//! Keep the update outside the running AppImage mount. The helper survives
//! Tauri shutdown, but never changes the installation while Studio is alive.
use super::{Package, Saved};
use std::fs::{self, File, Permissions};
use std::io::{self, Read, Seek};
use std::os::unix::fs::{MetadataExt, PermissionsExt};
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

const INSTALL: &str = include_str!("linux-install.sh");
const INVALID: &str = "verification_failed";
const FAILED: &str = "save_failed";
const UNSUPPORTED: &str = "unsupported";
const SYSTEM_APP: &str = "/usr/bin/holodisc-desktop";

fn image(path: &Path) -> bool {
    let mut magic = [0; 11];
    File::open(path)
        .and_then(|mut file| file.read_exact(&mut magic))
        .is_ok()
        && &magic[..4] == b"\x7fELF"
        && &magic[8..] == b"AI\x02"
}

fn installed_image() -> Result<PathBuf, &'static str> {
    let app = PathBuf::from(std::env::var_os("APPIMAGE").ok_or(UNSUPPORTED)?);
    let mount = PathBuf::from(std::env::var_os("APPDIR").ok_or(UNSUPPORTED)?);
    let running = std::env::current_exe().map_err(|_| UNSUPPORTED)?;
    let meta = app.symlink_metadata().map_err(|_| UNSUPPORTED)?;
    if !mount.is_absolute()
        || !running.starts_with(&mount)
        || !app.is_absolute()
        || app.canonicalize().as_ref().ok() != Some(&app)
        || !meta.is_file()
        || meta.uid() != unsafe { libc::geteuid() }
        || meta.mode() & 0o700 != 0o700
        || meta.mode() & 0o6022 != 0
        || !image(&app)
    {
        return Err(UNSUPPORTED);
    }
    Ok(app)
}

fn check_package(package: Package, file: &Path, download: &str) -> Result<(), &'static str> {
    let name = Path::new(download)
        .file_name()
        .and_then(|s| s.to_str())
        .ok_or(INVALID)?;
    let mut query = match package {
        Package::Deb => {
            let mut cmd = Command::new("/usr/bin/dpkg-deb");
            cmd.args([
                "--show",
                "--showformat=${Package} ${Version} ${Architecture}",
            ]);
            cmd
        }
        Package::Rpm => {
            let mut cmd = Command::new("/usr/bin/rpm");
            cmd.args(["-qp", "--queryformat", "%{NAME} %{VERSION} %{ARCH}"]);
            cmd
        }
        Package::AppImage if image(file) => return Ok(()),
        _ => return Err(INVALID),
    };
    let output = query.arg(file).output().map_err(|_| UNSUPPORTED)?;
    let fields = std::str::from_utf8(&output.stdout).map_err(|_| INVALID)?;
    let (version, suffix) = match package {
        Package::Deb => (name.strip_prefix("HoloDisc_"), "_amd64"),
        _ => (name.strip_prefix("HoloDisc-"), "-1.x86_64"),
    };
    let (version, _) = version.and_then(|s| s.split_once(suffix)).ok_or(INVALID)?;
    let arch = if package == Package::Deb {
        "amd64"
    } else {
        "x86_64"
    };
    if !output.status.success() || fields != format!("holo-disc {version} {arch}") {
        return Err(INVALID);
    }
    Ok(())
}

fn other_instance(proc: &Path) -> Result<bool, &'static str> {
    for entry in fs::read_dir(proc).map_err(|_| UNSUPPORTED)?.flatten() {
        let Some(pid) = entry
            .file_name()
            .to_str()
            .and_then(|s| s.parse::<u32>().ok())
        else {
            continue;
        };
        if pid == std::process::id() {
            continue;
        }
        // Processes may disappear during enumeration. Linux also restricts
        // access to other users' executables, so only inspect visible links.
        if let Ok(exe) = fs::read_link(entry.path().join("exe")) {
            if let Some(name) = exe.file_name().and_then(|s| s.to_str()) {
                if matches!(
                    name.trim_end_matches(" (deleted)"),
                    "holodisc-desktop" | "holodisc-mcp"
                ) {
                    return Ok(true);
                }
            }
        }
    }
    Ok(false)
}

pub(super) fn install(
    saved: &Saved,
    package: Package,
    mut verified: &File,
    confirm: impl FnOnce() -> Result<(), &'static str>,
) -> Result<(), &'static str> {
    let (app, kind, manager) = match package {
        Package::AppImage => (installed_image()?, "AppImage", None),
        Package::Deb => (SYSTEM_APP.into(), "deb", Some("/usr/bin/apt-get")),
        Package::Rpm => (SYSTEM_APP.into(), "rpm", Some("/usr/bin/dnf")),
        _ => return Err(UNSUPPORTED),
    };
    if let Some(manager) = manager {
        if std::env::current_exe().map_err(|_| UNSUPPORTED)? != app
            || !Path::new("/usr/bin/pkexec").is_file()
            || !Path::new(manager).is_file()
        {
            return Err(UNSUPPORTED);
        }
    }

    // Staging by descriptor prevents a Downloads rename from redirecting the
    // copy. Rehash the copy now and again after waiting for the parent to exit.
    let parent = if package == Package::AppImage {
        app.parent().ok_or(UNSUPPORTED)?
    } else {
        Path::new("/var/tmp")
    };
    let dir = tempfile::Builder::new()
        .prefix(".holodisc-")
        .permissions(Permissions::from_mode(0o700))
        .tempdir_in(parent)
        .map_err(|_| FAILED)?;
    let payload = dir.path().join(format!("update.{kind}"));
    verified.rewind().map_err(|_| INVALID)?;
    let mut dest = File::create_new(&payload).map_err(|_| FAILED)?;
    io::copy(&mut verified, &mut dest).map_err(|_| FAILED)?;
    dest.sync_all().map_err(|_| FAILED)?;
    drop(dest);
    let digest: String = saved.digest.iter().map(|b| format!("{b:02x}")).collect();
    let hash = Command::new("/usr/bin/sha256sum")
        .stdin(File::open(&payload).map_err(|_| FAILED)?)
        .output()
        .map_err(|_| UNSUPPORTED)?;
    if !hash.status.success() || !hash.stdout.starts_with(digest.as_bytes()) {
        return Err(INVALID);
    }
    check_package(package, &payload, &saved.path)?;
    if package == Package::AppImage {
        fs::set_permissions(&payload, Permissions::from_mode(0o700)).map_err(|_| FAILED)?;
        fs::hard_link(&app, dir.path().join("previous")).map_err(|_| FAILED)?;
    }

    let mut helper = Command::new("/bin/sh");
    helper
        .args(["-c", INSTALL, "holodisc-update"])
        .arg(std::process::id().to_string())
        .arg(kind)
        .arg(&app)
        .arg(dir.path())
        .arg(digest)
        .current_dir("/")
        .env("PATH", "/usr/bin:/bin")
        .process_group(0)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null());
    // The AppImage runtime unmounts its libraries as soon as Studio exits.
    for name in [
        "APPIMAGE",
        "APPDIR",
        "ARGV0",
        "OWD",
        "LD_LIBRARY_PATH",
        "LD_PRELOAD",
        "GIO_MODULE_DIR",
        "GDK_PIXBUF_MODULE_FILE",
        "GSETTINGS_SCHEMA_DIR",
    ] {
        helper.env_remove(name);
    }
    if other_instance(Path::new("/proc"))? {
        return Err("busy");
    }
    confirm()?;
    helper.spawn().map_err(|_| FAILED)?;
    let _ = dir.keep(); // the helper owns cleanup from here
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{thread, time::Duration};

    #[test]
    fn ignores_current_studio_but_blocks_other_writers() {
        let proc = tempfile::tempdir().unwrap();
        let process = |pid: u32, name: &str| {
            let path = proc.path().join(pid.to_string());
            fs::create_dir_all(&path).unwrap();
            std::os::unix::fs::symlink(Path::new("/usr/bin").join(name), path.join("exe")).unwrap();
        };
        let pid = std::process::id();
        process(pid, "holodisc-desktop");
        process(pid + 1, "holodisc-mcp-test");
        assert!(!other_instance(proc.path()).unwrap());
        for name in ["holodisc-desktop", "holodisc-mcp", "holodisc-mcp (deleted)"] {
            process(pid + 2, name);
            assert!(other_instance(proc.path()).unwrap());
            fs::remove_file(proc.path().join((pid + 2).to_string()).join("exe")).unwrap();
        }
    }

    fn exercise_image(new: &str, tamper: bool, expect: &str) {
        let home = tempfile::tempdir().unwrap();
        let app = home.path().join("Studio's $(false).AppImage");
        let stage = home.path().join("staging");
        fs::create_dir(&stage).unwrap();
        let payload = stage.join("update.AppImage");
        let marker = home.path().join("started");
        let old = "#!/bin/sh\necho old > \"$MARKER\"\n";
        for (path, body) in [(&app, old), (&payload, new)] {
            fs::write(path, body).unwrap();
            fs::set_permissions(path, Permissions::from_mode(0o700)).unwrap();
        }
        fs::hard_link(&app, stage.join("previous")).unwrap();
        let sum = Command::new("/usr/bin/sha256sum")
            .arg(&payload)
            .output()
            .unwrap();
        let mut parent = Command::new("/bin/sleep").arg("30").spawn().unwrap();
        let mut child = Command::new("/bin/sh")
            .args(["-c", INSTALL, "holodisc-update"])
            .arg(parent.id().to_string())
            .arg("AppImage")
            .arg(&app)
            .arg(&stage)
            .arg(std::str::from_utf8(&sum.stdout[..64]).unwrap())
            .env("MARKER", &marker)
            .spawn()
            .unwrap();
        thread::sleep(Duration::from_millis(200));
        assert!(!marker.exists());
        assert_eq!(fs::read_to_string(&app).unwrap(), old);
        if tamper {
            fs::write(&payload, "#!/bin/sh\necho wrong > \"$MARKER\"\n").unwrap();
        }
        parent.kill().unwrap();
        parent.wait().unwrap();
        assert!(child.wait().unwrap().success());
        assert_eq!(fs::read_to_string(marker).unwrap().trim(), expect);
        assert_eq!(
            fs::read_to_string(app).unwrap(),
            if expect == "old" { old } else { new }
        );
        assert!(!stage.exists());
    }

    #[test]
    fn image_update_waits_for_exit_and_restarts_in_place() {
        exercise_image("#!/bin/sh\necho new > \"$MARKER\"\n", false, "new");
    }

    #[test]
    fn image_update_rolls_back_a_failed_launch() {
        exercise_image("#!/bin/sh\nexit 1\n", false, "old");
    }

    #[test]
    fn image_update_rejects_changes_during_shutdown() {
        exercise_image("#!/bin/sh\nexit 0\n", true, "old");
    }
}
