//! Portable `.holodisc` project bundle I/O, atomic persistent Projects Library,
//! and Saved Assets disk store matching `core/schema/holodisc-project.v1.schema.json`
//! and macOS `ProjectStore` (`project.json` + binary `assets/*.hdm1` / `assets/*.bin`
//! `HDM1` meshes + optional `thumbnail.png`).

use serde::{Deserialize, Serialize};
use std::fs::{self, File};
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{SystemTime, UNIX_EPOCH};

static ATOMIC_TMP_SEQ: AtomicU64 = AtomicU64::new(1);

// =========================================================================
// Portable Base64 Helpers (zero external crate dependency)
// =========================================================================

const B64_TABLE: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

pub fn base64_encode(input: &[u8]) -> String {
    let mut out = String::with_capacity(input.len().div_ceil(3) * 4);
    let mut i = 0;
    while i + 3 <= input.len() {
        let n = ((input[i] as u32) << 16) | ((input[i + 1] as u32) << 8) | (input[i + 2] as u32);
        out.push(B64_TABLE[((n >> 18) & 0x3F) as usize] as char);
        out.push(B64_TABLE[((n >> 12) & 0x3F) as usize] as char);
        out.push(B64_TABLE[((n >> 6) & 0x3F) as usize] as char);
        out.push(B64_TABLE[(n & 0x3F) as usize] as char);
        i += 3;
    }
    let rem = input.len() - i;
    if rem == 1 {
        let n = (input[i] as u32) << 16;
        out.push(B64_TABLE[((n >> 18) & 0x3F) as usize] as char);
        out.push(B64_TABLE[((n >> 12) & 0x3F) as usize] as char);
        out.push('=');
        out.push('=');
    } else if rem == 2 {
        let n = ((input[i] as u32) << 16) | ((input[i + 1] as u32) << 8);
        out.push(B64_TABLE[((n >> 18) & 0x3F) as usize] as char);
        out.push(B64_TABLE[((n >> 12) & 0x3F) as usize] as char);
        out.push(B64_TABLE[((n >> 6) & 0x3F) as usize] as char);
        out.push('=');
    }
    out
}

pub fn base64_decode(raw: &str) -> Result<Vec<u8>, String> {
    let stripped = match raw.find("base64,") {
        Some(idx) => &raw[idx + "base64,".len()..],
        None => raw,
    };
    let mut vals: Vec<u8> = Vec::with_capacity(stripped.len());
    for b in stripped.bytes() {
        if b.is_ascii_whitespace() {
            continue;
        }
        if b == b'=' {
            vals.push(64);
            continue;
        }
        let v = match b {
            b'A'..=b'Z' => b - b'A',
            b'a'..=b'z' => b - b'a' + 26,
            b'0'..=b'9' => b - b'0' + 52,
            b'+' => 62,
            b'/' => 63,
            _ => return Err("Invalid base64 character".to_string()),
        };
        vals.push(v);
    }
    if vals.len() % 4 != 0 {
        return Err("Invalid base64 length".to_string());
    }
    let mut out = Vec::with_capacity((vals.len() / 4) * 3);
    for chunk in vals.chunks_exact(4) {
        if chunk[0] == 64 || chunk[1] == 64 {
            return Err("Invalid base64 padding".to_string());
        }
        let a = chunk[0] as u32;
        let b = chunk[1] as u32;
        let c = if chunk[2] == 64 { 0 } else { chunk[2] as u32 };
        let d = if chunk[3] == 64 { 0 } else { chunk[3] as u32 };
        let n = (a << 18) | (b << 12) | (c << 6) | d;
        out.push(((n >> 16) & 0xFF) as u8);
        if chunk[2] != 64 {
            out.push(((n >> 8) & 0xFF) as u8);
        }
        if chunk[3] != 64 {
            out.push((n & 0xFF) as u8);
        }
    }
    Ok(out)
}

// =========================================================================
// Project Schema
// =========================================================================

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct CurvedTextSpec {
    pub text: String,
    #[serde(default = "default_font_family")]
    pub font_family: String,
    #[serde(default)]
    pub font_style: Option<String>,
    #[serde(default = "default_font_size")]
    pub font_size_mm: f64,
    #[serde(default = "default_tracking")]
    pub tracking_em: f64,
    #[serde(default = "default_extrusion")]
    pub extrusion_depth_mm: f64,
    #[serde(default)]
    pub bevel_mm: Option<f64>,
    #[serde(default)]
    pub arc_span_deg: Option<f64>,
    #[serde(default)]
    pub flip_for_bottom_arc: bool,
}

fn default_font_family() -> String {
    "Segoe UI".to_string()
}
fn default_font_size() -> f64 {
    5.2
}
fn default_tracking() -> f64 {
    0.10
}
fn default_extrusion() -> f64 {
    1.2
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HoloDiscLayer {
    pub id: String,
    pub name: String,
    pub kind: String,
    #[serde(default = "default_true")]
    pub is_visible: bool,
    #[serde(default)]
    pub fill_mode: Option<String>,
    #[serde(default)]
    pub radius_mm: Option<f64>,
    #[serde(default)]
    pub angle_deg: Option<f64>,
    #[serde(default)]
    pub scale: Option<f64>,
    #[serde(default)]
    pub rotation_deg: Option<f64>,
    #[serde(default)]
    pub yaw3_d_deg: Option<f64>,
    #[serde(default)]
    pub pitch3_d_deg: Option<f64>,
    #[serde(default)]
    pub roll3_d_deg: Option<f64>,
    #[serde(default)]
    pub depth_scale: Option<f64>,
    #[serde(default)]
    pub z_offset_mm: Option<f64>,
    #[serde(default)]
    pub curve_around_disc: Option<bool>,
    #[serde(default)]
    pub curve_strength: Option<f64>,
    #[serde(default)]
    pub carrier_period_um: Option<f64>,
    #[serde(default)]
    pub spectral_tint: Option<String>,
    #[serde(default)]
    pub stereo_view_mask: Option<u8>,
    #[serde(default)]
    pub symmetry_mode: Option<String>,
    #[serde(default)]
    pub repeat_count: Option<u32>,
    #[serde(default)]
    pub symmetry_spacing: Option<f64>,
    // Group transforms are independent of each member's own symmetry.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub group_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub group_repeat_count: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub group_spacing: Option<f64>,
    #[serde(default)]
    pub cover_zoom: Option<f64>,
    #[serde(default)]
    pub cover_offset_x_mm: Option<f64>,
    #[serde(default)]
    pub cover_offset_y_mm: Option<f64>,
    #[serde(default)]
    pub model_id: Option<String>,
    #[serde(default)]
    pub obj_text: Option<String>,
    /// Package-relative binary mesh reference (`assets/<name>.hdm1` or `assets/<name>.bin`).
    #[serde(default)]
    pub mesh: Option<String>,
    #[serde(default)]
    pub text: Option<CurvedTextSpec>,
    #[serde(default)]
    pub image_data_url: Option<String>,
}

fn default_true() -> bool {
    true
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HoloDiscProject {
    #[serde(default = "default_schema_version")]
    pub schema_version: u32,
    pub title: String,
    #[serde(default = "default_disc_format")]
    pub disc_format: String,
    #[serde(default = "default_media_preset")]
    pub media_preset: String,
    #[serde(default = "default_render_style")]
    pub render_style: String,
    #[serde(default = "default_disc_span")]
    pub disc_span: String,
    #[serde(default = "default_elevation")]
    pub light_elevation_deg: f64,
    #[serde(default = "default_azimuth")]
    pub light_azimuth_deg: f64,
    #[serde(default)]
    pub spiral_shear_trim_deg: f64,
    #[serde(default)]
    pub stereo_view_preset: Option<String>,
    /// Stereo projection mode: macOS Codable enum object (`{"uprightTopArc":{}}`,
    /// `{"tangential":{}}`, `{"sectorUpright":{"sectorCount":6}}`) or plain string.
    #[serde(default)]
    pub stereo_projection_mode: Option<serde_json::Value>,
    #[serde(default)]
    pub trim_unused_outer_margin: bool,
    /// Optional multi-disc holographic wall grid (`cols`, `rows`, `gapMm`, `tileStatus`, etc.).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub tile_grid: Option<serde_json::Value>,
    #[serde(default = "default_views")]
    pub views: u32,
    #[serde(default)]
    pub layers: Vec<HoloDiscLayer>,
}

fn default_schema_version() -> u32 {
    1
}
fn default_disc_format() -> String {
    "bdr25".to_string()
}
fn default_media_preset() -> String {
    "cmcmagBA5".to_string()
}
fn default_render_style() -> String {
    "stereoParallax3D".to_string()
}
fn default_disc_span() -> String {
    "full".to_string()
}
fn default_elevation() -> f64 {
    35.0
}
fn default_azimuth() -> f64 {
    225.0
}
fn default_views() -> u32 {
    16
}

impl Default for HoloDiscProject {
    fn default() -> Self {
        Self {
            schema_version: 1,
            title: "Untitled Disc".to_string(),
            disc_format: default_disc_format(),
            media_preset: default_media_preset(),
            render_style: default_render_style(),
            disc_span: default_disc_span(),
            light_elevation_deg: default_elevation(),
            light_azimuth_deg: default_azimuth(),
            spiral_shear_trim_deg: 0.0,
            stereo_view_preset: Some("continuousFullBand8".to_string()),
            stereo_projection_mode: Some(serde_json::json!({ "uprightTopArc": {} })),
            trim_unused_outer_margin: false,
            tile_grid: None,
            views: default_views(),
            layers: Vec::new(),
        }
    }
}

// =========================================================================
// Platform App Data Directories
// =========================================================================

pub fn user_home_dir() -> PathBuf {
    #[cfg(windows)]
    {
        if let Ok(p) = std::env::var("USERPROFILE") {
            if !p.trim().is_empty() {
                return PathBuf::from(p);
            }
        }
        if let (Ok(drive), Ok(path)) = (std::env::var("HOMEDRIVE"), std::env::var("HOMEPATH")) {
            return PathBuf::from(format!("{drive}{path}"));
        }
    }
    if let Ok(home) = std::env::var("HOME") {
        if !home.trim().is_empty() {
            return PathBuf::from(home);
        }
    }
    std::env::temp_dir()
}

#[cfg(any(windows, target_os = "macos"))]
const DATA_FOLDER: &str = if cfg!(feature = "nightly") { "HoloDisc Nightly" } else { "HoloDisc" };
#[cfg(not(any(windows, target_os = "macos")))]
const DATA_FOLDER: &str = if cfg!(feature = "nightly") { "holodisc-nightly" } else { "holodisc" };

/// Platform app data root:
/// - Windows: `%APPDATA%\HoloDisc`
/// - macOS: `~/Library/Application Support/HoloDisc`
/// - Linux: `$XDG_DATA_HOME/holodisc` or `~/.local/share/holodisc`
pub fn holodisc_app_data_dir() -> PathBuf {
    #[cfg(windows)]
    {
        if let Ok(appdata) = std::env::var("APPDATA") {
            if !appdata.trim().is_empty() {
                return PathBuf::from(appdata).join(DATA_FOLDER);
            }
        }
        return user_home_dir()
            .join("AppData")
            .join("Roaming")
            .join(DATA_FOLDER);
    }
    #[cfg(target_os = "macos")]
    {
        return user_home_dir()
            .join("Library")
            .join("Application Support")
            .join(DATA_FOLDER);
    }
    #[cfg(all(not(windows), not(target_os = "macos")))]
    {
        if let Ok(xdg) = std::env::var("XDG_DATA_HOME") {
            if !xdg.trim().is_empty() {
                return PathBuf::from(xdg).join(DATA_FOLDER);
            }
        }
        user_home_dir().join(".local").join("share").join(DATA_FOLDER)
    }
}

pub fn default_projects_dir() -> PathBuf {
    holodisc_app_data_dir().join("Projects")
}

pub fn default_assets_dir() -> PathBuf {
    holodisc_app_data_dir().join("Assets")
}

// =========================================================================
// HDM1 Binary Mesh Codec (cross-platform macOS <-> Windows/Linux)
// =========================================================================

/// Encode Wavefront OBJ text into the compact `HDM1` binary mesh format.
pub fn encode_obj_to_hdm1(obj_text: &str) -> Result<Vec<u8>, String> {
    let mut verts: Vec<[f32; 3]> = Vec::new();
    let mut parsed_normals: Vec<[f32; 3]> = Vec::new();
    let mut indices: Vec<u32> = Vec::new();

    for line in obj_text.lines() {
        let trimmed = line.trim();
        if let Some(rest) = trimmed.strip_prefix("v ") {
            let nums: Vec<f32> = rest
                .split_whitespace()
                .filter_map(|t| t.parse::<f32>().ok())
                .collect();
            if nums.len() >= 3 {
                verts.push([nums[0], nums[1], nums[2]]);
            }
        } else if let Some(rest) = trimmed.strip_prefix("vn ") {
            let nums: Vec<f32> = rest
                .split_whitespace()
                .filter_map(|t| t.parse::<f32>().ok())
                .collect();
            if nums.len() >= 3 {
                parsed_normals.push([nums[0], nums[1], nums[2]]);
            }
        } else if let Some(rest) = trimmed.strip_prefix("f ") {
            let mut face: Vec<u32> = Vec::new();
            for tok in rest.split_whitespace() {
                let first = tok.split('/').next().unwrap_or("");
                if let Ok(idx) = first.parse::<i64>() {
                    let resolved = if idx < 0 {
                        (verts.len() as i64) + idx
                    } else {
                        idx - 1
                    };
                    if resolved >= 0 && (resolved as usize) < verts.len() {
                        face.push(resolved as u32);
                    }
                }
            }
            if face.len() >= 3 {
                for k in 1..(face.len() - 1) {
                    indices.push(face[0]);
                    indices.push(face[k]);
                    indices.push(face[k + 1]);
                }
            }
        }
    }

    if verts.is_empty() || indices.is_empty() {
        return Err("OBJ mesh has no valid vertices or faces".to_string());
    }

    // Preserve baked vertex normals when provided 1:1 with vertices; otherwise compute smooth normals.
    let normals = if parsed_normals.len() == verts.len() {
        parsed_normals
    } else {
        let mut computed = vec![[0.0f32; 3]; verts.len()];
        for tri in indices.chunks_exact(3) {
            let a = verts[tri[0] as usize];
            let b = verts[tri[1] as usize];
            let c = verts[tri[2] as usize];
            let e1 = [b[0] - a[0], b[1] - a[1], b[2] - a[2]];
            let e2 = [c[0] - a[0], c[1] - a[1], c[2] - a[2]];
            let nx = e1[1] * e2[2] - e1[2] * e2[1];
            let ny = e1[2] * e2[0] - e1[0] * e2[2];
            let nz = e1[0] * e2[1] - e1[1] * e2[0];
            for &vi in tri {
                let n = &mut computed[vi as usize];
                n[0] += nx;
                n[1] += ny;
                n[2] += nz;
            }
        }
        for n in &mut computed {
            let len = (n[0] * n[0] + n[1] * n[1] + n[2] * n[2]).sqrt();
            if len > 1e-8 {
                n[0] /= len;
                n[1] /= len;
                n[2] /= len;
            } else {
                *n = [0.0, 0.0, 1.0];
            }
        }
        computed
    };

    let mut out = Vec::with_capacity(12 + verts.len() * 24 + indices.len() * 4);
    out.extend_from_slice(b"HDM1");
    out.extend_from_slice(&(verts.len() as u32).to_le_bytes());
    out.extend_from_slice(&(indices.len() as u32).to_le_bytes());
    for v in &verts {
        out.extend_from_slice(&v[0].to_le_bytes());
        out.extend_from_slice(&v[1].to_le_bytes());
        out.extend_from_slice(&v[2].to_le_bytes());
    }
    for n in &normals {
        out.extend_from_slice(&n[0].to_le_bytes());
        out.extend_from_slice(&n[1].to_le_bytes());
        out.extend_from_slice(&n[2].to_le_bytes());
    }
    for &idx in &indices {
        out.extend_from_slice(&idx.to_le_bytes());
    }
    Ok(out)
}

/// Decode a `HDM1` binary mesh asset into Wavefront OBJ text.
pub fn decode_hdm1_to_obj(bytes: &[u8]) -> Result<String, String> {
    if bytes.len() < 12 || &bytes[0..4] != b"HDM1" {
        return Err("Not a valid HDM1 mesh asset".to_string());
    }
    let v_count = u32::from_le_bytes(bytes[4..8].try_into().unwrap()) as usize;
    let i_count = u32::from_le_bytes(bytes[8..12].try_into().unwrap()) as usize;
    if v_count == 0
        || i_count == 0
        || i_count % 3 != 0
        || v_count > 2_000_000
        || i_count > 6_000_000
    {
        return Err(format!(
            "Unsupported HDM1 mesh counts ({v_count} verts, {i_count} indices)"
        ));
    }
    let expected = 12usize
        .saturating_add(v_count.saturating_mul(24))
        .saturating_add(i_count.saturating_mul(4));
    if bytes.len() != expected {
        return Err(format!(
            "Truncated HDM1 mesh: got {} bytes, expected {expected}",
            bytes.len()
        ));
    }

    let mut obj = String::with_capacity(v_count * 52 + i_count * 8);
    let mut off = 12;
    for _ in 0..v_count {
        let x = f32::from_le_bytes(bytes[off..off + 4].try_into().unwrap());
        let y = f32::from_le_bytes(bytes[off + 4..off + 8].try_into().unwrap());
        let z = f32::from_le_bytes(bytes[off + 8..off + 12].try_into().unwrap());
        off += 12;
        obj.push_str(&format!("v {x:.5} {y:.5} {z:.5}\n"));
    }
    // Emit baked camera-space vertex normals (v_count * 12 bytes) so normal-guided relief meshes
    // preserve exact macOS shading across round-trips.
    for _ in 0..v_count {
        let nx = f32::from_le_bytes(bytes[off..off + 4].try_into().unwrap());
        let ny = f32::from_le_bytes(bytes[off + 4..off + 8].try_into().unwrap());
        let nz = f32::from_le_bytes(bytes[off + 8..off + 12].try_into().unwrap());
        off += 12;
        obj.push_str(&format!("vn {nx:.4} {ny:.4} {nz:.4}\n"));
    }
    for tri in 0..(i_count / 3) {
        let base = off + tri * 12;
        let a = u32::from_le_bytes(bytes[base..base + 4].try_into().unwrap()) as usize;
        let b = u32::from_le_bytes(bytes[base + 4..base + 8].try_into().unwrap()) as usize;
        let c = u32::from_le_bytes(bytes[base + 8..base + 12].try_into().unwrap()) as usize;
        if a < v_count && b < v_count && c < v_count {
            obj.push_str(&format!("f {} {} {}\n", a + 1, b + 1, c + 1));
        }
    }
    Ok(obj)
}

fn is_safe_asset_ref(reference: &str) -> bool {
    if !reference.starts_with("assets/") {
        return false;
    }
    let name = &reference["assets/".len()..];
    !name.is_empty() && !name.contains('/') && !name.contains('\\') && name != "." && name != ".."
}

pub fn sanitize_filename_stem(raw: &str, fallback: &str) -> String {
    let mut out = String::new();
    for ch in raw.trim().chars() {
        if ch.is_ascii_alphanumeric() || ch == '-' || ch == '_' || ch == ' ' {
            out.push(ch);
        } else {
            out.push('_');
        }
    }
    let collapsed = out.trim().trim_matches('.').to_string();
    if collapsed.is_empty() {
        fallback.to_string()
    } else {
        collapsed.chars().take(80).collect()
    }
}

fn is_holodisc_package_path(path: &Path) -> bool {
    path.extension()
        .and_then(|s| s.to_str())
        .is_some_and(|ext| ext.eq_ignore_ascii_case("holodisc"))
}

fn resolve_project_json_path(path: &Path) -> PathBuf {
    if path.is_dir() || is_holodisc_package_path(path) {
        path.join("project.json")
    } else {
        path.to_path_buf()
    }
}

fn write_file_synced(path: &Path, bytes: &[u8]) -> Result<(), String> {
    let mut file = File::create(path)
        .map_err(|e| format!("Could not create '{}': {e}", path.display()))?;
    file.write_all(bytes)
        .map_err(|e| format!("Could not write '{}': {e}", path.display()))?;
    file.sync_all()
        .map_err(|e| format!("Could not sync '{}': {e}", path.display()))?;
    Ok(())
}

/// Atomically replace `target` directory with `staging` directory, rolling back on failure.
fn atomic_swap_dir(staging: &Path, target: &Path) -> Result<(), String> {
    if !target.exists() {
        fs::rename(staging, target).map_err(|e| {
            format!(
                "Could not move staged project into '{}': {e}",
                target.display()
            )
        })?;
        return Ok(());
    }
    let parent = target
        .parent()
        .ok_or_else(|| "Target project path has no parent directory".to_string())?;
    let seq = ATOMIC_TMP_SEQ.fetch_add(1, Ordering::Relaxed);
    let backup = parent.join(format!(".bak-{}-{seq}.holodisc", std::process::id()));
    fs::rename(target, &backup).map_err(|e| {
        format!(
            "Could not stage previous project backup for '{}': {e}",
            target.display()
        )
    })?;
    if let Err(e) = fs::rename(staging, target) {
        let _ = fs::rename(&backup, target);
        return Err(format!(
            "Could not commit project '{}': {e}",
            target.display()
        ));
    }
    let _ = fs::remove_dir_all(&backup);
    Ok(())
}

/// Atomically replace a single file with a sibling temporary file.
pub fn atomic_write_file(target: &Path, bytes: &[u8]) -> Result<(), String> {
    let parent = target
        .parent()
        .ok_or_else(|| "Target file path has no parent directory".to_string())?;
    fs::create_dir_all(parent)
        .map_err(|e| format!("Could not create directory '{}': {e}", parent.display()))?;
    let seq = ATOMIC_TMP_SEQ.fetch_add(1, Ordering::Relaxed);
    let file_name = target
        .file_name()
        .and_then(|s| s.to_str())
        .unwrap_or("file");
    let tmp = parent.join(format!(".{file_name}.tmp-{}-{seq}", std::process::id()));
    if let Err(e) = write_file_synced(&tmp, bytes) {
        let _ = fs::remove_file(&tmp);
        return Err(e);
    }
    #[cfg(windows)]
    {
        if target.exists() {
            let bak = parent.join(format!(".{file_name}.bak-{}-{seq}", std::process::id()));
            if let Err(e) = fs::rename(target, &bak) {
                let _ = fs::remove_file(&tmp);
                return Err(format!("Could not prepare atomic replace: {e}"));
            }
            if let Err(e) = fs::rename(&tmp, target) {
                let _ = fs::rename(&bak, target);
                let _ = fs::remove_file(&tmp);
                return Err(format!("Could not commit '{}': {e}", target.display()));
            }
            let _ = fs::remove_file(&bak);
            return Ok(());
        }
    }
    if let Err(e) = fs::rename(&tmp, target) {
        let _ = fs::remove_file(&tmp);
        return Err(format!("Could not commit '{}': {e}", target.display()));
    }
    Ok(())
}

pub fn load_project(path: &Path) -> Result<HoloDiscProject, String> {
    let json_path = resolve_project_json_path(path);
    let raw = fs::read_to_string(&json_path)
        .map_err(|e| format!("Could not read project '{}': {e}", json_path.display()))?;
    let mut project: HoloDiscProject =
        serde_json::from_str(&raw).map_err(|e| format!("Invalid HoloDisc project JSON: {e}"))?;

    if project.media_preset == "cdR700" || project.disc_format == "cdr700" {
        project.disc_format = "cdr700".into();
        project.media_preset = "cdR700".into();
    }

    if let Some(pkg_dir) = json_path.parent() {
        for layer in &mut project.layers {
            if layer.kind == "model3D" && layer.obj_text.is_none() {
                if let Some(ref mesh_ref) = layer.mesh {
                    if is_safe_asset_ref(mesh_ref) {
                        let asset_path = pkg_dir.join(mesh_ref);
                        if let Ok(bytes) = fs::read(&asset_path) {
                            if let Ok(obj) = decode_hdm1_to_obj(&bytes) {
                                layer.obj_text = Some(obj);
                            }
                        }
                    }
                }
            }
        }
    }

    Ok(project)
}

/// Atomically save a `.holodisc` package (`project.json` + `assets/*.hdm1` + optional `thumbnail.png`).
/// When `path` is a direct `.json` file (not a `.holodisc` folder), writes atomically via temp file + rename.
pub fn save_project_atomic(
    path: &Path,
    project: &HoloDiscProject,
    thumbnail_png: Option<&[u8]>,
) -> Result<String, String> {
    if !path.is_dir() && !is_holodisc_package_path(path) {
        let payload = serde_json::to_string_pretty(project)
            .map_err(|e| format!("Could not serialize project: {e}"))?;
        atomic_write_file(path, payload.as_bytes())?;
        return Ok(path.display().to_string());
    }

    let parent = path
        .parent()
        .ok_or_else(|| "Project package path has no parent directory".to_string())?;
    fs::create_dir_all(parent)
        .map_err(|e| format!("Could not create projects directory: {e}"))?;

    let seq = ATOMIC_TMP_SEQ.fetch_add(1, Ordering::Relaxed);
    let staging = parent.join(format!(".tmp-{}-{seq}.holodisc", std::process::id()));
    let assets_dir = staging.join("assets");
    fs::create_dir_all(&assets_dir)
        .map_err(|e| format!("Could not create staging assets directory: {e}"))?;

    let mut staged_project = project.clone();
    let prev_assets = path.join("assets");

    let write_res: Result<(), String> = (|| {
        for (idx, layer) in staged_project.layers.iter_mut().enumerate() {
            if layer.kind == "model3D" {
                if let Some(ref obj_text) = layer.obj_text {
                    if let Ok(hdm1) = encode_obj_to_hdm1(obj_text) {
                        let stem = sanitize_filename_stem(&layer.id, &format!("mesh-{idx}"));
                        let rel = format!("assets/{stem}.hdm1");
                        write_file_synced(&staging.join(&rel), &hdm1)?;
                        layer.mesh = Some(rel);
                        layer.obj_text = None;
                    }
                } else if let Some(ref mesh_ref) = layer.mesh {
                    if is_safe_asset_ref(mesh_ref) {
                        let src = prev_assets.join(
                            mesh_ref.strip_prefix("assets/").unwrap_or(mesh_ref),
                        );
                        if src.is_file() {
                            if let Ok(bytes) = fs::read(&src) {
                                write_file_synced(&staging.join(mesh_ref), &bytes)?;
                            }
                        }
                    }
                }
            }
        }

        if let Some(png) = thumbnail_png {
            if !png.is_empty() {
                write_file_synced(&staging.join("thumbnail.png"), png)?;
            }
        } else {
            let prev_thumb = path.join("thumbnail.png");
            if prev_thumb.is_file() {
                if let Ok(bytes) = fs::read(&prev_thumb) {
                    write_file_synced(&staging.join("thumbnail.png"), &bytes)?;
                }
            }
        }

        let payload = serde_json::to_string_pretty(&staged_project)
            .map_err(|e| format!("Could not serialize project: {e}"))?;
        write_file_synced(&staging.join("project.json"), payload.as_bytes())?;
        atomic_swap_dir(&staging, path)
    })();

    if let Err(err) = write_res {
        let _ = fs::remove_dir_all(&staging);
        return Err(err);
    }

    Ok(path.join("project.json").display().to_string())
}

pub fn save_project(path: &Path, project: &HoloDiscProject) -> Result<String, String> {
    save_project_atomic(path, project, None)
}

// =========================================================================
// Persistent Projects Library
// =========================================================================

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SavedProjectSummary {
    pub id: String,
    pub path: String,
    pub title: String,
    pub file_name: String,
    pub render_style: String,
    pub disc_format: String,
    pub layer_count: usize,
    pub saved_at_ms: u64,
    pub saved_at_iso: String,
    pub is_autosave: bool,
    pub thumbnail_data_url: Option<String>,
}

fn system_time_to_ms_and_iso(time: SystemTime) -> (u64, String) {
    let dur = time.duration_since(UNIX_EPOCH).unwrap_or_default();
    let ms = dur.as_millis() as u64;
    let secs = dur.as_secs();
    // Civil date conversion from Unix timestamp (Howard Hinnant algorithm)
    let days = (secs / 86_400) as i64;
    let rem = secs % 86_400;
    let hour = rem / 3600;
    let min = (rem % 3600) / 60;
    let sec = rem % 60;
    let z = days + 719_468;
    let era = if z >= 0 { z } else { z - 146_096 } / 146_097;
    let doe = (z - era * 146_097) as u64;
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365;
    let y = (yoe as i64) + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    let year = y + i64::from(m <= 2);
    let iso = format!("{year:04}-{m:02}-{d:02}T{hour:02}:{min:02}:{sec:02}Z");
    (ms, iso)
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct ProjectHeaderPeek {
    title: Option<String>,
    render_style: Option<String>,
    disc_format: Option<String>,
    layers: Option<Vec<serde_json::Value>>,
}

pub fn summarize_project_package(pkg_path: &Path) -> Option<SavedProjectSummary> {
    if !pkg_path.is_dir() || !is_holodisc_package_path(pkg_path) {
        return None;
    }
    let json_path = pkg_path.join("project.json");
    let raw = fs::read_to_string(&json_path).ok()?;
    let peek: ProjectHeaderPeek = serde_json::from_str(&raw).ok()?;
    let modified = fs::metadata(&json_path)
        .and_then(|m| m.modified())
        .or_else(|_| fs::metadata(pkg_path).and_then(|m| m.modified()))
        .unwrap_or(UNIX_EPOCH);
    let (saved_at_ms, saved_at_iso) = system_time_to_ms_and_iso(modified);

    let file_name = pkg_path
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or("Untitled")
        .to_string();
    let is_autosave = file_name.eq_ignore_ascii_case("Autosave");
    let raw_title = peek.title.unwrap_or_default().trim().to_string();
    let title = if raw_title.is_empty() {
        if is_autosave {
            "Untitled Disc".to_string()
        } else {
            file_name.clone()
        }
    } else {
        raw_title
    };

    let thumb_path = pkg_path.join("thumbnail.png");
    let thumbnail_data_url = fs::read(&thumb_path)
        .ok()
        .filter(|b| !b.is_empty())
        .map(|b| format!("data:image/png;base64,{}", base64_encode(&b)));

    let canonical = fs::canonicalize(pkg_path).unwrap_or_else(|_| pkg_path.to_path_buf());
    let path_str = canonical.display().to_string();

    Some(SavedProjectSummary {
        id: path_str.clone(),
        path: path_str,
        title,
        file_name,
        render_style: peek
            .render_style
            .unwrap_or_else(default_render_style),
        disc_format: peek
            .disc_format
            .unwrap_or_else(default_disc_format),
        layer_count: peek.layers.map_or(0, |l| l.len()),
        saved_at_ms,
        saved_at_iso,
        is_autosave,
        thumbnail_data_url,
    })
}

pub fn list_saved_projects_in(projects_dir: &Path) -> Vec<SavedProjectSummary> {
    let mut summaries = Vec::new();
    let Ok(entries) = fs::read_dir(projects_dir) else {
        return summaries;
    };
    for entry in entries.flatten() {
        let p = entry.path();
        if let Some(name) = p.file_name().and_then(|s| s.to_str()) {
            if name.starts_with('.') {
                continue;
            }
        }
        if let Some(summary) = summarize_project_package(&p) {
            summaries.push(summary);
        }
    }
    summaries.sort_by(|a, b| {
        b.saved_at_ms
            .cmp(&a.saved_at_ms)
            .then_with(|| a.title.to_lowercase().cmp(&b.title.to_lowercase()))
    });
    summaries
}

pub fn save_project_to_library_in(
    projects_dir: &Path,
    project: &HoloDiscProject,
    file_name: Option<&str>,
    thumbnail_data_url: Option<&str>,
) -> Result<SavedProjectSummary, String> {
    fs::create_dir_all(projects_dir)
        .map_err(|e| format!("Could not create Projects directory: {e}"))?;
    let stem = match file_name {
        Some(f) if !f.trim().is_empty() => {
            let trimmed = f.trim();
            let without_ext = trimmed
                .strip_suffix(".holodisc")
                .or_else(|| trimmed.strip_suffix(".HOLODISC"))
                .unwrap_or(trimmed);
            sanitize_filename_stem(without_ext, "Untitled Disc")
        }
        _ => sanitize_filename_stem(&project.title, "Untitled Disc"),
    };
    let target = projects_dir.join(format!("{stem}.holodisc"));
    let thumb_bytes = match thumbnail_data_url {
        Some(raw) if !raw.trim().is_empty() => Some(base64_decode(raw)?),
        _ => None,
    };
    save_project_atomic(&target, project, thumb_bytes.as_deref())?;
    summarize_project_package(&target)
        .ok_or_else(|| format!("Saved project '{}' could not be read back", target.display()))
}

pub fn delete_saved_project_at(path: &Path) -> Result<(), String> {
    if !is_holodisc_package_path(path) {
        return Err(format!(
            "Refusing to delete non-.holodisc path '{}'",
            path.display()
        ));
    }
    if !path.exists() {
        return Ok(());
    }
    if !path.is_dir() {
        return Err(format!(
            "Expected .holodisc package directory at '{}'",
            path.display()
        ));
    }
    fs::remove_dir_all(path)
        .map_err(|e| format!("Could not delete project '{}': {e}", path.display()))
}

fn unique_package_path(parent: &Path, stem: &str, skip_same: Option<&Path>) -> PathBuf {
    let base = parent.join(format!("{stem}.holodisc"));
    if !base.exists() || skip_same.is_some_and(|s| s == base) {
        return base;
    }
    for n in 2..=9999 {
        let cand = parent.join(format!("{stem} {n}.holodisc"));
        if !cand.exists() {
            return cand;
        }
    }
    parent.join(format!(
        "{stem}-{}.holodisc",
        ATOMIC_TMP_SEQ.fetch_add(1, Ordering::Relaxed)
    ))
}

pub fn rename_saved_project_at(path: &Path, new_title: &str) -> Result<SavedProjectSummary, String> {
    let trimmed = new_title.trim();
    if trimmed.is_empty() {
        return Err("New project title must not be empty".to_string());
    }
    if !is_holodisc_package_path(path) || !path.is_dir() {
        return Err(format!("'{}' is not a .holodisc project package", path.display()));
    }
    let parent = path
        .parent()
        .ok_or_else(|| "Project path has no parent directory".to_string())?;
    let mut project = load_project(path)?;
    project.title = trimmed.to_string();
    let thumb = fs::read(path.join("thumbnail.png")).ok();

    let new_stem = sanitize_filename_stem(trimmed, "Untitled Disc");
    let dest = unique_package_path(parent, &new_stem, Some(path));
    save_project_atomic(&dest, &project, thumb.as_deref())?;
    if dest != path {
        let _ = fs::remove_dir_all(path);
    }
    summarize_project_package(&dest)
        .ok_or_else(|| "Could not summarize renamed project".to_string())
}

pub fn duplicate_saved_project_at(
    path: &Path,
    new_title: Option<&str>,
) -> Result<SavedProjectSummary, String> {
    if !is_holodisc_package_path(path) || !path.is_dir() {
        return Err(format!("'{}' is not a .holodisc project package", path.display()));
    }
    let parent = path
        .parent()
        .ok_or_else(|| "Project path has no parent directory".to_string())?;
    let mut project = load_project(path)?;
    let dup_title = match new_title {
        Some(t) if !t.trim().is_empty() => t.trim().to_string(),
        _ => format!("{} Copy", project.title.trim()),
    };
    project.title = dup_title.clone();
    let thumb = fs::read(path.join("thumbnail.png")).ok();
    let stem = sanitize_filename_stem(&dup_title, "Untitled Copy");
    let dest = unique_package_path(parent, &stem, None);
    save_project_atomic(&dest, &project, thumb.as_deref())?;
    summarize_project_package(&dest)
        .ok_or_else(|| "Could not summarize duplicated project".to_string())
}

/// The path the OS file manager should reveal for `path`. Anything inside a
/// `.holodisc` package (`project.json`, `assets/`, `thumbnail.png`) maps to the
/// outermost package directory, so the file manager selects the project in its
/// parent folder (macOS Finder parity) and never opens the package internals.
/// Purely lexical: paths outside a package come back unchanged.
pub fn holodisc_reveal_target(path: &Path) -> PathBuf {
    path.ancestors()
        .filter(|ancestor| is_holodisc_package_path(ancestor))
        .last()
        .unwrap_or(path)
        .to_path_buf()
}

/// Percent-encodes absolute POSIX path bytes as a `file://` URI (RFC 8089 / RFC 3986).
/// Only the unreserved set `A-Z a-z 0-9 - . _ ~` and the `/` separator stay literal.
/// Every other byte (space, `#`, `?`, `%`, `'`, `,`, non-ASCII UTF-8 and non-UTF-8
/// bytes) becomes `%XX`, so GIO / KIO file managers decode the exact file name, and
/// the URI is safe inside a GVariant `'…'` literal and a `dbus-send array:string:` list.
pub fn file_uri_from_path_bytes(path_bytes: &[u8]) -> String {
    const HEX: &[u8; 16] = b"0123456789ABCDEF";
    let mut uri = String::with_capacity(8 + path_bytes.len() * 3);
    uri.push_str("file://");
    if path_bytes.first() != Some(&b'/') {
        uri.push('/');
    }
    for &byte in path_bytes {
        if byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'.' | b'_' | b'~' | b'/') {
            uri.push(char::from(byte));
        } else {
            uri.push('%');
            uri.push(char::from(HEX[usize::from(byte >> 4)]));
            uri.push(char::from(HEX[usize::from(byte & 0x0F)]));
        }
    }
    uri
}

/// `file://` URI for an absolute path, built from its raw OS bytes (Linux file
/// names do not have to be UTF-8).
#[cfg(unix)]
pub fn file_uri_for_path(path: &Path) -> String {
    use std::os::unix::ffi::OsStrExt;
    file_uri_from_path_bytes(path.as_os_str().as_bytes())
}

pub fn reveal_path_in_file_manager(path: &Path) -> Result<(), String> {
    if !path.exists() {
        return Err(format!("Path does not exist: '{}'", path.display()));
    }
    #[cfg(windows)]
    {
        let target = holodisc_reveal_target(path);
        std::process::Command::new("explorer")
            .arg(format!("/select,{}", target.display()))
            .spawn()
            .map_err(|e| format!("Failed to open Explorer: {e}"))?;
        return Ok(());
    }
    #[cfg(target_os = "macos")]
    {
        let target = holodisc_reveal_target(path);
        std::process::Command::new("open")
            .arg("-R")
            .arg(&target)
            .spawn()
            .map_err(|e| format!("Failed to open Finder: {e}"))?;
        return Ok(());
    }
    #[cfg(all(not(windows), not(target_os = "macos")))]
    {
        // Resolve `..` and symlinks first, so the package check sees the real location.
        let absolute = fs::canonicalize(path).unwrap_or_else(|_| {
            std::env::current_dir()
                .map(|cwd| cwd.join(path))
                .unwrap_or_else(|_| path.to_path_buf())
        });
        let target = holodisc_reveal_target(&absolute);
        let uri = file_uri_for_path(&target);
        let parent = target
            .parent()
            .map_or_else(|| target.clone(), Path::to_path_buf);
        // `reveal_in_file_manager` is a sync Tauri command, so it runs on the main
        // thread. A D-Bus call can wait seconds for the file manager to start, so
        // run the whole fallback chain on a worker thread.
        std::thread::Builder::new()
            .name("holodisc-reveal".into())
            .spawn(move || reveal_with_freedesktop_file_manager(&uri, &parent))
            .map_err(|e| format!("Failed to open file manager: {e}"))?;
        Ok(())
    }
}

/// Linux / BSD reveal: `org.freedesktop.FileManager1.ShowItems` opens the parent
/// folder with the item selected (Nautilus, Dolphin, Nemo, Caja, Thunar, ...).
/// It uses `gdbus`, or `dbus-send` when `gdbus` is not installed. When no file
/// manager answers on D-Bus, it opens the parent folder with `xdg-open`.
#[cfg(all(not(windows), not(target_os = "macos")))]
fn reveal_with_freedesktop_file_manager(uri: &str, parent: &Path) {
    use std::process::{Command, Stdio};

    // `None` when the tool cannot be started (not installed), else whether it succeeded.
    fn run_quietly(command: &mut Command) -> Option<bool> {
        command
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .status()
            .ok()
            .map(|status| status.success())
    }

    let gvariant_items = format!("['{uri}']");
    let dbus_send_items = format!("array:string:{uri}");
    let gdbus_result = run_quietly(Command::new("gdbus").args([
        "call",
        "--session",
        "--dest",
        "org.freedesktop.FileManager1",
        "--object-path",
        "/org/freedesktop/FileManager1",
        "--method",
        "org.freedesktop.FileManager1.ShowItems",
        "--timeout",
        "15",
        gvariant_items.as_str(),
        // GVariant literal for the empty startup-id string.
        "''",
    ]));
    let shown = match gdbus_result {
        Some(ok) => ok,
        None => run_quietly(Command::new("dbus-send").args([
            "--session",
            "--print-reply",
            "--reply-timeout=15000",
            "--dest=org.freedesktop.FileManager1",
            "--type=method_call",
            "/org/freedesktop/FileManager1",
            "org.freedesktop.FileManager1.ShowItems",
            dbus_send_items.as_str(),
            "string:",
        ]))
        .unwrap_or(false),
    };
    if !shown {
        let _ = run_quietly(Command::new("xdg-open").arg(parent));
    }
}

// =========================================================================
// Saved Assets Disk Store
// =========================================================================

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SavedAssetItem {
    pub id: String,
    pub name: String,
    pub kind: String,
    pub extension: String,
    pub path: String,
    pub size_bytes: u64,
    pub modified_at_ms: u64,
    pub thumbnail_data_url: Option<String>,
}

fn classify_asset_kind(ext: &str) -> &'static str {
    match ext.to_ascii_lowercase().as_str() {
        "obj" | "stl" | "ply" | "usdz" | "glb" | "gltf" | "hdm1" => "mesh",
        "png" | "jpg" | "jpeg" | "webp" | "svg" => "image",
        "depth" | "exr" | "pfm" => "depth",
        _ => "other",
    }
}

pub fn list_saved_assets_in(assets_dir: &Path) -> Vec<SavedAssetItem> {
    let mut items = Vec::new();
    let Ok(entries) = fs::read_dir(assets_dir) else {
        return items;
    };
    for entry in entries.flatten() {
        let p = entry.path();
        if !p.is_file() {
            continue;
        }
        let Some(fname) = p.file_name().and_then(|s| s.to_str()) else {
            continue;
        };
        if fname.starts_with('.') || fname.ends_with(".thumb.png") {
            continue;
        }
        let ext = p
            .extension()
            .and_then(|s| s.to_str())
            .unwrap_or("")
            .to_ascii_lowercase();
        let name = p
            .file_stem()
            .and_then(|s| s.to_str())
            .unwrap_or(fname)
            .to_string();
        let Ok(meta) = fs::metadata(&p) else {
            continue;
        };
        let modified_at_ms = meta
            .modified()
            .ok()
            .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
            .map_or(0, |d| d.as_millis() as u64);

        let sidecar_thumb = assets_dir.join(format!("{fname}.thumb.png"));
        let thumbnail_data_url = fs::read(&sidecar_thumb)
            .ok()
            .filter(|b| !b.is_empty())
            .map(|b| format!("data:image/png;base64,{}", base64_encode(&b)));

        let canonical = fs::canonicalize(&p).unwrap_or_else(|_| p.clone());
        let path_str = canonical.display().to_string();
        items.push(SavedAssetItem {
            id: path_str.clone(),
            name,
            kind: classify_asset_kind(&ext).to_string(),
            extension: ext,
            path: path_str,
            size_bytes: meta.len(),
            modified_at_ms,
            thumbnail_data_url,
        });
    }
    items.sort_by(|a, b| {
        b.modified_at_ms
            .cmp(&a.modified_at_ms)
            .then_with(|| a.name.to_lowercase().cmp(&b.name.to_lowercase()))
    });
    items
}

pub fn save_saved_asset_in(
    assets_dir: &Path,
    name: &str,
    extension: &str,
    data_base64: Option<&str>,
    text_content: Option<&str>,
    thumbnail_data_url: Option<&str>,
) -> Result<SavedAssetItem, String> {
    fs::create_dir_all(assets_dir)
        .map_err(|e| format!("Could not create Assets directory: {e}"))?;
    let stem = sanitize_filename_stem(name, "asset");
    let clean_ext: String = extension
        .trim()
        .trim_start_matches('.')
        .chars()
        .filter(|c| c.is_ascii_alphanumeric())
        .collect::<String>()
        .to_ascii_lowercase();
    if clean_ext.is_empty() {
        return Err("Asset extension must not be empty".to_string());
    }
    let bytes = if let Some(b64) = data_base64 {
        base64_decode(b64)?
    } else if let Some(txt) = text_content {
        txt.as_bytes().to_vec()
    } else {
        return Err("Either dataBase64 or textContent is required".to_string());
    };

    let target = assets_dir.join(format!("{stem}.{clean_ext}"));
    atomic_write_file(&target, &bytes)?;

    let thumb_url = if let Some(raw_thumb) = thumbnail_data_url {
        if !raw_thumb.trim().is_empty() {
            let png = base64_decode(raw_thumb)?;
            let sidecar = assets_dir.join(format!("{stem}.{clean_ext}.thumb.png"));
            atomic_write_file(&sidecar, &png)?;
            Some(format!("data:image/png;base64,{}", base64_encode(&png)))
        } else {
            None
        }
    } else {
        None
    };

    let canonical = fs::canonicalize(&target).unwrap_or_else(|_| target.clone());
    let path_str = canonical.display().to_string();
    let modified_at_ms = fs::metadata(&target)
        .and_then(|m| m.modified())
        .ok()
        .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
        .map_or(0, |d| d.as_millis() as u64);

    Ok(SavedAssetItem {
        id: path_str.clone(),
        name: stem,
        kind: classify_asset_kind(&clean_ext).to_string(),
        extension: clean_ext,
        path: path_str,
        size_bytes: bytes.len() as u64,
        modified_at_ms,
        thumbnail_data_url: thumb_url,
    })
}

pub fn delete_saved_asset_at(assets_dir: &Path, asset_path: &Path) -> Result<(), String> {
    let canon_dir = fs::canonicalize(assets_dir).unwrap_or_else(|_| assets_dir.to_path_buf());
    let canon_file = fs::canonicalize(asset_path)
        .map_err(|e| format!("Asset '{}' not found: {e}", asset_path.display()))?;
    if !canon_file.starts_with(&canon_dir) {
        return Err("Refusing to delete file outside the Saved Assets directory".to_string());
    }
    if let Some(fname) = canon_file.file_name().and_then(|s| s.to_str()) {
        let sidecar = canon_dir.join(format!("{fname}.thumb.png"));
        let _ = fs::remove_file(sidecar);
    }
    fs::remove_file(&canon_file)
        .map_err(|e| format!("Could not delete asset '{}': {e}", canon_file.display()))
}

#[cfg(test)]
mod tests {
    #[test]
    fn channel_data_directory() {
        let path = super::holodisc_app_data_dir();
        let name = path.file_name().unwrap().to_string_lossy().to_lowercase();
        assert_eq!(name.ends_with("nightly"), cfg!(feature = "nightly"));
    }

    use super::*;

    #[test]
    fn loads_portable_solid_recipe() {
        let root = Path::new(env!("CARGO_MANIFEST_DIR"));
        let fixture = ["../../core/schema", "../../../core/schema"]
            .iter()
            .map(|dir| root.join(dir).join("fixtures/Windows.holodisc"))
            .find(|path| path.is_dir())
            .expect("shared recipe fixture");
        let project = load_project(&fixture).unwrap();
        assert_eq!(project.views, 8);
        let layer = &project.layers[0];
        assert_eq!(layer.stereo_view_mask, Some(255));
        assert_eq!(layer.spectral_tint.as_deref(), Some("neutral"));
        let obj = layer.obj_text.as_ref().unwrap();
        assert_eq!(obj.lines().filter(|line| line.starts_with("v ")).count(), 912);
    }

    fn unique_test_dir(label: &str) -> PathBuf {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!(
            "holodisc-proj-{label}-{}-{nanos}",
            std::process::id()
        ));
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn grouped_layers_keep_their_own_symmetry_and_legacy_layers_stay_ungrouped() {
        let root = tempfile::tempdir().unwrap();
        let path = root.path().join("Array.holodisc");
        let group = "26f377fd-9921-49f4-a763-b7cf8b006be4";
        let project: HoloDiscProject = serde_json::from_value(serde_json::json!({
            "title": "Array",
            "layers": [
                {"id":"a", "kind":"shape", "name":"A", "groupId":group,
                 "groupRepeatCount":6, "groupSpacing":0.75, "repeatCount":2},
                {"id":"b", "kind":"shape", "name":"B", "groupId":group,
                 "groupRepeatCount":6, "groupSpacing":0.75, "repeatCount":3},
                {"id":"c", "kind":"shape", "name":"C"}
            ]
        })).unwrap();
        save_project_atomic(&path, &project, None).unwrap();
        let loaded = load_project(&path).unwrap();
        for (index, layer) in loaded.layers[..2].iter().enumerate() {
            assert_eq!(layer.group_id.as_deref(), Some(group));
            assert_eq!(layer.group_repeat_count, Some(6));
            assert_eq!(layer.group_spacing, Some(0.75));
            assert_eq!(layer.repeat_count, Some(index as u32 + 2));
        }
        let legacy = serde_json::to_value(&loaded.layers[2]).unwrap();
        for key in ["groupId", "groupRepeatCount", "groupSpacing"] {
            assert!(legacy.get(key).is_none());
        }
    }

    #[test]
    fn round_trips_portable_holodisc_bundle_with_hdm1_and_thumbnail() {
        let root = unique_test_dir("roundtrip");
        let dir = root.join("Windows Studio Test.holodisc");
        let sample_obj = "v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3\n".to_string();
        let project = HoloDiscProject {
            schema_version: 1,
            title: "Windows Studio Test".to_string(),
            disc_format: "dvdr47".to_string(),
            media_preset: "dvdR47".to_string(),
            render_style: "stereoParallax3D".to_string(),
            disc_span: "full".to_string(),
            light_elevation_deg: 35.0,
            light_azimuth_deg: 225.0,
            spiral_shear_trim_deg: -3.0,
            stereo_view_preset: Some("continuousFullBand8".to_string()),
            stereo_projection_mode: Some(serde_json::json!({ "uprightTopArc": {} })),
            trim_unused_outer_margin: false,
            tile_grid: Some(serde_json::json!({
                "enabled": true,
                "cols": 12,
                "rows": 12,
                "gapMm": 6,
                "activeCol": 5,
                "activeRow": 5,
                "registrationMarks": "innerRing",
                "spotlightConvergence": true,
                "spotlightDistanceMm": 1800,
                "spotlightElevationMm": 1200,
                "tileStatus": { "A1": "burned" }
            })),
            views: 16,
            layers: vec![
                HoloDiscLayer {
                    id: "layer-1".to_string(),
                    name: "Star Mesh".to_string(),
                    kind: "model3D".to_string(),
                    is_visible: true,
                    fill_mode: Some("cover".to_string()),
                    radius_mm: Some(41.0),
                    angle_deg: Some(90.0),
                    scale: Some(10.0),
                    rotation_deg: Some(0.0),
                    yaw3_d_deg: Some(15.0),
                    pitch3_d_deg: Some(10.0),
                    roll3_d_deg: Some(0.0),
                    depth_scale: Some(1.0),
                    z_offset_mm: Some(0.0),
                    curve_around_disc: Some(false),
                    curve_strength: Some(0.0),
                    carrier_period_um: Some(1.19),
                    spectral_tint: Some("neutral".to_string()),
                    stereo_view_mask: Some(0xFF),
                    symmetry_mode: Some("none".to_string()),
                    repeat_count: Some(1),
                    symmetry_spacing: Some(1.0),
                    group_id: None,
                    group_repeat_count: None,
                    group_spacing: None,
                    cover_zoom: Some(1.0),
                    cover_offset_x_mm: Some(0.0),
                    cover_offset_y_mm: Some(0.0),
                    model_id: Some("star".to_string()),
                    obj_text: Some(sample_obj),
                    mesh: None,
                    text: None,
                    image_data_url: None,
                },
                HoloDiscLayer {
                    id: "layer-2".to_string(),
                    name: "HOLODISC".to_string(),
                    kind: "curvedText3D".to_string(),
                    is_visible: true,
                    fill_mode: Some("ring".to_string()),
                    radius_mm: Some(50.5),
                    angle_deg: Some(90.0),
                    scale: Some(1.0),
                    rotation_deg: Some(0.0),
                    yaw3_d_deg: None,
                    pitch3_d_deg: None,
                    roll3_d_deg: None,
                    depth_scale: Some(1.0),
                    z_offset_mm: Some(0.0),
                    curve_around_disc: Some(true),
                    curve_strength: Some(1.0),
                    carrier_period_um: Some(1.19),
                    spectral_tint: Some("warmGold".to_string()),
                    stereo_view_mask: Some(0xFF),
                    symmetry_mode: Some("none".to_string()),
                    repeat_count: Some(1),
                    symmetry_spacing: Some(1.0),
                    group_id: None,
                    group_repeat_count: None,
                    group_spacing: None,
                    cover_zoom: None,
                    cover_offset_x_mm: None,
                    cover_offset_y_mm: None,
                    model_id: None,
                    obj_text: None,
                    mesh: None,
                    text: Some(CurvedTextSpec {
                        text: "HOLODISC".to_string(),
                        font_family: "Segoe UI".to_string(),
                        font_style: Some("Bold".to_string()),
                        font_size_mm: 5.2,
                        tracking_em: 0.14,
                        extrusion_depth_mm: 0.4,
                        bevel_mm: Some(0.05),
                        arc_span_deg: None,
                        flip_for_bottom_arc: false,
                    }),
                    image_data_url: None,
                },
            ],
        };

        save_project_atomic(&dir, &project, Some(&[0x89, b'P', b'N', b'G'])).unwrap();
        assert!(dir.join("assets/layer-1.hdm1").is_file());
        assert!(dir.join("thumbnail.png").is_file());

        let loaded = load_project(&dir).unwrap();
        assert_eq!(loaded.title, "Windows Studio Test");
        assert_eq!(loaded.layers.len(), 2);
        assert!(loaded.layers[0]
            .obj_text
            .as_deref()
            .unwrap()
            .contains("v 1.00000 0.00000 0.00000"));
        assert_eq!(loaded.layers[1].text.as_ref().unwrap().text, "HOLODISC");
        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn library_crud_and_saved_assets_store_work_atomically() {
        let root = unique_test_dir("library");
        let projects_dir = root.join("Projects");
        let assets_dir = root.join("Assets");

        let proj = HoloDiscProject {
            title: "Alpha Disc".to_string(),
            ..Default::default()
        };
        let thumb_b64 = format!("data:image/png;base64,{}", base64_encode(&[1, 2, 3, 4]));
        let saved = save_project_to_library_in(&projects_dir, &proj, None, Some(&thumb_b64)).unwrap();
        assert_eq!(saved.title, "Alpha Disc");
        assert!(saved.thumbnail_data_url.is_some());

        let listed = list_saved_projects_in(&projects_dir);
        assert_eq!(listed.len(), 1);

        let dup = duplicate_saved_project_at(Path::new(&saved.path), None).unwrap();
        assert_eq!(dup.title, "Alpha Disc Copy");
        assert_eq!(list_saved_projects_in(&projects_dir).len(), 2);

        let renamed = rename_saved_project_at(Path::new(&dup.path), "Beta Disc").unwrap();
        assert_eq!(renamed.title, "Beta Disc");
        assert_eq!(list_saved_projects_in(&projects_dir).len(), 2);

        delete_saved_project_at(Path::new(&renamed.path)).unwrap();
        assert_eq!(list_saved_projects_in(&projects_dir).len(), 1);

        let asset = save_saved_asset_in(
            &assets_dir,
            "crystal",
            "obj",
            None,
            Some("v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3\n"),
            None,
        )
        .unwrap();
        assert_eq!(asset.kind, "mesh");
        assert_eq!(list_saved_assets_in(&assets_dir).len(), 1);

        delete_saved_asset_at(&assets_dir, Path::new(&asset.path)).unwrap();
        assert_eq!(list_saved_assets_in(&assets_dir).len(), 0);

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn decodes_macos_hdm1_binary_mesh() {
        let mut hdm1 = Vec::new();
        hdm1.extend_from_slice(b"HDM1");
        hdm1.extend_from_slice(&3u32.to_le_bytes());
        hdm1.extend_from_slice(&3u32.to_le_bytes());
        for (x, y, z) in [(0.0f32, 0.0f32, 0.0f32), (1.0, 0.0, 0.0), (0.0, 1.0, 0.0)] {
            hdm1.extend_from_slice(&x.to_le_bytes());
            hdm1.extend_from_slice(&y.to_le_bytes());
            hdm1.extend_from_slice(&z.to_le_bytes());
        }
        for _ in 0..3 {
            for c in [0.0f32, 0.0, 1.0] {
                hdm1.extend_from_slice(&c.to_le_bytes());
            }
        }
        for idx in [0u32, 1, 2] {
            hdm1.extend_from_slice(&idx.to_le_bytes());
        }
        let obj = decode_hdm1_to_obj(&hdm1).unwrap();
        assert!(obj.contains("v 1.00000 0.00000 0.00000"));
        assert!(obj.contains("f 1 2 3"));
    }

    #[test]
    fn file_uri_percent_encodes_reserved_and_non_ascii_bytes() {
        assert_eq!(
            file_uri_from_path_bytes(b"/home/u/a-b_c.d~e/Proj"),
            "file:///home/u/a-b_c.d~e/Proj"
        );
        assert_eq!(
            file_uri_from_path_bytes("/home/u/My Projects/Café #1.holodisc".as_bytes()),
            "file:///home/u/My%20Projects/Caf%C3%A9%20%231.holodisc"
        );
        assert_eq!(
            file_uri_from_path_bytes(b"/x/100%?'[a],b\\c"),
            "file:///x/100%25%3F%27%5Ba%5D%2Cb%5Cc"
        );
        // Linux file names can hold bytes that are not valid UTF-8.
        assert_eq!(file_uri_from_path_bytes(b"/x/\xFE\xFF"), "file:///x/%FE%FF");
        // Input without a leading slash still gives an absolute-form URI.
        assert_eq!(file_uri_from_path_bytes(b"rel"), "file:///rel");
    }

    #[cfg(unix)]
    #[test]
    fn file_uri_for_path_uses_raw_os_bytes() {
        use std::ffi::OsStr;
        use std::os::unix::ffi::OsStrExt;
        let path = Path::new(OsStr::from_bytes(b"/tmp/holo\xFFdisc/Night Sky.holodisc"));
        assert_eq!(
            file_uri_for_path(path),
            "file:///tmp/holo%FFdisc/Night%20Sky.holodisc"
        );
    }

    #[test]
    fn reveal_target_never_points_inside_a_holodisc_package() {
        assert_eq!(
            holodisc_reveal_target(Path::new(
                "/lib/Projects/Night Sky.holodisc/assets/mesh-1.hdm1"
            )),
            PathBuf::from("/lib/Projects/Night Sky.holodisc")
        );
        assert_eq!(
            holodisc_reveal_target(Path::new("/lib/Projects/Night Sky.HOLODISC/project.json")),
            PathBuf::from("/lib/Projects/Night Sky.HOLODISC")
        );
        assert_eq!(
            holodisc_reveal_target(Path::new("/lib/Projects/Night Sky.holodisc")),
            PathBuf::from("/lib/Projects/Night Sky.holodisc")
        );
        // Nested packages resolve to the outermost package.
        assert_eq!(
            holodisc_reveal_target(Path::new(
                "/lib/Outer.holodisc/assets/Inner.holodisc/project.json"
            )),
            PathBuf::from("/lib/Outer.holodisc")
        );
        // Paths outside a package, and a hidden `.holodisc` folder, stay unchanged.
        for plain in [
            "/lib/Exports/disc.iso",
            "/lib/Projects",
            "/home/u/.holodisc/cache.bin",
        ] {
            assert_eq!(holodisc_reveal_target(Path::new(plain)), PathBuf::from(plain));
        }
    }
}
