pub mod burner;
mod cd_channel;
mod drive_access;
mod drive_test;
pub mod fast_optical;
pub mod iso_encoder;
pub mod mcp;
pub mod mmc;
pub mod project;
mod queue_files;
pub mod transport;
mod updater;
#[cfg(any(windows, target_os = "linux", test))]
mod staged_image;

use std::collections::HashMap;
use std::fs::{self, File, OpenOptions};
use std::io::{BufWriter, Write};
use std::path::PathBuf;
#[cfg(any(windows, target_os = "linux"))]
use std::sync::atomic::Ordering;
use std::sync::{Arc, Mutex};
use tauri::window::{ProgressBarState, ProgressBarStatus};
use tauri::{Emitter, Manager, State, WindowEvent};
use tauri_plugin_dialog::DialogExt;

use burner::{BurnProgress, BurnSession, BurnStage, DiscProbe};
use drive_access::DriveAccess;
use iso_encoder::{HologramIsoReader, HologramStreamSpec, MixtapeDiskFile};
use mcp::{McpClientStatus, McpClientTarget, McpConfigSnippet, McpInstaller, McpStatusReport};
use mmc::BurnSpeed;
use project::{
    default_assets_dir, default_projects_dir, delete_saved_asset_at, delete_saved_project_at,
    duplicate_saved_project_at, list_saved_assets_in, list_saved_projects_in, load_project,
    rename_saved_project_at, reveal_path_in_file_manager, save_project, save_project_to_library_in,
    save_saved_asset_in, HoloDiscProject, SavedAssetItem, SavedProjectSummary,
};
use transport::{
    host_platform_info, list_available_drives, open_transport, open_transport_with_mode,
    HostPlatformInfo, OpenMode, OpticalDrive,
};

struct AppState {
    update: tokio::sync::Mutex<Option<updater::Saved>>,
    update_open: Arc<updater::OpenConfirmation>,
    drive: Arc<DriveAccess>,
    queue_files: Arc<queue_files::QueueFiles>,
    open_iso_files: Mutex<HashMap<String, File>>,
    calibration_file: Mutex<Option<tempfile::TempPath>>,
}

#[tauri::command]
async fn snapshot_queue_files(
    app: tauri::AppHandle,
    state: State<'_, AppState>,
    files: Vec<MixtapeDiskFile>,
) -> Result<queue_files::Snapshot, String> {
    let cache = app.path().app_cache_dir().map_err(|e| e.to_string())?;
    let store = Arc::clone(&state.queue_files);
    tauri::async_runtime::spawn_blocking(move || store.snapshot(&cache, files))
        .await
        .map_err(|e| format!("Could not prepare queued files: {e}"))?
}

#[tauri::command]
fn release_queue_files(state: State<'_, AppState>, token: String) -> Result<(), String> {
    state.queue_files.release(&token)
}

#[cfg(any(windows, target_os = "linux"))]
fn staging_directory(_app: &tauri::AppHandle) -> Result<PathBuf, String> {
    // Match the native and hybrid stream paths. On Linux /tmp can be RAM-backed.
    #[cfg(windows)]
    return Ok(std::env::temp_dir());
    #[cfg(target_os = "linux")]
    _app.path().app_cache_dir().map_err(|e| e.to_string())
}

#[tauri::command]
async fn staging_free_bytes(app: tauri::AppHandle) -> Result<u64, String> {
    #[cfg(any(windows, target_os = "linux"))]
    return tauri::async_runtime::spawn_blocking(move || {
        staged_image::free_bytes(&staging_directory(&app)?)
    }).await.map_err(|e| e.to_string())?;
    #[cfg(not(any(windows, target_os = "linux")))]
    Err("Image staging is unavailable on this platform.".into())
}

fn update_taskbar_progress(app: &tauri::AppHandle, progress: Option<&BurnProgress>) {
    let Some(win) = app.get_webview_window("main") else {
        return;
    };
    let state = match progress {
        None => ProgressBarState {
            status: Some(ProgressBarStatus::None),
            progress: None,
        },
        Some(p) => match p.stage {
            BurnStage::Probing | BurnStage::SettingSpeed | BurnStage::Calibrating => ProgressBarState {
                status: Some(ProgressBarStatus::Indeterminate),
                progress: None,
            },
            BurnStage::Writing
            | BurnStage::Synchronizing
            | BurnStage::ClosingTrack
            | BurnStage::Finalizing
            | BurnStage::Ejecting => {
                let pct = if p.total_clusters > 0 {
                    ((p.clusters_written.saturating_mul(100)) / p.total_clusters).min(100)
                } else {
                    0
                };
                ProgressBarState {
                    status: Some(ProgressBarStatus::Normal),
                    progress: Some(pct),
                }
            }
            BurnStage::Failed => ProgressBarState {
                status: Some(ProgressBarStatus::Error),
                progress: Some(100),
            },
            BurnStage::Completed | BurnStage::Cancelled => ProgressBarState {
                status: Some(ProgressBarStatus::None),
                progress: None,
            },
        },
    };
    let _ = win.set_progress_bar(state);
}

#[tauri::command]
fn get_host_platform() -> HostPlatformInfo {
    host_platform_info()
}

#[tauri::command]
async fn list_drives(state: State<'_, AppState>) -> Result<Vec<OpticalDrive>, String> {
    let permit = state.drive.command()?;
    // Some writers block for seconds on spin-up. Keep Cancel available.
    tauri::async_runtime::spawn_blocking(move || {
        let _guard = permit;
        list_available_drives()
    })
    .await
    .map_err(|e| e.to_string())
}

#[tauri::command]
async fn probe_drive(state: State<'_, AppState>, drive_id: String) -> Result<DiscProbe, String> {
    let permit = state.drive.command()?;
    tauri::async_runtime::spawn_blocking(move || {
        let _guard = permit;
        // Only a read-only probe can use a shared handle to a mounted disc.
        let mut transport = open_transport_with_mode(&drive_id, OpenMode::Query)?;
        let probe = BurnSession::new(transport.as_mut()).probe()?;
        if probe.ready && !drive_id.starts_with("virtual://") && !probe.identifies_writer() {
            return Err("Cannot check this drive. Select Refresh drives to try again.".into());
        }
        Ok(probe)
    })
    .await
    .map_err(|e| e.to_string())?
}

fn checked_selection(drive_id: &str, disc: Option<DiscProbe>) -> Result<Option<DiscProbe>, String> {
    if drive_id.starts_with("virtual://") {
        return Ok(None);
    }
    if !disc.as_ref().is_some_and(|d| d.ready && d.is_blank && d.identifies_writer()) {
        return Err("Cannot check this drive. Select Refresh drives to try again.".into());
    }
    Ok(disc)
}

#[tauri::command]
fn eject_drive(state: State<'_, AppState>, drive_id: String) -> Result<(), String> {
    let _guard = state.drive.command()?;
    let mut transport = open_transport(&drive_id)?;
    BurnSession::new(transport.as_mut()).eject()
}

#[tauri::command]
fn cancel_burn(state: State<'_, AppState>) {
    state.drive.cancel();
}

#[tauri::command]
fn inspect_drive_test(path: String) -> Result<String, String> {
    drive_test::open(std::path::Path::new(&path)).map(|(_, tag, _)| tag)
}

#[tauri::command]
async fn burn_iso_file(
    app: tauri::AppHandle,
    state: State<'_, AppState>,
    drive_id: String,
    iso_path: String,
    speed: BurnSpeed,
    eject_after: bool,
    delete_iso_after: Option<bool>,
    drive_test_stock: Option<String>,
    expected_drive: Option<burner::ExpectedDrive>,
    expected_format: Option<mmc::DiscFormat>,
    selected_disc: Option<DiscProbe>,
) -> Result<BurnProgress, String> {
    let selected_disc = checked_selection(&drive_id, selected_disc)?;
    let path = PathBuf::from(&iso_path);
    let cleanup = delete_iso_after.unwrap_or(false);
    let test_image = drive_test_stock.is_some();
    if test_image && (cleanup || speed == BurnSpeed::Max || drive_id.starts_with("virtual://")
        || expected_format != Some(mmc::DiscFormat::Bdr))
    {
        return Err("Select a physical BD-R drive and a fixed write speed.".into());
    }

    let (permit, cancel_flag) = state.drive.begin_burn()?;
    let result = tauri::async_runtime::spawn_blocking(move || {
        let _drive_guard = permit;
        #[cfg(target_os = "linux")]
        let _awake = (!drive_id.starts_with("virtual://")).then(staged_image::inhibit_sleep);
        #[cfg(windows)]
        let _awake = staged_image::KeepAwake::acquire()?;

        let test_file = if let Some(expected) = drive_test_stock {
            let (file, preset, bytes) = drive_test::open(&path)?;
            if preset != expected {
                return Err("The image changed. Choose it again.".into());
            }
            // The final exclusive probe must match the captured hardware and BA5 stock.
            if drive_test::requires_ba5(&preset) &&
                !expected_drive.as_ref().is_some_and(|identity| identity.3 == "CMCMAG BA5") {
                return Err("This image needs CMCMAG BA5 media.".into());
            }
            Some((file, bytes))
        } else {
            None
        };
        let mut transport = open_transport(&drive_id)?;
        let mut session = BurnSession::new(transport.as_mut()).with_expected_drive(expected_drive)
            .with_selected_disc(selected_disc);
        if let Some(format) = expected_format {
            session = session.with_expected_format(format);
        }
        let notify = |progress: BurnProgress| {
            update_taskbar_progress(&app, Some(&progress));
            let _ = app.emit("burn-progress", &progress);
        };
        let outcome = if let Some((mut file, bytes)) = test_file {
            session.burn_iso_reader(&mut file, bytes, speed, eject_after, Some(&cancel_flag), notify)
        } else {
            session.burn_iso_path(&path, speed, eject_after, Some(&cancel_flag), notify)
        };
        if outcome.is_err() {
            update_taskbar_progress(&app, None);
        }
        if cleanup {
            let _ = fs::remove_file(&path);
        }
        outcome
    })
    .await
    .map_err(|e| format!("Burn worker panicked: {e}"))?;

    result
}

#[tauri::command]
async fn burn_hologram_stream(
    app: tauri::AppHandle,
    state: State<'_, AppState>,
    drive_id: String,
    spec: HologramStreamSpec,
    expected_drive: Option<burner::ExpectedDrive>,
    selected_disc: Option<DiscProbe>,
    speed: BurnSpeed,
    eject_after: bool,
) -> Result<BurnProgress, String> {
    let selected_disc = checked_selection(&drive_id, selected_disc)?;
    let (permit, cancel_flag) = state.drive.begin_burn()?;
    tauri::async_runtime::spawn_blocking(move || {
        let _drive_guard = permit;
        #[cfg(target_os = "linux")]
        let _awake = (!drive_id.starts_with("virtual://")).then(staged_image::inhibit_sleep);
        #[cfg(windows)]
        let _awake = staged_image::KeepAwake::acquire()?;

        let format = mmc::DiscFormat::from_stream_name(&spec.format)
            .ok_or_else(|| format!("Unknown optical format: {}", spec.format))?;
        let mut reader = HologramIsoReader::new(spec)?;
        let total_bytes = reader.total_bytes();
        #[cfg(any(windows, target_os = "linux"))]
        let mut reader: Box<dyn std::io::Read> = if format == mmc::DiscFormat::Bdr
            && !drive_id.starts_with("virtual://")
        {
            let started = std::time::Instant::now();
            let mut last_percent = None;
            let mut notify = |done: u64, cancelled: bool| {
                let percent = done.saturating_mul(100) / total_bytes.max(1);
                let progress = BurnProgress {
                    ejected: false,
                    preparation_percent: (!cancelled).then_some(percent.min(100) as u8),
                    stage: if cancelled {
                        BurnStage::Cancelled
                    } else {
                        BurnStage::Probing
                    },
                    clusters_written: 0,
                    total_clusters: total_bytes / 65536,
                    bytes_written: 0,
                    total_bytes,
                    radius_mm: 24.0,
                    speed_mb_s: 0.0,
                    requested_kbs: None,
                    drive_start_kbs: None,
                    drive_end_kbs: None,
                    elapsed_secs: started.elapsed().as_secs_f64(),
                    used_write10_fallback: false,
                    message: if cancelled {
                        "Cancelled before writing. The disc is unchanged.".into()
                    } else {
                        format!("Preparing disc image {percent}%. No data written yet.")
                    },
                };
                if cancelled || last_percent != Some(percent) {
                    let _ = app.emit("burn-progress", &progress);
                    last_percent = Some(percent);
                }
                progress
            };
            notify(0, false);
            let failure = |e: std::io::Error| {
                format!("Could not prepare the disc image. The disc is unchanged. {e}")
            };
            let mut image = staged_image::image(&staging_directory(&app)?, total_bytes)?;
            let ready =
                staged_image::prepare(&mut reader, &mut image, total_bytes, &cancel_flag, |done| {
                    notify(done, false);
                })
                .map_err(failure)?;
            if !ready {
                return Ok(notify(0, true));
            }
            drop(reader); // Release the 3D field and encoder buffers before recording.
            image.sync_all().map_err(failure)?;
            if cancel_flag.load(Ordering::Relaxed) {
                return Ok(notify(0, true));
            }
            Box::new(image)
        } else {
            Box::new(reader)
        };
        let mut transport = open_transport(&drive_id)?;
        let mut session = BurnSession::new(transport.as_mut()).with_expected_format(format)
            .with_expected_drive(expected_drive).with_selected_disc(selected_disc);
        let outcome = session.burn_iso_reader(
            &mut reader,
            total_bytes,
            speed,
            eject_after,
            Some(&cancel_flag),
            |progress| {
                update_taskbar_progress(&app, Some(&progress));
                let _ = app.emit("burn-progress", &progress);
            },
        );
        if outcome.is_err() {
            update_taskbar_progress(&app, None);
        }
        outcome
    })
    .await
    .map_err(|e| format!("Burn worker panicked: {e}"))?
}

#[tauri::command]
async fn export_hologram_iso(path: String, spec: HologramStreamSpec) -> Result<String, String> {
    tauri::async_runtime::spawn_blocking(move || {
        let mut reader = HologramIsoReader::new(spec)?;
        let file = OpenOptions::new()
            .create(true)
            .write(true)
            .truncate(true)
            .open(&path)
            .map_err(|e| format!("Failed to create '{path}': {e}"))?;
        let mut writer = BufWriter::with_capacity(1024 * 1024, file);
        std::io::copy(&mut reader, &mut writer)
            .map_err(|e| format!("Failed writing ISO '{path}': {e}"))?;
        writer
            .flush()
            .map_err(|e| format!("Failed flushing ISO '{path}': {e}"))?;
        Ok(path)
    })
    .await
    .map_err(|e| format!("ISO export worker panicked: {e}"))?
}

// Keep ownership through confirmation and readback. The webview can release
// only this temporary file, never a project or a manually selected image.
#[tauri::command]
fn begin_calibration_image(app: tauri::AppHandle, state: State<'_, AppState>) -> Result<String, String> {
    #[cfg(any(windows, target_os = "linux"))]
    {
        let mut current = state.calibration_file.lock().map_err(|_| "Calibration lock unavailable")?;
        if current.is_some() {
            return Err("A test is already in progress.".into());
        }
        let dir = staging_directory(&app)?;
        staged_image::check_available(drive_test::SIZE, staged_image::free_bytes(&dir)?)?;
        let image = tempfile::Builder::new().prefix("holodisc-test-").suffix(".iso")
            .tempfile_in(dir).map_err(|e| e.to_string())?;
        let path = image.path().to_str().ok_or("Invalid temporary image path.")?.to_owned();
        let (file, owned) = image.into_parts();
        state.open_iso_files.lock().map_err(|_| "ISO handle lock unavailable")?.insert(path.clone(), file);
        *current = Some(owned);
        Ok(path)
    }
    #[cfg(not(any(windows, target_os = "linux")))]
    Err("Image staging is unavailable on this platform.".into())
}

#[tauri::command]
fn discard_calibration_image(state: State<'_, AppState>, path: String) -> Result<(), String> {
    let mut current = state.calibration_file.lock().map_err(|_| "Calibration lock unavailable")?;
    if current.as_deref() != Some(std::path::Path::new(&path)) {
        return Err("Unknown test file.".into());
    }
    state.open_iso_files.lock().map_err(|_| "ISO handle lock unavailable")?.remove(&path);
    if let Some(owned) = current.take() {
        owned.close().map_err(|e| format!("Could not remove temporary test: {e}"))?;
    }
    Ok(())
}

#[tauri::command]
fn create_iso_stream(
    app: tauri::AppHandle,
    state: State<'_, AppState>,
    path: String,
    size_bytes: Option<u64>,
) -> Result<String, String> {
    let (file, target) = if path.is_empty() {
        #[cfg(any(windows, target_os = "linux"))]
        {
            let size = size_bytes.filter(|bytes| *bytes > 0).ok_or("Invalid disc image size.")?;
            staged_image::named_image(&staging_directory(&app)?, size)?
        }
        #[cfg(not(any(windows, target_os = "linux")))]
        return Err("Image staging is unavailable on this platform.".into());
    } else {
        let file = OpenOptions::new()
            .create(true)
            .write(true)
            .truncate(true)
            .open(&path)
            .map_err(|e| format!("Could not create ISO file '{path}': {e}"))?;
        (file, path)
    };
    state
        .open_iso_files
        .lock()
        .map_err(|_| "ISO handle lock poisoned".to_string())?
        .insert(target.clone(), file);
    Ok(target)
}

#[tauri::command]
fn write_iso_chunk(
    state: State<'_, AppState>,
    path: String,
    bytes: Vec<u8>,
) -> Result<(), String> {
    let mut guard = state
        .open_iso_files
        .lock()
        .map_err(|_| "ISO handle lock poisoned".to_string())?;
    let file = guard
        .get_mut(&path)
        .ok_or_else(|| format!("ISO stream not open for '{path}'"))?;
    file.write_all(&bytes)
        .map_err(|e| format!("Failed writing ISO chunk: {e}"))
}

fn decode_header_path(raw: &str) -> String {
    let bytes = raw.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' && i + 2 < bytes.len() {
            if let Ok(hex) = std::str::from_utf8(&bytes[i + 1..i + 3]) {
                if let Ok(val) = u8::from_str_radix(hex, 16) {
                    out.push(val);
                    i += 3;
                    continue;
                }
            }
        }
        out.push(bytes[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

/// Fast zero-copy binary IPC chunk writer (`ArrayBuffer`/`Uint8Array` body via `tauri::ipc::Request`).
#[tauri::command]
fn write_iso_chunk_raw(
    state: State<'_, AppState>,
    request: tauri::ipc::Request<'_>,
) -> Result<(), String> {
    let raw_path = request
        .headers()
        .get("x-iso-path")
        .and_then(|v| v.to_str().ok())
        .ok_or_else(|| "Missing x-iso-path header".to_string())?;
    let path = decode_header_path(raw_path);
    let bytes = match request.body() {
        tauri::ipc::InvokeBody::Raw(raw) => raw.as_slice(),
        tauri::ipc::InvokeBody::Json(_) => {
            return Err("Expected raw binary body for write_iso_chunk_raw".to_string())
        }
    };
    let mut guard = state
        .open_iso_files
        .lock()
        .map_err(|_| "ISO handle lock poisoned".to_string())?;
    let file = guard
        .get_mut(&path)
        .ok_or_else(|| format!("ISO stream not open for '{path}'"))?;
    file.write_all(bytes)
        .map_err(|e| format!("Failed writing raw ISO chunk: {e}"))
}

#[tauri::command]
fn close_iso_stream(state: State<'_, AppState>, path: String) -> Result<(), String> {
    let mut guard = state
        .open_iso_files
        .lock()
        .map_err(|_| "ISO handle lock poisoned".to_string())?;
    if let Some(mut file) = guard.remove(&path) {
        file.flush()
            .map_err(|e| format!("Failed flushing ISO stream: {e}"))?;
    }
    Ok(())
}

#[tauri::command]
fn load_holodisc_project(path: String) -> Result<HoloDiscProject, String> {
    load_project(&PathBuf::from(path))
}

#[tauri::command]
fn save_holodisc_project(path: String, project: HoloDiscProject) -> Result<String, String> {
    save_project(&PathBuf::from(path), &project)
}

#[tauri::command]
fn list_saved_projects() -> Vec<SavedProjectSummary> {
    list_saved_projects_in(&default_projects_dir())
}

#[tauri::command]
fn save_project_to_library(
    project: HoloDiscProject,
    file_name: Option<String>,
    thumbnail_data_url: Option<String>,
) -> Result<SavedProjectSummary, String> {
    save_project_to_library_in(
        &default_projects_dir(),
        &project,
        file_name.as_deref(),
        thumbnail_data_url.as_deref(),
    )
}

#[tauri::command]
fn delete_saved_project(path: String) -> Result<(), String> {
    delete_saved_project_at(&PathBuf::from(path))
}

#[tauri::command]
fn rename_saved_project(path: String, new_title: String) -> Result<SavedProjectSummary, String> {
    rename_saved_project_at(&PathBuf::from(path), &new_title)
}

#[tauri::command]
fn duplicate_saved_project(
    path: String,
    new_title: Option<String>,
) -> Result<SavedProjectSummary, String> {
    duplicate_saved_project_at(&PathBuf::from(path), new_title.as_deref())
}

#[tauri::command]
fn reveal_in_file_manager(path: String) -> Result<(), String> {
    reveal_path_in_file_manager(&PathBuf::from(path))
}

#[tauri::command]
fn list_saved_assets() -> Vec<SavedAssetItem> {
    list_saved_assets_in(&default_assets_dir())
}

#[tauri::command]
fn save_saved_asset(
    name: String,
    extension: String,
    data_base64: Option<String>,
    text_content: Option<String>,
    thumbnail_data_url: Option<String>,
) -> Result<SavedAssetItem, String> {
    save_saved_asset_in(
        &default_assets_dir(),
        &name,
        &extension,
        data_base64.as_deref(),
        text_content.as_deref(),
        thumbnail_data_url.as_deref(),
    )
}

#[tauri::command]
fn delete_saved_asset(path: String) -> Result<(), String> {
    delete_saved_asset_at(&default_assets_dir(), &PathBuf::from(path))
}

#[tauri::command]
async fn pick_mixtape_paths(app: tauri::AppHandle) -> Result<Vec<MixtapeDiskFile>, String> {
    tauri::async_runtime::spawn_blocking(move || {
        let picked = app.dialog().file().blocking_pick_files();
        let Some(files) = picked else {
            return Ok(Vec::new());
        };
        let mut out = Vec::new();
        for fp in files {
            let Ok(path) = fp.into_path() else {
                continue;
            };
            let Ok(meta) = fs::metadata(&path) else {
                continue;
            };
            if !meta.is_file() {
                continue;
            }
            let iso_name = path
                .file_name()
                .and_then(|s| s.to_str())
                .unwrap_or("file.bin")
                .to_string();
            out.push(MixtapeDiskFile {
                path: path.display().to_string(),
                iso_name,
                size_bytes: meta.len(),
            });
        }
        Ok(out)
    })
    .await
    .map_err(|e| format!("File picker worker panicked: {e}"))?
}

#[tauri::command]
fn get_mcp_status() -> McpStatusReport {
    McpInstaller::default().status_report()
}

#[tauri::command]
fn install_mcp_client(
    target: String,
    connect: Option<bool>,
    read_only: Option<bool>,
) -> Result<McpClientStatus, String> {
    let parsed = McpClientTarget::from_id(&target)
        .ok_or_else(|| format!("Unknown MCP client target '{target}'"))?;
    McpInstaller::default().install_client(
        parsed,
        connect.unwrap_or(true),
        read_only.unwrap_or(false),
    )
}

#[tauri::command]
fn get_mcp_config_snippet(read_only: Option<bool>) -> Result<McpConfigSnippet, String> {
    McpInstaller::default().config_snippet(read_only.unwrap_or(false))
}

#[tauri::command]
fn open_external_url(url: String) -> Result<(), String> {
    let trimmed = url.trim();
    if !trimmed.starts_with("https://")
        || trimmed.contains(['\r', '\n', '"', '`', '$', ';', '|', '&'])
    {
        return Err("Only clean https:// URLs can be opened.".to_string());
    }
    #[cfg(windows)]
    {
        std::process::Command::new("rundll32")
            .args(["url.dll,FileProtocolHandler", trimmed])
            .spawn()
            .map_err(|e| format!("Failed to open browser: {e}"))?;
        return Ok(());
    }
    #[cfg(target_os = "macos")]
    {
        std::process::Command::new("open")
            .arg(trimmed)
            .spawn()
            .map_err(|e| format!("Failed to open browser: {e}"))?;
        return Ok(());
    }
    #[cfg(all(not(windows), not(target_os = "macos")))]
    {
        std::process::Command::new("xdg-open")
            .arg(trimmed)
            .spawn()
            .map_err(|e| format!("Failed to open browser: {e}"))?;
        Ok(())
    }
}

/// Validate that a Meshy asset download URL targets HTTPS on an official Meshy CDN host.
fn validate_meshy_asset_url(raw: &str) -> Result<url::Url, String> {
    let parsed = url::Url::parse(raw).map_err(|e| format!("Invalid asset URL: {e}"))?;
    if parsed.scheme() != "https" {
        return Err("Meshy asset downloads require HTTPS.".to_string());
    }
    let host = parsed
        .host_str()
        .ok_or_else(|| "Missing host in Meshy asset URL.".to_string())?
        .to_ascii_lowercase();
    if host != "assets.meshy.ai" && !host.ends_with(".meshy.ai") {
        return Err(format!("Refusing non-Meshy asset host: {host}"));
    }
    Ok(parsed)
}

/// Download a generated Meshy 3D asset (.obj/.glb) natively so WebView2/WebKitGTK CORS
/// does not block `https://assets.meshy.ai` (which omits Access-Control-Allow-Origin).
#[tauri::command]
async fn download_meshy_asset(url: String) -> Result<tauri::ipc::Response, String> {
    let parsed = validate_meshy_asset_url(&url)?;
    let client = reqwest::Client::builder()
        .timeout(std::time::Duration::from_secs(90))
        .build()
        .map_err(|e| format!("HTTP client error: {e}"))?;
    let resp = client
        .get(parsed)
        .send()
        .await
        .map_err(|e| format!("Meshy asset download failed: {e}"))?;
    if !resp.status().is_success() {
        return Err(format!(
            "Meshy asset download returned HTTP {}.",
            resp.status().as_u16()
        ));
    }
    const MAX_BYTES: usize = 64 * 1024 * 1024;
    if let Some(len) = resp.content_length() {
        if len as usize > MAX_BYTES {
            return Err("Meshy asset exceeds 64 MB safety limit.".to_string());
        }
    }
    let bytes = resp
        .bytes()
        .await
        .map_err(|e| format!("Failed reading Meshy asset body: {e}"))?;
    if bytes.len() > MAX_BYTES {
        return Err("Meshy asset exceeds 64 MB safety limit.".to_string());
    }
    Ok(tauri::ipc::Response::new(bytes.to_vec()))
}

#[cfg(test)]
mod meshy_url_tests {
    use super::validate_meshy_asset_url;

    #[test]
    fn allows_https_meshy_assets() {
        assert!(validate_meshy_asset_url("https://assets.meshy.ai/abc/model.obj?sig=1").is_ok());
        assert!(validate_meshy_asset_url("https://cdn.meshy.ai/abc/model.glb").is_ok());
    }

    #[test]
    fn rejects_non_meshy_or_http_urls() {
        assert!(validate_meshy_asset_url("http://assets.meshy.ai/abc/model.obj").is_err());
        assert!(validate_meshy_asset_url("https://evil.example.com/assets.meshy.ai").is_err());
        assert!(validate_meshy_asset_url("file:///etc/passwd").is_err());
    }
}

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    tauri::Builder::default()
        .plugin(tauri_plugin_dialog::init())
        .manage(AppState {
            update: tokio::sync::Mutex::new(None),
            update_open: Arc::default(),
            drive: Arc::new(DriveAccess::default()),
            queue_files: Arc::new(queue_files::QueueFiles::default()),
            open_iso_files: Mutex::new(HashMap::new()),
            calibration_file: Mutex::new(None),
        })
        .on_window_event(|window, event| {
            if matches!(event, WindowEvent::Destroyed) && window.label() == "main" {
                window.state::<AppState>().queue_files.close();
            }
            if let WindowEvent::CloseRequested { api, .. } = event {
                let state = window.state::<AppState>();
                if state.drive.is_burning() {
                    api.prevent_close();
                    let _ = window.emit("burn-close-blocked", ());
                }
            }
        })
        .invoke_handler(tauri::generate_handler![
            updater::update_installation,
            updater::check_for_update,
            updater::download_update,
            updater::open_downloaded_update,
            updater::resolve_update_open,
            get_host_platform,
            list_drives,
            probe_drive,
            staging_free_bytes,
            eject_drive,
            cancel_burn,
            snapshot_queue_files,
            release_queue_files,
            inspect_drive_test,
            begin_calibration_image,
            discard_calibration_image,
            burn_iso_file,
            burn_hologram_stream,
            export_hologram_iso,
            create_iso_stream,
            write_iso_chunk,
            write_iso_chunk_raw,
            close_iso_stream,
            load_holodisc_project,
            save_holodisc_project,
            list_saved_projects,
            save_project_to_library,
            delete_saved_project,
            rename_saved_project,
            duplicate_saved_project,
            reveal_in_file_manager,
            list_saved_assets,
            save_saved_asset,
            delete_saved_asset,
            pick_mixtape_paths,
            get_mcp_status,
            install_mcp_client,
            get_mcp_config_snippet,
            open_external_url,
            download_meshy_asset,
        ])
        .run(tauri::generate_context!())
        .expect("error while running HoloDisc Desktop Studio");
}
