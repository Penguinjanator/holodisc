//! Cross-platform MMC-5 optical drive transport abstraction:
//! - On Windows (`cfg(windows)`): Win32 SCSI Pass-Through Interface (SPTI).
//! - On Linux (`cfg(target_os = "linux")`): Linux SCSI Generic (`SG_IO` on `/dev/srN` / `/dev/sgN`).
//! - Everywhere: `VirtualBurnerTransport` for deterministic dry-runs & automated tests.

use serde::{Deserialize, Serialize};
use std::fs;
use std::path::Path;
use std::sync::Mutex;
use std::thread;
use std::time::Duration;

use crate::mmc::{
    be16, be32, is_cd_profile, is_dvdr_profile, SenseCode, FEATURE_REAL_TIME_STREAMING, PROFILE_BD_R_SRM,
    PROFILE_CD_RW, PROFILE_DVD_R_SEQ,
};

#[cfg(target_os = "linux")]
mod linux_sgio;
#[cfg(windows)]
mod win32_spti;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TransferDirection {
    None,
    Read,
    Write,
}

#[derive(Debug, Clone)]
pub struct ScsiResult {
    pub ok: bool,
    pub scsi_status: u8,
    pub sense: Option<SenseCode>,
    pub bytes_transferred: usize,
    pub transport_error: Option<String>,
    /// The drive may still be executing an interrupted data-out command.
    pub write_interrupted: bool,
}

impl ScsiResult {
    pub fn success(bytes_transferred: usize) -> Self {
        Self {
            ok: true,
            scsi_status: 0,
            sense: None,
            bytes_transferred,
            transport_error: None,
            write_interrupted: false,
        }
    }

    pub fn check_condition(sense: SenseCode) -> Self {
        Self {
            ok: false,
            scsi_status: 0x02,
            sense: Some(sense),
            bytes_transferred: 0,
            transport_error: None,
            write_interrupted: false,
        }
    }

    pub fn transport_err(msg: impl Into<String>) -> Self {
        Self {
            ok: false,
            scsi_status: 0xFF,
            sense: None,
            bytes_transferred: 0,
            transport_error: Some(msg.into()),
            write_interrupted: false,
        }
    }

    #[cfg(any(target_os = "linux", test))]
    pub fn interrupted_write() -> Self {
        Self {
            write_interrupted: true,
            ..Self::transport_err("SG_IO write interrupted; the drive's write outcome is unknown")
        }
    }
}

pub trait MmcTransport: Send {
    fn verify_bdr_after_close(&self) -> bool { false }
    fn execute(
        &mut self,
        cdb: &[u8],
        direction: TransferDirection,
        buffer: Option<&mut [u8]>,
        timeout_ms: u32,
    ) -> ScsiResult;

    /// Maximum single SCSI data-transfer length (bytes) supported by the host adapter/bridge.
    /// Returns `None` when unbounded/unknown.
    fn max_transfer_bytes(&self) -> Option<usize> {
        None
    }

    /// True when this handle was opened without exclusive access (the Linux read-only fallback
    /// for an auto-mounted disc, or a `SharedQuery` listing handle, see `OpenMode`). Such a handle
    /// only sends read-only queries; burns and eject need an `OpenMode::Exclusive` handle.
    fn is_shared_read_only(&self) -> bool {
        false
    }
}

/// How a physical optical drive is opened. Linux maps each mode to `open(2)` flags on
/// `/dev/srN` / `/dev/sgN`; Windows SPTI opens every mode as the same shared read/write handle.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum OpenMode {
    /// Burn or eject. Linux requires `O_EXCL`: a mounted or busy drive fails with an
    /// "unmount the disc" error, and there is no fallback.
    Exclusive,
    /// Disc probe and other read-only queries. Linux opens with `O_EXCL` when it can. It reopens
    /// read-only without `O_EXCL` only when that open fails with `EBUSY` and the disc is mounted
    /// (auto-mounted media). Such a shared handle refuses every command that writes, closes,
    /// calibrates or ejects. An `EBUSY` from another `O_EXCL` holder (another program's burn)
    /// fails at once, like `Exclusive`, so a probe never sends commands into that burn.
    Query,
    /// Drive listing. Linux opens read-only without `O_EXCL` from the start, so listing drives
    /// never blocks a mount or a burn that is opening the drive. Same refusals as a shared `Query`.
    SharedQuery,
}

impl OpenMode {
    /// True when an exclusive open that fails with `EBUSY` on a mounted disc may be retried
    /// read-only and shared. Only `Query` falls back; burns and eject (`Exclusive`) never do.
    pub fn allows_shared_fallback(self) -> bool {
        matches!(self, OpenMode::Query)
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OpticalDrive {
    /// Device identifier (`\\.\E:` on Windows, `/dev/sr0` on Linux, `virtual://bdr` or `virtual://dvdr` for dry-run).
    pub id: String,
    pub display_name: String,
    pub vendor: String,
    pub product: String,
    pub revision: String,
    pub is_virtual: bool,
    pub virtual_profile: Option<u16>,
}

impl OpticalDrive {
    pub fn virtual_bdr() -> Self {
        Self {
            id: "virtual://bdr".to_string(),
            display_name: "Virtual Dry-Run Burner (BD-R 25 GB)".to_string(),
            vendor: "HOLODISC".to_string(),
            product: "VIRTUAL BD-R".to_string(),
            revision: "2.1".to_string(),
            is_virtual: true,
            virtual_profile: Some(PROFILE_BD_R_SRM),
        }
    }

    pub fn virtual_cd() -> Self {
        Self {
            id: "virtual://cdr700".into(),
            vendor: "HoloDisc".into(),
            product: "Virtual CD-RW".into(),
            revision: "1.0".into(),
            display_name: "Virtual Dry-Run Burner (CD-RW)".into(),
            is_virtual: true,
            virtual_profile: Some(PROFILE_CD_RW),
        }
    }

    pub fn virtual_dvdr() -> Self {
        Self {
            id: "virtual://dvdr".to_string(),
            display_name: "Virtual Dry-Run Burner (DVD-R 4.7 GB)".to_string(),
            vendor: "HOLODISC".to_string(),
            product: "VIRTUAL DVD-R".to_string(),
            revision: "2.1".to_string(),
            is_virtual: true,
            virtual_profile: Some(PROFILE_DVD_R_SEQ),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HostPlatformInfo {
    pub os: String,
    pub arch: String,
    pub transport_name: String,
    pub device_example: String,
    pub desktop_env: Option<String>,
    pub design_language: String,
}

fn parse_desktop_value(raw: Option<&str>) -> Option<String> {
    let raw = raw?;
    let mut first_non_empty: Option<String> = None;
    for segment in raw.split(':') {
        let trimmed = segment.trim();
        if trimmed.is_empty() {
            continue;
        }
        if first_non_empty.is_none() {
            first_non_empty = Some(trimmed.to_string());
        }
        let canonical = match trimmed.to_ascii_lowercase().as_str() {
            "gnome" => Some("GNOME"),
            "kde" => Some("KDE"),
            "cosmic" => Some("COSMIC"),
            "hyprland" => Some("Hyprland"),
            "xfce" => Some("XFCE"),
            "cinnamon" => Some("Cinnamon"),
            "mate" => Some("MATE"),
            "lxqt" => Some("LXQt"),
            "sway" => Some("Sway"),
            _ => None,
        };
        if let Some(name) = canonical {
            return Some(name.to_string());
        }
    }
    first_non_empty
}

/// Detects the active Linux desktop environment from `XDG_CURRENT_DESKTOP` or `DESKTOP_SESSION`.
pub fn detect_desktop_env(
    xdg_current_desktop: Option<&str>,
    desktop_session: Option<&str>,
) -> Option<String> {
    parse_desktop_value(xdg_current_desktop).or_else(|| parse_desktop_value(desktop_session))
}

pub fn host_platform_info() -> HostPlatformInfo {
    let os = std::env::consts::OS.to_string();
    let arch = std::env::consts::ARCH.to_string();
    let (transport_name, device_example) = match std::env::consts::OS {
        "windows" => ("Win32 SCSI SPTI", r"\\.\E:"),
        "linux" => ("Linux SCSI SG_IO", "/dev/sr0"),
        "macos" => ("IOKit SCSI", "IOKit BD-R"),
        _ => ("Virtual SCSI MMC-5", "virtual://bdr"),
    };
    #[cfg(target_os = "linux")]
    let desktop_env = detect_desktop_env(
        std::env::var("XDG_CURRENT_DESKTOP").ok().as_deref(),
        std::env::var("DESKTOP_SESSION").ok().as_deref(),
    );
    #[cfg(not(target_os = "linux"))]
    let desktop_env = None;

    let design_language = match std::env::consts::OS {
        "linux" => "adwaita",
        "windows" => "fluent",
        "macos" => "macos",
        _ => "studio",
    };

    HostPlatformInfo {
        os,
        arch,
        transport_name: transport_name.to_string(),
        device_example: device_example.to_string(),
        desktop_env,
        design_language: design_language.to_string(),
    }
}

/// Decodes fixed-format (`0x70`/`0x71`, >=14 bytes) and descriptor-format (`0x72`/`0x73`, >=8 bytes)
/// SCSI sense buffers.
pub fn parse_scsi_sense(sense: &[u8]) -> Option<SenseCode> {
    if sense.len() < 4 {
        return None;
    }
    let code = sense[0] & 0x7F;
    if code == 0x70 || code == 0x71 {
        return SenseCode::from_sense_buffer(sense);
    }
    if (code == 0x72 || code == 0x73) && sense.len() >= 8 {
        let key = sense[1] & 0x0F;
        let asc = sense[2];
        let ascq = sense[3];
        if key == 0 && asc == 0 && ascq == 0 {
            return None;
        }
        return Some(SenseCode { key, asc, ascq });
    }
    None
}

/// Ensures Linux raw SCSI opens target strictly `/dev/sr[0-9]+` or `/dev/sg[0-9]+`.
pub fn validate_linux_optical_path(path: &str) -> Result<(), String> {
    let suffix = path
        .strip_prefix("/dev/sr")
        .or_else(|| path.strip_prefix("/dev/sg"));
    match suffix {
        Some(digits) if !digits.is_empty() && digits.bytes().all(|b| b.is_ascii_digit()) => Ok(()),
        _ => Err(format!(
            "Refusing to open non-optical device path '{path}'. Expected /dev/srN or /dev/sgN."
        )),
    }
}

/// Parses numeric `srN` entries from a sysfs block directory (`device/type == "5"`) whose device node exists.
pub fn parse_sysfs_optical_drives(sys_block_dir: &Path, dev_dir: &Path) -> Vec<OpticalDrive> {
    let entries = match fs::read_dir(sys_block_dir) {
        Ok(rd) => rd,
        Err(_) => return Vec::new(),
    };

    let mut found: Vec<(u32, OpticalDrive)> = Vec::new();
    for entry in entries.flatten() {
        let name_os = entry.file_name();
        let Some(name) = name_os.to_str() else {
            continue;
        };
        let Some(index_str) = name.strip_prefix("sr") else {
            continue;
        };
        if index_str.is_empty() || !index_str.bytes().all(|b| b.is_ascii_digit()) {
            continue;
        }
        let Ok(index) = index_str.parse::<u32>() else {
            continue;
        };

        let sys_entry = entry.path();
        let dev_type = fs::read_to_string(sys_entry.join("device/type"))
            .unwrap_or_default()
            .trim()
            .to_string();
        // SCSI Peripheral Device Type 5 = C/DVD/BD MMC optical drive.
        if dev_type != "5" {
            continue;
        }

        let dev_path = dev_dir.join(name);
        if !dev_path.exists() {
            continue;
        }

        let read_attr = |rel: &str| -> String {
            fs::read_to_string(sys_entry.join(rel))
                .unwrap_or_default()
                .trim()
                .to_string()
        };
        let vendor = {
            let v = read_attr("device/vendor");
            if v.is_empty() {
                "Optical".to_string()
            } else {
                v
            }
        };
        let product = {
            let p = read_attr("device/model");
            if p.is_empty() {
                format!("Drive ({name})")
            } else {
                p
            }
        };
        let revision = read_attr("device/rev");
        let id = dev_path.to_string_lossy().into_owned();
        let display_name = format!("{vendor} {product} ({id})").trim().to_string();

        found.push((
            index,
            OpticalDrive {
                id,
                display_name,
                vendor,
                product,
                revision,
                is_virtual: false,
                virtual_profile: None,
            },
        ));
    }

    found.sort_by(|(idx_a, a), (idx_b, b)| {
        let key = |d: &OpticalDrive| -> u8 {
            let p = d.product.to_ascii_uppercase();
            let v = d.vendor.to_ascii_uppercase();
            if p.contains("VIRTUAL") || v.contains("VIRTUAL") {
                2
            } else if p.contains("BD") {
                0
            } else {
                1
            }
        };
        key(a).cmp(&key(b)).then_with(|| idx_a.cmp(idx_b))
    });

    found.into_iter().map(|(_, drive)| drive).collect()
}

/// Reads Linux sysfs `max_sectors_kb` and `max_hw_sectors_kb` to bound single `SG_IO` writes.
pub fn parse_sysfs_max_transfer_bytes(queue_dir: &Path) -> Option<usize> {
    let read_kb = |name: &str| -> Option<usize> {
        let raw = fs::read_to_string(queue_dir.join(name)).ok()?;
        let kb = raw.trim().parse::<usize>().ok()?;
        if kb > 0 {
            Some(kb.saturating_mul(1024))
        } else {
            None
        }
    };
    match (read_kb("max_sectors_kb"), read_kb("max_hw_sectors_kb")) {
        (Some(a), Some(b)) => Some(a.min(b)),
        (Some(a), None) => Some(a),
        (None, Some(b)) => Some(b),
        (None, None) => None,
    }
}

/// Deterministic in-memory MMC-5 responder for dry-runs and automated tests.
pub struct VirtualBurnerTransport {
    pub profile: u16,
    pub supports_write12_streaming: bool,
    pub max_write_speed_kbs: u32,
    pub simulated_mb_s: Option<f64>,
    pub formatted_spare_areas: bool,
    pub track_start_lba: u32,
    pub nwa_valid: bool,
    pub next_writable_address: u32,
    pub free_blocks_override: Option<u32>,
    pub media_id: Option<String>,
    pub bd_mark_polarity: u8,
    pub reported_max_transfer_bytes: Option<usize>,
    pub reject_transfers_over_bytes: Option<usize>,
    pub busy_write_responses_remaining: usize,
    /// Test fault injection: a CDB that starts with one of these prefixes answers CHECK CONDITION
    /// with the paired sense (first match wins). Empty by default.
    pub forced_check_conditions: Vec<(Vec<u8>, SenseCode)>,
    /// Reported by `is_shared_read_only` (simulates the Linux shared read-only fallback).
    pub shared_read_only: bool,
    pub log: Mutex<Vec<Vec<u8>>>,
    pub bytes_written: u64,
    pub finalized: bool,
    pub ejected: bool,
}

impl VirtualBurnerTransport {
    pub fn new(profile: u16) -> Self {
        let is_dvd = is_dvdr_profile(profile);
        let is_cd = is_cd_profile(profile);
        let max_write_speed_kbs = if is_cd {
            4_234 // 24x CD-RW
        } else if is_dvd {
            11_080 // 8x DVD-R
        } else {
            26_970 // 6x BD-R
        };
        Self {
            profile,
            supports_write12_streaming: !is_dvd && !is_cd,
            max_write_speed_kbs,
            simulated_mb_s: None,
            formatted_spare_areas: false,
            track_start_lba: 0,
            nwa_valid: true,
            next_writable_address: 0,
            free_blocks_override: None,
            bd_mark_polarity: 0,
            media_id: if is_dvd || is_cd {
                None
            } else {
                Some("CMCMAG BA5".to_string())
            },
            reported_max_transfer_bytes: None,
            reject_transfers_over_bytes: None,
            busy_write_responses_remaining: 0,
            forced_check_conditions: Vec::new(),
            shared_read_only: false,
            log: Mutex::new(Vec::new()),
            bytes_written: 0,
            finalized: false,
            ejected: false,
        }
    }

    fn nominal_capacity_blocks(&self) -> u32 {
        if is_cd_profile(self.profile) {
            crate::cd_channel::SECTORS_PER_DISC as u32
        } else if is_dvdr_profile(self.profile) {
            2_295_104
        } else {
            12_219_392
        }
    }

    pub fn recorded_log(&self) -> Vec<Vec<u8>> {
        self.log.lock().unwrap().clone()
    }
}

impl MmcTransport for VirtualBurnerTransport {
    fn execute(
        &mut self,
        cdb: &[u8],
        _direction: TransferDirection,
        buffer: Option<&mut [u8]>,
        _timeout_ms: u32,
    ) -> ScsiResult {
        if let Ok(mut guard) = self.log.lock() {
            guard.push(cdb.to_vec());
        }
        if cdb.is_empty() {
            return ScsiResult::transport_err("Empty CDB");
        }
        if let Some((_, sense)) = self
            .forced_check_conditions
            .iter()
            .find(|(prefix, _)| cdb.starts_with(prefix))
        {
            return ScsiResult::check_condition(*sense);
        }

        match cdb[0] {
            0x00 => ScsiResult::success(0), // TEST UNIT READY
            0x12 => {
                // INQUIRY
                if let Some(buf) = buffer {
                    buf.fill(0);
                    if buf.len() >= 36 {
                        buf[0] = 0x05; // MMC optical device
                        let v = b"HOLODISC";
                        let p = if is_dvdr_profile(self.profile) {
                            b"VIRTUAL DVD-R   "
                        } else {
                            b"VIRTUAL BD-R    "
                        };
                        let r = b"2.10";
                        buf[8..16].copy_from_slice(v);
                        buf[16..32].copy_from_slice(p);
                        buf[32..36].copy_from_slice(r);
                    }
                    return ScsiResult::success(buf.len());
                }
                ScsiResult::success(0)
            }
            0x46 => {
                // GET CONFIGURATION
                let starting_feature = be16(cdb, 2);
                if let Some(buf) = buffer {
                    buf.fill(0);
                    if buf.len() >= 8 {
                        buf[6] = (self.profile >> 8) as u8;
                        buf[7] = (self.profile & 0xFF) as u8;
                    }
                    if starting_feature == FEATURE_REAL_TIME_STREAMING
                        && self.supports_write12_streaming
                        && buf.len() >= 16
                    {
                        buf[8] = (FEATURE_REAL_TIME_STREAMING >> 8) as u8;
                        buf[9] = (FEATURE_REAL_TIME_STREAMING & 0xFF) as u8;
                        buf[10] = 0x01; // Current
                        buf[11] = 0x04; // Additional length
                        buf[12] = 0x01; // SW (Stream Writing)
                    }
                    return ScsiResult::success(buf.len());
                }
                ScsiResult::success(0)
            }
            0x51 => {
                // READ DISC INFORMATION
                if let Some(buf) = buffer {
                    buf.fill(0);
                    if buf.len() >= 34 {
                        buf[2] = if self.finalized {
                            0x0E
                        } else if self.next_writable_address == 0 {
                            0x00
                        } else {
                            0x01
                        };
                    }
                    return ScsiResult::success(buf.len());
                }
                ScsiResult::success(0)
            }
            0x52 => {
                // READ TRACK INFORMATION
                if let Some(buf) = buffer {
                    buf.fill(0);
                    let cap = self.nominal_capacity_blocks();
                    let free = self
                        .free_blocks_override
                        .unwrap_or_else(|| cap.saturating_sub(self.next_writable_address));
                    if buf.len() >= 28 {
                        buf[1] = 46;
                        buf[2] = 1; // track 1
                        buf[3] = 1; // session 1
                        buf[6] = if self.next_writable_address == 0 && !self.finalized {
                            0x40
                        } else {
                            0x00
                        };
                        buf[7] = if self.nwa_valid && !self.finalized {
                            0x01
                        } else {
                            0x00
                        };
                        buf[8..12].copy_from_slice(&self.track_start_lba.to_be_bytes());
                        buf[12..16].copy_from_slice(&self.next_writable_address.to_be_bytes());
                        buf[16..20].copy_from_slice(&free.to_be_bytes());
                        buf[24..28].copy_from_slice(&cap.to_be_bytes());
                    }
                    return ScsiResult::success(buf.len());
                }
                ScsiResult::success(0)
            }
            0xAD => {
                // READ DISC STRUCTURE (Media Type 0x01 BD, Format 0x00 DI)
                let Some(ref media_id) = self.media_id else {
                    return ScsiResult::check_condition(SenseCode {
                        key: 0x05,
                        asc: 0x20,
                        ascq: 0x00,
                    });
                };
                if media_id.is_empty() || cdb.len() < 8 || cdb[1] != 0x01 || cdb[7] != 0x00 {
                    return ScsiResult::check_condition(SenseCode {
                        key: 0x05,
                        asc: 0x20,
                        ascq: 0x00,
                    });
                }
                if let Some(buf) = buffer {
                    buf.fill(0);
                    if buf.len() >= 116 {
                        buf[0..2].copy_from_slice(&114u16.to_be_bytes());
                        buf[4] = b'D';
                        buf[5] = b'I';
                        buf[12] = b'B';
                        buf[13] = b'D';
                        buf[14] = b'R';
                        buf[16] = 0x12;
                        buf[19] = self.bd_mark_polarity;
                        let mut parts = media_id.splitn(2, ' ');
                        let mfr = parts.next().unwrap_or("");
                        let typ = parts.next().unwrap_or("");
                        for (i, ch) in mfr.bytes().take(6).enumerate() {
                            buf[104 + i] = ch;
                        }
                        for (i, ch) in typ.bytes().take(3).enumerate() {
                            buf[110 + i] = ch;
                        }
                    }
                    return ScsiResult::success(buf.len().min(116));
                }
                ScsiResult::success(0)
            }
            0x43 if is_cd_profile(self.profile) && cdb.get(1..3) == Some(&[0x02, 4]) => {
                let Some(buf) = buffer.filter(|buf| buf.len() >= 16) else {
                    return ScsiResult::success(0);
                };
                buf.fill(0);
                buf[1] = 30;
                buf[6] = if self.profile == PROFILE_CD_RW { 0xc0 } else { 0x80 };
                buf[12..15].copy_from_slice(&[79, 59, 74]);
                ScsiResult::success(buf.len())
            }
            0x5A if is_cd_profile(self.profile) => {
                let Some(buf) = buffer.filter(|buf| buf.len() >= 60) else {
                    return ScsiResult::success(0);
                };
                buf.fill(0);
                buf[1] = 58;
                buf[8] = 0x05;
                buf[9] = 50;
                ScsiResult::success(60)
            }
            0x55 if is_cd_profile(self.profile) => {
                if let Some(buf) = buffer.filter(|buf| buf.len() >= 18
                    && buf[10] & 15 == 1 && buf[11] == 4 && buf[12] == 8) {
                    ScsiResult::success(buf.len())
                } else {
                    ScsiResult::check_condition(SenseCode { key: 0x05, asc: 0x26, ascq: 0 })
                }
            }
            0x23 => {
                // READ FORMAT CAPACITIES
                if let Some(buf) = buffer {
                    buf.fill(0);
                    if buf.len() >= 12 {
                        buf[3] = 8;
                        let blocks = self.nominal_capacity_blocks();
                        buf[4..8].copy_from_slice(&blocks.to_be_bytes());
                        buf[8] = if self.formatted_spare_areas {
                            0x02
                        } else {
                            0x01
                        };
                    }
                    return ScsiResult::success(buf.len());
                }
                ScsiResult::success(0)
            }
            0xAC => {
                // GET PERFORMANCE (Write Speeds)
                if let Some(buf) = buffer {
                    buf.fill(0);
                    if buf.len() >= 24 {
                        buf[0..4].copy_from_slice(&20u32.to_be_bytes());
                        buf[20..24].copy_from_slice(&self.max_write_speed_kbs.to_be_bytes());
                    }
                    return ScsiResult::success(buf.len());
                }
                ScsiResult::success(0)
            }
            0xAA => {
                // WRITE(12)
                let blocks = be32(cdb, 6) as u64;
                let written = blocks * 2048;
                if let Some(limit) = self.reject_transfers_over_bytes {
                    if (written as usize) > limit {
                        return ScsiResult::transport_err(
                            "SCSI transfer exceeded adapter limit",
                        );
                    }
                }
                if self.busy_write_responses_remaining > 0 {
                    self.busy_write_responses_remaining -= 1;
                    return ScsiResult::check_condition(SenseCode {
                        key: 0x02,
                        asc: 0x04,
                        ascq: 0x08,
                    });
                }
                if !self.supports_write12_streaming && (cdb[10] & 0x80) != 0 {
                    return ScsiResult::check_condition(SenseCode {
                        key: 0x05,
                        asc: 0x24,
                        ascq: 0x00,
                    });
                }
                self.next_writable_address =
                    self.next_writable_address.saturating_add(blocks as u32);
                self.bytes_written += written;
                if let Some(mb_s) = self.simulated_mb_s {
                    if mb_s > 0.0 {
                        let secs = (written as f64) / (mb_s * 1_048_576.0);
                        thread::sleep(Duration::from_secs_f64(secs.min(0.25)));
                    }
                }
                ScsiResult::success(written as usize)
            }
            0x2A => {
                // WRITE(10)
                let blocks = be16(cdb, 7) as u64;
                let written = blocks * 2048;
                if let Some(limit) = self.reject_transfers_over_bytes {
                    if (written as usize) > limit {
                        return ScsiResult::transport_err(
                            "SCSI transfer exceeded adapter limit",
                        );
                    }
                }
                if self.busy_write_responses_remaining > 0 {
                    self.busy_write_responses_remaining -= 1;
                    return ScsiResult::check_condition(SenseCode {
                        key: 0x02,
                        asc: 0x04,
                        ascq: 0x08,
                    });
                }
                self.next_writable_address =
                    self.next_writable_address.saturating_add(blocks as u32);
                self.bytes_written += written;
                if let Some(mb_s) = self.simulated_mb_s {
                    if mb_s > 0.0 {
                        let secs = (written as f64) / (mb_s * 1_048_576.0);
                        thread::sleep(Duration::from_secs_f64(secs.min(0.25)));
                    }
                }
                ScsiResult::success(written as usize)
            }
            0x5B => {
                // CLOSE TRACK/SESSION
                if cdb.len() >= 3 && (cdb[2] == 0x02 || cdb[2] == 0x06) {
                    self.finalized = true;
                }
                ScsiResult::success(0)
            }
            0x1B => {
                // START STOP UNIT
                if cdb.len() >= 5 && cdb[4] == 0x02 {
                    self.ejected = true;
                }
                ScsiResult::success(0)
            }
            0xB6 | 0x54 | 0x35 | 0x1E => ScsiResult::success(0),
            _ => ScsiResult::success(0),
        }
    }

    fn max_transfer_bytes(&self) -> Option<usize> {
        self.reported_max_transfer_bytes
    }

    fn is_shared_read_only(&self) -> bool {
        self.shared_read_only
    }
}

pub fn list_available_drives() -> Vec<OpticalDrive> {
    #[cfg(windows)]
    let mut drives = win32_spti::enumerate_physical_drives();
    #[cfg(target_os = "linux")]
    let mut drives = linux_sgio::enumerate_physical_drives();
    #[cfg(not(any(windows, target_os = "linux")))]
    let mut drives = Vec::new();

    drives.push(OpticalDrive::virtual_bdr());
    drives.push(OpticalDrive::virtual_dvdr());
    drives.push(OpticalDrive::virtual_cd());
    drives
}

/// Opens `drive_id` for a burn or eject: same as
/// `open_transport_with_mode(drive_id, OpenMode::Exclusive)`. A disc probe should call
/// `open_transport_with_mode(drive_id, OpenMode::Query)` so an auto-mounted disc can still be read.
pub fn open_transport(drive_id: &str) -> Result<Box<dyn MmcTransport>, String> {
    open_transport_with_mode(drive_id, OpenMode::Exclusive)
}

/// Opens `drive_id` (`virtual://bdr`, `virtual://dvdr`, a Windows `\\.\E:` path or a Linux
/// `/dev/srN` / `/dev/sgN` node) in `mode`. See `OpenMode` for what each mode allows.
pub fn open_transport_with_mode(
    drive_id: &str,
    mode: OpenMode,
) -> Result<Box<dyn MmcTransport>, String> {
    if drive_id == "virtual://bdr" {
        let mut t = VirtualBurnerTransport::new(PROFILE_BD_R_SRM);
        t.simulated_mb_s = Some(64.0);
        return Ok(Box::new(t));
    }
    if drive_id == "virtual://cdr700" {
        return Ok(Box::new(VirtualBurnerTransport::new(PROFILE_CD_RW)));
    }
    if drive_id == "virtual://dvdr" {
        let mut t = VirtualBurnerTransport::new(PROFILE_DVD_R_SEQ);
        t.simulated_mb_s = Some(32.0);
        return Ok(Box::new(t));
    }
    #[cfg(windows)]
    {
        // SPTI opens one shared read/write handle for every mode.
        let _ = mode;
        let t = win32_spti::Win32SptiTransport::open(drive_id)?;
        Ok(Box::new(t))
    }
    #[cfg(target_os = "linux")]
    {
        let t = linux_sgio::LinuxSgIoTransport::open(drive_id, mode)?;
        Ok(Box::new(t))
    }
    #[cfg(not(any(windows, target_os = "linux")))]
    {
        let _ = mode;
        Err(format!(
            "Physical optical burning for '{drive_id}' is supported on Windows (SPTI) and Linux (SG_IO). Use a Virtual Dry-Run Burner on this host."
        ))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::{SystemTime, UNIX_EPOCH};

    fn unique_temp_dir(label: &str) -> std::path::PathBuf {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!(
            "holodisc-{label}-{}-{nanos}",
            std::process::id()
        ));
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn decodes_fixed_and_descriptor_scsi_sense() {
        let mut fixed = [0u8; 18];
        fixed[0] = 0x70;
        fixed[2] = 0x02;
        fixed[12] = 0x04;
        fixed[13] = 0x08;
        assert_eq!(
            parse_scsi_sense(&fixed),
            Some(SenseCode {
                key: 0x02,
                asc: 0x04,
                ascq: 0x08
            })
        );

        let desc = [0x72, 0x05, 0x24, 0x00, 0x00, 0x00, 0x00, 0x00];
        assert_eq!(
            parse_scsi_sense(&desc),
            Some(SenseCode {
                key: 0x05,
                asc: 0x24,
                ascq: 0x00
            })
        );

        let mut all_zero = [0u8; 14];
        all_zero[0] = 0x70;
        assert_eq!(parse_scsi_sense(&all_zero), None);
    }

    #[test]
    fn validates_linux_optical_device_paths() {
        assert!(validate_linux_optical_path("/dev/sr0").is_ok());
        assert!(validate_linux_optical_path("/dev/sr12").is_ok());
        assert!(validate_linux_optical_path("/dev/sg3").is_ok());

        assert!(validate_linux_optical_path("/dev/sda").is_err());
        assert!(validate_linux_optical_path("/dev/nvme0n1").is_err());
        assert!(validate_linux_optical_path("/dev/sr").is_err());
        assert!(validate_linux_optical_path("/dev/sr0/extra").is_err());
        assert!(validate_linux_optical_path("../sr0").is_err());
        assert!(validate_linux_optical_path("").is_err());
    }

    #[test]
    fn enumerates_sysfs_optical_drives_only_type_5_sorted_numerically() {
        let root = unique_temp_dir("sysfs-drives");
        let sys = root.join("sys_block");
        let dev = root.join("dev");
        fs::create_dir_all(&sys).unwrap();
        fs::create_dir_all(&dev).unwrap();

        // Non-optical NVMe / disk block device should be ignored
        fs::create_dir_all(sys.join("sda/device")).unwrap();
        fs::write(sys.join("sda/device/type"), "0\n").unwrap();
        fs::write(dev.join("sda"), b"").unwrap();

        // /dev/sr10 (DVD)
        fs::create_dir_all(sys.join("sr10/device")).unwrap();
        fs::write(sys.join("sr10/device/type"), "5\n").unwrap();
        fs::write(sys.join("sr10/device/vendor"), "ASUS    \n").unwrap();
        fs::write(sys.join("sr10/device/model"), "DRW-24B1ST\n").unwrap();
        fs::write(sys.join("sr10/device/rev"), "1.00\n").unwrap();
        fs::write(dev.join("sr10"), b"").unwrap();

        // /dev/sr2 (Blu-ray, should sort before sr10 DVD)
        fs::create_dir_all(sys.join("sr2/device")).unwrap();
        fs::write(sys.join("sr2/device/type"), "5\n").unwrap();
        fs::write(sys.join("sr2/device/vendor"), "HL-DT-ST\n").unwrap();
        fs::write(sys.join("sr2/device/model"), "BD-RE BU40N\n").unwrap();
        fs::write(sys.join("sr2/device/rev"), "1.03\n").unwrap();
        fs::write(dev.join("sr2"), b"").unwrap();

        // /dev/sr0 (missing device node under dev/ -> skipped)
        fs::create_dir_all(sys.join("sr0/device")).unwrap();
        fs::write(sys.join("sr0/device/type"), "5\n").unwrap();

        let drives = parse_sysfs_optical_drives(&sys, &dev);
        let _ = fs::remove_dir_all(&root);

        assert_eq!(drives.len(), 2);
        assert_eq!(drives[0].product, "BD-RE BU40N");
        assert!(drives[0].id.ends_with("sr2"));
        assert_eq!(drives[1].product, "DRW-24B1ST");
        assert!(drives[1].id.ends_with("sr10"));
    }

    #[test]
    fn reads_sysfs_queue_max_transfer_bytes() {
        let root = unique_temp_dir("sysfs-queue");
        fs::write(root.join("max_sectors_kb"), "128\n").unwrap();
        fs::write(root.join("max_hw_sectors_kb"), "256\n").unwrap();
        assert_eq!(parse_sysfs_max_transfer_bytes(&root), Some(131_072));

        fs::write(root.join("max_hw_sectors_kb"), "64\n").unwrap();
        assert_eq!(parse_sysfs_max_transfer_bytes(&root), Some(65_536));
        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn only_query_mode_may_fall_back_to_a_shared_handle() {
        assert!(OpenMode::Query.allows_shared_fallback());
        assert!(!OpenMode::Exclusive.allows_shared_fallback());
        assert!(!OpenMode::SharedQuery.allows_shared_fallback());
    }

    #[test]
    fn virtual_transport_is_exclusive_and_honours_forced_check_conditions() {
        let mut t = VirtualBurnerTransport::new(PROFILE_BD_R_SRM);
        assert!(!t.is_shared_read_only());
        let unsupported = SenseCode {
            key: 0x05,
            asc: 0x20,
            ascq: 0x00,
        };
        t.forced_check_conditions.push((vec![0xB6], unsupported));
        let res = t.execute(&[0xB6, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x1C, 0], TransferDirection::Write, None, 1_000);
        assert!(!res.ok);
        assert_eq!(res.sense, Some(unsupported));
        let tur = t.execute(&[0u8; 6], TransferDirection::None, None, 1_000);
        assert!(tur.ok);
    }

    #[test]
    fn detects_linux_desktop_environment() {
        assert_eq!(
            detect_desktop_env(Some("ubuntu:GNOME"), None),
            Some("GNOME".to_string())
        );
        assert_eq!(
            detect_desktop_env(Some("KDE"), None),
            Some("KDE".to_string())
        );
        assert_eq!(
            detect_desktop_env(Some("COSMIC"), None),
            Some("COSMIC".to_string())
        );
        assert_eq!(
            detect_desktop_env(None, Some("sway")),
            Some("Sway".to_string())
        );
        assert_eq!(detect_desktop_env(None, None), None);
    }
}
