use super::{idle, DriveAccess};
use std::os::windows::{ffi::OsStrExt, process::CommandExt};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

// Use the installed Windows tools, independent of PATH or the working directory.
#[link(name = "kernel32")]
extern "system" {
    fn GetSystemDirectoryW(buffer: *mut u16, size: u32) -> u32;
}

#[link(name = "shell32")]
extern "system" {
    fn ShellExecuteW(
        window: *mut std::ffi::c_void,
        verb: *const u16,
        file: *const u16,
        parameters: *const u16,
        directory: *const u16,
        show: i32,
    ) -> isize;
}

// The filename is data, never PowerShell source. Apply the same publisher
// and timestamp requirements as packaging/windows/build.ps1.
const CHECK: &str = r#"
$ErrorActionPreference = 'Stop'
$sig = Microsoft.PowerShell.Security\Get-AuthenticodeSignature -LiteralPath $env:HOLODISC_SAVED_INSTALLER
if ($sig.Status -ne 'Valid' -or $sig.SignatureType -ne 'Authenticode' -or
    !$sig.SignerCertificate -or !$sig.TimeStamperCertificate -or
    $sig.SignerCertificate.GetNameInfo('SimpleName', $false) -cne 'Divine Inside LLC') { exit 1 }
exit 0
"#;

pub(super) fn open(
    path: &Path,
    drive: &DriveAccess,
    confirm: impl FnOnce() -> Result<(), &'static str>,
) -> Result<(), &'static str> {
    let invalid = "verification_failed";
    let mut system = [0u16; 32768];
    // SAFETY: the buffer length passed to Win32 is in UTF-16 code units.
    let len = unsafe { GetSystemDirectoryW(system.as_mut_ptr(), system.len() as u32) } as usize;
    if len == 0 || len >= system.len() {
        return Err(invalid);
    }
    let dir = PathBuf::from(String::from_utf16(&system[..len]).map_err(|_| invalid)?);
    let mut child = Command::new(dir.join(r"WindowsPowerShell\v1.0\powershell.exe"))
        .current_dir(&dir)
        .env("HOLODISC_SAVED_INSTALLER", path)
        .env("PSModulePath", dir.join(r"WindowsPowerShell\v1.0\Modules"))
        .args([
            "-NoLogo",
            "-NoProfile",
            "-NonInteractive",
            "-Command",
            CHECK,
        ])
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .creation_flags(0x08000000) // CREATE_NO_WINDOW for signature verification only.
        .spawn()
        .map_err(|_| invalid)?;
    let start = Instant::now();
    loop {
        match child.try_wait() {
            Ok(Some(status)) if status.success() => break,
            Ok(Some(_)) => return Err(invalid),
            Ok(None) if !drive.is_burning() && start.elapsed() < Duration::from_secs(30) => {
                std::thread::sleep(Duration::from_millis(50))
            }
            _ => {
                let _ = child.kill();
                let _ = child.wait();
                idle(drive)?;
                return Err(invalid);
            }
        }
    }
    confirm()?;
    idle(drive)?;
    let file: Vec<u16> = path.as_os_str().encode_wide().chain([0]).collect();
    let verb: Vec<u16> = "open".encode_utf16().chain([0]).collect();
    // SAFETY: both UTF-16 strings remain terminated and live for this call.
    // No arguments, elevation, silent switches or security prompt suppression.
    let result = unsafe {
        ShellExecuteW(
            std::ptr::null_mut(),
            verb.as_ptr(),
            file.as_ptr(),
            std::ptr::null(),
            system.as_ptr(),
            1,
        )
    };
    if result > 32 {
        Ok(())
    } else {
        Err("save_failed")
    }
}
