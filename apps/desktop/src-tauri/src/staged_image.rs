//! Finish CPU-bound encoding before starting a physical BD-R write.
//! The drive cannot wait for an arbitrarily slow 3D encoder once recording begins.
use std::io::{self, Read, Seek, Write};
use std::sync::atomic::{AtomicBool, Ordering};

pub fn prepare(
    reader: &mut impl Read,
    file: &mut (impl Write + Seek),
    size: u64,
    cancel: &AtomicBool,
    mut progress: impl FnMut(u64),
) -> io::Result<bool> {
    let mut buffer = vec![0; 1024 * 1024];
    let mut done = 0;
    while done < size {
        if cancel.load(Ordering::Relaxed) {
            return Ok(false);
        }
        let count = (size - done).min(buffer.len() as u64) as usize;
        reader.read_exact(&mut buffer[..count])?;
        file.write_all(&buffer[..count])?;
        done += count as u64;
        progress(done);
    }
    file.flush()?;
    file.rewind()?;
    Ok(!cancel.load(Ordering::Relaxed))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Cursor;

    #[test]
    fn exact_image_rewinds_and_preserves_last_cluster() {
        let mut data = vec![42; 1024 * 1024 + 65536];
        *data.last_mut().unwrap() = 99;
        let mut out = Cursor::new(Vec::new());
        let mut counts = vec![];
        assert!(prepare(
            &mut data.as_slice(),
            &mut out,
            data.len() as u64,
            &AtomicBool::new(false),
            |n| counts.push(n)
        )
        .unwrap());
        assert_eq!(out.position(), 0);
        assert_eq!(out.into_inner(), data);
        assert_eq!(counts, [1048576, 1114112]);
    }

    #[test]
    fn short_image_or_full_disk_never_becomes_ready() {
        let cancel = AtomicBool::new(false);
        let mut out = Cursor::new([0; 3]);
        assert_eq!(
            prepare(&mut &[1u8][..], &mut out, 4, &cancel, |_| {})
                .unwrap_err()
                .kind(),
            io::ErrorKind::UnexpectedEof
        );
        assert_eq!(
            prepare(&mut &[1u8; 4][..], &mut out, 4, &cancel, |_| {})
                .unwrap_err()
                .kind(),
            io::ErrorKind::WriteZero
        );
    }

    #[test]
    fn cancellation_including_final_chunk_never_becomes_ready() {
        for size in [65536, 2097152] {
            let cancel = AtomicBool::new(false);
            let mut out = Cursor::new(Vec::new());
            assert!(
                !prepare(&mut io::repeat(0), &mut out, size, &cancel, |_| cancel
                    .store(true, Ordering::Relaxed))
                .unwrap()
            );
        }
    }
}

#[cfg(windows)]
pub fn check_space(size: u64) -> Result<(), String> {
    use std::os::windows::ffi::OsStrExt;
    use windows_sys::Win32::Storage::FileSystem::GetDiskFreeSpaceExW;
    let path: Vec<u16> = std::env::temp_dir()
        .as_os_str()
        .encode_wide()
        .chain(Some(0))
        .collect();
    let mut available = 0u64;
    let ok = unsafe {
        GetDiskFreeSpaceExW(
            path.as_ptr(),
            &mut available,
            std::ptr::null_mut(),
            std::ptr::null_mut(),
        )
    };
    if ok == 0 {
        return Err(io::Error::last_os_error().to_string());
    }
    check_available(size, available)
}

#[cfg(any(windows, target_os = "linux", test))]
fn check_available(size: u64, available: u64) -> Result<(), String> {
    let required = size.saturating_add(1024 * 1024 * 1024);
    if available < required {
        return Err(format!(
            "Free {} GB for the temporary disc image and try again.",
            required.div_ceil(1_000_000_000)
        ));
    }
    Ok(())
}

#[cfg(windows)]
pub struct KeepAwake(u32);

#[cfg(windows)]
impl KeepAwake {
    pub fn acquire() -> Result<Self, String> {
        use windows_sys::Win32::System::Power::{
            SetThreadExecutionState, ES_CONTINUOUS, ES_SYSTEM_REQUIRED,
        };
        let previous = unsafe { SetThreadExecutionState(ES_CONTINUOUS | ES_SYSTEM_REQUIRED) };
        if previous == 0 {
            return Err(io::Error::last_os_error().to_string());
        }
        Ok(Self(previous))
    }
}

#[cfg(windows)]
impl Drop for KeepAwake {
    fn drop(&mut self) {
        use windows_sys::Win32::System::Power::{SetThreadExecutionState, ES_CONTINUOUS};
        unsafe {
            SetThreadExecutionState(self.0 | ES_CONTINUOUS);
        }
    }
}

#[cfg(target_os = "linux")]
pub fn linux_image(cache: &std::path::Path, size: u64) -> Result<std::fs::File, String> {
    use std::os::fd::AsRawFd;
    // /tmp is commonly RAM backed. Use a private, unlinked file in the application cache.
    std::fs::create_dir_all(cache).map_err(|e| e.to_string())?;
    let file = tempfile::tempfile_in(cache).map_err(|e| e.to_string())?;
    let mut stats = std::mem::MaybeUninit::<libc::statfs>::uninit();
    // SAFETY: the live file owns this descriptor and fstatfs initializes stats on success.
    if unsafe { libc::fstatfs(file.as_raw_fd(), stats.as_mut_ptr()) } != 0 {
        return Err(io::Error::last_os_error().to_string());
    }
    let stats = unsafe { stats.assume_init() };
    const RAMFS_MAGIC: libc::c_long = 0x858458f6;
    let available = if stats.f_type == libc::TMPFS_MAGIC || stats.f_type == RAMFS_MAGIC {
        0
    } else {
        (stats.f_bavail as u64).saturating_mul(stats.f_bsize as u64)
    };
    check_available(size, available)?;
    Ok(file)
}

// A login1 inhibitor is released by closing the owned fd, including after a crash.
// On non-systemd desktops the optical transport must remain usable.
#[cfg(target_os = "linux")]
pub fn inhibit_sleep() -> Option<std::os::fd::OwnedFd> {
    use gio::prelude::*;
    let bus = gio::bus_get_sync(gio::BusType::System, None::<&gio::Cancellable>).ok()?;
    let args = ("sleep", "HoloDisc", "Burn Disc", "block").to_variant();
    let (_, descriptors) = bus.call_with_unix_fd_list_sync(
        Some("org.freedesktop.login1"),
        "/org/freedesktop/login1",
        "org.freedesktop.login1.Manager",
        "Inhibit",
        Some(&args),
        None,
        gio::DBusCallFlags::NONE,
        3000,
        None::<&gio::UnixFDList>,
        None::<&gio::Cancellable>,
    ).ok()?;
    descriptors?.get(0).ok()
}

#[test]
fn staging_reserves_one_gib_before_encoding() {
    let bytes = 12_219_392 * 2048u64;
    assert!(check_available(bytes, bytes + (1 << 30) - 1).is_err());
    assert!(check_available(bytes, bytes + (1 << 30)).is_ok());
}

#[cfg(target_os = "linux")]
#[test]
fn oversized_image_fails_without_leaving_a_file() {
    let dir = tempfile::tempdir().unwrap();
    assert!(linux_image(dir.path(), u64::MAX).is_err());
    assert_eq!(dir.path().read_dir().unwrap().count(), 0);
}
