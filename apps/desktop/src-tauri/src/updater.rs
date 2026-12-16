//! Checking, downloading and handing off to the OS are separate commands.
#[cfg(target_os = "linux")]
mod linux;
mod package;
#[cfg(windows)]
mod windows;

use crate::{drive_access::DriveAccess, AppState};
pub(crate) use package::Saved;
use package::{Download, Package, Update};
use reqwest::{Client, Response, StatusCode, Url};
use serde::Serialize;
use std::sync::{mpsc, Mutex};
use std::time::Duration;
use tauri::{utils::config::BundleType, Emitter, Manager, State};
use tokio::io::{AsyncWriteExt, BufWriter};

const LATEST: &str = "https://api.github.com/repos/blosmo/holodisc/releases/latest";
const MAX_METADATA: usize = 1024 * 1024;
const VERSION: &str = env!("CARGO_PKG_VERSION");

#[derive(Serialize)]
pub(crate) struct Installation {
    version: &'static str,
    package: Option<Package>,
}

#[tauri::command]
pub(crate) fn update_installation() -> Installation {
    let package = if cfg!(feature = "nightly") || !cfg!(target_arch = "x86_64") {
        None
    } else {
        match tauri::utils::platform::bundle_type() {
            Some(BundleType::Msi) if cfg!(windows) => Some(Package::Msi),
            Some(BundleType::Nsis) if cfg!(windows) => Some(Package::Exe),
            Some(BundleType::Deb) if cfg!(target_os = "linux") => Some(Package::Deb),
            Some(BundleType::Rpm) if cfg!(target_os = "linux") => Some(Package::Rpm),
            Some(BundleType::AppImage) if cfg!(target_os = "linux") => Some(Package::AppImage),
            _ => None,
        }
    };
    Installation {
        version: VERSION,
        package,
    }
}

fn idle(drive: &DriveAccess) -> Result<(), &'static str> {
    // Never reserve the drive. A burn can start even during a slow request.
    if drive.is_burning() {
        return Err("busy");
    }
    Ok(())
}

fn reserve<'a>(
    drive: &DriveAccess,
    update: &'a tokio::sync::Mutex<Option<Saved>>,
) -> Result<tokio::sync::MutexGuard<'a, Option<Saved>>, &'static str> {
    idle(drive)?;
    update.try_lock().map_err(|_| "busy")
}

fn allowed_redirect(url: &Url) -> bool {
    url.scheme() == "https"
        && url.host_str() == Some("release-assets.githubusercontent.com")
        && url.port().is_none()
        && url.username().is_empty()
        && url.password().is_none()
        && url.fragment().is_none()
}

fn client() -> Result<Client, &'static str> {
    Client::builder()
        .https_only(true)
        .user_agent(concat!("HoloDisc/", env!("CARGO_PKG_VERSION")))
        .referer(false)
        .connect_timeout(Duration::from_secs(8))
        .read_timeout(Duration::from_secs(20))
        .redirect(reqwest::redirect::Policy::custom(|attempt| {
            match attempt.previous() {
                [source]
                    if source.host_str() == Some("github.com")
                        && allowed_redirect(attempt.url()) =>
                {
                    attempt.follow()
                }
                _ => attempt.stop(),
            }
        }))
        .build()
        .map_err(|_| "check_failed")
}

async fn latest(
    state: &AppState,
    client: &Client,
    package: Package,
) -> Result<Option<Update>, &'static str> {
    idle(&state.drive)?;
    let mut response = client
        .get(LATEST)
        .timeout(Duration::from_secs(15))
        .send()
        .await
        .map_err(|_| "check_failed")?;
    if response.status() != StatusCode::OK
        || response
            .content_length()
            .is_some_and(|n| n > MAX_METADATA as u64)
    {
        return Err("check_failed");
    }
    let mut bytes = Vec::new();
    while let Some(chunk) = response.chunk().await.map_err(|_| "check_failed")? {
        idle(&state.drive)?;
        if chunk.len() > MAX_METADATA - bytes.len() {
            return Err("check_failed");
        }
        bytes.extend_from_slice(&chunk);
    }
    package::select(&bytes, VERSION, package)
}

#[tauri::command]
pub(crate) async fn check_for_update(
    state: State<'_, AppState>,
) -> Result<Option<Update>, &'static str> {
    let package = update_installation().package.ok_or("unsupported")?;
    let _guard = reserve(&state.drive, &state.update)?;
    latest(&state, &client()?, package).await
}

async fn save(
    app: &tauri::AppHandle,
    state: &AppState,
    mut response: Response,
    mut download: Download,
) -> Result<Saved, &'static str> {
    let file = download.file.reopen().map_err(|_| "save_failed")?;
    let mut writer = BufWriter::with_capacity(128 * 1024, tokio::fs::File::from_std(file));
    let _ = app.emit("update-progress", 0u8);
    while let Some(chunk) = response.chunk().await.map_err(|_| "download_failed")? {
        idle(&state.drive)?;
        download.accept(&chunk)?;
        writer.write_all(&chunk).await.map_err(|_| "save_failed")?;
        if let Some(percent) = download.progress() {
            let _ = app.emit("update-progress", percent);
        }
    }
    writer.flush().await.map_err(|_| "save_failed")?;
    writer
        .get_ref()
        .sync_all()
        .await
        .map_err(|_| "save_failed")?;
    drop(writer);
    idle(&state.drive)?;
    download.finish()
}

#[tauri::command]
pub(crate) async fn download_update(
    app: tauri::AppHandle,
    state: State<'_, AppState>,
    version: String,
) -> Result<Saved, &'static str> {
    let package = update_installation().package.ok_or("unsupported")?;
    let mut session = reserve(&state.drive, &state.update)?;
    *session = None;
    let client = client()?;
    let update = latest(&state, &client, package)
        .await?
        .filter(|update| update.version == version)
        .ok_or("update_changed")?;
    idle(&state.drive)?;
    let dir = app.path().download_dir().map_err(|_| "save_failed")?;
    let response = client
        .get(&update.url)
        .timeout(Duration::from_secs(300))
        .send()
        .await
        .map_err(|_| "download_failed")?;
    idle(&state.drive)?;
    if response.status() != StatusCode::OK {
        return Err("download_failed");
    }
    if response
        .content_length()
        .is_some_and(|length| length != update.size)
    {
        return Err("verification_failed");
    }
    let saved = save(&app, &state, response, Download::start(&dir, update)?).await?;
    *session = Some(saved.clone());
    let _ = app.emit("update-progress", 100u8);
    Ok(saved)
}

/// Verification may outlast the user's last edit. Before invoking the OS,
/// ask the originating window whether the project and queue are still idle.
/// A lost window, an old response or a timeout cannot approve a handoff.
#[derive(Default)]
pub(crate) struct OpenConfirmation(Mutex<Option<(String, mpsc::SyncSender<bool>)>>);

impl OpenConfirmation {
    fn request(&self, send: impl FnOnce(String) -> bool) -> Result<(), &'static str> {
        let token = uuid::Uuid::new_v4().to_string();
        let (sender, receiver) = mpsc::sync_channel(1);
        {
            let mut slot = self.0.lock().map_err(|_| "busy")?;
            if slot.is_some() {
                return Err("busy");
            }
            *slot = Some((token.clone(), sender));
        }
        let allowed = send(token) && receiver.recv_timeout(Duration::from_secs(3)) == Ok(true);
        self.0.lock().map_err(|_| "busy")?.take();
        if allowed {
            Ok(())
        } else {
            Err("busy")
        }
    }

    fn resolve(&self, token: &str, allowed: bool) {
        if let Ok(slot) = self.0.lock() {
            if let Some((expected, reply)) = slot.as_ref() {
                if expected == token {
                    let _ = reply.try_send(allowed);
                }
            }
        }
    }
}

#[tauri::command]
pub(crate) fn resolve_update_open(state: State<'_, AppState>, token: String, allowed: bool) {
    state.update_open.resolve(&token, allowed);
}

#[tauri::command]
pub(crate) async fn open_downloaded_update(
    app: tauri::AppHandle,
    state: State<'_, AppState>,
    approval: tauri::ipc::Channel<String>,
    reveal_only: bool,
) -> Result<(), &'static str> {
    let package = update_installation().package.ok_or("unsupported")?;
    let session = reserve(&state.drive, &state.update)?;
    let saved = session.as_ref().ok_or("verification_failed")?.clone();
    let drive = std::sync::Arc::clone(&state.drive);
    let gate = std::sync::Arc::clone(&state.update_open);
    tauri::async_runtime::spawn_blocking(move || {
        let _verified_file = saved.verify(package, || idle(&drive))?;
        idle(&drive)?;
        let path = std::path::Path::new(&saved.path);
        let confirm = || {
            gate.request(|token| approval.send(token).is_ok())?;
            idle(&drive)
        };
        if reveal_only {
            confirm()?;
            saved.verify_path(&_verified_file)?;
            return crate::project::reveal_path_in_file_manager(path).map_err(|_| "save_failed");
        }
        // A final idle check alone would leave a race between approval and quit.
        // Reserve the drive until Tauri destroys the app, even if exit is deferred.
        let permit = drive.command().map_err(|_| "busy")?;
        saved.verify_path(&_verified_file)?;
        match package {
            #[cfg(windows)]
            Package::Msi | Package::Exe => windows::install(&saved, package, confirm),
            #[cfg(target_os = "linux")]
            Package::Deb | Package::Rpm | Package::AppImage => {
                linux::install(&saved, package, &_verified_file, confirm)
            }
            _ => Err("unsupported"),
        }?;
        app.manage(permit);
        app.exit(0);
        Ok(())
    })
    .await
    .map_err(|_| "verification_failed")?
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn installer_requires_a_fresh_confirmation_after_verification() {
        let gate = OpenConfirmation::default();
        assert_eq!(gate.request(|_| false), Err("busy"));
        assert_eq!(
            gate.request(|token| {
                gate.resolve("previous-click", true);
                gate.resolve(&token, false);
                true
            }),
            Err("busy")
        );
        assert!(gate
            .request(|token| {
                gate.resolve(&token, true);
                true
            })
            .is_ok());
    }

    #[test]
    fn updates_exclude_each_other_and_yield_to_burns() {
        let drive = std::sync::Arc::new(DriveAccess::default());
        let update = tokio::sync::Mutex::new(None);
        let first = reserve(&drive, &update).unwrap();
        assert_eq!(reserve(&drive, &update).unwrap_err(), "busy");
        let (burn, _) = drive.begin_burn().unwrap();
        assert_eq!(idle(&drive), Err("busy"));
        drop(first);
        assert_eq!(reserve(&drive, &update).unwrap_err(), "busy");
        drop(burn);
        assert!(reserve(&drive, &update).is_ok());
    }

    #[test]
    fn only_the_https_release_asset_host_can_receive_redirects() {
        assert!(allowed_redirect(
            &Url::parse("https://release-assets.githubusercontent.com/a?sig=x").unwrap()
        ));
        for target in [
            "http://release-assets.githubusercontent.com/a",
            "https://release-assets.githubusercontent.com.example.org/a",
            "https://release-assets.githubusercontent.com:8443/a",
            "https://user:pass@release-assets.githubusercontent.com/a",
            "https://github.com/blosmo/holodisc",
        ] {
            assert!(!allowed_redirect(&Url::parse(target).unwrap()));
        }
    }
}
