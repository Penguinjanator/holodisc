use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::fs::{File, OpenOptions};
use std::io::{ErrorKind, Read};
use std::path::Path;
use tempfile::NamedTempFile;

const MAX_SIZE: u64 = 512 * 1024 * 1024;

#[derive(Clone, Copy, Serialize, Debug, PartialEq, Eq)]
#[serde(rename_all = "lowercase")]
pub(super) enum Package {
    Msi,
    Exe,
    Deb,
    Rpm,
    AppImage,
}

impl Package {
    fn name(self, version: &str) -> String {
        match self {
            Self::Msi => format!("HoloDisc_{version}_x64_en-US.msi"),
            Self::Exe => format!("HoloDisc_{version}_x64-setup.exe"),
            Self::Deb => format!("HoloDisc_{version}_amd64.deb"),
            Self::Rpm => format!("HoloDisc-{version}-1.x86_64.rpm"),
            Self::AppImage => format!("HoloDisc_{version}_amd64.AppImage"),
        }
    }
}

#[derive(Deserialize)]
struct Release {
    tag_name: String,
    draft: bool,
    prerelease: bool,
    assets: Vec<Asset>,
}

#[derive(Deserialize)]
struct Asset {
    name: String,
    state: String,
    browser_download_url: String,
    size: u64,
    digest: Option<String>,
}

#[derive(Serialize, Debug)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Update {
    pub(super) version: String,
    package: Package,
    file_name: String,
    pub(super) size: u64,
    #[serde(skip)]
    pub(super) url: String,
    #[serde(skip)]
    digest: [u8; 32],
}

fn numbers(version: &str) -> Option<[u64; 3]> {
    let mut parts = version.split('.');
    let mut result = [0; 3];
    for component in &mut result {
        let part = parts.next()?;
        *component = part.parse().ok()?;
        if component.to_string() != part {
            return None;
        }
    }
    parts.next().is_none().then_some(result)
}

pub(super) fn select(
    bytes: &[u8],
    current: &str,
    package: Package,
) -> Result<Option<Update>, &'static str> {
    let invalid = "check_failed";
    let release: Release = serde_json::from_slice(bytes).map_err(|_| invalid)?;
    if release.draft || release.prerelease {
        return Err(invalid);
    }
    let version = release.tag_name.strip_prefix('v').ok_or(invalid)?;
    if numbers(version).ok_or(invalid)? <= numbers(current).ok_or(invalid)? {
        return Ok(None);
    }
    let file_name = package.name(version);
    let url =
        format!("https://github.com/blosmo/holodisc/releases/download/v{version}/{file_name}");
    let mut matches = release
        .assets
        .into_iter()
        .filter(|asset| asset.name == file_name);
    let asset = matches.next().ok_or(invalid)?;
    let digest = asset
        .digest
        .as_deref()
        .and_then(|d| d.strip_prefix("sha256:"))
        .ok_or(invalid)?;
    if matches.next().is_some()
        || asset.state != "uploaded"
        || asset.browser_download_url != url
        || !(1..=MAX_SIZE).contains(&asset.size)
        || digest.len() != 64
        || !digest.bytes().all(|b| b.is_ascii_hexdigit())
    {
        return Err(invalid);
    }
    let mut expected = [0; 32];
    for (index, byte) in expected.iter_mut().enumerate() {
        let start = 2 * index;
        *byte = u8::from_str_radix(&digest[start..start + 2], 16).map_err(|_| invalid)?;
    }
    Ok(Some(Update {
        version: version.into(),
        package,
        file_name,
        size: asset.size,
        url,
        digest: expected,
    }))
}

#[derive(Clone, Serialize, Debug)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Saved {
    file_name: String,
    pub(super) path: String,
    #[serde(skip)]
    package: Package,
    #[serde(skip)]
    size: u64,
    #[serde(skip)]
    pub(super) digest: [u8; 32],
}

#[cfg(windows)]
const INTERNET_ZONE: &[u8] = b"[ZoneTransfer]\r\nZoneId=3\r\n";

#[cfg(windows)]
fn zone_stream(path: &Path) -> std::ffi::OsString {
    let mut zone = path.as_os_str().to_owned();
    zone.push(":Zone.Identifier");
    zone
}

impl Saved {
    pub(super) fn verify_path(&self, file: &File) -> Result<(), &'static str> {
        let invalid = "verification_failed";
        let current = Path::new(&self.path)
            .symlink_metadata()
            .map_err(|_| invalid)?;
        let original = file.metadata().map_err(|_| invalid)?;
        if !current.is_file()
            || !safe_path(&current)
            || current.len() != self.size
            || original.len() != self.size
        {
            return Err(invalid);
        }
        #[cfg(unix)]
        {
            use std::os::unix::fs::MetadataExt;
            if original.ino() != current.ino() || original.dev() != current.dev() {
                return Err(invalid);
            }
        }
        Ok(())
    }

    // Keep the read handle alive through handoff. On Windows this denies
    // writes, replacement and deletion during signature checks and launch.
    pub(super) fn verify(
        &self,
        package: Package,
        mut check_idle: impl FnMut() -> Result<(), &'static str>,
    ) -> Result<File, &'static str> {
        let invalid = "verification_failed";
        let path = Path::new(&self.path);
        let extension = match package {
            Package::Msi => "msi",
            Package::Exe => "exe",
            Package::Deb => "deb",
            Package::Rpm => "rpm",
            Package::AppImage => "AppImage",
        };
        if package != self.package
            || !path.is_absolute()
            || path.file_name() != Some(self.file_name.as_ref())
            || path.extension() != Some(extension.as_ref())
        {
            return Err(invalid);
        }
        for parent in path.ancestors().skip(1) {
            let meta = parent.symlink_metadata().map_err(|_| invalid)?;
            if !safe_path(&meta) || !meta.is_dir() {
                return Err(invalid);
            }
        }
        let meta = path.symlink_metadata().map_err(|_| invalid)?;
        if !meta.is_file() || !safe_path(&meta) || meta.len() != self.size {
            return Err(invalid);
        }
        let mut options = OpenOptions::new();
        options.read(true);
        #[cfg(target_os = "linux")]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK);
        }
        #[cfg(windows)]
        {
            use std::os::windows::fs::OpenOptionsExt;
            use windows_sys::Win32::Storage::FileSystem::{
                FILE_FLAG_OPEN_REPARSE_POINT, FILE_SHARE_READ,
            };
            options
                .share_mode(FILE_SHARE_READ)
                .custom_flags(FILE_FLAG_OPEN_REPARSE_POINT);
        }
        let mut file = options.open(path).map_err(|_| invalid)?;
        let opened = file.metadata().map_err(|_| invalid)?;
        if !opened.is_file() || !safe_path(&opened) || opened.len() != self.size {
            return Err(invalid);
        }
        #[cfg(windows)]
        {
            let mut zone = Vec::new();
            File::open(zone_stream(path))
                .map_err(|_| invalid)?
                .take(INTERNET_ZONE.len() as u64 + 1)
                .read_to_end(&mut zone)
                .map_err(|_| invalid)?;
            if zone != INTERNET_ZONE {
                return Err(invalid);
            }
        }
        let mut hash = Sha256::new();
        let mut remaining = self.size;
        let mut buffer = vec![0; 128 * 1024];
        while remaining != 0 {
            check_idle()?;
            let len = remaining.min(buffer.len() as u64) as usize;
            file.read_exact(&mut buffer[..len]).map_err(|_| invalid)?;
            hash.update(&buffer[..len]);
            remaining -= len as u64;
        }
        if hash.finalize().as_slice() != self.digest {
            return Err(invalid);
        }
        #[cfg(unix)]
        {
            use std::os::unix::fs::MetadataExt;
            let current = path.symlink_metadata().map_err(|_| invalid)?;
            if current.dev() != opened.dev()
                || current.ino() != opened.ino()
                || current.len() != self.size
                || current.mode() & 0o177 != 0
                || current.ctime() != opened.ctime()
                || current.ctime_nsec() != opened.ctime_nsec()
            {
                return Err(invalid);
            }
        }
        Ok(file)
    }
}

pub(super) struct Download {
    pub(super) file: NamedTempFile,
    hash: Sha256,
    remaining: u64,
    last_percent: u8,
    update: Update,
}

fn safe_path(meta: &std::fs::Metadata) -> bool {
    #[cfg(windows)]
    {
        use std::os::windows::fs::MetadataExt;
        use windows_sys::Win32::Storage::FileSystem::FILE_ATTRIBUTE_REPARSE_POINT;
        if meta.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT != 0 {
            return false;
        }
    }
    !meta.is_symlink()
}

impl Download {
    pub(super) fn start(dir: &Path, update: Update) -> Result<Self, &'static str> {
        if !dir.is_absolute() || dir.to_str().is_none() {
            return Err("save_failed");
        }
        let meta = dir.symlink_metadata().map_err(|_| "save_failed")?;
        if !meta.is_dir() || !safe_path(&meta) {
            return Err("save_failed");
        }
        let file = NamedTempFile::new_in(dir).map_err(|_| "save_failed")?;
        Ok(Self {
            file,
            hash: Sha256::new(),
            remaining: update.size,
            last_percent: 0,
            update,
        })
    }

    pub(super) fn accept(&mut self, bytes: &[u8]) -> Result<(), &'static str> {
        self.remaining = self
            .remaining
            .checked_sub(bytes.len() as u64)
            .ok_or("verification_failed")?;
        self.hash.update(bytes);
        Ok(())
    }

    pub(super) fn progress(&mut self) -> Option<u8> {
        // Only a verified, persisted download is complete.
        let percent =
            (((self.update.size - self.remaining) * 100 / self.update.size).min(99)) as u8;
        if self.last_percent == percent {
            return None;
        }
        self.last_percent = percent;
        Some(percent)
    }

    pub(super) fn finish(self) -> Result<Saved, &'static str> {
        if self.remaining != 0 || self.hash.finalize().as_slice() != self.update.digest {
            return Err("verification_failed");
        }
        let mut file = self.file;
        let meta = file.path().symlink_metadata().map_err(|_| "save_failed")?;
        if !meta.is_file() || !safe_path(&meta) || meta.len() != self.update.size {
            return Err("save_failed");
        }
        #[cfg(unix)]
        {
            use std::os::unix::fs::MetadataExt;
            let original = file.as_file().metadata().map_err(|_| "save_failed")?;
            if (meta.dev(), meta.ino()) != (original.dev(), original.ino()) {
                return Err("save_failed");
            }
        }
        #[cfg(windows)]
        {
            // The alternate stream moves with the installer. Fail closed on volumes
            // that cannot store Mark of the Web.
            std::fs::write(zone_stream(file.path()), INTERNET_ZONE).map_err(|_| "save_failed")?;
        }
        let name = self.update.file_name;
        let (stem, extension) = name.rsplit_once('.').ok_or("save_failed")?;
        for index in 0..100 {
            let file_name = if index == 0 {
                name.clone()
            } else {
                format!("{stem} ({index}).{extension}")
            };
            let path = file.path().with_file_name(&file_name);
            match file.persist_noclobber(&path) {
                Ok(_) => {
                    return Ok(Saved {
                        file_name,
                        package: self.update.package,
                        digest: self.update.digest,
                        size: self.update.size,
                        path: path.to_str().ok_or("save_failed")?.into(),
                    })
                }
                Err(err) if err.error.kind() == ErrorKind::AlreadyExists => {
                    let meta = path.symlink_metadata().map_err(|_| "save_failed")?;
                    if !safe_path(&meta) || !meta.is_file() {
                        return Err("save_failed");
                    }
                    file = err.file;
                }
                Err(_) => return Err("save_failed"),
            }
        }
        Err("save_failed")
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::{json, Value};
    use std::{fs, io::Write};

    const NAME: &str = "HoloDisc_2.10.0_amd64.deb";

    fn release(name: &str) -> Value {
        json!({
            "tag_name": "v2.10.0", "draft": false, "prerelease": false,
            "assets": [{
                "name": name, "size": 3, "state": "uploaded",
                "browser_download_url": format!("https://github.com/blosmo/holodisc/releases/download/v2.10.0/{name}"),
                "digest": "sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
            }]
        })
    }

    fn check(
        value: &Value,
        current: &str,
        package: Package,
    ) -> Result<Option<Update>, &'static str> {
        select(&serde_json::to_vec(value).unwrap(), current, package)
    }

    #[test]
    fn exact_package_and_numeric_versions_only() {
        for (package, label, name) in [
            (Package::Msi, "msi", "HoloDisc_2.10.0_x64_en-US.msi"),
            (Package::Exe, "exe", "HoloDisc_2.10.0_x64-setup.exe"),
            (Package::Deb, "deb", NAME),
            (Package::Rpm, "rpm", "HoloDisc-2.10.0-1.x86_64.rpm"),
            (
                Package::AppImage,
                "appimage",
                "HoloDisc_2.10.0_amd64.AppImage",
            ),
        ] {
            let value = release(name);
            let update = check(&value, "2.9.9", package).unwrap().unwrap();
            assert_eq!(
                serde_json::to_value(update).unwrap(),
                json!({
                    "version": "2.10.0", "package": label, "fileName": name, "size": 3
                })
            );
            for installed in ["2.10.0", "3.0.0"] {
                assert!(check(&value, installed, package).unwrap().is_none());
            }
        }
    }

    #[test]
    fn invalid_or_missing_assets_never_report_up_to_date() {
        let reject = |value: Value| {
            assert_eq!(
                check(&value, "2.9.9", Package::Deb).unwrap_err(),
                "check_failed"
            );
        };
        for tag in [
            "2.10.0",
            "v2.10",
            "v2.10.0-rc",
            "v2.010.0",
            "v2.10.0+build",
            "v2.10.0/evil",
            "v+2.10.0",
        ] {
            let mut value = release(NAME);
            value["tag_name"] = json!(tag);
            reject(value);
        }
        for field in ["draft", "prerelease"] {
            let mut value = release(NAME);
            value[field] = json!(true);
            reject(value);
        }
        for (key, bad) in [
            ("state", json!("starter")), ("size", json!(0)), ("size", json!(MAX_SIZE + 1)),
            ("digest", Value::Null), ("digest", json!("sha256:abcd")),
            ("browser_download_url", json!("https://github.com/blosmo/other/releases/download/v2.10.0/HoloDisc_2.10.0_amd64.deb")),
        ] {
            let mut value = release(NAME);
            value["assets"][0][key] = bad;
            reject(value);
        }
        reject(release("HoloDisc_2.10.0_arm64.deb"));
        let mut duplicate = release(NAME);
        duplicate["assets"]
            .as_array_mut()
            .unwrap()
            .push(release(NAME)["assets"][0].clone());
        reject(duplicate);
    }

    fn write(dir: &Path, bytes: &[u8]) -> Result<Saved, &'static str> {
        let update = check(&release(NAME), "2.9.9", Package::Deb)?.unwrap();
        let mut download = Download::start(dir, update)?;
        for chunk in bytes.chunks(2) {
            download.accept(chunk)?;
            download.file.write_all(chunk).unwrap();
        }
        download.finish()
    }

    #[test]
    fn bad_or_partial_data_is_removed_and_retry_cannot_clobber() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path();
        for bad in [&b"ab"[..], b"abcd", b"xyz"] {
            assert_eq!(write(path, bad).unwrap_err(), "verification_failed");
            assert_eq!(fs::read_dir(path).unwrap().count(), 0);
        }
        fs::write(path.join(NAME), b"previous").unwrap();
        let saved = write(path, b"abc").unwrap();
        assert_eq!(saved.file_name, "HoloDisc_2.10.0_amd64 (1).deb");
        assert_eq!(Path::new(&saved.path), path.join(&saved.file_name));
        assert_eq!(fs::read(path.join(NAME)).unwrap(), b"previous");
        assert_eq!(fs::read(&saved.path).unwrap(), b"abc");
        assert_eq!(fs::read_dir(path).unwrap().count(), 2);
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            assert_eq!(
                fs::metadata(&saved.path).unwrap().permissions().mode() & 0o777,
                0o600
            );
        }
        #[cfg(windows)]
        assert_eq!(
            fs::read_to_string(format!("{}:Zone.Identifier", saved.path)).unwrap(),
            "[ZoneTransfer]\r\nZoneId=3\r\n"
        );
    }

    #[test]
    fn progress_only_changes_on_whole_percentages_and_never_completes_before_verification() {
        let dir = tempfile::tempdir().unwrap();
        let mut update = check(&release(NAME), "2.9.9", Package::Deb)
            .unwrap()
            .unwrap();
        update.size = 200;
        let mut download = Download::start(dir.path(), update).unwrap();
        let mut emitted = Vec::new();
        for _ in 0..200 {
            download.accept(b"x").unwrap();
            if let Some(percent) = download.progress() {
                emitted.push(percent);
            }
        }
        assert_eq!(emitted, (1..=99).collect::<Vec<_>>());
        assert_eq!(download.finish().unwrap_err(), "verification_failed");
        assert_eq!(fs::read_dir(dir.path()).unwrap().count(), 0);
    }

    #[cfg(any(target_os = "linux", windows))]
    #[test]
    fn handoff_requires_session_package_size_and_digest_and_keeps_trust_data_private() {
        let dir = tempfile::tempdir().unwrap();
        let saved = write(dir.path(), b"abc").unwrap();
        assert_eq!(
            serde_json::to_value(&saved).unwrap(),
            json!({"fileName": NAME, "path": saved.path})
        );
        assert!(saved.verify(Package::Deb, || Ok(())).is_ok());
        assert_eq!(
            saved.verify(Package::Deb, || Err("busy")).unwrap_err(),
            "busy"
        );
        assert_eq!(
            saved.verify(Package::Rpm, || Ok(())).unwrap_err(),
            "verification_failed"
        );
        for changed in [&b"xyz"[..], b"abcx"] {
            fs::write(&saved.path, changed).unwrap();
            assert_eq!(
                saved.verify(Package::Deb, || Ok(())).unwrap_err(),
                "verification_failed"
            );
        }
        fs::remove_file(&saved.path).unwrap();
        assert_eq!(
            saved.verify(Package::Deb, || Ok(())).unwrap_err(),
            "verification_failed"
        );
    }

    #[cfg(target_os = "linux")]
    #[test]
    fn handoff_rejects_replaced_symlinks_and_executable_packages() {
        use std::os::unix::fs::{symlink, PermissionsExt};
        let dir = tempfile::tempdir().unwrap();
        let saved = write(dir.path(), b"abc").unwrap();
        fs::set_permissions(&saved.path, fs::Permissions::from_mode(0o700)).unwrap();
        assert_eq!(
            saved.verify(Package::Deb, || Ok(())).unwrap_err(),
            "verification_failed"
        );
        fs::set_permissions(&saved.path, fs::Permissions::from_mode(0o600)).unwrap();
        let target = dir.path().join("moved");
        fs::rename(&saved.path, &target).unwrap();
        symlink(target, &saved.path).unwrap();
        assert_eq!(
            saved.verify(Package::Deb, || Ok(())).unwrap_err(),
            "verification_failed"
        );
    }

    #[cfg(windows)]
    #[test]
    fn handoff_refuses_a_removed_internet_zone() {
        let dir = tempfile::tempdir().unwrap();
        let saved = write(dir.path(), b"abc").unwrap();
        fs::remove_file(zone_stream(Path::new(&saved.path))).unwrap();
        assert_eq!(
            saved.verify(Package::Deb, || Ok(())).unwrap_err(),
            "verification_failed"
        );
    }

    #[cfg(unix)]
    #[test]
    fn refuses_symlink_destinations_and_download_directories() {
        use std::os::unix::fs::symlink;
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path();
        symlink(path, path.join("link")).unwrap();
        assert_eq!(
            write(&path.join("link"), b"abc").unwrap_err(),
            "save_failed"
        );
        symlink(path.join("target"), path.join(NAME)).unwrap();
        assert_eq!(write(path, b"abc").unwrap_err(), "save_failed");
        assert!(!path.join("target").exists());
        assert_eq!(fs::read_dir(path).unwrap().count(), 2);
    }
}
