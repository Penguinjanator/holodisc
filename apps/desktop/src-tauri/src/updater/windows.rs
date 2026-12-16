use super::{Package, Saved};
use std::io::{Read, Write};
use std::os::windows::process::CommandExt;
use std::path::PathBuf;
use std::process::{Child, Command, Stdio};
use std::sync::mpsc;
use std::time::Duration;

#[link(name = "kernel32")]
extern "system" {
    fn GetSystemDirectoryW(buffer: *mut u16, size: u32) -> u32;
}

fn powershell() -> Result<Command, &'static str> {
    let mut system = [0u16; 32768];
    // SAFETY: the buffer length passed to Win32 is in UTF-16 code units.
    let len = unsafe { GetSystemDirectoryW(system.as_mut_ptr(), system.len() as u32) } as usize;
    if len == 0 || len >= system.len() {
        return Err("unsupported");
    }
    let dir = PathBuf::from(String::from_utf16(&system[..len]).map_err(|_| "unsupported")?);
    let mut command = Command::new(dir.join(r"WindowsPowerShell\v1.0\powershell.exe"));
    command
        .current_dir(&dir)
        .env("PSModulePath", dir.join(r"WindowsPowerShell\v1.0\Modules"))
        .args(["-NoLogo", "-NoProfile", "-NonInteractive", "-Command"])
        .creation_flags(0x08000000); // CREATE_NO_WINDOW for the helper, not the installer.
    Ok(command)
}

// Do not quit until the helper holds its own deny-write handle, has authenticated
// the installer and has opened a handle to this exact process. EOF never approves.
fn authorize(
    child: &mut Child,
    confirm: impl FnOnce() -> Result<(), &'static str>,
) -> Result<(), &'static str> {
    let mut output = child.stdout.take().ok_or("save_failed")?;
    let (tx, rx) = mpsc::sync_channel(1);
    std::thread::Builder::new()
        .spawn(move || {
            let mut ready = [0u8; 5];
            if output.read_exact(&mut ready).is_ok() {
                let _ = tx.send(ready);
            }
        })
        .map_err(|_| "save_failed")?;
    match rx.recv_timeout(Duration::from_secs(45)).as_ref() {
        Ok(b"READY") => confirm()?,
        Ok(b"INUSE") => return Err("busy"),
        _ => return Err("verification_failed"),
    }
    child
        .stdin
        .take()
        .ok_or("save_failed")?
        .write_all(b"INSTALL\n")
        .map_err(|_| "save_failed")
}

pub(super) fn install(
    saved: &Saved,
    package: Package,
    confirm: impl FnOnce() -> Result<(), &'static str>,
) -> Result<(), &'static str> {
    let kind = match package {
        Package::Msi => "msi",
        Package::Exe => "exe",
        _ => return Err("unsupported"),
    };
    let digest: String = saved.digest.iter().map(|b| format!("{b:02X}")).collect();
    // Only the embedded script is executable text. Even paths containing
    // metacharacters or non-ASCII names are passed as environment data.
    let mut child = powershell()?
        .arg(include_str!("windows.ps1"))
        .env("HOLODISC_SAVED_INSTALLER", &saved.path)
        .env("HOLODISC_INSTALLER_KIND", kind)
        .env("HOLODISC_INSTALLER_SHA", digest)
        .env("HOLODISC_PARENT_PID", std::process::id().to_string())
        .env(
            "HOLODISC_STUDIO",
            std::env::current_exe().map_err(|_| "save_failed")?,
        )
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .map_err(|_| "save_failed")?;
    if let Err(error) = authorize(&mut child, confirm) {
        let _ = child.kill();
        let _ = child.wait();
        return Err(error);
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn windows_handoff_requires_verified_helper_and_fresh_idle_approval() {
        for (marker, idle, expected) in [
            ("ERROR", true, Err("verification_failed")),
            ("INUSE", true, Err("busy")),
            ("READY", false, Err("busy")),
            ("READY", true, Ok(())),
        ] {
            let mut child = powershell()
                .unwrap()
                .arg("[Console]::Write($env:REPLY); if ([Console]::ReadLine() -ceq 'INSTALL') { exit 0 }; exit 1")
                .env("REPLY", marker)
                .stdin(Stdio::piped())
                .stdout(Stdio::piped())
                .spawn()
                .unwrap();
            let result = authorize(&mut child, || {
                assert_eq!(marker, "READY");
                idle.then_some(()).ok_or("busy")
            });
            drop(child.stdin.take());
            assert_eq!(child.wait().unwrap().success(), expected.is_ok());
            assert_eq!(result, expected);
        }
    }

    #[test]
    fn rejects_unsigned_package_before_prompting_the_app_to_exit() {
        use sha2::{Digest, Sha256};
        let fake = tempfile::Builder::new()
            .suffix(".exe")
            .tempfile()
            .unwrap()
            .into_temp_path();
        let digest: String = Sha256::digest([])
            .iter()
            .map(|b| format!("{b:02X}"))
            .collect();
        let result = powershell()
            .unwrap()
            .arg(include_str!("windows.ps1"))
            .env("HOLODISC_SAVED_INSTALLER", &fake)
            .env("HOLODISC_INSTALLER_SHA", digest)
            .env("HOLODISC_PARENT_PID", std::process::id().to_string())
            .env("HOLODISC_INSTALLER_KIND", "exe")
            .stdin(Stdio::null())
            .output()
            .unwrap();
        assert!(!result.status.success());
        assert!(result.stdout.is_empty());
    }
}
