//! Linux SCSI Generic (`SG_IO`) optical drive transport.
//!
//! Issues raw MMC-5 CDBs directly via `ioctl(fd, SG_IO, &sg_io_hdr)` on `/dev/srN` or `/dev/sgN`,
//! giving HoloDisc exclusive sector-level BD-R & DVD-R burning without `xorriso` or `cdrskin`.

use libc::{c_int, c_uchar, c_uint, c_ushort, c_void};
use std::ffi::CString;
use std::fs;
use std::path::{Path, PathBuf};
use std::ptr::null_mut;

use crate::mmc::{inquiry, is_read_only_query, parse_inquiry};
use super::{
    parse_scsi_sense, parse_sysfs_max_transfer_bytes, parse_sysfs_optical_drives,
    validate_linux_optical_path, MmcTransport, OpenMode, OpticalDrive, ScsiResult,
    TransferDirection,
};

const SG_IO: libc::Ioctl = 0x2285;
const SG_INTERFACE_ID: c_int = b'S' as c_int;
const SG_DXFER_NONE: c_int = -1;
const SG_DXFER_TO_DEV: c_int = -2;
const SG_DXFER_FROM_DEV: c_int = -3;
const DRIVER_SENSE: u16 = 0x08;

/// Exclusive handle for burns, eject and (when possible) probes.
const EXCLUSIVE_OPEN_FLAGS: c_int = libc::O_RDWR | libc::O_NONBLOCK | libc::O_EXCL | libc::O_CLOEXEC;
/// Shared read-only handle for queries against a mounted or busy drive. Without write access the
/// kernel's SG_IO command filter also refuses data-out commands for non-root users.
const SHARED_READ_ONLY_OPEN_FLAGS: c_int = libc::O_RDONLY | libc::O_NONBLOCK | libc::O_CLOEXEC;

/// Re-issues allowed for a read or no-data `SG_IO` call interrupted by a signal.
const MAX_EINTR_RETRIES: u32 = 64;

/// Whether an `SG_IO` call that failed with `EINTR` may be issued again.
/// A data-out command (WRITE(10)/(12), SET STREAMING) may already have reached the drive when the
/// wait was interrupted; re-sending it risks a double write, so it is never retried and the caller
/// gets an error. Reads and no-data commands retry, up to `MAX_EINTR_RETRIES` times.
fn may_retry_after_eintr(direction: TransferDirection, retries_so_far: u32) -> bool {
    direction != TransferDirection::Write && retries_so_far < MAX_EINTR_RETRIES
}

fn submit_sg_io(
    direction: TransferDirection,
    mut submit: impl FnMut() -> std::io::Result<()>,
) -> Result<(), ScsiResult> {
    let mut eintr_retries = 0u32;
    loop {
        match submit() {
            Ok(()) => return Ok(()),
            Err(err) if err.raw_os_error() == Some(libc::EINTR) => {
                if may_retry_after_eintr(direction, eintr_retries) {
                    eintr_retries += 1;
                    continue;
                }
                if direction == TransferDirection::Write {
                    // The drive may still complete the write after ioctl returns EINTR.
                    return Err(ScsiResult::interrupted_write());
                }
                return Err(ScsiResult::transport_err(format!(
                    "SG_IO ioctl was interrupted by signals {eintr_retries} times in a row (EINTR)."
                )));
            }
            Err(err) => return Err(ScsiResult::transport_err(format!("SG_IO ioctl failed: {err}"))),
        }
    }
}

/// Whether an exclusive open that failed with `errno` may be retried read-only without `O_EXCL`.
/// Only `OpenMode::Query` falls back, only on `EBUSY`, and only when the disc is mounted. Any other
/// `EBUSY` means another process (an external burner, holodisc-mcp `burn_disc`, a second HoloDisc)
/// holds `O_EXCL`, likely mid-burn, so the probe fails at once and sends nothing into that burn
/// (macOS ObtainExclusiveAccess parity). Burns and eject (`OpenMode::Exclusive`) never fall back.
fn should_reopen_shared(
    mode: OpenMode,
    errno: c_int,
    disc_is_mounted: impl FnOnce() -> bool,
) -> bool {
    mode.allows_shared_fallback() && errno == libc::EBUSY && disc_is_mounted()
}

/// True when a `/proc/self/mountinfo` entry is backed by block device `dev` ("major:minor",
/// field 3).
fn mountinfo_mounts_device(mountinfo: &str, dev: &str) -> bool {
    mountinfo.lines().any(|line| line.split_whitespace().nth(2) == Some(dev))
}

/// True when `/dev/<sr_name>` backs a mount in this process's mount namespace. Reads sysfs/procfs
/// only; never opens the drive.
fn block_device_is_mounted(sr_name: &str) -> bool {
    let Ok(dev) = fs::read_to_string(Path::new("/sys/block").join(sr_name).join("dev")) else {
        return false;
    };
    let dev = dev.trim();
    !dev.is_empty()
        && fs::read_to_string("/proc/self/mountinfo")
            .is_ok_and(|mountinfo| mountinfo_mounts_device(&mountinfo, dev))
}

/// A shared (non-`O_EXCL`) handle sends only read-only queries: no data-out command, and only
/// opcodes `crate::mmc::is_read_only_query` lists (never WRITE, CLOSE, OPC, SET STREAMING,
/// SYNCHRONIZE CACHE, PREVENT/ALLOW or START STOP UNIT).
fn shared_handle_allows(cdb: &[u8], direction: TransferDirection) -> bool {
    direction != TransferDirection::Write && cdb.first().is_some_and(|&op| is_read_only_query(op))
}

/// Readable `open(2)` failure. `EBUSY` means the disc is mounted or another program holds the
/// drive; `block_device` is the `/dev/srN` node to unmount when `canonical` is a `/dev/sgN` node.
fn open_error_message(canonical: &str, block_device: Option<&str>, err: &std::io::Error) -> String {
    match err.raw_os_error() {
        Some(e) if e == libc::EACCES || e == libc::EPERM => format!(
            "Permission denied opening {canonical}. Install HoloDisc udev rules or add your user to the cdrom group (sudo usermod -aG cdrom $USER; on Arch Linux use the optical group), then replug the drive or log back in."
        ),
        Some(e) if e == libc::EBUSY => {
            let unmount_target = block_device.unwrap_or(canonical);
            format!(
                "Optical drive {canonical} is busy: the disc is mounted or another program is using the drive. Unmount the disc first (e.g. udisksctl unmount -b {unmount_target}), close other burning apps, and retry."
            )
        }
        _ => format!("Could not open optical drive {canonical}: {err}"),
    }
}

/// `open(2)` returning the descriptor or the OS error.
fn open_fd(path: &CString, flags: c_int) -> Result<c_int, std::io::Error> {
    let fd = unsafe { libc::open(path.as_ptr(), flags) };
    if fd < 0 {
        Err(std::io::Error::last_os_error())
    } else {
        Ok(fd)
    }
}

#[repr(C)]
struct SgIoHdr {
    interface_id: c_int,
    dxfer_direction: c_int,
    cmd_len: c_uchar,
    mx_sb_len: c_uchar,
    iovec_count: c_ushort,
    dxfer_len: c_uint,
    dxferp: *mut c_void,
    cmdp: *const c_uchar,
    sbp: *mut c_uchar,
    timeout: c_uint,
    flags: c_uint,
    pack_id: c_int,
    usr_ptr: *mut c_void,
    status: c_uchar,
    masked_status: c_uchar,
    msg_status: c_uchar,
    sb_len_wr: c_uchar,
    host_status: c_ushort,
    driver_status: c_ushort,
    resid: c_int,
    duration: c_uint,
    info: c_uint,
}

pub struct LinuxSgIoTransport {
    fd: c_int,
    max_transfer_bytes: Option<usize>,
    /// Opened without `O_EXCL` (shared `Query` fallback or `SharedQuery`): only read-only queries.
    shared_read_only: bool,
}

// Opened optical file descriptor moves to a single dedicated burn worker thread.
unsafe impl Send for LinuxSgIoTransport {}

fn resolve_optical_path(device_path: &str) -> Result<String, String> {
    if !device_path.starts_with("/dev/") || device_path.contains("..") {
        return Err(format!(
            "Refusing to open non-optical device path '{device_path}'. Expected /dev/srN or /dev/sgN."
        ));
    }
    let resolved = if device_path.starts_with("/dev/sr") || device_path.starts_with("/dev/sg") {
        device_path.to_string()
    } else {
        fs::canonicalize(device_path)
            .map(|p| p.to_string_lossy().into_owned())
            .unwrap_or_else(|_| device_path.to_string())
    };
    validate_linux_optical_path(&resolved)?;
    Ok(resolved)
}

fn find_sr_block_name(canonical_path: &str) -> Option<String> {
    if let Some(sr) = canonical_path.strip_prefix("/dev/") {
        if sr.starts_with("sr") {
            return Some(sr.to_string());
        }
        if sr.starts_with("sg") {
            let block_dir = PathBuf::from("/sys/class/scsi_generic")
                .join(sr)
                .join("device/block");
            if let Ok(entries) = fs::read_dir(block_dir) {
                for entry in entries.flatten() {
                    if let Some(name) = entry.file_name().to_str() {
                        if name.starts_with("sr") {
                            return Some(name.to_string());
                        }
                    }
                }
            }
        }
    }
    None
}

impl LinuxSgIoTransport {
    /// Opens `/dev/srN` or `/dev/sgN` in `mode`:
    /// - `Exclusive` (burn, eject): `O_RDWR | O_EXCL`; `EBUSY` fails with "Unmount the disc first".
    /// - `Query` (probe): `O_RDWR | O_EXCL`; on `EBUSY` from a mounted disc reopens `O_RDONLY`
    ///   without `O_EXCL`; any other `EBUSY` fails like `Exclusive`.
    /// - `SharedQuery` (drive listing): `O_RDONLY` without `O_EXCL`.
    pub fn open(device_path: &str, mode: OpenMode) -> Result<Self, String> {
        let canonical = resolve_optical_path(device_path)?;
        let c_path = CString::new(canonical.as_str())
            .map_err(|_| format!("Invalid device path '{canonical}'"))?;
        let sr_name = find_sr_block_name(&canonical);
        let block_device = sr_name.as_ref().map(|sr| format!("/dev/{sr}"));

        let (fd, shared_read_only) = if mode == OpenMode::SharedQuery {
            let fd = open_fd(&c_path, SHARED_READ_ONLY_OPEN_FLAGS)
                .map_err(|err| open_error_message(&canonical, block_device.as_deref(), &err))?;
            (fd, true)
        } else {
            match open_fd(&c_path, EXCLUSIVE_OPEN_FLAGS) {
                Ok(fd) => (fd, false),
                Err(err)
                    if err.raw_os_error().is_some_and(|errno| {
                        should_reopen_shared(mode, errno, || {
                            sr_name.as_deref().is_some_and(block_device_is_mounted)
                        })
                    }) =>
                {
                    // Auto-mounted disc: answer read-only queries through a shared handle. EBUSY
                    // from another O_EXCL holder (a burn in progress) takes the error arm below.
                    // Burns and eject still require O_EXCL.
                    let fd = open_fd(&c_path, SHARED_READ_ONLY_OPEN_FLAGS).map_err(|shared_err| {
                        open_error_message(&canonical, block_device.as_deref(), &shared_err)
                    })?;
                    (fd, true)
                }
                Err(err) => {
                    return Err(open_error_message(&canonical, block_device.as_deref(), &err));
                }
            }
        };

        let max_transfer_bytes = sr_name.and_then(|sr| {
            parse_sysfs_max_transfer_bytes(&PathBuf::from("/sys/block").join(sr).join("queue"))
        });

        Ok(Self {
            fd,
            max_transfer_bytes,
            shared_read_only,
        })
    }
}

impl Drop for LinuxSgIoTransport {
    fn drop(&mut self) {
        if self.fd >= 0 {
            unsafe {
                libc::close(self.fd);
            }
        }
    }
}

impl MmcTransport for LinuxSgIoTransport {
    fn verify_bdr_after_close(&self) -> bool { true }

    fn execute(
        &mut self,
        cdb: &[u8],
        direction: TransferDirection,
        buffer: Option<&mut [u8]>,
        timeout_ms: u32,
    ) -> ScsiResult {
        if cdb.len() > 16 {
            return ScsiResult::transport_err("CDB exceeds 16 bytes");
        }
        if self.shared_read_only && !shared_handle_allows(cdb, direction) {
            return ScsiResult::transport_err(
                "The optical drive is open without exclusive access because the disc is mounted or another program is using the drive. Unmount the disc and close other burning apps before burning or ejecting.",
            );
        }
        let (data_ptr, data_len) = match buffer {
            Some(b) => (b.as_mut_ptr() as *mut c_void, b.len() as c_uint),
            None => (null_mut(), 0),
        };
        let dxfer_direction = match direction {
            TransferDirection::Write => SG_DXFER_TO_DEV,
            TransferDirection::Read => SG_DXFER_FROM_DEV,
            TransferDirection::None => SG_DXFER_NONE,
        };

        let mut cdb_arr = [0u8; 16];
        cdb_arr[..cdb.len()].copy_from_slice(cdb);
        let mut sense_buf = [0u8; 32];

        let mut hdr = SgIoHdr {
            interface_id: SG_INTERFACE_ID,
            dxfer_direction,
            cmd_len: cdb.len() as c_uchar,
            mx_sb_len: sense_buf.len() as c_uchar,
            iovec_count: 0,
            dxfer_len: data_len,
            dxferp: data_ptr,
            cmdp: cdb_arr.as_ptr(),
            sbp: sense_buf.as_mut_ptr(),
            timeout: timeout_ms.max(5_000),
            flags: 0,
            pack_id: 0,
            usr_ptr: null_mut(),
            status: 0,
            masked_status: 0,
            msg_status: 0,
            sb_len_wr: 0,
            host_status: 0,
            driver_status: 0,
            resid: 0,
            duration: 0,
            info: 0,
        };

        if let Err(failure) = submit_sg_io(direction, || {
            let res = unsafe { libc::ioctl(self.fd, SG_IO, &mut hdr) };
            if res < 0 {
                Err(std::io::Error::last_os_error())
            } else {
                Ok(())
            }
        }) {
            return failure;
        }

        let sense_written = (hdr.sb_len_wr as usize).min(sense_buf.len());
        let sense = parse_scsi_sense(&sense_buf[..sense_written]);
        let transferred = (data_len as i64)
            .saturating_sub(hdr.resid.max(0) as i64)
            .max(0) as usize;
        let non_sense_driver_err = hdr.driver_status & !DRIVER_SENSE;

        if hdr.host_status != 0 || non_sense_driver_err != 0 {
            return ScsiResult::transport_err(format!(
                "SG_IO transport error (host_status=0x{:04X}, driver_status=0x{:04X})",
                hdr.host_status, hdr.driver_status
            ));
        }

        // Treat SCSI GOOD (0x00) with no sense or NO SENSE (0x00) / RECOVERED ERROR (0x01) as success
        // so Linux SG_IO drives that report recovered write retries do not abort an active burn.
        let benign_sense = sense.map_or(true, |s| s.key <= 0x01);
        if hdr.status == 0 && ((hdr.driver_status & DRIVER_SENSE) == 0 || benign_sense) {
            ScsiResult::success(transferred)
        } else {
            ScsiResult {
                ok: false,
                scsi_status: hdr.status,
                sense,
                bytes_transferred: transferred,
                transport_error: None,
                write_interrupted: false,
            }
        }
    }

    fn max_transfer_bytes(&self) -> Option<usize> {
        self.max_transfer_bytes
    }

    fn is_shared_read_only(&self) -> bool {
        self.shared_read_only
    }
}

pub fn enumerate_physical_drives() -> Vec<OpticalDrive> {
    let mut drives = parse_sysfs_optical_drives(Path::new("/sys/class/block"), Path::new("/dev"));
    for drive in &mut drives {
        if drive.vendor != "Optical" && !drive.product.is_empty() && !drive.revision.is_empty() {
            continue;
        }
        // Listing only sends INQUIRY: never take O_EXCL here, so it cannot block a mount or a burn.
        if let Ok(mut transport) = LinuxSgIoTransport::open(&drive.id, OpenMode::SharedQuery) {
            let mut buf = vec![0u8; 96];
            let res = transport.execute(&inquiry(96), TransferDirection::Read, Some(&mut buf), 5_000);
            if res.ok {
                let info = parse_inquiry(&buf);
                if !info.vendor.is_empty() {
                    drive.vendor = info.vendor;
                }
                if !info.product.is_empty() {
                    drive.product = info.product;
                }
                if !info.revision.is_empty() {
                    drive.revision = info.revision;
                }
                drive.display_name =
                    format!("{} {} ({})", drive.vendor, drive.product, drive.id)
                        .trim()
                        .to_string();
            }
        }
    }
    drives
}

#[cfg(test)]
mod linux_tests {
    use super::*;
    use super::super::list_available_drives;
    use std::mem::size_of;

    #[test]
    fn interrupted_write_is_submitted_once() {
        let mut calls = 0;
        let result = submit_sg_io(TransferDirection::Write, || {
            calls += 1;
            if calls == 1 { Err(std::io::Error::from_raw_os_error(libc::EINTR)) } else { Ok(()) }
        }).unwrap_err();
        assert_eq!(calls, 1);
        assert!(result.write_interrupted);
    }

    #[test]
    fn interrupted_read_can_retry() {
        let mut calls = 0;
        submit_sg_io(TransferDirection::Read, || {
            calls += 1;
            if calls == 1 { Err(std::io::Error::from_raw_os_error(libc::EINTR)) } else { Ok(()) }
        }).unwrap();
        assert_eq!(calls, 2);
    }

    #[test]
    fn sg_io_hdr_matches_linux_abi() {
        #[cfg(target_pointer_width = "64")]
        assert_eq!(size_of::<SgIoHdr>(), 88);
        #[cfg(target_pointer_width = "32")]
        assert_eq!(size_of::<SgIoHdr>(), 64);
    }

    #[test]
    fn linux_drive_enumeration_includes_virtual_fallback() {
        let drives = list_available_drives();
        assert!(drives.iter().any(|d| d.id == "virtual://bdr"));
        assert!(drives.iter().any(|d| d.id == "virtual://dvdr"));
    }

    #[test]
    fn eintr_is_never_retried_for_data_out_commands() {
        assert!(!may_retry_after_eintr(TransferDirection::Write, 0));
        assert!(may_retry_after_eintr(TransferDirection::Read, 0));
        assert!(may_retry_after_eintr(TransferDirection::None, 0));
        assert!(may_retry_after_eintr(TransferDirection::Read, MAX_EINTR_RETRIES - 1));
        assert!(!may_retry_after_eintr(TransferDirection::Read, MAX_EINTR_RETRIES));
        assert!(!may_retry_after_eintr(TransferDirection::None, MAX_EINTR_RETRIES));
    }

    #[test]
    fn only_query_opens_of_a_mounted_disc_fall_back_to_a_shared_handle() {
        assert!(should_reopen_shared(OpenMode::Query, libc::EBUSY, || true));
        // EBUSY without a mount: another process holds O_EXCL (likely mid-burn), so no fallback.
        assert!(!should_reopen_shared(OpenMode::Query, libc::EBUSY, || false));
        assert!(!should_reopen_shared(OpenMode::Exclusive, libc::EBUSY, || true));
        assert!(!should_reopen_shared(OpenMode::SharedQuery, libc::EBUSY, || true));
        assert!(!should_reopen_shared(OpenMode::Query, libc::EACCES, || true));
        assert!(!should_reopen_shared(OpenMode::Query, libc::EPERM, || true));
        assert!(!should_reopen_shared(OpenMode::Query, libc::ENOENT, || true));
    }

    #[test]
    fn mount_check_matches_the_drive_major_minor_in_mountinfo() {
        let mi = "22 1 254:4 / / rw,relatime shared:1 - ext4 /dev/vda4 rw\n\
                  612 30 11:0 / /media/u/DISC ro,nosuid shared:300 - udf /dev/sr0 ro\n";
        assert!(mountinfo_mounts_device(mi, "11:0"));
        assert!(!mountinfo_mounts_device(mi, "11:1"));
        assert!(!mountinfo_mounts_device("", "11:0"));
    }

    #[test]
    fn shared_handle_sends_only_read_only_queries() {
        use crate::mmc::{
            close_track_session, get_configuration, prevent_allow_medium_removal,
            read_track_information, set_streaming, start_stop_unit, synchronize_cache,
            test_unit_ready, write10, write12, CloseFunction,
        };
        assert!(shared_handle_allows(&inquiry(96), TransferDirection::Read));
        assert!(shared_handle_allows(&test_unit_ready(), TransferDirection::None));
        assert!(shared_handle_allows(&get_configuration(2, 0, 8), TransferDirection::Read));
        assert!(shared_handle_allows(&read_track_information(1, 48), TransferDirection::Read));
        // A data-out transfer is refused even when the opcode is a query.
        assert!(!shared_handle_allows(&inquiry(96), TransferDirection::Write));
        assert!(!shared_handle_allows(&write12(0, 32, true), TransferDirection::Write));
        assert!(!shared_handle_allows(&write10(0, 32), TransferDirection::Write));
        assert!(!shared_handle_allows(&set_streaming(28), TransferDirection::Write));
        assert!(!shared_handle_allows(&synchronize_cache(false), TransferDirection::None));
        assert!(!shared_handle_allows(
            &close_track_session(CloseFunction::Finalize, 0, false),
            TransferDirection::None
        ));
        assert!(!shared_handle_allows(&start_stop_unit(true, false, false), TransferDirection::None));
        assert!(!shared_handle_allows(&prevent_allow_medium_removal(false), TransferDirection::None));
        assert!(!shared_handle_allows(&[], TransferDirection::None));
    }

    #[test]
    fn busy_open_error_tells_the_user_to_unmount_the_disc() {
        let busy = std::io::Error::from_raw_os_error(libc::EBUSY);
        let msg = open_error_message("/dev/sg1", Some("/dev/sr0"), &busy);
        assert!(msg.contains("Unmount the disc"));
        assert!(msg.contains("udisksctl unmount -b /dev/sr0"));
        let denied = std::io::Error::from_raw_os_error(libc::EACCES);
        assert!(open_error_message("/dev/sr0", None, &denied).contains("Permission denied"));
    }
}
