//! Native HoloDisc Model Context Protocol (MCP) JSON-RPC 2.0 server and
//! cross-platform 1-click MCP client installer (Claude Code, Claude Desktop,
//! Cursor, Codex CLI, Antigravity).

use serde::{Deserialize, Serialize};
use serde_json::{json, Map, Value};
use std::ffi::OsStr;
use std::fs;
use std::io::{self, BufRead, BufWriter, Write};
use std::path::{Path, PathBuf};

use crate::burner::BurnSession;
use crate::iso_encoder::{minimal_stream_spec, HologramIsoReader};
use crate::mmc::{BurnSpeed, PAYLOAD_BYTES_PER_CLUSTER};
use crate::project::{
    atomic_write_file, base64_encode, default_projects_dir, list_saved_projects_in, load_project,
    sanitize_filename_stem, save_project_atomic, user_home_dir, CurvedTextSpec, HoloDiscLayer,
    HoloDiscProject,
};
use crate::transport::{list_available_drives, open_transport, open_transport_with_mode, OpenMode};

pub const MCP_SERVER_NAME: &str = "holodisc";
pub const MCP_SERVER_VERSION: &str = env!("CARGO_PKG_VERSION");
pub const SUPPORTED_PROTOCOL_VERSIONS: &[&str] = &["2025-06-18", "2025-03-26", "2024-11-05"];
pub const PREVIEW_RESOURCE_URI: &str = "ui://holodisc/preview";

// =========================================================================
// Minimal Pure-Rust Valid PNG Encoder (uncompressed zlib/DEFLATE blocks)
// =========================================================================

fn crc32_ieee(data: &[u8]) -> u32 {
    let mut crc = 0xFFFF_FFFFu32;
    for &b in data {
        crc ^= b as u32;
        for _ in 0..8 {
            crc = if (crc & 1) != 0 {
                (crc >> 1) ^ 0xEDB8_8320
            } else {
                crc >> 1
            };
        }
    }
    !crc
}

fn adler32(data: &[u8]) -> u32 {
    const MOD_ADLER: u32 = 65_521;
    let mut a = 1u32;
    let mut b = 0u32;
    for &byte in data {
        a = (a + byte as u32) % MOD_ADLER;
        b = (b + a) % MOD_ADLER;
    }
    (b << 16) | a
}

fn png_chunk(chunk_type: &[u8; 4], payload: &[u8], out: &mut Vec<u8>) {
    out.extend_from_slice(&(payload.len() as u32).to_be_bytes());
    out.extend_from_slice(chunk_type);
    out.extend_from_slice(payload);
    let mut crc_in = Vec::with_capacity(4 + payload.len());
    crc_in.extend_from_slice(chunk_type);
    crc_in.extend_from_slice(payload);
    out.extend_from_slice(&crc32_ieee(&crc_in).to_be_bytes());
}

fn encode_rgba_png(width: u32, height: u32, rgba: &[u8]) -> Vec<u8> {
    let row_bytes = (width as usize) * 4;
    let mut raw = Vec::with_capacity((height as usize) * (1 + row_bytes));
    for y in 0..(height as usize) {
        raw.push(0); // filter type 0 (None)
        let start = y * row_bytes;
        raw.extend_from_slice(&rgba[start..start + row_bytes]);
    }

    // Wrap raw scanlines in valid zlib stream with stored DEFLATE blocks (max 65535 bytes each)
    let mut zlib = Vec::with_capacity(raw.len() + 64);
    zlib.push(0x78); // CMF: deflate, 32K window
    zlib.push(0x01); // FLG: no dict, check bits
    let mut off = 0usize;
    while off < raw.len() {
        let len = (raw.len() - off).min(65_535);
        let is_final = off + len >= raw.len();
        zlib.push(if is_final { 0x01 } else { 0x00 });
        let l16 = len as u16;
        zlib.extend_from_slice(&l16.to_le_bytes());
        zlib.extend_from_slice(&(!l16).to_le_bytes());
        zlib.extend_from_slice(&raw[off..off + len]);
        off += len;
    }
    zlib.extend_from_slice(&adler32(&raw).to_be_bytes());

    let mut png = Vec::with_capacity(zlib.len() + 128);
    png.extend_from_slice(b"\x89PNG\r\n\x1a\n");
    let mut ihdr = [0u8; 13];
    ihdr[0..4].copy_from_slice(&width.to_be_bytes());
    ihdr[4..8].copy_from_slice(&height.to_be_bytes());
    ihdr[8] = 8; // bit depth
    ihdr[9] = 6; // RGBA
    png_chunk(b"IHDR", &ihdr, &mut png);
    png_chunk(b"IDAT", &zlib, &mut png);
    png_chunk(b"IEND", &[], &mut png);
    png
}

// =========================================================================
// Project Field & Preview Synthesis Helpers
// =========================================================================

fn stream_format(project: &HoloDiscProject) -> &'static str {
    match project.disc_format.as_str() {
        "cdr700" => "cdr700",
        "dvdr47" => "dvdr",
        _ => "bdr",
    }
}

fn clusters_for_project(project: &HoloDiscProject) -> u64 {
    let format = stream_format(project);
    let full = match format {
        "cdr700" => crate::cd_channel::SECTORS_PER_DISC / 32,
        "dvdr" => 71_722,
        _ => 381_856,
    };
    let count = match project.disc_span.as_str() {
        "lab" => 64,
        "band" => 1_024,
        "track" => 2_048,
        "ring" | "quickRing" if format == "cdr700" => crate::cd_channel::clusters_to_radius(32.0),
        "halfDisc" if format == "cdr700" => crate::cd_channel::clusters_to_radius(45.0),
        "ring" | "quickRing" if format == "dvdr" => 9_000,
        "halfDisc" if format == "dvdr" => 34_000,
        "ring" | "quickRing" => 56_000,
        "halfDisc" => 190_928,
        _ => full,
    };
    count.min(full)
}

fn cd_effect(project: &HoloDiscProject) -> Option<&'static str> {
    (stream_format(project) == "cdr700").then_some(crate::cd_channel::EFFECT_LABEL)
}

fn has_cd_calibration_spokes(project: &HoloDiscProject) -> bool {
    stream_format(project) == "cdr700"
        && project.layers.iter().any(|layer| {
            layer.is_visible && layer.name == crate::cd_channel::CALIBRATION_SPOKE
        })
}

fn field_dimensions(project: &HoloDiscProject, fallback: (usize, usize)) -> (usize, usize) {
    if has_cd_calibration_spokes(project) {
        // Half-mm radial cells align with the nominal 35–45 mm band edges.
        // At 45 mm an angular cell is under 0.37 mm wide, smaller than a 0.6 mm spoke.
        (68, 768)
    } else {
        fallback
    }
}

const PREVIEW_NOTICE: &str = "The command-line preview shows approximate placement only. Open the project in HoloDisc Studio to see the actual artwork.";
const ARTWORK_REQUIRES_STUDIO: &str = "Use HoloDisc Studio to export or burn this project. The desktop MCP preview doesn't render the original artwork.";
const VIRTUAL_NOTICE: &str = "The virtual test checks the drive workflow with a small sample. It can't check the artwork.";

/// The only project with an exact encoder here is the CD calibration target.
/// Check the original JSON, including fields the portable reader would ignore,
/// and the actual mesh bytes. A layer name alone never authorizes output.
fn calibration_output(path: &Path) -> Result<(HoloDiscProject, HologramIsoReader), String> {
    let (json_path, raw) = crate::project::read_project_json(path)?;
    let project: HoloDiscProject = serde_json::from_str(&raw)
        .map_err(|e| format!("Invalid HoloDisc project JSON: {e}"))?;
    let [layer] = project.layers.as_slice() else {
        return Err(ARTWORK_REQUIRES_STUDIO.into());
    };
    if !has_cd_calibration_spokes(&project)
        || !(-60.0..=60.0).contains(&project.spiral_shear_trim_deg)
    {
        return Err(ARTWORK_REQUIRES_STUDIO.into());
    }
    let mut expected = make_template_project(&project.title, "cdrw_calibration_spoke");
    expected.spiral_shear_trim_deg = project.spiral_shear_trim_deg;
    let spoke = &mut expected.layers[0];
    spoke.id.clone_from(&layer.id);
    if let Some(asset) = &layer.mesh {
        if !crate::project::is_safe_asset_ref(asset) || layer.obj_text.is_some() {
            return Err(ARTWORK_REQUIRES_STUDIO.into());
        }
        let canonical = crate::project::encode_obj_to_hdm1(
            &spoke.obj_text.take().expect("calibration template contains OBJ geometry"),
        )?;
        let parent = json_path.parent().ok_or(ARTWORK_REQUIRES_STUDIO)?;
        if crate::project::read_asset(parent, asset, canonical.len() as u64).ok().as_ref() != Some(&canonical)
        {
            return Err(ARTWORK_REQUIRES_STUDIO.into());
        }
        // Old calibration bundles predate the optional explicit coordinate marker.
        if let Some(space) = &layer.mesh_space {
            if space != "project" { return Err(ARTWORK_REQUIRES_STUDIO.into()); }
            spoke.mesh_space = Some(space.clone());
        }
        spoke.mesh = Some(asset.clone());
    }
    if serde_json::from_str::<Value>(&raw).map_err(|e| e.to_string())?
        != serde_json::to_value(expected).map_err(|e| e.to_string())?
    {
        return Err(ARTWORK_REQUIRES_STUDIO.into());
    }
    let reader = HologramIsoReader::cd_calibration_spokes(
        clusters_for_project(&project), project.title.clone(), project.spiral_shear_trim_deg,
    )?;
    Ok((project, reader))
}

fn select_writer(
    drives: Vec<crate::transport::OpticalDrive>,
    requested: Option<&str>,
) -> Result<String, String> {
    let mut matching = drives.into_iter()
        .filter(|d| !d.is_virtual && requested.is_none_or(|id| id == d.id));
    let selected = matching.next().ok_or("No matching physical drive. Check list_drives.")?;
    if matching.next().is_some() {
        return Err("Choose a drive_id from list_drives before burning.".into());
    }
    Ok(selected.id)
}

fn compose_field_u8(project: &HoloDiscProject, radial_bins: usize, angular_bins: usize) -> Vec<u8> {
    let mut field = vec![0u8; radial_bins * angular_bins];
    let r_min = 24.0_f64;
    let r_max = 58.0_f64;
    // Placement guide only. This approximation must never reach an ISO or a drive.
    let visible_layers: Vec<_> = project.layers.iter().filter(|l| l.is_visible).map(|layer| {
        let angle = layer.angle_deg.unwrap_or(90.0);
        let repeat = layer.repeat_count.unwrap_or(1).clamp(1, 12);
        let step = 360.0 / f64::from(repeat) * layer.symmetry_spacing.unwrap_or(1.0).clamp(0.15, 1.0);
        let copies = if layer.group_id.is_some() {
            layer.group_repeat_count.unwrap_or(1).clamp(1, 16)
        } else {
            1
        };
        let group_step = 360.0 / f64::from(copies) * layer.group_spacing.unwrap_or(1.0).clamp(0.15, 1.0);
        let mut centers = Vec::with_capacity((copies * repeat) as usize);
        for copy in 0..copies {
            let base = angle + f64::from(copy) * group_step;
            for k in 0..repeat {
                centers.push((base + f64::from(k) * step).rem_euclid(360.0));
            }
        }
        (layer, centers)
    }).collect();
    if visible_layers.is_empty() {
        return field;
    }
    for ri in 0..radial_bins {
        let r = r_min + ((ri as f64 + 0.5) / (radial_bins as f64)) * (r_max - r_min);
        for ai in 0..angular_bins {
            let theta_deg = ((ai as f64 + 0.5) / (angular_bins as f64)) * 360.0;
            let mut val = 0.0_f64;
            for (layer, centers) in &visible_layers {
                let lr = layer.radius_mm.unwrap_or(41.0);
                let half_r = (layer.scale.unwrap_or(8.0).abs()).clamp(2.5, 16.0);
                for &target_a in centers {
                    let mut da = (theta_deg - target_a).abs();
                    if da > 180.0 {
                        da = 360.0 - da;
                    }
                    let dr = (r - lr).abs();
                    let arc_mm = (da.to_radians()) * r;
                    if layer.name == crate::cd_channel::CALIBRATION_SPOKE {
                        if r >= lr - half_r && r < lr + half_r && arc_mm < half_r * 0.06 {
                            val = 1.0;
                        }
                        continue;
                    }
                    let dist = (dr * dr + arc_mm * arc_mm).sqrt();
                    if dist < half_r {
                        let b = 1.0 - (dist / half_r) * 0.5;
                        if b > val {
                            val = b;
                        }
                    }
                }
            }
            field[ri * angular_bins + ai] = (val.clamp(0.0, 1.0) * 255.0).round() as u8;
        }
    }
    field
}

struct PreviewMetrics {
    coverage_percent: f64,
    dark_field_percent: f64,
    active_outer_radius_mm: f64,
    hub_clearance_warning: bool,
    rim_clearance_warning: bool,
    optical_png: Vec<u8>,
    anaglyph_png: Vec<u8>,
}

fn render_project_preview(project: &HoloDiscProject, panel_size: u32) -> PreviewMetrics {
    let size = panel_size.clamp(64, 512);
    let (radial_bins, angular_bins) = field_dimensions(project, (64, 256));
    let field = compose_field_u8(project, radial_bins, angular_bins);

    let mut lit_cells = 0usize;
    let mut active_outer_mm = 24.0_f64;
    let mut active_inner_mm = 58.0_f64;
    for ri in 0..radial_bins {
        let r = 24.0 + ((ri as f64 + 0.5) / (radial_bins as f64)) * 34.0;
        let row = &field[ri * angular_bins..(ri + 1) * angular_bins];
        let row_lit = row.iter().filter(|&&b| b > 16).count();
        lit_cells += row_lit;
        if row_lit > 0 {
            if r > active_outer_mm {
                active_outer_mm = r;
            }
            if r < active_inner_mm {
                active_inner_mm = r;
            }
        }
    }
    let total_cells = (radial_bins * angular_bins).max(1);
    let coverage_percent = (lit_cells as f64) * 100.0 / (total_cells as f64);
    let dark_field_percent = (100.0 - coverage_percent).clamp(0.0, 100.0);
    let hub_clearance_warning = lit_cells > 0 && active_inner_mm < 25.5;
    let rim_clearance_warning = lit_cells > 0 && active_outer_mm > 56.5;

    let mut optical_rgba = vec![0u8; (size * size * 4) as usize];
    let mut anaglyph_rgba = vec![0u8; (size * size * 4) as usize];
    let half = (size as f64) * 0.5;
    let two_pi = 2.0 * std::f64::consts::PI;

    for y in 0..size {
        for x in 0..size {
            let nx = ((x as f64 + 0.5) - half) / half;
            let ny = (half - (y as f64 + 0.5)) / half;
            let r_mm = (nx * nx + ny * ny).sqrt() * 60.0;
            let idx = ((y * size + x) * 4) as usize;
            if r_mm > 60.0 || r_mm < 7.5 {
                optical_rgba[idx..idx + 4].copy_from_slice(&[10, 12, 18, 255]);
                anaglyph_rgba[idx..idx + 4].copy_from_slice(&[10, 12, 18, 255]);
                continue;
            }
            if !(24.0..=58.0).contains(&r_mm) {
                optical_rgba[idx..idx + 4].copy_from_slice(&[24, 28, 38, 255]);
                anaglyph_rgba[idx..idx + 4].copy_from_slice(&[24, 28, 38, 255]);
                continue;
            }
            let theta = ny.atan2(nx).rem_euclid(two_pi);
            let ri = (((r_mm - 24.0) / 34.0) * (radial_bins as f64))
                .floor()
                .clamp(0.0, (radial_bins - 1) as f64) as usize;
            let ai = ((theta / two_pi) * (angular_bins as f64))
                .floor()
                .clamp(0.0, (angular_bins - 1) as f64) as usize;
            let b = field[ri * angular_bins + ai] as f64 / 255.0;

            // Spectral rainbow diffraction tint across azimuth
            let hue = (theta / two_pi) * 6.0;
            let r_ch = (25.0 + b * (140.0 + 90.0 * (hue).cos().abs())) as u8;
            let g_ch = (30.0 + b * (150.0 + 85.0 * (hue + 2.0).cos().abs())) as u8;
            let b_ch = (45.0 + b * (180.0 + 70.0 * (hue + 4.0).cos().abs())) as u8;
            optical_rgba[idx..idx + 4].copy_from_slice(&[r_ch, g_ch, b_ch, 255]);

            // Red/cyan stereo depth anaglyph shift
            let ai_l = (ai + angular_bins - 2) % angular_bins;
            let ai_r = (ai + 2) % angular_bins;
            let bl = field[ri * angular_bins + ai_l];
            let br = field[ri * angular_bins + ai_r];
            anaglyph_rgba[idx..idx + 4].copy_from_slice(&[bl.max(18), br.max(18), br.max(24), 255]);
        }
    }

    PreviewMetrics {
        coverage_percent,
        dark_field_percent,
        active_outer_radius_mm: active_outer_mm,
        hub_clearance_warning,
        rim_clearance_warning,
        optical_png: encode_rgba_png(size, size, &optical_rgba),
        anaglyph_png: encode_rgba_png(size, size, &anaglyph_rgba),
    }
}

fn make_template_project(title: &str, template: &str) -> HoloDiscProject {
    let mut proj = HoloDiscProject {
        title: title.to_string(),
        ..Default::default()
    };
    let make_layer = |id: &str, name: &str, kind: &str, model_id: Option<&str>| HoloDiscLayer {
        id: id.to_string(),
        name: name.to_string(),
        kind: kind.to_string(),
        is_visible: true,
        fill_mode: Some("ring".to_string()),
        radius_mm: Some(41.0),
        angle_deg: Some(90.0),
        scale: Some(9.5),
        rotation_deg: Some(0.0),
        yaw3_d_deg: Some(0.0),
        pitch3_d_deg: Some(0.0),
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
        model_id: model_id.map(str::to_string),
        obj_text: None,
        mesh: None,
        mesh_space: None,
        text: None,
        image_data_url: None,
        image: Default::default(),
    };

    match template.to_ascii_lowercase().as_str() {
        "blank" => {}
        "rotating_3d" => {
            proj.render_style = "sculpted3D".to_string();
            let mut l = make_layer("layer-crystal", "Crystal Prism", "model3D", Some("crystal"));
            l.fill_mode = Some("cover".to_string());
            proj.layers.push(l);
        }
        "stereo_showcase" => {
            proj.render_style = "stereoParallax3D".to_string();
            let mut l = make_layer("layer-star", "Stereo Star", "model3D", Some("star"));
            l.fill_mode = Some("cover".to_string());
            proj.layers.push(l);
        }
        "cdrw_calibration_spoke" => {
            proj.disc_format = "cdr700".into();
            proj.media_preset = "cdR700".into();
            proj.render_style = "crispHologram".into();
            proj.disc_span = "halfDisc".into();
            proj.views = 1;
            let mut l = make_layer(
                &uuid::Uuid::new_v4().to_string(),
                crate::cd_channel::CALIBRATION_SPOKE,
                "model3D",
                None,
            );
            l.radius_mm = Some(40.0);
            l.angle_deg = Some(90.0);
            l.scale = Some(5.0);
            l.symmetry_mode = Some("radial".into());
            l.repeat_count = Some(12);
            l.obj_text = Some(concat!(
                "v -.06 -1 -.04\nv .06 -1 -.04\nv .06 1 -.04\nv -.06 1 -.04\n",
                "v -.06 -1 .04\nv .06 -1 .04\nv .06 1 .04\nv -.06 1 .04\n",
                "f 4 3 2 1\nf 5 6 7 8\nf 1 2 6 5\nf 4 8 7 3\nf 1 5 8 4\nf 2 3 7 6\n"
            ).into());
            proj.layers.push(l);
        }
        "calibration" => {
            proj.render_style = "crispHologram".to_string();
            proj.disc_span = "band".to_string();
            let mut l = make_layer(
                &uuid::Uuid::new_v4().to_string(),
                "Calibration Spokes",
                "model3D",
                Some("spokes"),
            );
            l.repeat_count = Some(8);
            proj.layers.push(l);
        }
        _ => {
            let mut star = make_layer("layer-1", "Star Emblem", "model3D", Some("star"));
            star.fill_mode = Some("cover".to_string());
            let mut txt = make_layer("layer-2", title, "curvedText3D", None);
            txt.radius_mm = Some(50.5);
            txt.curve_around_disc = Some(true);
            txt.curve_strength = Some(1.0);
            txt.text = Some(CurvedTextSpec {
                text: title.to_uppercase(),
                font_family: "Inter".to_string(),
                font_style: Some("Bold".to_string()),
                font_size_mm: 5.2,
                tracking_em: 0.12,
                extrusion_depth_mm: 1.0,
                bevel_mm: Some(0.08),
                arc_span_deg: None,
                flip_for_bottom_arc: false,
            });
            proj.layers.push(star);
            proj.layers.push(txt);
        }
    }
    proj
}

// =========================================================================
// MCP Server (JSON-RPC 2.0 over stdio)
// =========================================================================

#[derive(Debug, Clone)]
pub struct McpConfig {
    pub read_only: bool,
    pub allow_physical_burn: bool,
    pub projects_dir: PathBuf,
}

impl Default for McpConfig {
    fn default() -> Self {
        Self {
            read_only: false,
            allow_physical_burn: false,
            projects_dir: default_projects_dir(),
        }
    }
}

pub struct McpServer {
    config: McpConfig,
}

impl McpServer {
    pub fn new(config: McpConfig) -> Self {
        Self { config }
    }

    pub fn run_stdio(&self) -> io::Result<()> {
        let stdin = io::stdin();
        let stdout = io::stdout();
        let mut out = BufWriter::new(stdout.lock());
        for line in stdin.lock().lines() {
            let line = line?;
            if let Some(resp) = self.handle_line(&line) {
                writeln!(out, "{resp}")?;
                out.flush()?;
            }
        }
        Ok(())
    }

    pub fn handle_line(&self, line: &str) -> Option<String> {
        let trimmed = line.trim();
        if trimmed.is_empty() {
            return None;
        }
        let raw: Value = match serde_json::from_str(trimmed) {
            Ok(v) => v,
            Err(_) => {
                return Some(
                    Self::error_response(Value::Null, -32700, "Parse error: invalid JSON")
                        .to_string(),
                );
            }
        };

        let obj = match raw.as_object() {
            Some(o) => o,
            None => {
                return Some(
                    Self::error_response(Value::Null, -32600, "Invalid Request: expected object")
                        .to_string(),
                );
            }
        };

        let id = obj.get("id").cloned();
        let has_id = matches!(id, Some(ref v) if !v.is_null());
        let Some(method) = obj.get("method").and_then(|v| v.as_str()) else {
            if !has_id {
                return None;
            }
            return Some(
                Self::error_response(
                    id.unwrap_or(Value::Null),
                    -32600,
                    "Invalid Request: missing method",
                )
                .to_string(),
            );
        };

        // JSON-RPC notifications (no id) require no response.
        if !has_id {
            return None;
        }
        let id = id.unwrap();
        let params = obj
            .get("params")
            .and_then(|v| v.as_object())
            .cloned()
            .unwrap_or_default();

        let response = match method {
            "initialize" => {
                let requested = params.get("protocolVersion").and_then(|v| v.as_str());
                let negotiated = requested
                    .filter(|r| SUPPORTED_PROTOCOL_VERSIONS.contains(r))
                    .unwrap_or(SUPPORTED_PROTOCOL_VERSIONS[0]);
                Self::success_response(
                    id,
                    json!({
                        "protocolVersion": negotiated,
                        "capabilities": {
                            "tools": { "listChanged": false },
                            "resources": { "subscribe": false, "listChanged": false },
                            "prompts": { "listChanged": false }
                        },
                        "serverInfo": {
                            "name": MCP_SERVER_NAME,
                            "title": "HoloDisc Studio",
                            "version": MCP_SERVER_VERSION
                        },
                        "instructions": "Inspect and edit .holodisc projects, check approximate placement and test a virtual drive. Only the original CD calibration template supports ISO export and physical burning here. Use HoloDisc Studio to review and burn artwork."
                    }),
                )
            }
            "ping" => Self::success_response(id, json!({})),
            "tools/list" => Self::success_response(id, json!({ "tools": self.tool_definitions() })),
            "tools/call" => {
                let Some(name) = params.get("name").and_then(|v| v.as_str()) else {
                    return Some(
                        Self::error_response(id, -32602, "Missing required parameter: name")
                            .to_string(),
                    );
                };
                let args = params
                    .get("arguments")
                    .and_then(|v| v.as_object())
                    .cloned()
                    .unwrap_or_default();
                Self::success_response(id, self.call_tool(name, &args))
            }
            "resources/list" => Self::success_response(
                id,
                json!({
                    "resources": [
                        {
                            "uri": PREVIEW_RESOURCE_URI,
                            "name": "HoloDisc Optical Preview",
                            "description": "Approximate layer placement. Review artwork in HoloDisc Studio.",
                            "mimeType": "text/html"
                        },
                        {
                            "uri": "holodisc://projects",
                            "name": "Saved HoloDisc Projects",
                            "description": "JSON catalog of saved .holodisc project packages.",
                            "mimeType": "application/json"
                        },
                        {
                            "uri": "holodisc://drives",
                            "name": "Optical Drives",
                            "description": "JSON list of attached optical drives and virtual dry-run burners.",
                            "mimeType": "application/json"
                        }
                    ]
                }),
            ),
            "resources/read" => {
                let Some(uri) = params.get("uri").and_then(|v| v.as_str()) else {
                    return Some(
                        Self::error_response(id, -32602, "Missing required parameter: uri")
                            .to_string(),
                    );
                };
                match self.read_resource(uri) {
                    Ok(contents) => Self::success_response(id, json!({ "contents": contents })),
                    Err(e) => Self::error_response(id, -32002, &e),
                }
            }
            "prompts/list" => Self::success_response(
                id,
                json!({
                    "prompts": [
                        {
                            "name": "design_hologram_disc",
                            "description": "Create a HoloDisc project from a brief. Check approximate placement and review the artwork in Studio.",
                            "arguments": [
                                { "name": "brief", "description": "What the hologram disc should depict", "required": true },
                                { "name": "title", "description": "Project title", "required": false }
                            ]
                        },
                        {
                            "name": "pre_burn_audit",
                            "description": "Inspect a saved .holodisc project and test the virtual drive. Review the artwork in Studio.",
                            "arguments": [
                                { "name": "project_path", "description": "Path or name of the .holodisc project", "required": true }
                            ]
                        }
                    ]
                }),
            ),
            "prompts/get" => {
                let Some(name) = params.get("name").and_then(|v| v.as_str()) else {
                    return Some(
                        Self::error_response(id, -32602, "Missing required parameter: name")
                            .to_string(),
                    );
                };
                let args = params
                    .get("arguments")
                    .and_then(|v| v.as_object())
                    .cloned()
                    .unwrap_or_default();
                match self.get_prompt(name, &args) {
                    Some(res) => Self::success_response(id, res),
                    None => Self::error_response(id, -32602, &format!("Unknown prompt: {name}")),
                }
            }
            _ => Self::error_response(id, -32601, &format!("Method not found: {method}")),
        };
        Some(response.to_string())
    }

    fn tool_definitions(&self) -> Vec<Value> {
        let mut tools = vec![
            json!({
                "name": "list_projects",
                "title": "List HoloDisc Projects",
                "description": "List saved .holodisc project packages in the HoloDisc Projects library.",
                "inputSchema": {
                    "type": "object",
                    "properties": {},
                    "additionalProperties": false
                },
                "annotations": {
                    "readOnlyHint": true,
                    "destructiveHint": false,
                    "idempotentHint": true,
                    "openWorldHint": false
                }
            }),
            json!({
                "name": "inspect_project",
                "title": "Inspect HoloDisc Project",
                "description": "Load a .holodisc project package and return its layers, render style, lighting, cluster count, and estimated burn time.",
                "inputSchema": {
                    "type": "object",
                    "properties": {
                        "project_path": {
                            "type": "string",
                            "description": "Absolute path to a .holodisc package, or a project title/file name from list_projects."
                        }
                    },
                    "required": ["project_path"],
                    "additionalProperties": false
                },
                "annotations": {
                    "readOnlyHint": true,
                    "destructiveHint": false,
                    "idempotentHint": true,
                    "openWorldHint": false
                }
            }),
            json!({
                "name": "render_preview",
                "title": "Preview Approximate Layer Placement",
                "description": PREVIEW_NOTICE,
                "inputSchema": {
                    "type": "object",
                    "properties": {
                        "project_path": { "type": "string" },
                        "panel_size": { "type": "integer", "description": "Pixel size (64-512, default 256)." },
                        "save_dir": { "type": "string", "description": "Optional directory to save optical-multiangle.png and anaglyph-depth.png." }
                    },
                    "required": ["project_path"],
                    "additionalProperties": false
                },
                "annotations": {
                    "readOnlyHint": true,
                    "destructiveHint": false,
                    "idempotentHint": true,
                    "openWorldHint": false
                }
            }),
            json!({
                "name": "list_drives",
                "title": "List Optical Drives",
                "description": "List attached physical optical drives plus the virtual dry-run burners, optionally probing blank disc status.",
                "inputSchema": {
                    "type": "object",
                    "properties": {
                        "probe": { "type": "boolean", "description": "If true, runs a non-destructive SCSI disc probe." }
                    },
                    "additionalProperties": false
                },
                "annotations": {
                    "readOnlyHint": true,
                    "destructiveHint": false,
                    "idempotentHint": true,
                    "openWorldHint": false
                }
            }),
        ];

        if !self.config.read_only {
            tools.extend([
                json!({
                    "name": "create_project",
                    "title": "Create HoloDisc Project",
                    "description": "Create and save a new .holodisc project package from a template (starter, blank, rotating_3d, stereo_showcase, calibration, cdrw_calibration_spoke).",
                    "inputSchema": {
                        "type": "object",
                        "properties": {
                            "title": { "type": "string" },
                            "template": {
                                "type": "string",
                                "enum": ["starter", "blank", "rotating_3d", "stereo_showcase", "calibration", "cdrw_calibration_spoke"]
                            },
                            "output_path": { "type": "string" },
                            "overwrite": { "type": "boolean" }
                        },
                        "required": ["title"],
                        "additionalProperties": false
                    },
                    "annotations": {
                        "readOnlyHint": false,
                        "destructiveHint": false,
                        "idempotentHint": false,
                        "openWorldHint": false
                    }
                }),
                json!({
                    "name": "edit_project",
                    "title": "Edit HoloDisc Project",
                    "description": "Apply a structured DiscDesignPlan (operations array) to a .holodisc project and save atomically.",
                    "inputSchema": {
                        "type": "object",
                        "properties": {
                            "project_path": { "type": "string" },
                            "plan": { "type": "object" }
                        },
                        "required": ["project_path", "plan"],
                        "additionalProperties": false
                    },
                    "annotations": {
                        "readOnlyHint": false,
                        "destructiveHint": false,
                        "idempotentHint": false,
                        "openWorldHint": false
                    }
                }),
                json!({
                    "name": "export_iso",
                    "title": "Export CD Calibration ISO",
                    "description": "Export the unmodified cdrw_calibration_spoke template. Use HoloDisc Studio for artwork.",
                    "inputSchema": {
                        "type": "object",
                        "properties": {
                            "project_path": { "type": "string" },
                            "output_iso_path": { "type": "string" },
                            "overwrite": { "type": "boolean" }
                        },
                        "required": ["project_path", "output_iso_path"],
                        "additionalProperties": false
                    },
                    "annotations": {
                        "readOnlyHint": false,
                        "destructiveHint": false,
                        "idempotentHint": true,
                        "openWorldHint": false
                    }
                }),
                json!({
                    "name": "burn_disc",
                    "title": "Burn or Dry-Run Optical Disc",
                    "description": "Test the virtual drive with a small sample by default. Only the unmodified cdrw_calibration_spoke template supports physical output. This requires --allow-physical-burn, dry_run: false and confirm_physical_burn: true. Use HoloDisc Studio for artwork.",
                    "inputSchema": {
                        "type": "object",
                        "properties": {
                            "project_path": { "type": "string" },
                            "dry_run": { "type": "boolean" },
                            "drive_id": { "type": "string", "description": "An ID from list_drives. Required when more than one physical drive is connected." },
                            "confirm_physical_burn": { "type": "boolean" },
                            "speed": { "type": "string", "enum": ["2x", "4x", "6x", "8x", "max"] },
                            "eject_when_done": { "type": "boolean" }
                        },
                        "required": ["project_path"],
                        "additionalProperties": false
                    },
                    "annotations": {
                        "readOnlyHint": false,
                        "destructiveHint": true,
                        "idempotentHint": false,
                        "openWorldHint": true
                    }
                }),
            ]);
        }
        tools
    }

    fn call_tool(&self, name: &str, args: &Map<String, Value>) -> Value {
        let mutating = matches!(
            name,
            "create_project" | "edit_project" | "export_iso" | "burn_disc"
        );
        if self.config.read_only && mutating {
            return Self::tool_error(&format!(
                "Tool '{name}' is disabled because holodisc-mcp was started with --read-only."
            ));
        }
        let outcome = match name {
            "list_projects" => Ok(self.handle_list_projects()),
            "inspect_project" => self.handle_inspect_project(args),
            "render_preview" => self.handle_render_preview(args),
            "list_drives" => Ok(self.handle_list_drives(args)),
            "create_project" => self.handle_create_project(args),
            "edit_project" => self.handle_edit_project(args),
            "export_iso" => self.handle_export_iso(args),
            "burn_disc" => self.handle_burn_disc(args),
            _ => Err(format!("Unknown tool: {name}")),
        };
        match outcome {
            Ok(v) => v,
            Err(e) => Self::tool_error(&e),
        }
    }

    fn resolve_project_path(&self, args: &Map<String, Value>) -> Result<PathBuf, String> {
        let raw = args
            .get("project_path")
            .and_then(|v| v.as_str())
            .ok_or_else(|| "Missing required parameter: project_path".to_string())?
            .trim();
        if raw.is_empty() {
            return Err("project_path must not be empty".to_string());
        }
        let expanded = expand_tilde(raw);
        if expanded.exists() {
            return Ok(expanded);
        }
        let lower = raw.to_ascii_lowercase();
        for p in list_saved_projects_in(&self.config.projects_dir) {
            if p.title.to_ascii_lowercase() == lower
                || p.file_name.to_ascii_lowercase() == lower
                || Path::new(&p.path)
                    .file_name()
                    .and_then(|s| s.to_str())
                    .is_some_and(|f| f.to_ascii_lowercase() == lower)
            {
                return Ok(PathBuf::from(p.path));
            }
        }
        Err(format!("Project not found: {raw}"))
    }

    fn handle_list_projects(&self) -> Value {
        let saved = list_saved_projects_in(&self.config.projects_dir);
        let items: Vec<Value> = saved
            .iter()
            .map(|p| {
                json!({
                    "title": p.title,
                    "fileName": p.file_name,
                    "path": p.path,
                    "layerCount": p.layer_count,
                    "renderStyle": p.render_style,
                    "discFormat": p.disc_format,
                    "isAutosave": p.is_autosave,
                    "savedAt": p.saved_at_iso
                })
            })
            .collect();
        let summary = if saved.is_empty() {
            format!(
                "No saved .holodisc projects found in {}.",
                self.config.projects_dir.display()
            )
        } else {
            let names: Vec<&str> = saved.iter().take(10).map(|p| p.title.as_str()).collect();
            format!("Found {} project(s): {}", saved.len(), names.join(", "))
        };
        Self::tool_success(
            &summary,
            json!({
                "projectsDirectory": self.config.projects_dir.display().to_string(),
                "count": items.len(),
                "projects": items
            }),
        )
    }

    fn handle_inspect_project(&self, args: &Map<String, Value>) -> Result<Value, String> {
        let path = self.resolve_project_path(args)?;
        let project = load_project(&path)?;
        let total_clusters = clusters_for_project(&project);
        let bytes = total_clusters * (PAYLOAD_BYTES_PER_CLUSTER as u64);
        let rate_bps = match stream_format(&project) {
            "cdr700" => 307_200.0,
            "dvdr" => 2_770_000.0,
            _ => 8_990_000.0,
        };
        let eta_2x_secs = (bytes as f64) / rate_bps;
        let summary = format!(
            "{} ({}, {} layers, {} clusters, ~{}m at 2x)",
            project.title,
            cd_effect(&project).unwrap_or(&project.render_style),
            project.layers.len(),
            total_clusters,
            (eta_2x_secs / 60.0).round() as u64
        );
        Ok(Self::tool_success(
            &summary,
            json!({
                "path": path.display().to_string(),
                "title": project.title,
                "discFormat": project.disc_format,
                "opticalEffect": cd_effect(&project),
                "opticalEffectDescription": cd_effect(&project).map(|_| crate::cd_channel::EFFECT_DESCRIPTION),
                "renderStyle": project.render_style,
                "discSpan": project.disc_span,
                "mediaPreset": project.media_preset,
                "layerCount": project.layers.len(),
                "totalClusters": total_clusters,
                "estimatedBurnSeconds2x": eta_2x_secs,
                "project": project
            }),
        ))
    }

    fn handle_render_preview(&self, args: &Map<String, Value>) -> Result<Value, String> {
        let path = self.resolve_project_path(args)?;
        let project = load_project(&path)?;
        let panel_size = args
            .get("panel_size")
            .and_then(|v| v.as_u64())
            .map_or(256u32, |n| n as u32)
            .clamp(64, 512);

        let save_dir = match args.get("save_dir").and_then(|v| v.as_str()) {
            Some(raw) if !raw.trim().is_empty() => {
                if self.config.read_only {
                    return Err(
                        "save_dir is disabled because holodisc-mcp was started with --read-only."
                            .to_string(),
                    );
                }
                Some(expand_tilde(raw.trim()))
            }
            _ => None,
        };

        let metrics = render_project_preview(&project, panel_size);
        let mut saved_optical: Option<String> = None;
        let mut saved_depth: Option<String> = None;
        if let Some(dir) = save_dir {
            fs::create_dir_all(&dir)
                .map_err(|e| format!("Could not create save_dir '{}': {e}", dir.display()))?;
            let opt_p = dir.join("optical-multiangle.png");
            let dep_p = dir.join("anaglyph-depth.png");
            atomic_write_file(&opt_p, &metrics.optical_png)?;
            atomic_write_file(&dep_p, &metrics.anaglyph_png)?;
            saved_optical = Some(opt_p.display().to_string());
            saved_depth = Some(dep_p.display().to_string());
        }

        let opt_b64 = base64_encode(&metrics.optical_png);
        let dep_b64 = base64_encode(&metrics.anaglyph_png);
        let summary = format!(
            "{PREVIEW_NOTICE} {}: {:.1}% estimated coverage, outer r={:.1}mm.",
            project.title, metrics.coverage_percent, metrics.active_outer_radius_mm
        );

        let mut structured = json!({
            "approximate": true,
            "artworkRendered": false,
            "notice": PREVIEW_NOTICE,
            "path": path.display().to_string(),
            "title": project.title,
            "renderStyle": project.render_style,
            "layerCount": project.layers.len(),
            "totalClusters": clusters_for_project(&project),
            "coveragePercent": metrics.coverage_percent,
            "darkFieldPercent": metrics.dark_field_percent,
            "activeOuterRadiusMm": metrics.active_outer_radius_mm,
            "hubClearanceWarning": metrics.hub_clearance_warning,
            "rimClearanceWarning": metrics.rim_clearance_warning,
            "opticalMultiAngleDataUrl": format!("data:image/png;base64,{opt_b64}"),
            "anaglyphDepthDataUrl": format!("data:image/png;base64,{dep_b64}")
        });
        if let Some(map) = structured.as_object_mut() {
            if let Some(p) = saved_optical {
                map.insert("savedOpticalPath".to_string(), Value::String(p));
            }
            if let Some(p) = saved_depth {
                map.insert("savedDepthPath".to_string(), Value::String(p));
            }
        }

        Ok(json!({
            "content": [
                { "type": "text", "text": summary },
                { "type": "image", "data": opt_b64, "mimeType": "image/png" },
                { "type": "image", "data": dep_b64, "mimeType": "image/png" }
            ],
            "structuredContent": structured,
            "isError": false
        }))
    }

    fn handle_list_drives(&self, args: &Map<String, Value>) -> Value {
        let should_probe = args.get("probe").and_then(|v| v.as_bool()).unwrap_or(false);
        let drives = list_available_drives();
        let mut items = Vec::with_capacity(drives.len());
        let mut physical_count = 0usize;
        for d in &drives {
            if !d.is_virtual {
                physical_count += 1;
            }
            let mut item = json!({
                "id": d.id,
                "drive_id": d.id,
                "displayName": d.display_name,
                "vendor": d.vendor,
                "product": d.product,
                "revision": d.revision,
                "isVirtual": d.is_virtual
            });
            if should_probe {
                if let Ok(mut transport) = open_transport_with_mode(&d.id, OpenMode::Query) {
                    match BurnSession::new(transport.as_mut()).probe() {
                        Ok(probe) => {
                            if let Some(m) = item.as_object_mut() {
                                m.insert("probe".to_string(), json!(probe));
                            }
                        }
                        Err(e) => {
                            if let Some(m) = item.as_object_mut() {
                                m.insert("probeError".to_string(), Value::String(e));
                            }
                        }
                    }
                }
            }
            items.push(item);
        }
        let text = if physical_count == 0 {
            "No physical optical drives attached (virtual dry-run burners available).".to_string()
        } else {
            format!("Found {physical_count} physical optical drive(s) plus virtual dry-run burners.")
        };
        Self::tool_success(
            &text,
            json!({
                "physicalCount": physical_count,
                "drives": items
            }),
        )
    }

    fn handle_create_project(&self, args: &Map<String, Value>) -> Result<Value, String> {
        let title = args
            .get("title")
            .and_then(|v| v.as_str())
            .ok_or_else(|| "Missing required parameter: title".to_string())?
            .trim();
        if title.is_empty() {
            return Err("Project title must not be empty".to_string());
        }
        let template = args
            .get("template")
            .and_then(|v| v.as_str())
            .unwrap_or("starter");
        let overwrite = args
            .get("overwrite")
            .and_then(|v| v.as_bool())
            .unwrap_or(false);

        let dest = match args.get("output_path").and_then(|v| v.as_str()) {
            Some(raw) if !raw.trim().is_empty() => {
                let p = expand_tilde(raw.trim());
                if p.extension()
                    .and_then(|s| s.to_str())
                    .is_some_and(|e| e.eq_ignore_ascii_case("holodisc"))
                {
                    p
                } else {
                    PathBuf::from(format!("{}.holodisc", p.display()))
                }
            }
            _ => {
                let stem = sanitize_filename_stem(title, "Untitled Disc");
                self.config.projects_dir.join(format!("{stem}.holodisc"))
            }
        };

        if dest.exists() && !overwrite {
            return Err(format!(
                "Project already exists at {}. Pass overwrite: true or choose a different output_path.",
                dest.display()
            ));
        }

        let project = make_template_project(title, template);
        save_project_atomic(&dest, &project, None)?;
        Ok(Self::tool_success(
            &format!("Created {title} ({template}) at {}.", dest.display()),
            json!({
                "title": project.title,
                "template": template,
                "path": dest.display().to_string(),
                "layerCount": project.layers.len()
            }),
        ))
    }

    fn handle_edit_project(&self, args: &Map<String, Value>) -> Result<Value, String> {
        let path = self.resolve_project_path(args)?;
        let plan = args
            .get("plan")
            .and_then(|v| v.as_object())
            .ok_or_else(|| "Missing required object parameter: plan".to_string())?;
        let mut project = load_project(&path)?;
        let summary_text = plan
            .get("summary")
            .and_then(|v| v.as_str())
            .unwrap_or("Applied plan")
            .to_string();
        let ops = plan
            .get("operations")
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default();

        let mut did_change = false;
        let mut warnings: Vec<String> = Vec::new();
        for op in &ops {
            let Some(op_obj) = op.as_object() else {
                continue;
            };
            let kind = op_obj
                .get("op")
                .or_else(|| op_obj.get("type"))
                .and_then(|v| v.as_str())
                .unwrap_or("");
            match kind {
                "setProject" => {
                    if let Some(t) = op_obj.get("title").and_then(|v| v.as_str()) {
                        project.title = t.to_string();
                        did_change = true;
                    }
                    if let Some(s) = op_obj.get("renderStyle").and_then(|v| v.as_str()) {
                        project.render_style = s.to_string();
                        did_change = true;
                    }
                    if let Some(s) = op_obj.get("discSpan").and_then(|v| v.as_str()) {
                        project.disc_span = s.to_string();
                        did_change = true;
                    }
                    if let Some(s) = op_obj.get("mediaPreset").and_then(|v| v.as_str()) {
                        project.media_preset = s.to_string();
                        did_change = true;
                    }
                    if let Some(s) = op_obj.get("discFormat").and_then(|v| v.as_str()) {
                        project.disc_format = s.to_string();
                        if s == "cdr700" {
                            project.media_preset = "cdR700".into();
                        } else if project.media_preset == "cdR700" {
                            project.media_preset = if s == "dvdr47" { "dvdR47" } else { "cmcmagBA5" }.into();
                        }
                        did_change = true;
                    }
                    if let Some(el) = op_obj.get("lightElevationDeg").and_then(|v| v.as_f64()) {
                        project.light_elevation_deg = el;
                        did_change = true;
                    }
                    if let Some(az) = op_obj.get("lightAzimuthDeg").and_then(|v| v.as_f64()) {
                        project.light_azimuth_deg = az;
                        did_change = true;
                    }
                    if let Some(sh) = op_obj.get("spiralShearTrimDeg").and_then(|v| v.as_f64()) {
                        project.spiral_shear_trim_deg = sh;
                        did_change = true;
                    }
                }
                "addShape" => {
                    let id = op_obj
                        .get("id")
                        .and_then(|v| v.as_str())
                        .map(str::to_string)
                        .unwrap_or_else(|| uuid::Uuid::new_v4().to_string());
                    let name = op_obj
                        .get("name")
                        .or_else(|| op_obj.get("shape"))
                        .and_then(|v| v.as_str())
                        .unwrap_or("Shape")
                        .to_string();
                    let shape = op_obj
                        .get("shape")
                        .or_else(|| op_obj.get("modelId"))
                        .and_then(|v| v.as_str())
                        .unwrap_or("star")
                        .to_string();
                    if !matches!(shape.as_str(),
                        "star" | "crystal" | "torus" | "heart" | "crescent" | "saturn" |
                        "cubeCrystal" | "sealRing" | "lightningBolt" | "tetrahedron" |
                        "cube" | "octahedron" | "dodecahedron" | "icosahedron" | "spokes")
                    {
                        return Err(format!("Unknown shape “{shape}”. Choose a shape from the list."));
                    }
                    project.layers.push(HoloDiscLayer {
                        id,
                        name,
                        kind: "model3D".to_string(),
                        is_visible: true,
                        fill_mode: op_obj
                            .get("fillMode")
                            .and_then(|v| v.as_str())
                            .map(str::to_string)
                            .or_else(|| Some("ring".to_string())),
                        radius_mm: op_obj
                            .get("radiusMm")
                            .and_then(|v| v.as_f64())
                            .or(Some(41.0)),
                        angle_deg: op_obj
                            .get("angleDeg")
                            .and_then(|v| v.as_f64())
                            .or(Some(90.0)),
                        scale: op_obj.get("scale").and_then(|v| v.as_f64()).or(Some(8.5)),
                        rotation_deg: op_obj
                            .get("rotationDeg")
                            .and_then(|v| v.as_f64())
                            .or(Some(0.0)),
                        yaw3_d_deg: op_obj.get("yaw3DDeg").and_then(|v| v.as_f64()),
                        pitch3_d_deg: op_obj.get("pitch3DDeg").and_then(|v| v.as_f64()),
                        roll3_d_deg: op_obj.get("roll3DDeg").and_then(|v| v.as_f64()),
                        depth_scale: op_obj.get("depthScale").and_then(|v| v.as_f64()),
                        z_offset_mm: op_obj.get("zOffsetMm").and_then(|v| v.as_f64()),
                        curve_around_disc: Some(false),
                        curve_strength: Some(0.0),
                        carrier_period_um: op_obj
                            .get("carrierPeriodUm")
                            .and_then(|v| v.as_f64())
                            .or(Some(1.19)),
                        spectral_tint: op_obj
                            .get("spectralTint")
                            .and_then(|v| v.as_str())
                            .map(str::to_string),
                        stereo_view_mask: op_obj
                            .get("stereoViewMask")
                            .and_then(|v| v.as_u64())
                            .map(|n| n.min(255) as u8),
                        symmetry_mode: None,
                        repeat_count: op_obj
                            .get("repeatCount")
                            .and_then(|v| v.as_u64())
                            .map(|n| n as u32),
                        symmetry_spacing: None,
                        group_id: None,
                        group_repeat_count: None,
                        group_spacing: None,
                        cover_zoom: None,
                        cover_offset_x_mm: None,
                        cover_offset_y_mm: None,
                        model_id: Some(shape),
                        obj_text: None,
                        mesh: None,
                        mesh_space: None,
                        text: None,
                        image_data_url: None,
                        image: Default::default(),
                    });
                    did_change = true;
                }
                "addCurvedText" => {
                    let text_str = op_obj
                        .get("text")
                        .and_then(|v| v.as_str())
                        .unwrap_or("HOLODISC")
                        .to_string();
                    let id = op_obj
                        .get("id")
                        .and_then(|v| v.as_str())
                        .map(str::to_string)
                        .unwrap_or_else(|| uuid::Uuid::new_v4().to_string());
                    project.layers.push(HoloDiscLayer {
                        id,
                        name: text_str.clone(),
                        kind: "curvedText3D".to_string(),
                        is_visible: true,
                        fill_mode: Some("ring".to_string()),
                        radius_mm: op_obj
                            .get("radiusMm")
                            .and_then(|v| v.as_f64())
                            .or(Some(49.0)),
                        angle_deg: op_obj
                            .get("angleDeg")
                            .and_then(|v| v.as_f64())
                            .or(Some(90.0)),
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
                        spectral_tint: op_obj
                            .get("spectralTint")
                            .and_then(|v| v.as_str())
                            .map(str::to_string),
                        stereo_view_mask: op_obj
                            .get("stereoViewMask")
                            .and_then(|v| v.as_u64())
                            .map(|n| n.min(255) as u8),
                        symmetry_mode: None,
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
                        mesh_space: None,
                        text: Some(CurvedTextSpec {
                            text: text_str,
                            font_family: op_obj
                                .get("fontFamily")
                                .and_then(|v| v.as_str())
                                .unwrap_or("Inter")
                                .to_string(),
                            font_style: Some("Bold".to_string()),
                            font_size_mm: op_obj
                                .get("fontSizeMm")
                                .and_then(|v| v.as_f64())
                                .unwrap_or(5.2),
                            tracking_em: 0.12,
                            extrusion_depth_mm: 1.0,
                            bevel_mm: Some(0.06),
                            arc_span_deg: None,
                            flip_for_bottom_arc: op_obj
                                .get("flipForBottomArc")
                                .and_then(|v| v.as_bool())
                                .unwrap_or(false),
                        }),
                        image_data_url: None,
                        image: Default::default(),
                    });
                    did_change = true;
                }
                "updateLayer" => {
                    let target_id = op_obj.get("layerId").or_else(|| op_obj.get("id")).and_then(|v| v.as_str());
                    if let Some(tid) = target_id {
                        if let Some(layer) = project.layers.iter_mut().find(|l| l.id == tid || l.name == tid) {
                            if let Some(r) = op_obj.get("radiusMm").and_then(|v| v.as_f64()) {
                                layer.radius_mm = Some(r);
                            }
                            if let Some(a) = op_obj.get("angleDeg").and_then(|v| v.as_f64()) {
                                layer.angle_deg = Some(a);
                            }
                            if let Some(s) = op_obj.get("scale").and_then(|v| v.as_f64()) {
                                layer.scale = Some(s);
                            }
                            if let Some(v) = op_obj.get("isVisible").and_then(|v| v.as_bool()) {
                                layer.is_visible = v;
                            }
                            if let Some(n) = op_obj.get("name").and_then(|v| v.as_str()) {
                                layer.name = n.to_string();
                            }
                            did_change = true;
                        } else {
                            warnings.push(format!("Layer '{tid}' not found"));
                        }
                    }
                }
                "duplicateLayer" => {
                    if let Some(tid) = op_obj.get("layerId").or_else(|| op_obj.get("id")).and_then(|v| v.as_str()) {
                        if let Some(orig) = project.layers.iter().find(|l| l.id == tid || l.name == tid).cloned() {
                            let mut copy = orig;
                            copy.id = uuid::Uuid::new_v4().to_string();
                            copy.name = format!("{} Copy", copy.name);
                            project.layers.push(copy);
                            did_change = true;
                        }
                    }
                }
                "removeLayer" => {
                    if let Some(tid) = op_obj.get("layerId").or_else(|| op_obj.get("id")).and_then(|v| v.as_str()) {
                        let before = project.layers.len();
                        project.layers.retain(|l| l.id != tid && l.name != tid);
                        if project.layers.len() < before {
                            project.detach_missing_flipbook();
                            did_change = true;
                        }
                    }
                }
                "clearLayers" => {
                    if !project.layers.is_empty() {
                        project.layers.clear();
                        project.detach_missing_flipbook();
                        did_change = true;
                    }
                }
                other => {
                    if !other.is_empty() {
                        warnings.push(format!("Skipped unsupported operation '{other}'"));
                    }
                }
            }
        }

        if did_change {
            save_project_atomic(&path, &project, None)?;
        }
        let text = if did_change {
            format!(
                "Updated {}: {} ({} layers).",
                project.title,
                summary_text,
                project.layers.len()
            )
        } else {
            format!("No changes applied to {}.", project.title)
        };
        Ok(Self::tool_success(
            &text,
            json!({
                "path": path.display().to_string(),
                "title": project.title,
                "didChange": did_change,
                "summary": summary_text,
                "layerCount": project.layers.len(),
                "warnings": warnings
            }),
        ))
    }

    fn handle_export_iso(&self, args: &Map<String, Value>) -> Result<Value, String> {
        let path = self.resolve_project_path(args)?;
        let raw_iso = args
            .get("output_iso_path")
            .and_then(|v| v.as_str())
            .ok_or_else(|| "Missing required parameter: output_iso_path".to_string())?
            .trim();
        let iso_path = expand_tilde(raw_iso);
        if !iso_path
            .extension()
            .and_then(|s| s.to_str())
            .is_some_and(|e| e.eq_ignore_ascii_case("iso"))
        {
            return Err("output_iso_path must end with .iso.".to_string());
        }
        let overwrite = args
            .get("overwrite")
            .and_then(|v| v.as_bool())
            .unwrap_or(false);
        if iso_path.exists() && !overwrite {
            return Err(format!(
                "ISO file already exists at {}. Pass overwrite: true or choose a new output_iso_path.",
                iso_path.display()
            ));
        }
        let (project, mut reader) = calibration_output(&path)?;
        let total_clusters = clusters_for_project(&project);
        let total_bytes = reader.total_bytes();
        // Keep the previous image intact on encode errors and disk exhaustion.
        let parent = iso_path.parent().filter(|p| !p.as_os_str().is_empty())
            .unwrap_or_else(|| Path::new("."));
        fs::create_dir_all(parent)
            .map_err(|e| format!("Could not create ISO parent directory: {e}"))?;
        let mut file = tempfile::NamedTempFile::new_in(parent).map_err(|e| e.to_string())?;
        {
            let mut writer = BufWriter::with_capacity(1024 * 1024, file.as_file_mut());
            let bytes = io::copy(&mut reader, &mut writer)
                .map_err(|e| format!("Failed writing ISO '{}': {e}", iso_path.display()))?;
            if bytes != total_bytes {
                return Err(format!("Incomplete ISO ({bytes} of {total_bytes} bytes)."));
            }
            writer.flush().map_err(|e| format!("Failed flushing ISO: {e}"))?;
        }
        file.as_file().sync_all().map_err(|e| format!("Failed syncing ISO: {e}"))?;
        if overwrite {
            file.persist(&iso_path)
        } else {
            file.persist_noclobber(&iso_path)
        }.map_err(|e| format!("Failed to save ISO '{}': {e}", iso_path.display()))?;

        Ok(Self::tool_success(
            &format!(
                "Exported {} ({total_clusters} clusters, {total_bytes} bytes).",
                iso_path
                    .file_name()
                    .and_then(|s| s.to_str())
                    .unwrap_or("disc.iso")
            ),
            json!({
                "projectPath": path.display().to_string(),
                "isoPath": iso_path.display().to_string(),
                "discFormat": project.disc_format,
                "opticalEffect": cd_effect(&project),
                "totalClusters": total_clusters,
                "totalBytes": total_bytes
            }),
        ))
    }

    fn handle_burn_disc(&self, args: &Map<String, Value>) -> Result<Value, String> {
        let path = self.resolve_project_path(args)?;
        let dry_run = args.get("dry_run").and_then(|v| v.as_bool()).unwrap_or(true);
        let confirm_physical = args
            .get("confirm_physical_burn")
            .and_then(|v| v.as_bool())
            .unwrap_or(false);
        let eject_when_done = args
            .get("eject_when_done")
            .and_then(|v| v.as_bool())
            .unwrap_or(true);
        let speed_str = args
            .get("speed")
            .and_then(|v| v.as_str())
            .unwrap_or("2x")
            .to_ascii_lowercase();
        let speed = match speed_str.as_str() {
            "4x" => BurnSpeed::X4,
            "6x" => BurnSpeed::X6,
            "8x" => BurnSpeed::X8,
            "max" => BurnSpeed::Max,
            _ => BurnSpeed::X2,
        };

        if !dry_run && !self.config.allow_physical_burn {
            return Err(
                "Physical burns are disabled by default in holodisc-mcp. Start holodisc-mcp with --allow-physical-burn or burn interactively in HoloDisc Desktop."
                    .to_string(),
            );
        }
        if !dry_run && !confirm_physical {
            return Err(
                "Physical burns permanently write optical media. Pass both dry_run: false AND confirm_physical_burn: true to proceed."
                    .to_string(),
            );
        }

        // A virtual test exercises the transport and encoder with a bounded
        // diagnostic pattern. No output path ever reads the placement preview.
        let (project, mut reader) = if dry_run {
            let project = load_project(&path)?;
            let reader = HologramIsoReader::new(minimal_stream_spec(
                stream_format(&project), clusters_for_project(&project).min(64),
                Some("HoloDisc drive test".into()), None, None, vec![0, 255], 1, 2,
            ))?;
            (project, reader)
        } else {
            calibration_output(&path)?
        };
        let format = stream_format(&project);
        let drive_id = if dry_run {
            format!("virtual://{format}")
        } else {
            let requested = args.get("drive_id")
                .map(|v| v.as_str().ok_or("Invalid drive_id.")).transpose()?;
            select_writer(list_available_drives(), requested)?
        };
        let total_bytes = reader.total_bytes();
        let mut transport = open_transport(&drive_id)?;
        let selected = if dry_run { None } else {
            Some(BurnSession::new(transport.as_mut()).probe()?)
        };
        let mut session = BurnSession::new(transport.as_mut())
            .with_selected_disc(selected)
            .with_expected_format(crate::mmc::DiscFormat::from_stream_name(format).unwrap());
        let outcome = session.burn_iso_reader(
            &mut reader,
            total_bytes,
            speed,
            false, // Report ejection separately from successful writing.
            None,
            |_| {},
        )?;
        if outcome.stage != crate::burner::BurnStage::Completed
            || outcome.clusters_written != outcome.total_clusters
        {
            return Err(outcome.message);
        }
        let eject_requested = !dry_run && eject_when_done;
        let eject_error = if eject_requested { session.eject().err() } else { None };
        let warning = eject_error.as_ref()
            .map(|error| format!(" The burn finished, but the disc did not eject. {error}"))
            .unwrap_or_default();

        let label = if dry_run {
            VIRTUAL_NOTICE
        } else {
            "CD calibration burn complete."
        };
        Ok(Self::tool_success(
            &format!(
                "{label} {} ({}/{} clusters on {drive_id}).{warning}",
                project.title, outcome.clusters_written, outcome.total_clusters
            ),
            json!({
                "dryRun": dry_run,
                "artworkRendered": !dry_run,
                "notice": label,
                "discFormat": project.disc_format,
                "opticalEffect": cd_effect(&project),
                "drive": drive_id,
                "speed": speed_str,
                "clustersWritten": outcome.clusters_written,
                "totalClusters": outcome.total_clusters,
                "radiusMm": outcome.radius_mm,
                "ejected": eject_requested && eject_error.is_none(),
                "ejectWarning": warning
            }),
        ))
    }

    fn read_resource(&self, uri: &str) -> Result<Value, String> {
        match uri {
            PREVIEW_RESOURCE_URI => Ok(json!([{
                "uri": PREVIEW_RESOURCE_URI,
                "mimeType": "text/html",
                "text": "<!doctype html><html><body><h1>HoloDisc Optical Preview</h1></body></html>"
            }])),
            "holodisc://projects" => {
                let payload = self.handle_list_projects()["structuredContent"].clone();
                Ok(json!([{
                    "uri": uri,
                    "mimeType": "application/json",
                    "text": payload.to_string()
                }]))
            }
            "holodisc://drives" => {
                let mut args = Map::new();
                args.insert("probe".to_string(), Value::Bool(false));
                let payload = self.handle_list_drives(&args)["structuredContent"].clone();
                Ok(json!([{
                    "uri": uri,
                    "mimeType": "application/json",
                    "text": payload.to_string()
                }]))
            }
            _ => Err(format!("Resource not found: {uri}")),
        }
    }

    fn get_prompt(&self, name: &str, args: &Map<String, Value>) -> Option<Value> {
        match name {
            "design_hologram_disc" => {
                let brief = args
                    .get("brief")
                    .and_then(|v| v.as_str())
                    .unwrap_or("a celestial 3D hologram disc");
                let title = args
                    .get("title")
                    .and_then(|v| v.as_str())
                    .unwrap_or("NEW_HOLODISC");
                Some(json!({
                    "description": "Create, compose, and visually audit a 3D hologram disc.",
                    "messages": [{
                        "role": "user",
                        "content": {
                            "type": "text",
                            "text": format!("Create a new HoloDisc project titled '{title}' using create_project, apply a multi-layer DiscDesignPlan for {brief} via edit_project, then call render_preview for approximate placement. Check the artwork and clearances in HoloDisc Studio.")
                        }
                    }]
                }))
            }
            "pre_burn_audit" => {
                let path = args
                    .get("project_path")
                    .and_then(|v| v.as_str())
                    .unwrap_or("");
                Some(json!({
                    "description": "Check approximate placement and test the virtual drive.",
                    "messages": [{
                        "role": "user",
                        "content": {
                            "type": "text",
                            "text": format!("Inspect '{path}' with inspect_project, check approximate placement with render_preview, check drives with list_drives(probe: true), and test the virtual drive with burn_disc(dry_run: true). Review the artwork in HoloDisc Studio.")
                        }
                    }]
                }))
            }
            _ => None,
        }
    }

    fn tool_success(text: &str, structured: Value) -> Value {
        json!({
            "content": [{ "type": "text", "text": text }],
            "structuredContent": structured,
            "isError": false
        })
    }

    fn tool_error(message: &str) -> Value {
        json!({
            "content": [{ "type": "text", "text": message }],
            "isError": true
        })
    }

    fn success_response(id: Value, result: Value) -> Value {
        json!({
            "jsonrpc": "2.0",
            "id": id,
            "result": result
        })
    }

    fn error_response(id: Value, code: i32, message: &str) -> Value {
        json!({
            "jsonrpc": "2.0",
            "id": id,
            "error": {
                "code": code,
                "message": message
            }
        })
    }
}

fn expand_tilde(raw: &str) -> PathBuf {
    if let Some(rest) = raw.strip_prefix("~/").or_else(|| raw.strip_prefix("~\\")) {
        return user_home_dir().join(rest);
    }
    if raw == "~" {
        return user_home_dir();
    }
    PathBuf::from(raw)
}

/// Per-user config base directory on Linux and other XDG desktops:
/// `$XDG_CONFIG_HOME` when it holds an absolute path, else `~/.config`.
/// The XDG Base Directory spec says empty or relative values are invalid and
/// must be ignored. Pure: the caller passes the raw environment value.
pub fn xdg_config_home_dir(home_dir: &Path, xdg_config_home: Option<&OsStr>) -> PathBuf {
    match xdg_config_home.map(Path::new) {
        Some(dir) if dir.is_absolute() => dir.to_path_buf(),
        _ => home_dir.join(".config"),
    }
}

/// Claude Desktop config on Linux (Electron `userData`):
/// `$XDG_CONFIG_HOME/Claude/claude_desktop_config.json`, else
/// `~/.config/Claude/claude_desktop_config.json`.
pub fn claude_desktop_linux_config_path(
    home_dir: &Path,
    xdg_config_home: Option<&OsStr>,
) -> PathBuf {
    xdg_config_home_dir(home_dir, xdg_config_home)
        .join("Claude")
        .join("claude_desktop_config.json")
}

/// True when `path` is a regular file that can be run: any execute bit on Unix
/// (macOS `FileManager.isExecutableFile(atPath:)` parity), a regular file on Windows.
pub fn is_executable_file(path: &Path) -> bool {
    let Ok(meta) = fs::metadata(path) else {
        return false;
    };
    if !meta.is_file() {
        return false;
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        (meta.permissions().mode() & 0o111) != 0
    }
    #[cfg(not(unix))]
    {
        true
    }
}

/// True when `binary` sits inside the mount of the AppImage that HoloDisc runs
/// from (`$APPDIR` while `$APPIMAGE` is set). That mount disappears when HoloDisc
/// quits, so an MCP client config must never point there. Pure: the caller
/// passes the raw environment values.
pub fn is_in_running_appimage_mount(
    binary: &Path,
    appimage: Option<&OsStr>,
    appdir: Option<&OsStr>,
) -> bool {
    let running_appimage = appimage.is_some_and(|value| !value.is_empty());
    match appdir {
        Some(dir) if running_appimage && !dir.is_empty() => binary.starts_with(dir),
        _ => false,
    }
}

fn binary_in_running_appimage(binary: &Path) -> bool {
    is_in_running_appimage_mount(
        binary,
        std::env::var_os("APPIMAGE").as_deref(),
        std::env::var_os("APPDIR").as_deref(),
    )
}

// =========================================================================
// MCP Client Installer (Claude Code, Claude Desktop, Cursor, Codex, Antigravity)
// =========================================================================

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum McpClientTarget {
    ClaudeCode,
    ClaudeDesktop,
    Cursor,
    Codex,
    Antigravity,
}

impl McpClientTarget {
    pub const ALL: [Self; 5] = [
        Self::ClaudeCode,
        Self::ClaudeDesktop,
        Self::Cursor,
        Self::Codex,
        Self::Antigravity,
    ];

    pub fn from_id(id: &str) -> Option<Self> {
        match id.trim().to_ascii_lowercase().as_str() {
            "claudecode" | "claude_code" | "claude-code" => Some(Self::ClaudeCode),
            "claudedesktop" | "claude_desktop" | "claude-desktop" => Some(Self::ClaudeDesktop),
            "cursor" => Some(Self::Cursor),
            "codex" => Some(Self::Codex),
            "antigravity" => Some(Self::Antigravity),
            _ => None,
        }
    }

    pub fn id_str(self) -> &'static str {
        match self {
            Self::ClaudeCode => "claudeCode",
            Self::ClaudeDesktop => "claudeDesktop",
            Self::Cursor => "cursor",
            Self::Codex => "codex",
            Self::Antigravity => "antigravity",
        }
    }

    pub fn display_name(self) -> &'static str {
        match self {
            Self::ClaudeCode => "Claude Code",
            Self::ClaudeDesktop => "Claude Desktop",
            Self::Cursor => "Cursor",
            Self::Codex => "Codex CLI",
            Self::Antigravity => "Antigravity",
        }
    }

    pub fn config_format(self) -> &'static str {
        if self == Self::Codex {
            "TOML"
        } else {
            "JSON"
        }
    }

    pub fn config_path(self, home_dir: &Path) -> PathBuf {
        match self {
            Self::ClaudeCode => home_dir.join(".claude.json"),
            Self::ClaudeDesktop => {
                #[cfg(windows)]
                {
                    if let Ok(appdata) = std::env::var("APPDATA") {
                        if !appdata.trim().is_empty() {
                            return PathBuf::from(appdata)
                                .join("Claude")
                                .join("claude_desktop_config.json");
                        }
                    }
                    return home_dir
                        .join("AppData")
                        .join("Roaming")
                        .join("Claude")
                        .join("claude_desktop_config.json");
                }
                #[cfg(target_os = "macos")]
                {
                    return home_dir
                        .join("Library")
                        .join("Application Support")
                        .join("Claude")
                        .join("claude_desktop_config.json");
                }
                #[cfg(all(not(windows), not(target_os = "macos")))]
                {
                    claude_desktop_linux_config_path(
                        home_dir,
                        std::env::var_os("XDG_CONFIG_HOME").as_deref(),
                    )
                }
            }
            Self::Cursor => home_dir.join(".cursor").join("mcp.json"),
            Self::Codex => home_dir.join(".codex").join("config.toml"),
            Self::Antigravity => home_dir
                .join(".gemini")
                .join("antigravity")
                .join("mcp_config.json"),
        }
    }

    pub fn detection_paths(self, home_dir: &Path) -> Vec<PathBuf> {
        let cfg = self.config_path(home_dir);
        let mut paths = vec![cfg.clone()];
        if let Some(parent) = cfg.parent() {
            if parent != home_dir {
                paths.push(parent.to_path_buf());
            }
        }
        if self == Self::ClaudeCode {
            paths.push(home_dir.join(".claude"));
        }
        paths
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct McpClientStatus {
    pub target: String,
    pub display_name: String,
    pub config_format: String,
    pub is_detected: bool,
    pub is_connected: bool,
    pub config_path: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct McpStatusReport {
    pub binary_path: String,
    pub binary_available: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub setup_error: Option<String>,
    pub clients: Vec<McpClientStatus>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct McpConfigSnippet {
    pub binary_path: String,
    pub json_snippet: String,
    pub claude_code_command: String,
    pub cursor_deep_link: String,
}

pub struct McpInstaller {
    pub home_dir: PathBuf,
    pub binary_override: Option<PathBuf>,
}

impl Default for McpInstaller {
    fn default() -> Self {
        Self {
            home_dir: user_home_dir(),
            binary_override: None,
        }
    }
}

impl McpInstaller {
    pub fn resolved_binary_path(&self) -> PathBuf {
        if let Some(ref ov) = self.binary_override {
            return ov.clone();
        }
        let bin_name = if cfg!(windows) {
            "holodisc-mcp.exe"
        } else {
            "holodisc-mcp"
        };
        let sibling = std::env::current_exe()
            .ok()
            .and_then(|exe| exe.parent().map(|dir| dir.join(bin_name)));
        if let Some(ref sibling) = sibling {
            // An AppImage copy disappears when HoloDisc quits, so a persistent
            // ~/.local/bin copy is preferred over it.
            if is_executable_file(sibling) && !binary_in_running_appimage(sibling) {
                return sibling.clone();
            }
        }
        let local_bin = self.home_dir.join(".local").join("bin").join(bin_name);
        if is_executable_file(&local_bin) {
            return local_bin;
        }
        sibling.unwrap_or_else(|| PathBuf::from(bin_name))
    }

    fn check_binary(binary: &Path) -> Result<(), String> {
        if binary_in_running_appimage(binary) {
            return Err("The AppImage runs holodisc-mcp from a temporary folder. Install the DEB or RPM package so the tool stays available after you close HoloDisc.".into());
        }
        if !is_executable_file(binary) {
            return Err(format!(
                "Couldn't find the holodisc-mcp executable at '{}'. Reinstall HoloDisc, or put a holodisc-mcp build in ~/.local/bin, then connect again.",
                binary.display()
            ));
        }
        Ok(())
    }

    pub fn is_binary_available(&self) -> bool {
        Self::check_binary(&self.resolved_binary_path()).is_ok()
    }

    pub fn client_status(&self, target: McpClientTarget) -> McpClientStatus {
        let config_path = target.config_path(&self.home_dir);
        let detected = target
            .detection_paths(&self.home_dir)
            .into_iter()
            .any(|p| p.exists());
        let connected = self.is_connected(target, &config_path);
        McpClientStatus {
            target: target.id_str().to_string(),
            display_name: target.display_name().to_string(),
            config_format: target.config_format().to_string(),
            is_detected: detected || connected,
            is_connected: connected,
            config_path: config_path.display().to_string(),
        }
    }

    pub fn status_report(&self) -> McpStatusReport {
        let bin = self.resolved_binary_path();
        let setup_error = Self::check_binary(&bin).err();
        McpStatusReport {
            binary_available: setup_error.is_none(),
            setup_error,
            binary_path: bin.display().to_string(),
            clients: McpClientTarget::ALL
                .iter()
                .map(|&t| self.client_status(t))
                .collect(),
        }
    }

    pub fn install_client(
        &self,
        target: McpClientTarget,
        connect: bool,
        read_only: bool,
    ) -> Result<McpClientStatus, String> {
        let config_path = target.config_path(&self.home_dir);
        if connect {
            // Check the binary before any client config is written (macOS
            // `HoloDiscMCPInstaller.connect` parity), so no client gets a command
            // that cannot start. Disconnecting never needs the binary.
            let binary = self.resolved_binary_path();
            Self::check_binary(&binary)?;
            let cmd = binary.display().to_string();
            let args: Vec<String> = if read_only {
                vec!["--read-only".to_string()]
            } else {
                Vec::new()
            };
            if target == McpClientTarget::Codex {
                upsert_codex_toml(&config_path, &cmd, &args)?;
            } else {
                upsert_json_config(&config_path, &cmd, &args)?;
            }
        } else if config_path.exists() {
            if target == McpClientTarget::Codex {
                remove_codex_toml(&config_path)?;
            } else {
                remove_json_config(&config_path)?;
            }
        }
        Ok(self.client_status(target))
    }

    pub fn config_snippet(&self, read_only: bool) -> Result<McpConfigSnippet, String> {
        let binary = self.resolved_binary_path();
        Self::check_binary(&binary)?;
        let cmd = binary.display().to_string();
        let args: Vec<&str> = if read_only { vec!["--read-only"] } else { vec![] };
        let snippet_val = json!({
            "mcpServers": {
                MCP_SERVER_NAME: {
                    "command": cmd,
                    "args": args
                }
            }
        });
        let json_snippet =
            serde_json::to_string_pretty(&snippet_val).unwrap_or_else(|_| "{}".to_string());
        let tail = if read_only { " --read-only" } else { "" };
        let quoted = if cmd
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, '_' | '.' | '/' | ':' | '-' | '\\'))
        {
            cmd.clone()
        } else {
            format!("\"{}\"", cmd.replace('"', "\\\""))
        };
        let claude_code_command = format!(
            "claude mcp add --transport stdio --scope user {MCP_SERVER_NAME} -- {quoted}{tail}"
        );
        let entry_json = json!({ "command": cmd, "args": args }).to_string();
        let entry_b64 = base64_encode(entry_json.as_bytes());
        let cursor_deep_link = format!(
            "cursor://anysphere.cursor-deeplink/mcp/install?name={MCP_SERVER_NAME}&config={}",
            percent_encode_query(&entry_b64)
        );
        Ok(McpConfigSnippet {
            binary_path: cmd,
            json_snippet,
            claude_code_command,
            cursor_deep_link,
        })
    }

    fn is_connected(&self, target: McpClientTarget, config_path: &Path) -> bool {
        let Ok(raw) = fs::read_to_string(config_path) else {
            return false;
        };
        if target == McpClientTarget::Codex {
            return raw
                .lines()
                .any(|l| strip_toml_comment(l).trim() == format!("[mcp_servers.{MCP_SERVER_NAME}]"));
        }
        let Ok(Value::Object(root)) = serde_json::from_str::<Value>(&raw) else {
            return false;
        };
        root.get("mcpServers")
            .and_then(|v| v.as_object())
            .is_some_and(|servers| servers.contains_key(MCP_SERVER_NAME))
    }
}

fn percent_encode_query(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for b in s.bytes() {
        if b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b'.' | b'~') {
            out.push(b as char);
        } else {
            out.push_str(&format!("%{b:02X}"));
        }
    }
    out
}

fn upsert_json_config(path: &Path, command: &str, args: &[String]) -> Result<(), String> {
    let mut root: Map<String, Value> = if path.exists() {
        let raw = fs::read_to_string(path)
            .map_err(|e| format!("Could not read '{}': {e}", path.display()))?;
        if raw.trim().is_empty() {
            Map::new()
        } else {
            match serde_json::from_str::<Value>(&raw) {
                Ok(Value::Object(m)) => m,
                Ok(_) => {
                    return Err(format!(
                        "Existing config '{}' root is not a JSON object",
                        path.display()
                    ))
                }
                Err(e) => {
                    return Err(format!(
                        "Existing config '{}' is not valid JSON: {e}",
                        path.display()
                    ))
                }
            }
        }
    } else {
        Map::new()
    };

    let servers = root
        .entry("mcpServers".to_string())
        .or_insert_with(|| Value::Object(Map::new()));
    let Some(servers_map) = servers.as_object_mut() else {
        return Err("Existing mcpServers field is not a JSON object".to_string());
    };
    servers_map.insert(
        MCP_SERVER_NAME.to_string(),
        json!({
            "command": command,
            "args": args
        }),
    );

    let encoded = serde_json::to_string_pretty(&Value::Object(root))
        .map_err(|e| format!("Failed encoding JSON config: {e}"))?;
    atomic_write_file(path, format!("{encoded}\n").as_bytes())
}

fn remove_json_config(path: &Path) -> Result<(), String> {
    let raw = fs::read_to_string(path)
        .map_err(|e| format!("Could not read '{}': {e}", path.display()))?;
    if raw.trim().is_empty() {
        return Ok(());
    }
    let Ok(Value::Object(mut root)) = serde_json::from_str::<Value>(&raw) else {
        return Ok(());
    };
    if let Some(servers) = root.get_mut("mcpServers").and_then(|v| v.as_object_mut()) {
        if servers.remove(MCP_SERVER_NAME).is_none() {
            return Ok(());
        }
    } else {
        return Ok(());
    }
    let encoded = serde_json::to_string_pretty(&Value::Object(root))
        .map_err(|e| format!("Failed encoding JSON config: {e}"))?;
    atomic_write_file(path, format!("{encoded}\n").as_bytes())
}

fn strip_toml_comment(line: &str) -> &str {
    let mut in_double = false;
    let mut in_single = false;
    let mut escaped = false;
    for (idx, ch) in line.char_indices() {
        if escaped {
            escaped = false;
            continue;
        }
        if ch == '\\' && in_double {
            escaped = true;
            continue;
        }
        if ch == '"' && !in_single {
            in_double = !in_double;
        } else if ch == '\'' && !in_double {
            in_single = !in_single;
        } else if ch == '#' && !in_double && !in_single {
            return &line[..idx];
        }
    }
    line
}

fn strip_toml_section(section_name: &str, text: &str) -> String {
    let header = format!("[{section_name}]");
    let prefix = format!("[{section_name}.");
    let mut out = Vec::new();
    let mut skipping = false;
    for line in text.lines() {
        let trimmed = strip_toml_comment(line).trim();
        if trimmed.starts_with('[') && trimmed.ends_with(']') {
            if trimmed == header || trimmed.starts_with(&prefix) {
                skipping = true;
                continue;
            } else {
                skipping = false;
            }
        }
        if !skipping {
            out.push(line);
        }
    }
    out.join("\n")
}

fn toml_escape(val: &str) -> String {
    val.replace('\\', "\\\\").replace('"', "\\\"")
}

fn upsert_codex_toml(path: &Path, command: &str, args: &[String]) -> Result<(), String> {
    let existing = if path.exists() {
        fs::read_to_string(path)
            .map_err(|e| format!("Could not read '{}': {e}", path.display()))?
    } else {
        String::new()
    };
    let stripped = strip_toml_section(&format!("mcp_servers.{MCP_SERVER_NAME}"), &existing);
    let args_list = args
        .iter()
        .map(|a| format!("\"{}\"", toml_escape(a)))
        .collect::<Vec<_>>()
        .join(", ");
    let section = format!(
        "[mcp_servers.{MCP_SERVER_NAME}]\ncommand = \"{}\"\nargs = [{args_list}]\n",
        toml_escape(command)
    );
    let trimmed = stripped.trim();
    let updated = if trimmed.is_empty() {
        section
    } else {
        format!("{trimmed}\n\n{section}")
    };
    atomic_write_file(path, updated.as_bytes())
}

fn remove_codex_toml(path: &Path) -> Result<(), String> {
    let existing = fs::read_to_string(path)
        .map_err(|e| format!("Could not read '{}': {e}", path.display()))?;
    let stripped = strip_toml_section(&format!("mcp_servers.{MCP_SERVER_NAME}"), &existing);
    let trimmed = stripped.trim();
    let updated = if trimmed.is_empty() {
        String::new()
    } else {
        format!("{trimmed}\n")
    };
    atomic_write_file(path, updated.as_bytes())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::{SystemTime, UNIX_EPOCH};

    #[test]
    fn group_rotates_the_whole_member_array_in_preview() {
        let group = "26f377fd-9921-49f4-a763-b7cf8b006be4";
        let project: HoloDiscProject = serde_json::from_value(json!({
            "title": "Array",
            "layers": [
                {"id":"a", "kind":"shape", "name":"A", "radiusMm":32.5, "angleDeg":350.5,
                 "scale":3, "groupId":group, "groupRepeatCount":3, "groupSpacing":0.5,
                 "repeatCount":2, "symmetrySpacing":0.5},
                {"id":"b", "kind":"shape", "name":"B", "radiusMm":49.5, "angleDeg":20.5,
                 "scale":3, "groupId":group, "groupRepeatCount":3, "groupSpacing":0.5}
            ]
        })).unwrap();
        let field = compose_field_u8(&project, 2, 360);
        for angle in [350, 50, 110, 80, 140, 200] {
            assert_eq!(field[angle], 255);
        }
        for angle in [20, 80, 140] {
            assert_eq!(field[360 + angle], 255);
        }
        assert_eq!(field[170], 0);
        assert_eq!(field[360 + 200], 0);
    }

    #[test]
    fn span_counts_match_desktop_and_mac_studio() {
        let mut project = make_template_project("CD Calibration", "cdrw_calibration_spoke");
        for (format, quick, half, full) in [
            ("cdr700", crate::cd_channel::clusters_to_radius(32.0),
                crate::cd_channel::clusters_to_radius(45.0), crate::cd_channel::SECTORS_PER_DISC / 32),
            ("dvdr47", 9_000, 34_000, 71_722),
            ("bdr25", 56_000, 190_928, 381_856),
        ] {
            project.disc_format = format.into();
            for (span, expected) in [
                ("lab", 64), ("track", 2_048), ("band", 1_024), ("ring", quick),
                ("quickRing", quick), ("halfDisc", half), ("full", full), ("autoFit", full),
            ] {
                project.disc_span = span.into();
                assert_eq!(clusters_for_project(&project), expected, "{format} {span}");
            }
        }
    }

    #[test]
    fn only_exact_cd_calibration_geometry_can_reach_an_output() {
        let dir = tempfile::tempdir().unwrap();
        let mut target = make_template_project("CD", "cdrw_calibration_spoke");
        target.spiral_shear_trim_deg = -10.0;
        let json_path = dir.path().join("inline.json");
        let package = dir.path().join("CD.holodisc");
        for path in [&json_path, &package] {
            save_project_atomic(path, &target, None).unwrap();
            let (_, reader) = calibration_output(path).unwrap();
            assert_eq!(reader.total_bytes(), clusters_for_project(&target) * 65536);
        }
        let original = fs::read(package.join("project.json")).unwrap();
        let raw: Value = serde_json::from_slice(&original).unwrap();
        for (pointer, replacement) in [
            ("/discSpan", json!("full")),
            ("/discFormat", json!("bdr25")),
            ("/mediaPreset", json!("cmcmagBA5")),
            ("/layers/0/repeatCount", json!(1)),
            ("/layers/0/isVisible", json!(false)),
            ("/layers/0/mesh", json!("../other.hdm1")),
            ("/spiralShearTrimDeg", json!(61)),
        ] {
            let mut changed = raw.clone();
            *changed.pointer_mut(pointer).unwrap() = replacement;
            fs::write(package.join("project.json"), changed.to_string()).unwrap();
            assert!(calibration_output(&package).is_err(), "{pointer}");
        }
        let mut edited = raw.clone();
        edited["layers"][0]["unrecognizedArtwork"] = json!(true);
        fs::write(package.join("project.json"), edited.to_string()).unwrap();
        assert!(calibration_output(&package).is_err());
        let mut extra = raw.clone();
        extra["layers"].as_array_mut().unwrap().push(raw["layers"][0].clone());
        fs::write(package.join("project.json"), extra.to_string()).unwrap();
        assert!(calibration_output(&package).is_err());
        fs::write(package.join("project.json"), original).unwrap();
        let asset = package.join(raw["layers"][0]["mesh"].as_str().unwrap());
        let mut mesh = fs::read(&asset).unwrap();
        let last = mesh.len() - 1;
        mesh[last] ^= 1;
        fs::write(&asset, mesh).unwrap();
        assert!(calibration_output(&package).is_err());
        fs::remove_file(asset).unwrap();
        assert!(calibration_output(&package).is_err());
    }

    #[test]
    fn refused_artwork_never_touches_an_existing_iso_or_selects_a_drive() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("project.json");
        let iso = dir.path().join("existing.iso");
        fs::write(&iso, b"saved image").unwrap();
        let server = McpServer::new(McpConfig {
            projects_dir: dir.path().to_owned(), read_only: false, allow_physical_burn: true,
        });
        for template in ["starter", "rotating_3d", "calibration", "cdrw_calibration_spoke"] {
            let mut project = make_template_project("Art", template);
            project.disc_span = "lab".into();
            save_project_atomic(&path, &project, None).unwrap();
            let args = json!({
                "project_path": path, "output_iso_path": iso, "overwrite": true,
                "dry_run": false, "confirm_physical_burn": true, "drive_id": "missing-device"
            });
            let args = args.as_object().unwrap();
            assert_eq!(server.handle_export_iso(args).unwrap_err(), ARTWORK_REQUIRES_STUDIO);
            assert_eq!(server.handle_burn_disc(args).unwrap_err(), ARTWORK_REQUIRES_STUDIO);
            assert_eq!(fs::read(&iso).unwrap(), b"saved image");
        }
    }

    #[test]
    fn physical_writer_selection_rejects_virtual_unknown_or_ambiguous_targets() {
        use crate::transport::OpticalDrive;
        let writer = |id: &str| OpticalDrive {
            id: id.into(), is_virtual: false, virtual_profile: None, ..OpticalDrive::virtual_cd()
        };
        let drives = vec![OpticalDrive::virtual_cd(), writer("one"), writer("two")];
        for id in [None, Some("missing"), Some("virtual://cdr700")] {
            assert!(select_writer(drives.clone(), id).is_err());
        }
        assert_eq!(select_writer(drives, Some("two")).unwrap(), "two");
        assert_eq!(select_writer(vec![writer("one")], None).unwrap(), "one");
    }

    #[test]
    fn calibration_templates_generate_distinct_layer_uuids() {
        for template in ["cdrw_calibration_spoke", "calibration"] {
            let first = make_template_project("Calibration", template);
            let second = make_template_project("Calibration", template);
            let first_id = uuid::Uuid::parse_str(&first.layers[0].id).unwrap();
            let second_id = uuid::Uuid::parse_str(&second.layers[0].id).unwrap();
            assert_eq!(first_id.get_version_num(), 4);
            assert_eq!(second_id.get_version_num(), 4);
            assert_ne!(first_id, second_id);
        }
    }

    #[test]
    fn calibration_preview_keeps_all_twelve_spokes_on_every_row() {
        let project = make_template_project("CD Calibration", "cdrw_calibration_spoke");
        for fallback_grid in [(64, 256), (32, 128)] {
            let (radial, angular) = field_dimensions(&project, fallback_grid);
            let field = compose_field_u8(&project, radial, angular);
            let mut rows_in_band = 0;
            for (ri, row) in field.chunks_exact(angular).enumerate() {
                let radius = 24.0 + (ri as f64 + 0.5) * 34.0 / radial as f64;
                let spokes = row.iter().enumerate().filter(|&(ai, value)| {
                    *value != 0 && row[(ai + row.len() - 1) % row.len()] == 0
                }).count();
                if (35.0..45.0).contains(&radius) {
                    rows_in_band += 1;
                    assert_eq!(spokes, 12, "radius {radius} mm with {fallback_grid:?} fallback");
                } else {
                    assert_eq!(spokes, 0, "radius {radius} mm");
                }
            }
            assert_eq!(rows_in_band, 20);
        }
    }

    fn unique_temp_dir(label: &str) -> PathBuf {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!(
            "holodisc-mcp-{label}-{}-{nanos}",
            std::process::id()
        ));
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    /// Writes a stand-in `holodisc-mcp` that `is_executable_file` accepts (mode 0755 on Unix).
    fn write_fake_mcp_binary(path: &Path) {
        fs::write(path, b"#!/bin/sh\n").unwrap();
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            fs::set_permissions(path, fs::Permissions::from_mode(0o755)).unwrap();
        }
    }

    #[test]
    fn shape_edits_use_valid_ids_and_fail_atomically_for_unknown_shapes() {
        let root = tempfile::tempdir().unwrap();
        let path = root.path().join("Project.holodisc");
        let server = McpServer::new(McpConfig {
            projects_dir: root.path().to_owned(), read_only: false, allow_physical_burn: false,
        });
        let project = make_template_project("Test", "starter");
        save_project_atomic(&path, &project, None).unwrap();
        let edit = |operations: Value| server.handle_edit_project(json!({
            "project_path": path, "plan": {"operations": operations}
        }).as_object().unwrap());
        let before = fs::read(path.join("project.json")).unwrap();
        assert!(edit(json!([{"op":"clearLayers"}, {"op":"addShape","shape":"hexagon"}])).is_err());
        assert_eq!(fs::read(path.join("project.json")).unwrap(), before);
        edit(json!([{"op":"removeLayer","id":"layer-1"}, {"op":"addShape","shape":"cube"},
                    {"op":"addCurvedText","text":"Orbit"}, {"op":"duplicateLayer","id":"layer-2"}])).unwrap();
        let layers = load_project(&path).unwrap().layers;
        assert_eq!(layers.len(), 4);
        assert_eq!(layers[0].id, "layer-2");
        assert_eq!(layers[1].model_id.as_deref(), Some("cube"));
        for l in &layers[1..] {
            uuid::Uuid::parse_str(&l.id).unwrap();
        }
    }

    #[test]
    fn manifest_and_package_edits_keep_mesh_pixels_and_frames_and_detach_only_deleted_targets() {
        let root = tempfile::tempdir().unwrap();
        let path = root.path().join("Sequence.holodisc");
        let manifest = path.join("project.json");
        let server = McpServer::new(McpConfig {
            projects_dir: root.path().to_owned(), read_only: false, allow_physical_burn: false,
        });
        let first = base64_encode(b"HDB1\x01\0\0\0\x01\0\0\0\x55\xff");
        let second = base64_encode(b"HDB1\x01\0\0\0\x01\0\0\0\xff\xff");
        let obj = "v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3";
        let project: HoloDiscProject = serde_json::from_value(json!({
            "title":"Book",
            "layers":[
                {"id":"p","name":"Photo","kind":"design2D","bitmapData":first,
                 "relief":{"threshold":0.2,"invert":false,"reliefHeight":0.3,
                           "baseThickness":0.1,"resolution":100,"softness":0.1}},
                {"id":"m","name":"Triangle","kind":"model3D","objText":obj,
                 "image3DMode":"photoDepth","cutoutBackend":"nativeAlpha",
                 "extrudeThickness":0.32,"extrudeBevel":0.06,"cutoutDataUrl":"data:image/png;base64,ABCD"}],
            "animation":{"mode":"tiltFlipbook","frameCount":2,
                "flipbook":{"name":"Orbit","layerID":"p","frameData":[first,second]}}
        })).unwrap();
        save_project_atomic(&path, &project, None).unwrap();
        let edit = |target: &Path, op: Value| server.handle_edit_project(json!({
            "project_path": target, "plan": {"operations":[op]}
        }).as_object().unwrap()).unwrap();
        for (target, title) in [(&path, "First"), (&manifest, "Second")] {
            edit(target, json!({"op":"setProject","title":title}));
            let saved: Value = serde_json::from_slice(&fs::read(&manifest).unwrap()).unwrap();
            let read = |key: &Value| fs::read(path.join(key.as_str().unwrap())).unwrap();
            assert_eq!(saved["title"], title);
            assert_eq!(read(&saved["layers"][1]["mesh"]), crate::project::encode_obj_to_hdm1(obj).unwrap());
            assert_eq!(saved["layers"][1]["image3DMode"], "photoDepth");
            assert_eq!(saved["layers"][1]["extrudeThickness"], 0.32);
            assert_eq!(saved["layers"][1]["extrudeBevel"], 0.06);
            assert_eq!(saved["layers"][1]["cutoutBackend"], "nativeAlpha");
            assert_eq!(saved["layers"][1]["cutoutDataUrl"], "data:image/png;base64,ABCD");
            assert_eq!(base64_encode(&read(&saved["layers"][0]["bitmap"])), first);
            let frames = &saved["animation"]["flipbook"]["frames"];
            assert_eq!(base64_encode(&read(&frames[0])), first);
            assert_eq!(base64_encode(&read(&frames[1])), second);
        }
        edit(&manifest, json!({"op":"removeLayer","id":"m"}));
        assert!(load_project(&path).unwrap().animation.is_some());
        for op in [json!({"op":"removeLayer","id":"p"}), json!({"op":"clearLayers"})] {
            save_project_atomic(&path, &project, None).unwrap();
            edit(&manifest, op);
            assert!(load_project(&path).unwrap().animation.is_none());
            assert!(!path.join("assets/flipbook-0.bin").exists());
        }
    }

    #[test]
    fn mcp_jsonrpc_dispatches_all_8_tools_and_enforces_read_only() {
        let root = unique_temp_dir("dispatch");
        let projects_dir = root.join("Projects");
        let server = McpServer::new(McpConfig {
            read_only: false,
            allow_physical_burn: false,
            projects_dir: projects_dir.clone(),
        });

        // Initialize
        let init_resp: Value = serde_json::from_str(
            &server
                .handle_line(r#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#)
                .unwrap(),
        )
        .unwrap();
        assert_eq!(init_resp["result"]["protocolVersion"], "2025-06-18");

        // Notification returns None
        assert!(server
            .handle_line(r#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
            .is_none());

        // tools/list returns all 8 tools in read-write mode
        let list_resp: Value = serde_json::from_str(
            &server
                .handle_line(r#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#)
                .unwrap(),
        )
        .unwrap();
        let tool_names: Vec<&str> = list_resp["result"]["tools"]
            .as_array()
            .unwrap()
            .iter()
            .map(|t| t["name"].as_str().unwrap())
            .collect();
        assert_eq!(
            tool_names,
            vec![
                "list_projects",
                "inspect_project",
                "render_preview",
                "list_drives",
                "create_project",
                "edit_project",
                "export_iso",
                "burn_disc"
            ]
        );

        // create_project
        let create_resp: Value = serde_json::from_str(
            &server
                .handle_line(r#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"create_project","arguments":{"title":"Solar Ring","template":"starter"}}}"#)
                .unwrap(),
        )
        .unwrap();
        assert_eq!(create_resp["result"]["isError"], false);

        // list_projects + inspect_project
        let lp_resp: Value = serde_json::from_str(
            &server
                .handle_line(r#"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"list_projects","arguments":{}}}"#)
                .unwrap(),
        )
        .unwrap();
        assert_eq!(lp_resp["result"]["structuredContent"]["count"], 1);

        // edit_project
        let edit_resp: Value = serde_json::from_str(
            &server
                .handle_line(r#"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"edit_project","arguments":{"project_path":"Solar Ring","plan":{"summary":"Set lab span and add shape","operations":[{"op":"setProject","discSpan":"lab"},{"op":"addShape","shape":"cube","radiusMm":38.0}]}}}}"#)
                .unwrap(),
        )
        .unwrap();
        assert_eq!(edit_resp["result"]["isError"], false);
        assert_eq!(edit_resp["result"]["structuredContent"]["layerCount"], 3);

        // render_preview produces valid PNGs
        let preview_resp: Value = serde_json::from_str(
            &server
                .handle_line(r#"{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"render_preview","arguments":{"project_path":"Solar Ring","panel_size":64}}}"#)
                .unwrap(),
        )
        .unwrap();
        assert_eq!(preview_resp["result"]["isError"], false);
        let opt_b64 = preview_resp["result"]["content"][1]["data"].as_str().unwrap();
        let png_bytes = crate::project::base64_decode(opt_b64).unwrap();
        assert_eq!(&png_bytes[..8], b"\x89PNG\r\n\x1a\n");

        assert_eq!(preview_resp["result"]["structuredContent"]["artworkRendered"], false);
        assert_eq!(preview_resp["result"]["structuredContent"]["approximate"], true);

        // A placement preview cannot silently become the user's artwork.
        let iso_out = root.join("solar.iso");
        let export_req = json!({
            "jsonrpc": "2.0",
            "id": 7,
            "method": "tools/call",
            "params": {
                "name": "export_iso",
                "arguments": {
                    "project_path": "Solar Ring",
                    "output_iso_path": iso_out.display().to_string()
                }
            }
        });
        let export_resp: Value =
            serde_json::from_str(&server.handle_line(&export_req.to_string()).unwrap()).unwrap();
        assert_eq!(export_resp["result"]["isError"], true);
        assert!(!iso_out.exists());

        // burn_disc virtual dry-run succeeds; physical burn blocked without flag
        let dry_resp: Value = serde_json::from_str(
            &server
                .handle_line(r#"{"jsonrpc":"2.0","id":8,"method":"tools/call","params":{"name":"burn_disc","arguments":{"project_path":"Solar Ring","dry_run":true}}}"#)
                .unwrap(),
        )
        .unwrap();
        assert_eq!(dry_resp["result"]["isError"], false);
        assert_eq!(dry_resp["result"]["structuredContent"]["artworkRendered"], false);
        assert_eq!(dry_resp["result"]["structuredContent"]["notice"], VIRTUAL_NOTICE);
        assert_eq!(dry_resp["result"]["structuredContent"]["ejected"], false);
        assert_eq!(dry_resp["result"]["structuredContent"]["ejectWarning"], "");

        let phys_resp: Value = serde_json::from_str(
            &server
                .handle_line(r#"{"jsonrpc":"2.0","id":9,"method":"tools/call","params":{"name":"burn_disc","arguments":{"project_path":"Solar Ring","dry_run":false,"confirm_physical_burn":true}}}"#)
                .unwrap(),
        )
        .unwrap();
        assert_eq!(phys_resp["result"]["isError"], true);

        // Read-only server exposes only 4 tools and rejects mutating calls
        let ro = McpServer::new(McpConfig {
            read_only: true,
            allow_physical_burn: false,
            projects_dir,
        });
        let ro_list: Value = serde_json::from_str(
            &ro.handle_line(r#"{"jsonrpc":"2.0","id":10,"method":"tools/list"}"#)
                .unwrap(),
        )
        .unwrap();
        assert_eq!(ro_list["result"]["tools"].as_array().unwrap().len(), 4);

        let ro_create: Value = serde_json::from_str(
            &ro.handle_line(r#"{"jsonrpc":"2.0","id":11,"method":"tools/call","params":{"name":"create_project","arguments":{"title":"Blocked"}}}"#)
                .unwrap(),
        )
        .unwrap();
        assert_eq!(ro_create["result"]["isError"], true);

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn mcp_installer_upserts_and_removes_json_and_codex_toml() {
        let home = unique_temp_dir("installer");
        let fake_bin = home.join("holodisc-mcp");
        write_fake_mcp_binary(&fake_bin);

        let installer = McpInstaller {
            home_dir: home.clone(),
            binary_override: Some(fake_bin.clone()),
        };

        // Pre-seed Claude Code JSON with an existing server to verify non-destructive upsert
        fs::write(
            home.join(".claude.json"),
            r#"{"theme":"dark","mcpServers":{"other":{"command":"/usr/bin/other","args":[]}}}"#,
        )
        .unwrap();

        let st = installer
            .install_client(McpClientTarget::ClaudeCode, true, false)
            .unwrap();
        assert!(st.is_connected);
        let parsed: Value =
            serde_json::from_str(&fs::read_to_string(home.join(".claude.json")).unwrap()).unwrap();
        assert_eq!(parsed["theme"], "dark");
        assert!(parsed["mcpServers"]["other"].is_object());
        assert_eq!(
            parsed["mcpServers"]["holodisc"]["command"],
            fake_bin.display().to_string()
        );

        let st_off = installer
            .install_client(McpClientTarget::ClaudeCode, false, false)
            .unwrap();
        assert!(!st_off.is_connected);

        // Codex TOML upsert preserves other sections
        fs::create_dir_all(home.join(".codex")).unwrap();
        fs::write(
            home.join(".codex/config.toml"),
            "model = \"o3\"\n\n[mcp_servers.other]\ncommand = \"other\"\n",
        )
        .unwrap();
        let codex_on = installer
            .install_client(McpClientTarget::Codex, true, true)
            .unwrap();
        assert!(codex_on.is_connected);
        let toml_text = fs::read_to_string(home.join(".codex/config.toml")).unwrap();
        assert!(toml_text.contains("[mcp_servers.other]"));
        assert!(toml_text.contains("[mcp_servers.holodisc]"));
        assert!(toml_text.contains("--read-only"));

        let codex_off = installer
            .install_client(McpClientTarget::Codex, false, false)
            .unwrap();
        assert!(!codex_off.is_connected);
        let toml_after = fs::read_to_string(home.join(".codex/config.toml")).unwrap();
        assert!(toml_after.contains("[mcp_servers.other]"));
        assert!(!toml_after.contains("[mcp_servers.holodisc]"));

        let _ = fs::remove_dir_all(&home);
    }

    #[test]
    fn mcp_installer_refuses_to_connect_without_an_executable_binary() {
        let home = unique_temp_dir("installer-no-bin");
        let bin = home.join("holodisc-mcp");
        let installer = McpInstaller {
            home_dir: home.clone(),
            binary_override: Some(bin.clone()),
        };

        // Missing binary: clear error, and no client config is written.
        assert!(!installer.is_binary_available());
        assert!(!installer.status_report().binary_available);
        assert!(installer.status_report().setup_error.is_some());
        assert!(installer.config_snippet(true).is_err());
        let err = installer
            .install_client(McpClientTarget::ClaudeCode, true, false)
            .unwrap_err();
        assert!(err.contains("holodisc-mcp"), "{err}");
        assert!(!home.join(".claude.json").exists());
        assert!(installer
            .install_client(McpClientTarget::Codex, true, true)
            .is_err());
        assert!(!home.join(".codex").exists());

        // A file without an execute bit cannot start on Unix.
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            fs::write(&bin, b"#!/bin/sh\n").unwrap();
            fs::set_permissions(&bin, fs::Permissions::from_mode(0o644)).unwrap();
            assert!(!installer.is_binary_available());
            assert!(installer
                .install_client(McpClientTarget::Cursor, true, false)
                .is_err());
            assert!(!home.join(".cursor").exists());
        }

        // With a runnable binary, connect works. Disconnect never needs the binary.
        write_fake_mcp_binary(&bin);
        assert!(installer.is_binary_available());
        assert!(installer.status_report().binary_available);
        assert!(installer.status_report().setup_error.is_none());
        assert!(installer.config_snippet(true).unwrap().json_snippet.contains("--read-only"));
        let on = installer
            .install_client(McpClientTarget::ClaudeCode, true, false)
            .unwrap();
        assert!(on.is_connected);
        fs::remove_file(&bin).unwrap();
        let off = installer
            .install_client(McpClientTarget::ClaudeCode, false, false)
            .unwrap();
        assert!(!off.is_connected);

        let _ = fs::remove_dir_all(&home);
    }

    #[test]
    fn claude_desktop_linux_config_honors_absolute_xdg_config_home() {
        let home = std::env::temp_dir().join("holodisc-xdg-home");
        let xdg = std::env::temp_dir().join("holodisc-xdg-config");
        let fallback = home
            .join(".config")
            .join("Claude")
            .join("claude_desktop_config.json");

        assert_eq!(xdg_config_home_dir(&home, Some(xdg.as_os_str())), xdg);
        assert_eq!(xdg_config_home_dir(&home, None), home.join(".config"));
        assert_eq!(
            claude_desktop_linux_config_path(&home, Some(xdg.as_os_str())),
            xdg.join("Claude").join("claude_desktop_config.json")
        );
        assert_eq!(claude_desktop_linux_config_path(&home, None), fallback);
        // The XDG spec says empty or relative values are invalid and must be ignored.
        assert_eq!(
            claude_desktop_linux_config_path(&home, Some(OsStr::new(""))),
            fallback
        );
        assert_eq!(
            claude_desktop_linux_config_path(&home, Some(OsStr::new("relative/config"))),
            fallback
        );

        // The Linux client path uses the same helper with the live environment.
        #[cfg(all(not(windows), not(target_os = "macos")))]
        assert_eq!(
            McpClientTarget::ClaudeDesktop.config_path(&home),
            claude_desktop_linux_config_path(
                &home,
                std::env::var_os("XDG_CONFIG_HOME").as_deref()
            )
        );
    }

    #[test]
    fn appimage_mount_binaries_are_never_used_for_client_configs() {
        let mount = std::env::temp_dir().join(".mount_HoloDiAbC123");
        let inside = mount.join("usr").join("bin").join("holodisc-mcp");
        let installed = std::env::temp_dir()
            .join("usr")
            .join("bin")
            .join("holodisc-mcp");
        let appimage = OsStr::new("HoloDisc_2.1.0_amd64.AppImage");
        let appdir = Some(mount.as_os_str());

        assert!(is_in_running_appimage_mount(&inside, Some(appimage), appdir));
        assert!(!is_in_running_appimage_mount(&installed, Some(appimage), appdir));
        // Not running from an AppImage: $APPIMAGE unset or empty.
        assert!(!is_in_running_appimage_mount(&inside, None, appdir));
        assert!(!is_in_running_appimage_mount(&inside, Some(OsStr::new("")), appdir));
        // An unset or empty $APPDIR never matches everything.
        assert!(!is_in_running_appimage_mount(&inside, Some(appimage), None));
        assert!(!is_in_running_appimage_mount(
            &inside,
            Some(appimage),
            Some(OsStr::new(""))
        ));
    }
}
