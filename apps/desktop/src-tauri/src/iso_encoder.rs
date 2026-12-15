//! Native on-the-fly optical ISO-9660 + Joliet + scrambler-inverse stream encoder for
//! BD-R (ISO/IEC 30190 §13.4 via `CHoloDiscFast` LDC-interleaved CW spiral) and
//! DVD-R (ECMA-267 §13.3) and CD-R/RW Mode 1 (ECMA-130).
//!
//! Streams 64 KiB clusters directly into `BurnSession::burn_iso_reader` (or an `.iso`
//! export file) in constant RAM — including multi-GB Hybrid Mixtape files streamed
//! directly from disk without loading them into WebView memory.

use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};
use std::f64::consts::PI;
use std::fs::File;
use std::io::{self, Read, Seek, SeekFrom};
use std::path::PathBuf;

use crate::fast_optical::{
    BluRayMediaPreset, BluRaySpiralGeometry, PreparedOpticalPlan, DEFAULT_TRELLIS_DARK_PERIOD_UM,
    HD_CELL_ANIM, HD_CELL_CONST_BYTE, HD_CELL_CONST_MULTI, HD_CELL_DARK, HD_CELL_DITHER_MULTI,
    HD_CELL_DITHER_SINGLE,
};
use crate::mmc::{BYTES_PER_SECTOR, PAYLOAD_BYTES_PER_CLUSTER, SECTORS_PER_CLUSTER};

const BD_FIRST_LAYER0_PSN: u32 = 0x0010_0000;
const BD_BATCH_CLUSTERS: usize = 32;
const DVD_FIRST_LAYER0_PSN: u32 = 0x03_0000;
const DVD_INNER_RADIUS_MM: f64 = 24.0;
const DVD_TRACK_PITCH_MM: f64 = 0.000_74;
const DVD_CHANNEL_BITS_PER_ECC_BLOCK: f64 = 619_008.0;
const DVD_CHANNEL_BIT_LENGTH_MM: f64 = 133.333_333_333_333_34e-6;
const DVD_SECTOR_LENGTH_MM: f64 =
    (DVD_CHANNEL_BITS_PER_ECC_BLOCK * DVD_CHANNEL_BIT_LENGTH_MM) / 16.0;

const DVD_CHUNK_BYTES: usize = 128;
const DVD_CARRIER_LADDER: [u8; 6] = [0x00, 0x01, 0x11, 0x33, 0x55, 0xAA];

/// Largest single ISO-9660 extent: 4 GiB − 2 KiB (sector-aligned).
const ISO_MAX_EXTENT_BYTES: u64 = 0xFFFF_F800;
const ISO_MAX_HOLO_FILE_SECTORS: u64 = 65_535 * (SECTORS_PER_CLUSTER as u64);

/// ECMA-267 §13.3 Table 3 15-bit LFSR preset seeds.
const DVD_SCRAMBLER_PRESETS: [u16; 16] = [
    0x0001, 0x5500, 0x0002, 0x2a00, 0x0004, 0x5400, 0x0008, 0x2800, 0x0010, 0x5000, 0x0020,
    0x2001, 0x0040, 0x4002, 0x0080, 0x0005,
];

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MixtapeDiskFile {
    pub path: String,
    pub iso_name: String,
    pub size_bytes: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HologramStreamSpec {
    /// `"bdr"`, `"dvdr"` or `"cdr700"`.
    pub format: String,
    pub total_clusters: u64,
    pub radial_bins: usize,
    pub angular_bins: usize,
    pub r_min_mm: f64,
    pub r_max_mm: f64,
    pub r_cov0_mm: f64,
    pub r_cov1_mm: f64,
    #[serde(default)]
    pub uses_direct_physical_radius: bool,
    #[serde(default)]
    pub cd_calibration: crate::cd_channel::CdCalibration,
    #[serde(default)]
    pub carrier_bytes: Vec<u8>,
    #[serde(default)]
    pub filler_bytes: Vec<u8>,
    /// Row-major `radial_bins * angular_bins` brightness quantized to `0..=255`.
    #[serde(default)]
    pub field_u8: Vec<u8>,
    /// Pre-built 64 KiB cluster 0 containing ISO-9660 volume descriptors, or empty
    /// to let the native encoder synthesize ISO-9660 + Joliet metadata automatically.
    #[serde(default)]
    pub metadata_cluster0: Vec<u8>,

    // ---- macOS-parity multi-carrier / stereoParallax3D / sculpted3D / tiltAnimation LUTs ----
    #[serde(default)]
    pub cell_kind: Option<Vec<u8>>,
    #[serde(default)]
    pub cell_byte: Option<Vec<u8>>,
    #[serde(default)]
    pub cell_step: Option<Vec<u32>>,
    #[serde(default)]
    pub cell_carrier_offset: Option<Vec<u32>>,
    #[serde(default)]
    pub cell_carrier_len: Option<Vec<u16>>,
    #[serde(default)]
    pub carrier_pool: Option<Vec<u8>>,

    #[serde(default)]
    pub anim_carrier_count: Option<usize>,
    #[serde(default)]
    pub anim_pattern_count: Option<usize>,
    #[serde(default)]
    pub anim_pattern_index: Option<Vec<u16>>,
    #[serde(default)]
    pub anim_pattern_weights: Option<Vec<f32>>,
    #[serde(default)]
    pub anim_carrier_offsets: Option<Vec<u32>>,
    #[serde(default)]
    pub anim_carrier_lens: Option<Vec<u16>>,
    #[serde(default)]
    pub anim_carrier_pool: Option<Vec<u8>>,
    #[serde(default)]
    pub anim_carrier_periods_um: Option<Vec<f64>>,

    #[serde(default)]
    pub use_viterbi_trellis: Option<bool>,
    #[serde(default)]
    pub stereo_cosine_warp: Option<bool>,
    #[serde(default)]
    pub stereo_sector_count: Option<i32>,
    #[serde(default)]
    pub stereo_sector_center_rad: Option<f64>,
    #[serde(default)]
    pub trellis_dark_period_um: Option<f64>,
    #[serde(default)]
    pub trellis_block_group: Option<i32>,
    #[serde(default)]
    pub stereo_max_base_period_um: Option<f64>,

    #[serde(default)]
    pub media_preset: Option<String>,
    #[serde(default)]
    pub spiral_shear_trim_deg: Option<f64>,
    #[serde(default)]
    pub volume_id: Option<String>,

    // ---- Disk-streaming Hybrid Mixtape support ----
    #[serde(default)]
    pub mixtape_files: Option<Vec<MixtapeDiskFile>>,
    /// `"inner"` (default) or `"outer"`.
    #[serde(default)]
    pub media_position: Option<String>,
}

// =========================================================================
// Scramblers & Spiral Geometry (DVD-R fallback + BD-R test reference)
// =========================================================================

#[cfg(test)]
#[inline]
fn bd_scrambler_step(state: u16) -> u16 {
    let fb = ((state >> 15) ^ (state >> 14) ^ (state >> 12) ^ (state >> 3)) & 1;
    (state << 1) | fb
}

#[cfg(test)]
#[inline]
fn bd_scrambler_seed(psn: u32) -> u16 {
    0x8000 | (((psn >> 5) & 0x7fff) as u16)
}

#[inline]
fn dvd_scrambler_step(state: u16) -> u16 {
    let fb = ((state >> 14) ^ (state >> 10)) & 1;
    ((state << 1) | fb) & 0x7fff
}

#[cfg(test)]
struct BdStep8Tables {
    hi: [u16; 256],
    lo: [u16; 256],
}

#[cfg(test)]
impl BdStep8Tables {
    fn new() -> Self {
        let mut hi = [0u16; 256];
        let mut lo = [0u16; 256];
        for i in 0..256usize {
            let mut h = (i as u16) << 8;
            let mut l = i as u16;
            for _ in 0..8 {
                h = bd_scrambler_step(h);
                l = bd_scrambler_step(l);
            }
            hi[i] = h;
            lo[i] = l;
        }
        Self { hi, lo }
    }

    #[inline]
    fn fill_sector_key(&self, psn: u32, key: &mut [u8; BYTES_PER_SECTOR]) {
        let mut state = bd_scrambler_seed(psn);
        for slot in key.iter_mut() {
            *slot = (state & 0xff) as u8;
            state = self.hi[(state >> 8) as usize] ^ self.lo[(state & 0xff) as usize];
        }
    }
}

fn build_dvd_keystreams() -> Box<[[u8; BYTES_PER_SECTOR]; 16]> {
    let mut keys = Box::new([[0u8; BYTES_PER_SECTOR]; 16]);
    for (preset_idx, &seed) in DVD_SCRAMBLER_PRESETS.iter().enumerate() {
        let mut state = seed;
        for byte in keys[preset_idx].iter_mut() {
            *byte = (state & 0xff) as u8;
            for _ in 0..8 {
                state = dvd_scrambler_step(state);
            }
        }
    }
    keys
}

struct DvdSpiralGeometry {
    r0: f64,
    b: f64,
    sector_length_mm: f64,
    f0: f64,
}

impl DvdSpiralGeometry {
    fn new(r0: f64, pitch_mm: f64, sector_length_mm: f64) -> Self {
        let b = pitch_mm / (2.0 * PI);
        let f0 = Self::primitive(r0, b);
        Self {
            r0,
            b,
            sector_length_mm,
            f0,
        }
    }

    #[inline]
    fn primitive(r: f64, b: f64) -> f64 {
        (r * r.hypot(b) + b * b * (r / b).asinh()) / (2.0 * b)
    }

    #[inline]
    fn locate_sector(&self, lba: u64) -> (f64, f64) {
        self.locate_arc(lba as f64 * self.sector_length_mm)
    }

    fn locate_arc(&self, arc_mm: f64) -> (f64, f64) {
        if arc_mm <= 0.0 {
            return (self.r0, 0.0);
        }
        let target = self.f0 + arc_mm;
        let mut r = (self.r0 * self.r0 + 2.0 * self.b * arc_mm).sqrt();
        for _ in 0..4 {
            let hyp = r.hypot(self.b);
            let f = Self::primitive(r, self.b) - target;
            let fp = hyp / self.b;
            let fpp = r / (self.b * hyp);
            let step = f / (fp - (f * fpp) / (2.0 * fp));
            r -= step;
            if step.abs() < 1e-11 {
                break;
            }
        }
        // DVD-R spiral angle `+(r - r0) / b`, growing as the track winds outward. This matches
        // the macOS `HybridISOWriter` DVD-R branch (`rawTheta = (rPhys - r0) / b`) and the TS
        // `DvdTrackGeometry.locateSector`. BD-R keeps its own clockwise `-(r - r0) / b` spiral.
        let spiral_angle = (r - self.r0) / self.b;
        let two_pi = 2.0 * PI;
        let theta = spiral_angle.rem_euclid(two_pi);
        (r, theta)
    }
}

/// Per-sector DVD-R sampling frame (macOS `HybridISOWriter` DVD-R branch parity).
#[derive(Debug, Clone, Copy)]
struct DvdSectorFrame {
    theta0: f64,
    inv_speed: f64,
    curvature_correction: f64,
    frac0: f64,
    frac_per_rad: f64,
    shear_rad: f64,
}

impl DvdSectorFrame {
    /// Solve the spiral once per sector. The second-order expansion of dθ/ds =
    /// 1 / hypot(r, b) accounts for the increasing radius within each sector.
    #[inline]
    fn sample_at(&self, arc_mm: f64) -> (f64, f64) {
        let step = arc_mm * self.inv_speed;
        let advance = step * (1.0 - self.curvature_correction * step);
        let frac = self.frac0 + self.frac_per_rad * advance;
        (frac, self.theta0 + advance + self.shear_rad * frac)
    }
}

/// DVD-R per-spindle spiral shear trim in radians. The macOS `HybridISOWriter` DVD-R branch
/// twists every sample by `shearRad * frac` with `frac = (rDesign - rMin) / rSpan`.
/// A missing or non-finite trim is 0. The trim is clamped to ±60°, the same range as
/// `SpiralCalibrationStore` and `BluRaySpiralGeometry::solved_calibration`
/// (the UI caps it at ±45°).
fn dvd_shear_trim_rad(shear_trim_deg: Option<f64>) -> f64 {
    match shear_trim_deg {
        Some(deg) if deg.is_finite() => deg.clamp(-60.0, 60.0) * PI / 180.0,
        _ => 0.0,
    }
}

// =========================================================================
// ISO-9660 + Joliet Metadata Builder for Hybrid Mixtapes
// =========================================================================

#[derive(Debug, Clone)]
struct MediaExtent {
    start_lba: u64,
    sectors: u64,
    size_bytes: u64,
    path: PathBuf,
}

struct IsoFileEntry {
    iso_name: String,
    joliet_name: Vec<u8>,
    lba: u32,
    size_bytes: u64,
}

fn both16(buf: &mut [u8], off: usize, val: u16) {
    buf[off] = (val & 0xFF) as u8;
    buf[off + 1] = (val >> 8) as u8;
    buf[off + 2] = (val >> 8) as u8;
    buf[off + 3] = (val & 0xFF) as u8;
}

fn both32(buf: &mut [u8], off: usize, val: u32) {
    buf[off..off + 4].copy_from_slice(&val.to_le_bytes());
    buf[off + 4..off + 8].copy_from_slice(&val.to_be_bytes());
}

fn put_ascii(buf: &mut [u8], off: usize, len: usize, s: &str) {
    let bytes = s.as_bytes();
    for i in 0..len {
        buf[off + i] = if i < bytes.len() { bytes[i] & 0x7F } else { b' ' };
    }
}

fn ucs2_be(s: &str) -> Vec<u8> {
    let mut out = Vec::with_capacity(s.len() * 2);
    for unit in s.encode_utf16() {
        out.push((unit >> 8) as u8);
        out.push((unit & 0xFF) as u8);
    }
    out
}

fn put_ucs2(buf: &mut [u8], off: usize, len: usize, s: &str) {
    let u = ucs2_be(s);
    let mut i = 0;
    while i + 1 < len {
        if i + 1 < u.len() {
            buf[off + i] = u[i];
            buf[off + i + 1] = u[i + 1];
        } else {
            buf[off + i] = 0x00;
            buf[off + i + 1] = 0x20;
        }
        i += 2;
    }
}

fn iso_sanitize(s: &str, max_len: usize) -> String {
    let mut out = String::new();
    for ch in s.chars() {
        let up = ch.to_ascii_uppercase();
        if up.is_ascii_uppercase() || up.is_ascii_digit() || up == '_' {
            out.push(up);
        } else {
            out.push('_');
        }
        if out.len() >= max_len {
            break;
        }
    }
    out
}

fn unique_iso_file_name(raw_name: &str, used: &mut HashSet<String>) -> String {
    let leaf = raw_name.rsplit(['/', '\\']).next().unwrap_or(raw_name);
    let (base_raw, ext_raw) = match leaf.rfind('.') {
        Some(idx) if idx > 0 => (&leaf[..idx], &leaf[idx + 1..]),
        _ => (leaf, ""),
    };
    let mut base = iso_sanitize(base_raw, 24);
    if base.is_empty() {
        base.push('_');
    }
    let ext = iso_sanitize(ext_raw, 4);
    let compose = |b: &str| {
        if ext.is_empty() {
            format!("{b}.;1")
        } else {
            format!("{b}.{ext};1")
        }
    };
    let mut candidate = compose(&base);
    let mut n = 1usize;
    while used.contains(&candidate) {
        let suffix = format!("~{n}");
        let keep = 24usize.saturating_sub(suffix.len()).max(1);
        let prefix: String = base.chars().take(keep).collect();
        candidate = compose(&format!("{prefix}{suffix}"));
        n += 1;
    }
    used.insert(candidate.clone());
    candidate
}

fn unique_joliet_file_name(raw_name: &str, used: &mut HashSet<Vec<u8>>) -> Vec<u8> {
    let leaf = raw_name.rsplit(['/', '\\']).next().unwrap_or(raw_name);
    let cleaned: String = leaf
        .chars()
        .map(|c| if "*/:;?\\".contains(c) { '_' } else { c })
        .collect();
    let clip = |s: &str, max_chars: usize| -> String { s.chars().take(max_chars).collect() };
    let mut candidate = ucs2_be(&format!("{};1", clip(&cleaned, 62)));
    let mut n = 1usize;
    while used.contains(&candidate) {
        let tag = format!("~{n};1");
        let keep = 64usize.saturating_sub(tag.len()).max(1);
        candidate = ucs2_be(&format!("{}{}", clip(&cleaned, keep), tag));
        n += 1;
    }
    used.insert(candidate.clone());
    candidate
}

fn iso_dir_record(name: &[u8], lba: u32, size: u32, flags: u8) -> Vec<u8> {
    let len = 33 + name.len() + usize::from(name.len() % 2 == 0);
    let mut r = vec![0u8; len];
    r[0] = len as u8;
    both32(&mut r, 2, lba);
    both32(&mut r, 10, size);
    // Fixed deterministic UTC timestamp (2026-01-01 00:00:00 UTC)
    r[18] = 126; // 1900 + 126 = 2026
    r[19] = 1;
    r[20] = 1;
    r[25] = flags;
    both16(&mut r, 28, 1);
    r[32] = name.len() as u8;
    r[33..33 + name.len()].copy_from_slice(name);
    r
}

fn file_dir_records(name: &[u8], start_lba: u32, size_bytes: u64) -> Vec<Vec<u8>> {
    let mut out = Vec::new();
    let mut remaining = size_bytes;
    let mut lba = start_lba;
    loop {
        if remaining <= ISO_MAX_EXTENT_BYTES {
            out.push(iso_dir_record(name, lba, remaining as u32, 0x00));
            break;
        }
        out.push(iso_dir_record(name, lba, ISO_MAX_EXTENT_BYTES as u32, 0x80));
        remaining -= ISO_MAX_EXTENT_BYTES;
        lba = lba.saturating_add((ISO_MAX_EXTENT_BYTES / (BYTES_PER_SECTOR as u64)) as u32);
    }
    out
}

fn pack_dir_records(records: &[Vec<u8>]) -> (Vec<u8>, u32) {
    let mut sector = 0usize;
    let mut used = 0usize;
    let mut offsets = Vec::with_capacity(records.len());
    for r in records {
        if used + r.len() > BYTES_PER_SECTOR {
            sector += 1;
            used = 0;
        }
        offsets.push(sector * BYTES_PER_SECTOR + used);
        used += r.len();
    }
    let sectors = sector + 1;
    let mut buf = vec![0u8; sectors * BYTES_PER_SECTOR];
    for (r, off) in records.iter().zip(offsets.into_iter()) {
        buf[off..off + r.len()].copy_from_slice(r);
    }
    (buf, sectors as u32)
}

fn root_path_table(root_lba: u32, little_endian: bool) -> [u8; BYTES_PER_SECTOR] {
    let mut s = [0u8; BYTES_PER_SECTOR];
    s[0] = 1; // identifier length
    if little_endian {
        s[2..6].copy_from_slice(&root_lba.to_le_bytes());
        s[6..8].copy_from_slice(&1u16.to_le_bytes());
    } else {
        s[2..6].copy_from_slice(&root_lba.to_be_bytes());
        s[6..8].copy_from_slice(&1u16.to_be_bytes());
    }
    s[8] = 0; // root identifier
    s
}

fn build_volume_descriptor(
    joliet: bool,
    total_sectors: u32,
    volume_id: &str,
    path_l_lba: u32,
    path_m_lba: u32,
    root_lba: u32,
    root_sectors: u32,
) -> [u8; BYTES_PER_SECTOR] {
    let mut s = [0u8; BYTES_PER_SECTOR];
    s[0] = if joliet { 2 } else { 1 };
    put_ascii(&mut s, 1, 5, "CD001");
    s[6] = 1;
    if joliet {
        put_ucs2(&mut s, 8, 32, "HOLODISC");
        put_ucs2(&mut s, 40, 32, &volume_id.chars().take(16).collect::<String>());
        s[88] = 0x25;
        s[89] = 0x2F;
        s[90] = 0x45;
    } else {
        put_ascii(&mut s, 8, 32, "HOLODISC");
        put_ascii(&mut s, 40, 32, &iso_sanitize(volume_id, 32));
    }
    both32(&mut s, 80, total_sectors);
    both16(&mut s, 120, 1);
    both16(&mut s, 124, 1);
    both16(&mut s, 128, BYTES_PER_SECTOR as u16);
    both32(&mut s, 132, 10); // 1-entry root path table = 10 bytes
    s[140..144].copy_from_slice(&path_l_lba.to_le_bytes());
    s[148..152].copy_from_slice(&path_m_lba.to_be_bytes());
    let root_rec = iso_dir_record(&[0], root_lba, root_sectors * (BYTES_PER_SECTOR as u32), 0x02);
    s[156..156 + root_rec.len()].copy_from_slice(&root_rec);
    if joliet {
        put_ucs2(&mut s, 190, 128, "HOLODISC");
        put_ucs2(&mut s, 318, 128, "HOLODISC");
        put_ucs2(&mut s, 446, 128, "HOLODISC DESKTOP STUDIO");
        put_ucs2(&mut s, 574, 128, "ISO/IEC 30190 HYBRID HOLOGRAM");
    } else {
        put_ascii(&mut s, 190, 128, "HOLODISC");
        put_ascii(&mut s, 318, 128, "HOLODISC");
        put_ascii(&mut s, 446, 128, "HOLODISC DESKTOP STUDIO");
        put_ascii(&mut s, 574, 128, "ISO/IEC 30190 HYBRID HOLOGRAM");
    }
    put_ascii(&mut s, 813, 16, "2026010100000000");
    put_ascii(&mut s, 830, 16, "2026010100000000");
    put_ascii(&mut s, 847, 16, "0000000000000000");
    put_ascii(&mut s, 864, 16, "0000000000000000");
    s[881] = 1;
    s
}

fn build_hybrid_iso_metadata(
    total_clusters: u64,
    volume_id: &str,
    mixtape_files: &[MixtapeDiskFile],
    media_position_outer: bool,
) -> Result<(HashMap<u64, [u8; BYTES_PER_SECTOR]>, Vec<MediaExtent>), String> {
    let total_sectors = total_clusters * (SECTORS_PER_CLUSTER as u64);
    let mut used_iso = HashSet::new();
    let mut used_joliet = HashSet::new();

    // First estimate directory extent sizes so we know exact data_start_lba.
    let mut proto_entries: Vec<(String, Vec<u8>, u64)> = Vec::new();
    if !mixtape_files.is_empty() {
        for f in mixtape_files {
            let p = PathBuf::from(&f.path);
            let meta = std::fs::metadata(&p)
                .map_err(|e| format!("Mixtape file '{}' is unreadable: {e}", f.path))?;
            if !meta.is_file() {
                return Err(format!("Mixtape path '{}' is not a regular file", f.path));
            }
            let actual_size = if f.size_bytes > 0 { f.size_bytes } else { meta.len() };
            if actual_size > meta.len() {
                return Err(format!(
                    "Mixtape file '{}' is shorter on disk ({} B) than declared ({} B)",
                    f.path,
                    meta.len(),
                    actual_size
                ));
            }
            let iso_name = unique_iso_file_name(&f.iso_name, &mut used_iso);
            let joliet_name = unique_joliet_file_name(&f.iso_name, &mut used_joliet);
            proto_entries.push((iso_name, joliet_name, actual_size));
        }
    } else {
        // Synthetic HOLO0000.BIN.. files when no mixtape files are attached
        let mut remaining = total_sectors.saturating_sub(32);
        let mut idx = 0usize;
        while remaining > 0 {
            let secs = remaining.min(ISO_MAX_HOLO_FILE_SECTORS);
            let name = format!("HOLO{idx:04}.BIN");
            let iso_name = unique_iso_file_name(&name, &mut used_iso);
            let joliet_name = unique_joliet_file_name(&name, &mut used_joliet);
            proto_entries.push((iso_name, joliet_name, secs * (BYTES_PER_SECTOR as u64)));
            remaining -= secs;
            idx += 1;
        }
    }

    // Measure primary and Joliet root directory sector counts
    let mut primary_dummy = vec![iso_dir_record(&[0], 0, 2048, 2), iso_dir_record(&[1], 0, 2048, 2)];
    let mut joliet_dummy = vec![iso_dir_record(&[0], 0, 2048, 2), iso_dir_record(&[1], 0, 2048, 2)];
    for (iso_n, jol_n, sz) in &proto_entries {
        primary_dummy.extend(file_dir_records(iso_n.as_bytes(), 0, *sz));
        joliet_dummy.extend(file_dir_records(jol_n, 0, *sz));
    }
    let (_, iso_root_sectors) = pack_dir_records(&primary_dummy);
    let (_, jol_root_sectors) = pack_dir_records(&joliet_dummy);

    let iso_path_l = 19u32;
    let iso_path_m = 20u32;
    let jol_path_l = 21u32;
    let jol_path_m = 22u32;
    let iso_root_lba = 23u32;
    let jol_root_lba = iso_root_lba + iso_root_sectors;
    let meta_end_lba = (jol_root_lba + jol_root_sectors) as u64;
    let data_start_lba = meta_end_lba
        .max(SECTORS_PER_CLUSTER as u64)
        .div_ceil(SECTORS_PER_CLUSTER as u64)
        * (SECTORS_PER_CLUSTER as u64);

    let mut extents = Vec::new();
    let mut iso_files = Vec::with_capacity(proto_entries.len());

    if !mixtape_files.is_empty() {
        let total_media_sectors: u64 = proto_entries
            .iter()
            .map(|(_, _, sz)| (*sz).div_ceil(BYTES_PER_SECTOR as u64).max(1))
            .sum();
        let media_clusters = total_media_sectors.div_ceil(SECTORS_PER_CLUSTER as u64);
        let meta_clusters = data_start_lba / (SECTORS_PER_CLUSTER as u64);
        if meta_clusters + media_clusters > total_clusters {
            return Err(format!(
                "Mixtape files need {} clusters (plus {} metadata clusters), exceeding disc size of {} clusters",
                media_clusters, meta_clusters, total_clusters
            ));
        }

        let mut cursor_lba = if media_position_outer {
            total_sectors - media_clusters * (SECTORS_PER_CLUSTER as u64)
        } else {
            data_start_lba
        };

        for (i, (iso_n, jol_n, sz)) in proto_entries.into_iter().enumerate() {
            let secs = sz.div_ceil(BYTES_PER_SECTOR as u64).max(1);
            extents.push(MediaExtent {
                start_lba: cursor_lba,
                sectors: secs,
                size_bytes: sz,
                path: PathBuf::from(&mixtape_files[i].path),
            });
            iso_files.push(IsoFileEntry {
                iso_name: iso_n,
                joliet_name: jol_n,
                lba: cursor_lba as u32,
                size_bytes: sz,
            });
            cursor_lba += secs;
        }
    } else {
        let mut cursor_lba = data_start_lba;
        for (iso_n, jol_n, sz) in proto_entries {
            let secs = sz.div_ceil(BYTES_PER_SECTOR as u64).max(1);
            let clamped_secs = secs.min(total_sectors.saturating_sub(cursor_lba));
            let clamped_sz = clamped_secs * (BYTES_PER_SECTOR as u64);
            iso_files.push(IsoFileEntry {
                iso_name: iso_n,
                joliet_name: jol_n,
                lba: cursor_lba as u32,
                size_bytes: clamped_sz,
            });
            cursor_lba += clamped_secs;
        }
    }

    // Build sorted primary & Joliet root directory records
    let mut iso_sorted: Vec<&IsoFileEntry> = iso_files.iter().collect();
    iso_sorted.sort_by(|a, b| a.iso_name.as_bytes().cmp(b.iso_name.as_bytes()));
    let mut primary_recs = vec![
        iso_dir_record(&[0], iso_root_lba, iso_root_sectors * (BYTES_PER_SECTOR as u32), 2),
        iso_dir_record(&[1], iso_root_lba, iso_root_sectors * (BYTES_PER_SECTOR as u32), 2),
    ];
    for f in iso_sorted {
        primary_recs.extend(file_dir_records(f.iso_name.as_bytes(), f.lba, f.size_bytes));
    }
    let (primary_dir_bytes, _) = pack_dir_records(&primary_recs);

    let mut jol_sorted: Vec<&IsoFileEntry> = iso_files.iter().collect();
    jol_sorted.sort_by(|a, b| a.joliet_name.cmp(&b.joliet_name));
    let mut joliet_recs = vec![
        iso_dir_record(&[0], jol_root_lba, jol_root_sectors * (BYTES_PER_SECTOR as u32), 2),
        iso_dir_record(&[1], jol_root_lba, jol_root_sectors * (BYTES_PER_SECTOR as u32), 2),
    ];
    for f in jol_sorted {
        joliet_recs.extend(file_dir_records(&f.joliet_name, f.lba, f.size_bytes));
    }
    let (joliet_dir_bytes, _) = pack_dir_records(&joliet_recs);

    let mut metadata_sectors: HashMap<u64, [u8; BYTES_PER_SECTOR]> = HashMap::new();
    let vol_id = if volume_id.trim().is_empty() {
        "HOLODISC"
    } else {
        volume_id
    };

    metadata_sectors.insert(
        16,
        build_volume_descriptor(
            false,
            total_sectors as u32,
            vol_id,
            iso_path_l,
            iso_path_m,
            iso_root_lba,
            iso_root_sectors,
        ),
    );
    metadata_sectors.insert(
        17,
        build_volume_descriptor(
            true,
            total_sectors as u32,
            vol_id,
            jol_path_l,
            jol_path_m,
            jol_root_lba,
            jol_root_sectors,
        ),
    );

    let mut term = [0u8; BYTES_PER_SECTOR];
    term[0] = 255;
    put_ascii(&mut term, 1, 5, "CD001");
    term[6] = 1;
    metadata_sectors.insert(18, term);

    metadata_sectors.insert(iso_path_l as u64, root_path_table(iso_root_lba, true));
    metadata_sectors.insert(iso_path_m as u64, root_path_table(iso_root_lba, false));
    metadata_sectors.insert(jol_path_l as u64, root_path_table(jol_root_lba, true));
    metadata_sectors.insert(jol_path_m as u64, root_path_table(jol_root_lba, false));

    for k in 0..iso_root_sectors {
        let mut sec = [0u8; BYTES_PER_SECTOR];
        let lo = (k as usize) * BYTES_PER_SECTOR;
        let hi = (lo + BYTES_PER_SECTOR).min(primary_dir_bytes.len());
        if lo < hi {
            sec[..hi - lo].copy_from_slice(&primary_dir_bytes[lo..hi]);
        }
        metadata_sectors.insert((iso_root_lba + k) as u64, sec);
    }
    for k in 0..jol_root_sectors {
        let mut sec = [0u8; BYTES_PER_SECTOR];
        let lo = (k as usize) * BYTES_PER_SECTOR;
        let hi = (lo + BYTES_PER_SECTOR).min(joliet_dir_bytes.len());
        if lo < hi {
            sec[..hi - lo].copy_from_slice(&joliet_dir_bytes[lo..hi]);
        }
        metadata_sectors.insert((jol_root_lba + k) as u64, sec);
    }

    extents.sort_by_key(|e| e.start_lba);
    Ok((metadata_sectors, extents))
}

// =========================================================================
// Prepared Plan Builder from HologramStreamSpec
// =========================================================================

fn build_bd_optical_plan(spec: &HologramStreamSpec) -> Result<PreparedOpticalPlan, String> {
    let expected_cells = spec
        .radial_bins
        .checked_mul(spec.angular_bins)
        .ok_or_else(|| "Field dimensions overflow".to_string())?;
    let filler = spec.filler_bytes.first().copied().unwrap_or(0xAA);

    let preset = spec
        .media_preset
        .as_deref()
        .map(BluRayMediaPreset::parse_bd)
        .transpose()?
        .unwrap_or(BluRayMediaPreset::Standard);
    let shear_trim_deg = spec.spiral_shear_trim_deg.unwrap_or(0.0);
    let spiral = BluRaySpiralGeometry::from_preset(preset, shear_trim_deg);

    let r_cov0 = spec.r_cov0_mm;
    let r_cov1 = spec.r_cov1_mm.max(r_cov0 + 1e-9);
    let r_min = spec.r_min_mm;
    let r_max = spec.r_max_mm.max(r_min + 1e-9);
    let r_design_scale = (r_max - r_min) / (r_cov1 - r_cov0);
    let r_design_offset = r_min - r_cov0 * r_design_scale;

    let (
        cell_kind,
        cell_byte,
        cell_step,
        cell_carrier_offset,
        cell_carrier_len,
        carrier_pool,
    ) = if let Some(ref kinds) = spec.cell_kind {
        if kinds.len() < expected_cells {
            return Err(format!(
                "cellKind buffer too small ({} < {expected_cells})",
                kinds.len()
            ));
        }
        let cbyte = spec
            .cell_byte
            .clone()
            .unwrap_or_else(|| vec![filler; expected_cells]);
        if cbyte.len() < expected_cells {
            return Err(format!(
                "cellByte buffer too small ({} < {expected_cells})",
                cbyte.len()
            ));
        }
        let cstep = spec
            .cell_step
            .clone()
            .unwrap_or_else(|| vec![0u32; expected_cells]);
        if cstep.len() < expected_cells {
            return Err(format!(
                "cellStep buffer too small ({} < {expected_cells})",
                cstep.len()
            ));
        }
        // Validate multi-byte carrier pools if any cell references them
        let uses_multi = kinds
            .iter()
            .take(expected_cells)
            .any(|&k| k == HD_CELL_CONST_MULTI || k == HD_CELL_DITHER_MULTI);
        if uses_multi {
            let offs = spec
                .cell_carrier_offset
                .as_ref()
                .ok_or_else(|| "cellCarrierOffset required for multi-byte carrier cells".to_string())?;
            let lens = spec
                .cell_carrier_len
                .as_ref()
                .ok_or_else(|| "cellCarrierLen required for multi-byte carrier cells".to_string())?;
            let pool = spec
                .carrier_pool
                .as_ref()
                .ok_or_else(|| "carrierPool required for multi-byte carrier cells".to_string())?;
            if offs.len() < expected_cells || lens.len() < expected_cells {
                return Err("cellCarrierOffset/cellCarrierLen shorter than field".to_string());
            }
            for i in 0..expected_cells {
                if kinds[i] == HD_CELL_CONST_MULTI || kinds[i] == HD_CELL_DITHER_MULTI {
                    let end = (offs[i] as usize).saturating_add(lens[i] as usize);
                    if end > pool.len() {
                        return Err(format!(
                            "carrierPool out of bounds at cell {i} ({end} > {})",
                            pool.len()
                        ));
                    }
                }
            }
        }
        (
            kinds[..expected_cells].to_vec(),
            cbyte[..expected_cells].to_vec(),
            cstep[..expected_cells].to_vec(),
            spec.cell_carrier_offset.clone(),
            spec.cell_carrier_len.clone(),
            spec.carrier_pool.clone(),
        )
    } else {
        // Simple static spec fallback: build cell LUTs from field_u8 + carrier_bytes
        if spec.field_u8.len() < expected_cells {
            return Err(format!(
                "Field buffer too small ({} < {expected_cells})",
                spec.field_u8.len()
            ));
        }
        let carrier = if spec.carrier_bytes.is_empty() {
            vec![0xAAu8]
        } else {
            spec.carrier_bytes.clone()
        };
        let is_single = carrier.len() == 1;
        let single_byte = carrier[0];
        let mut kinds = vec![HD_CELL_DARK; expected_cells];
        let mut cbyte = vec![filler; expected_cells];
        let mut cstep = vec![0u32; expected_cells];
        let mut coffs = if is_single {
            None
        } else {
            Some(vec![0u32; expected_cells])
        };
        let mut clens = if is_single {
            None
        } else {
            Some(vec![carrier.len() as u16; expected_cells])
        };

        for i in 0..expected_cells {
            let v = spec.field_u8[i];
            if v == 0 {
                kinds[i] = HD_CELL_DARK;
            } else if v == 255 {
                if is_single {
                    kinds[i] = HD_CELL_CONST_BYTE;
                    cbyte[i] = single_byte;
                } else {
                    kinds[i] = HD_CELL_CONST_MULTI;
                }
            } else {
                let frac = (v as f64) / 255.0;
                cstep[i] = (frac * 4_294_967_296.0).round().min(u32::MAX as f64) as u32;
                if is_single {
                    kinds[i] = HD_CELL_DITHER_SINGLE;
                    cbyte[i] = single_byte;
                } else {
                    kinds[i] = HD_CELL_DITHER_MULTI;
                }
            }
        }
        let pool = if is_single { None } else { Some(carrier) };
        // Keep offsets/lens aligned with pool
        if pool.is_none() {
            coffs = None;
            clens = None;
        }
        (kinds, cbyte, cstep, coffs, clens, pool)
    };

    let has_anim_cells = cell_kind.iter().any(|&k| k == HD_CELL_ANIM);
    let has_animation = has_anim_cells
        && spec.anim_pattern_index.is_some()
        && spec.anim_pattern_weights.is_some();

    let anim_carrier_count = spec
        .anim_carrier_count
        .or_else(|| spec.anim_carrier_lens.as_ref().map(|v| v.len()))
        .or_else(|| spec.anim_carrier_periods_um.as_ref().map(|v| v.len()))
        .unwrap_or(0);
    let anim_pattern_count = spec.anim_pattern_count.unwrap_or_else(|| {
        if anim_carrier_count > 0 {
            spec.anim_pattern_weights
                .as_ref()
                .map_or(0, |w| w.len() / anim_carrier_count)
        } else {
            0
        }
    });

    if has_animation {
        let p_idx = spec
            .anim_pattern_index
            .as_ref()
            .ok_or_else(|| "animPatternIndex missing".to_string())?;
        if p_idx.len() < expected_cells {
            return Err("animPatternIndex shorter than field".to_string());
        }
        let weights = spec
            .anim_pattern_weights
            .as_ref()
            .ok_or_else(|| "animPatternWeights missing".to_string())?;
        let need_w = anim_pattern_count.saturating_mul(anim_carrier_count);
        if anim_carrier_count == 0 || weights.len() < need_w {
            return Err("animPatternWeights too small for pattern/carrier counts".to_string());
        }
        if !spec.use_viterbi_trellis.unwrap_or(false) {
            let offs = spec
                .anim_carrier_offsets
                .as_ref()
                .ok_or_else(|| "animCarrierOffsets missing for animated LUT".to_string())?;
            let lens = spec
                .anim_carrier_lens
                .as_ref()
                .ok_or_else(|| "animCarrierLens missing for animated LUT".to_string())?;
            let pool = spec
                .anim_carrier_pool
                .as_ref()
                .ok_or_else(|| "animCarrierPool missing for animated LUT".to_string())?;
            if offs.len() < anim_carrier_count || lens.len() < anim_carrier_count {
                return Err("animCarrierOffsets/Lens shorter than animCarrierCount".to_string());
            }
            for j in 0..anim_carrier_count {
                let end = (offs[j] as usize).saturating_add(lens[j] as usize);
                if end > pool.len() {
                    return Err(format!("animCarrierPool out of bounds for carrier {j}"));
                }
            }
        }
    }

    let use_viterbi_trellis = spec.use_viterbi_trellis.unwrap_or(false);
    if use_viterbi_trellis && has_animation {
        let periods = spec
            .anim_carrier_periods_um
            .as_ref()
            .ok_or_else(|| "animCarrierPeriodsUm required for Viterbi trellis animation".to_string())?;
        if periods.len() < anim_carrier_count {
            return Err("animCarrierPeriodsUm shorter than animCarrierCount".to_string());
        }
    }

    let row_uniform_byte = PreparedOpticalPlan::compute_row_uniform_bytes(
        spec.radial_bins,
        spec.angular_bins,
        &cell_kind,
        &cell_byte,
        filler,
    );

    Ok(PreparedOpticalPlan {
        radial_bins: spec.radial_bins,
        angular_bins: spec.angular_bins,
        cell_kind,
        cell_byte,
        cell_step,
        cell_carrier_offset,
        cell_carrier_len,
        carrier_pool,
        row_uniform_byte,
        has_animation,
        anim_carrier_count,
        anim_pattern_count,
        anim_pattern_index: spec.anim_pattern_index.clone(),
        anim_pattern_weights: spec.anim_pattern_weights.clone(),
        anim_carrier_offsets: spec.anim_carrier_offsets.clone(),
        anim_carrier_lens: spec.anim_carrier_lens.clone(),
        anim_carrier_pool: spec.anim_carrier_pool.clone(),
        spiral,
        covered_lo: r_cov0,
        covered_hi: r_cov1,
        r_min,
        r_max,
        r_design_scale,
        r_design_offset,
        filler,
        use_viterbi_trellis,
        anim_carrier_periods_um: spec.anim_carrier_periods_um.clone(),
        stereo_cosine_warp: spec.stereo_cosine_warp.unwrap_or(false),
        stereo_sector_count: spec.stereo_sector_count.unwrap_or(1).max(1),
        stereo_sector_center_rad: spec.stereo_sector_center_rad.unwrap_or(PI / 2.0),
        trellis_dark_period_um: spec
            .trellis_dark_period_um
            .filter(|&v| v > 0.25)
            .unwrap_or(DEFAULT_TRELLIS_DARK_PERIOD_UM),
        trellis_block_group: spec.trellis_block_group.unwrap_or(4).max(1),
        stereo_max_base_period_um: spec.stereo_max_base_period_um.unwrap_or(0.0),
    })
}

// =========================================================================
// HologramIsoReader (Streaming BD-R `CHoloDiscFast` + DVD-R + Disk Mixtape)
// =========================================================================

pub struct HologramIsoReader {
    is_dvdr: bool,
    cd_spiral: Option<crate::cd_channel::CdSpiral>,
    exact_cd_spokes: bool,
    uses_direct_physical_radius: bool,
    total_clusters: u64,
    current_cluster: u64,

    // BD-R CHoloDiscFast LDC-interleaved CW spiral plan
    bd_plan: Option<PreparedOpticalPlan>,

    // DVD-R ECMA-267 fallback state
    radial_bins: usize,
    angular_bins: usize,
    r_min_mm: f64,
    r_max_mm: f64,
    r_cov0_mm: f64,
    r_cov1_mm: f64,
    field_u8: Vec<u8>,
    dvd_geometry: DvdSpiralGeometry,
    dvd_keys: Box<[[u8; BYTES_PER_SECTOR]; 16]>,
    /// `spiralShearTrimDeg` in radians for the DVD-R twist
    /// (BD-R applies the trim through `BluRaySpiralGeometry`).
    dvd_shear_rad: f64,

    // ISO-9660 metadata (either pre-built cluster 0 OR generated sector map)
    metadata_cluster0: Option<Vec<u8>>,
    metadata_sectors: HashMap<u64, [u8; BYTES_PER_SECTOR]>,
    metadata_max_lba: Option<u64>,

    // Disk-streaming Hybrid Mixtape extents (constant O(1) open file handle)
    media_extents: Vec<MediaExtent>,
    open_media_idx: Option<usize>,
    open_media_file: Option<File>,

    // Current 64 KiB cluster output buffer
    cluster_buf: Vec<u8>,
    cluster_pos: usize,
    cluster_len: usize,
}

impl HologramIsoReader {
    pub fn new(spec: HologramStreamSpec) -> Result<Self, String> {
        if spec.total_clusters == 0 {
            return Err("totalClusters must be > 0".to_string());
        }
        if spec.radial_bins == 0 || spec.angular_bins == 0 {
            return Err("Multiview field dimensions must be non-zero".to_string());
        }
        let expected_cells = spec
            .radial_bins
            .checked_mul(spec.angular_bins)
            .ok_or_else(|| "Field dimensions overflow".to_string())?;

        let is_dvdr = BluRayMediaPreset::is_dvd_format(&spec.format);
        let is_cd = spec.format.eq_ignore_ascii_case("cdr700");
        if is_cd && spec.total_clusters > crate::cd_channel::SECTORS_PER_DISC / SECTORS_PER_CLUSTER as u64 {
            return Err("Image exceeds CD-R capacity".into());
        }
        let cd_spiral = is_cd
            .then(|| crate::cd_channel::CdSpiral::new(
                spec.total_clusters * SECTORS_PER_CLUSTER as u64,
                spec.spiral_shear_trim_deg.unwrap_or_default(),
                spec.cd_calibration,
            ))
            .transpose()?;
        let mixtape_list = spec.mixtape_files.as_deref().unwrap_or(&[]);
        let media_outer = spec
            .media_position
            .as_deref()
            .is_some_and(|p| p.eq_ignore_ascii_case("outer"));

        let (metadata_cluster0, metadata_sectors, media_extents) =
            if !mixtape_list.is_empty() || spec.metadata_cluster0.is_empty() {
                let vol_id = spec.volume_id.as_deref().unwrap_or("HOLODISC");
                let (sectors, extents) = build_hybrid_iso_metadata(
                    spec.total_clusters,
                    vol_id,
                    mixtape_list,
                    media_outer,
                )?;
                (None, sectors, extents)
            } else {
                if spec.metadata_cluster0.len() != PAYLOAD_BYTES_PER_CLUSTER {
                    return Err(format!(
                        "metadataCluster0 must be {} bytes (or empty), got {}",
                        PAYLOAD_BYTES_PER_CLUSTER,
                        spec.metadata_cluster0.len()
                    ));
                }
                (Some(spec.metadata_cluster0.clone()), HashMap::new(), Vec::new())
            };

        let metadata_max_lba = metadata_sectors.keys().copied().max();

        let bd_plan = if !is_dvdr && !is_cd {
            Some(build_bd_optical_plan(&spec)?)
        } else {
            if spec.field_u8.len() < expected_cells {
                return Err(format!(
                    "Field buffer too small ({} < {expected_cells})",
                    spec.field_u8.len()
                ));
            }
            if !(spec.r_min_mm.is_finite()
                && spec.r_max_mm.is_finite()
                && spec.r_max_mm - 1e-9 > spec.r_min_mm)
            {
                return Err(format!(
                    "DVD-R field band needs rMinMm < rMaxMm (got {} .. {} mm)",
                    spec.r_min_mm, spec.r_max_mm
                ));
            }
            None
        };
        let dvd_shear_rad = dvd_shear_trim_rad(spec.spiral_shear_trim_deg);

        Ok(Self {
            is_dvdr,
            cd_spiral,
            exact_cd_spokes: false,
            uses_direct_physical_radius: spec.uses_direct_physical_radius,
            total_clusters: spec.total_clusters,
            current_cluster: 0,
            bd_plan,
            radial_bins: spec.radial_bins,
            angular_bins: spec.angular_bins,
            r_min_mm: spec.r_min_mm,
            r_max_mm: spec.r_max_mm,
            r_cov0_mm: spec.r_cov0_mm,
            r_cov1_mm: spec.r_cov1_mm,
            field_u8: spec.field_u8,
            dvd_geometry: DvdSpiralGeometry::new(
                DVD_INNER_RADIUS_MM,
                DVD_TRACK_PITCH_MM,
                DVD_SECTOR_LENGTH_MM,
            ),
            dvd_keys: build_dvd_keystreams(),
            dvd_shear_rad,
            metadata_cluster0,
            metadata_sectors,
            metadata_max_lba,
            media_extents,
            open_media_idx: None,
            open_media_file: None,
            cluster_buf: vec![
                0u8;
                if is_dvdr || is_cd {
                    PAYLOAD_BYTES_PER_CLUSTER
                } else {
                    BD_BATCH_CLUSTERS * PAYLOAD_BYTES_PER_CLUSTER
                }
            ],
            cluster_pos: 0,
            cluster_len: 0,
        })
    }

    /// Only for the canonical calibration target. A preview grid loses thin
    /// spokes near the outer edge, so evaluate this pattern at each frame.
    pub(crate) fn cd_calibration_spokes(
        clusters: u64,
        title: String,
        shear_deg: f64,
    ) -> Result<Self, String> {
        let mut spec = minimal_stream_spec(
            "cdr700", clusters, Some(title), None, Some(shear_deg), vec![0], 1, 1,
        );
        spec.uses_direct_physical_radius = true;
        let mut reader = Self::new(spec)?;
        reader.exact_cd_spokes = true;
        Ok(reader)
    }

    pub fn total_bytes(&self) -> u64 {
        self.total_clusters * (PAYLOAD_BYTES_PER_CLUSTER as u64)
    }

    #[inline]
    fn sample_field(&self, radius_mm: f64, theta_rad: f64) -> f64 {
        if radius_mm < self.r_min_mm || radius_mm >= self.r_max_mm {
            return 0.0;
        }
        let r_span = (self.r_max_mm - self.r_min_mm).max(1e-9);
        self.field_brightness((radius_mm - self.r_min_mm) / r_span, theta_rad)
    }

    #[inline]
    fn field_brightness(&self, frac: f64, theta_rad: f64) -> f64 {
        let ri = (frac * (self.radial_bins as f64))
            .floor()
            .clamp(0.0, (self.radial_bins - 1) as f64) as usize;
        let two_pi = 2.0 * PI;
        let t = theta_rad.rem_euclid(two_pi);
        let ai = ((t / two_pi) * (self.angular_bins as f64))
            .floor()
            .clamp(0.0, (self.angular_bins - 1) as f64) as usize;
        (self.field_u8[ri * self.angular_bins + ai] as f64) * (1.0 / 255.0)
    }

    #[inline]
    fn dvd_carrier(&self, frac: f64, theta_rad: f64) -> u8 {
        if !(0.0..=1.0).contains(&frac) {
            return DVD_CARRIER_LADDER[0];
        }
        let brightness = self.field_brightness(frac, theta_rad);
        if brightness < 0.05 {
            return DVD_CARRIER_LADDER[0];
        }
        let last = DVD_CARRIER_LADDER.len() - 1;
        DVD_CARRIER_LADDER[((brightness * last as f64).round() as usize).clamp(1, last)]
    }

    fn find_media_extent(&self, lba: u64) -> Option<usize> {
        let mut lo = 0usize;
        let mut hi = self.media_extents.len();
        while lo < hi {
            let mid = lo + (hi - lo) / 2;
            let ext = &self.media_extents[mid];
            if lba < ext.start_lba {
                hi = mid;
            } else if lba >= ext.start_lba + ext.sectors {
                lo = mid + 1;
            } else {
                return Some(mid);
            }
        }
        None
    }

    fn holo_sector_mask(&self, cluster_lba: u64) -> u32 {
        let last_lba = cluster_lba + (SECTORS_PER_CLUSTER as u64) - 1;
        let hits_meta = self.metadata_max_lba.is_some_and(|max| cluster_lba <= max);
        let hits_media = !self.media_extents.is_empty()
            && last_lba >= self.media_extents[0].start_lba
            && cluster_lba
                <= self
                    .media_extents
                    .last()
                    .map_or(0, |e| e.start_lba + e.sectors - 1);
        if !hits_meta && !hits_media {
            return 0xFFFF_FFFF;
        }
        let mut mask = 0u32;
        for s in 0..SECTORS_PER_CLUSTER {
            let lba = cluster_lba + (s as u64);
            let is_meta = hits_meta && self.metadata_sectors.contains_key(&lba);
            let is_media = !is_meta && hits_media && self.find_media_extent(lba).is_some();
            if !is_meta && !is_media {
                mask |= 1u32 << s;
            }
        }
        mask
    }

    fn read_media_sectors(
        &mut self,
        extent_idx: usize,
        lba: u64,
        sectors: usize,
        dst_offset: usize,
    ) -> io::Result<()> {
        let ext = &self.media_extents[extent_idx];
        let byte_offset = (lba - ext.start_lba) * (BYTES_PER_SECTOR as u64);
        let dst_len = sectors * BYTES_PER_SECTOR;
        let want = ext
            .size_bytes
            .saturating_sub(byte_offset)
            .min(dst_len as u64) as usize;

        self.cluster_buf[dst_offset..dst_offset + dst_len].fill(0);
        if want == 0 {
            return Ok(());
        }

        if self.open_media_idx != Some(extent_idx) {
            let path = self.media_extents[extent_idx].path.clone();
            let file = File::open(&path)?;
            self.open_media_file = Some(file);
            self.open_media_idx = Some(extent_idx);
        }

        let file = self.open_media_file.as_mut().ok_or_else(|| {
            io::Error::new(io::ErrorKind::Other, "Mixtape file handle missing")
        })?;
        file.seek(SeekFrom::Start(byte_offset))?;
        file.read_exact(&mut self.cluster_buf[dst_offset..dst_offset + want])?;
        Ok(())
    }

    #[inline]
    fn dvd_sector_frame(&self, lba: u64) -> DvdSectorFrame {
        // For compressed artwork the normalized design radius is exactly the
        // physical fraction of the covered band. Smart trim keeps physical radii.
        let (lo, hi) = if self.uses_direct_physical_radius {
            (self.r_min_mm, self.r_max_mm)
        } else {
            (self.r_cov0_mm, self.r_cov1_mm)
        };
        let span = (hi - lo).max(1e-9);
        let (r, theta0) = self.dvd_geometry.locate_sector(lba);
        let b = self.dvd_geometry.b;
        let speed_squared = r * r + b * b;
        DvdSectorFrame {
            theta0,
            inv_speed: 1.0 / speed_squared.sqrt(),
            curvature_correction: 0.5 * b * r / speed_squared,
            frac0: (r - lo) / span,
            frac_per_rad: b / span,
            shear_rad: self.dvd_shear_rad,
        }
    }

    fn render_dvd_cluster(&mut self, cluster_lba: u64, holo_mask: u32) {
        // DVD EFMPlus uses a fixed brightness ladder. Ignore any Blu-ray
        // carrier, filler or dither settings left in an older Studio spec.
        let chunk_arc =
            self.dvd_geometry.sector_length_mm / (BYTES_PER_SECTOR / DVD_CHUNK_BYTES) as f64;
        for s in 0..SECTORS_PER_CLUSTER {
            if ((holo_mask >> s) & 1) == 0 {
                continue;
            }
            let lba = cluster_lba + s as u64;
            let frame = self.dvd_sector_frame(lba);
            let psn = DVD_FIRST_LAYER0_PSN.wrapping_add(lba as u32);
            let key = &self.dvd_keys[((psn >> 4) & 0x0f) as usize];
            for (chunk, key_bytes) in key.chunks_exact(DVD_CHUNK_BYTES).enumerate() {
                let (frac, theta) = frame.sample_at((chunk as f64 + 0.5) * chunk_arc);
                let carrier = self.dvd_carrier(frac, theta);
                let start = s * BYTES_PER_SECTOR + chunk * DVD_CHUNK_BYTES;
                let dst = &mut self.cluster_buf[start..start + DVD_CHUNK_BYTES];
                for (out, &mask) in dst.iter_mut().zip(key_bytes) {
                    *out = carrier ^ mask;
                }
            }
        }
    }

    fn render_cd_cluster(&mut self, spiral: crate::cd_channel::CdSpiral, lba: u64, mask: u32) {
        use crate::cd_channel::{self, FRAMES_PER_SECTOR, INNER_RADIUS_MM, LOOKAHEAD_FRAMES};

        let first = lba * FRAMES_PER_SECTOR as u64;
        let width = spiral.covered_radius_mm - INNER_RADIUS_MM;
        let design_width = self.r_max_mm - self.r_min_mm;
        let mut target = [0; SECTORS_PER_CLUSTER * FRAMES_PER_SECTOR + LOOKAHEAD_FRAMES];
        for (i, symbol) in target.iter_mut().enumerate() {
            let frame = first + i as u64;
            let (radius, theta) = spiral.position(frame);
            let r = if self.uses_direct_physical_radius {
                radius
            } else {
                self.r_min_mm + (radius - INNER_RADIUS_MM) / width * design_width
            };
            let level = if self.exact_cd_spokes {
                cd_channel::calibration_spoke(r, theta)
            } else {
                (self.sample_field(r, theta) * 255.0).round() as u8
            };
            *symbol = cd_channel::contrast(frame, level);
        }

        for (sector, payload) in self.cluster_buf[..PAYLOAD_BYTES_PER_CLUSTER]
            .chunks_exact_mut(BYTES_PER_SECTOR)
            .enumerate()
        {
            if mask & (1 << sector) != 0 {
                cd_channel::write_payload(
                    lba + sector as u64,
                    spiral.recorder_phase,
                    payload,
                    |frame, _| target[(frame - first) as usize],
                );
            }
        }
    }

    fn fill_non_holo_sectors(
        &mut self,
        cluster_lba: u64,
        holo_mask: u32,
        cluster_byte_offset: usize,
    ) -> io::Result<()> {
        let mut s = 0usize;
        while s < SECTORS_PER_CLUSTER {
            if ((holo_mask >> s) & 1) != 0 {
                s += 1;
                continue;
            }
            let lba = cluster_lba + (s as u64);
            let off = cluster_byte_offset + s * BYTES_PER_SECTOR;
            if let Some(meta) = self.metadata_sectors.get(&lba) {
                self.cluster_buf[off..off + BYTES_PER_SECTOR].copy_from_slice(meta);
                s += 1;
                continue;
            }
            if let Some(ext_idx) = self.find_media_extent(lba) {
                let ext_end =
                    self.media_extents[ext_idx].start_lba + self.media_extents[ext_idx].sectors;
                let run = ((SECTORS_PER_CLUSTER - s) as u64).min(ext_end - lba) as usize;
                self.read_media_sectors(ext_idx, lba, run, off)?;
                s += run;
                continue;
            }
            self.cluster_buf[off..off + BYTES_PER_SECTOR].fill(0);
            s += 1;
        }
        Ok(())
    }

    fn render_next_cluster(&mut self) -> io::Result<bool> {
        if self.current_cluster >= self.total_clusters {
            return Ok(false);
        }
        let c = self.current_cluster;

        if c == 0 {
            if let Some(ref c0) = self.metadata_cluster0 {
                self.current_cluster += 1;
                self.cluster_buf[..PAYLOAD_BYTES_PER_CLUSTER].copy_from_slice(c0);
                self.cluster_pos = 0;
                self.cluster_len = PAYLOAD_BYTES_PER_CLUSTER;
                return Ok(true);
            }
        }

        // Fast multi-threaded batch path for BD-R CHoloDiscFast clusters (saturates 4× USB drives on 17PP trellis)
        if !self.is_dvdr && self.bd_plan.is_some() {
            let batch_n = ((self.total_clusters - c) as usize).min(BD_BATCH_CLUSTERS);
            let mut masks = [0u32; BD_BATCH_CLUSTERS];
            for i in 0..batch_n {
                let cluster_lba = (c + (i as u64)) * (SECTORS_PER_CLUSTER as u64);
                masks[i] = self.holo_sector_mask(cluster_lba);
            }
            let total_bytes = batch_n * PAYLOAD_BYTES_PER_CLUSTER;
            if let Some(ref plan) = self.bd_plan {
                plan.design_and_scramble_batch(
                    c as u32,
                    BD_FIRST_LAYER0_PSN,
                    &masks[..batch_n],
                    &mut self.cluster_buf[..total_bytes],
                );
            }
            for i in 0..batch_n {
                if masks[i] != 0xFFFF_FFFF {
                    let cluster_lba = (c + (i as u64)) * (SECTORS_PER_CLUSTER as u64);
                    self.fill_non_holo_sectors(
                        cluster_lba,
                        masks[i],
                        i * PAYLOAD_BYTES_PER_CLUSTER,
                    )?;
                }
            }
            self.current_cluster += batch_n as u64;
            self.cluster_pos = 0;
            self.cluster_len = total_bytes;
            return Ok(true);
        }

        self.current_cluster += 1;
        let cluster_lba = c * (SECTORS_PER_CLUSTER as u64);
        let holo_mask = self.holo_sector_mask(cluster_lba);

        if holo_mask != 0 {
            if let Some(spiral) = self.cd_spiral {
                self.render_cd_cluster(spiral, cluster_lba, holo_mask);
            } else if self.is_dvdr {
                self.render_dvd_cluster(cluster_lba, holo_mask);
            }
        }

        if holo_mask != 0xFFFF_FFFF {
            self.fill_non_holo_sectors(cluster_lba, holo_mask, 0)?;
        }

        self.cluster_pos = 0;
        self.cluster_len = PAYLOAD_BYTES_PER_CLUSTER;
        Ok(true)
    }
}

impl Read for HologramIsoReader {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        if buf.is_empty() {
            return Ok(0);
        }
        let mut written = 0usize;
        while written < buf.len() {
            if self.cluster_pos >= self.cluster_len && !self.render_next_cluster()? {
                break;
            }
            let avail = self.cluster_len - self.cluster_pos;
            let take = avail.min(buf.len() - written);
            buf[written..written + take]
                .copy_from_slice(&self.cluster_buf[self.cluster_pos..self.cluster_pos + take]);
            self.cluster_pos += take;
            written += take;
        }
        Ok(written)
    }
}

/// Helper to build a minimal default static `HologramStreamSpec` for programmatic / MCP exports.
pub fn minimal_stream_spec(
    format: &str,
    total_clusters: u64,
    volume_id: Option<String>,
    media_preset: Option<String>,
    spiral_shear_trim_deg: Option<f64>,
    field_u8: Vec<u8>,
    radial_bins: usize,
    angular_bins: usize,
) -> HologramStreamSpec {
    let is_dvd = BluRayMediaPreset::is_dvd_format(format);
    HologramStreamSpec {
        format: format.to_string(),
        total_clusters,
        radial_bins,
        angular_bins,
        r_min_mm: 24.0,
        r_max_mm: 58.0,
        r_cov0_mm: 24.0,
        r_cov1_mm: 58.0,
        uses_direct_physical_radius: false,
        cd_calibration: Default::default(),
        // BD-R: 0x44 bright grating carrier, 0xAA TIR dark-field filler.
        // DVD-R: 0xAA bright 3T-4T carrier, 0x00 long-run dark filler.
        carrier_bytes: if is_dvd { vec![0xAA] } else { vec![0x44] },
        filler_bytes: if is_dvd { vec![0x00] } else { vec![0xAA] },
        field_u8,
        metadata_cluster0: Vec::new(),
        cell_kind: None,
        cell_byte: None,
        cell_step: None,
        cell_carrier_offset: None,
        cell_carrier_len: None,
        carrier_pool: None,
        anim_carrier_count: None,
        anim_pattern_count: None,
        anim_pattern_index: None,
        anim_pattern_weights: None,
        anim_carrier_offsets: None,
        anim_carrier_lens: None,
        anim_carrier_pool: None,
        anim_carrier_periods_um: None,
        use_viterbi_trellis: None,
        stereo_cosine_warp: None,
        stereo_sector_count: None,
        stereo_sector_center_rad: None,
        trellis_dark_period_um: None,
        trellis_block_group: None,
        stereo_max_base_period_um: None,
        media_preset,
        spiral_shear_trim_deg,
        volume_id,
        mixtape_files: None,
        media_position: None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::fast_optical::sector_keystream_fast;
    use std::fs;
    use std::time::{SystemTime, UNIX_EPOCH};

    #[test]
    fn exact_cd_target_matches_the_physical_spokes_across_sector_boundaries() {
        use crate::cd_channel::{self, HIGH_TRANSITION, LOW_TRANSITION};
        let mut reader = HologramIsoReader::cd_calibration_spokes(
            cd_channel::clusters_to_radius(45.0), "Calibration".into(), -10.0,
        ).unwrap();
        let spiral = reader.cd_spiral.unwrap();
        for radius in [34.5, 35.5, 40.0, 44.9] {
            let lba = cd_channel::clusters_to_radius(radius) * SECTORS_PER_CLUSTER as u64;
            reader.render_cd_cluster(spiral, lba, u32::MAX);
            let mut illuminated = false;
            for sector in 0..SECTORS_PER_CLUSTER {
                let mut expected = [0; BYTES_PER_SECTOR];
                cd_channel::write_payload(lba + sector as u64, 0, &mut expected, |frame, _| {
                    let (r, theta) = spiral.position(frame);
                    let angle = theta.to_degrees().rem_euclid(30.0);
                    if (35.0..45.0).contains(&r) && angle.min(30.0 - angle).to_radians() * r < 0.3 {
                        illuminated = true;
                        HIGH_TRANSITION
                    } else {
                        LOW_TRANSITION
                    }
                });
                let start = sector * BYTES_PER_SECTOR;
                assert_eq!(reader.cluster_buf[start..start + BYTES_PER_SECTOR], expected);
            }
            assert_eq!(illuminated, radius >= 35.0);
        }
    }

    #[test]
    fn cd_trimmed_layout_samples_at_the_physical_radius() {
        use crate::cd_channel::{self, HIGH_TRANSITION, LOW_TRANSITION};

        let mut field = vec![0; 68];
        field[22..24].fill(255); // 35–36 mm on the 24–58 mm design field.
        let mut spec = minimal_stream_spec(
            "cdr700", cd_channel::clusters_to_radius(45.0), None, None, None, field, 68, 1,
        );
        let mut compressed = HologramIsoReader::new(spec.clone()).unwrap();
        spec.uses_direct_physical_radius = true;
        let mut direct = HologramIsoReader::new(spec).unwrap();
        let lba = cd_channel::clusters_to_radius(35.5) * SECTORS_PER_CLUSTER as u64;
        compressed.render_cd_cluster(compressed.cd_spiral.unwrap(), lba, 1);
        direct.render_cd_cluster(direct.cd_spiral.unwrap(), lba, 1);

        for (reader, symbol) in [(compressed, LOW_TRANSITION), (direct, HIGH_TRANSITION)] {
            let mut expected = [0; BYTES_PER_SECTOR];
            cd_channel::write_payload(lba, 0, &mut expected, |_, _| symbol);
            assert_eq!(reader.cluster_buf[..BYTES_PER_SECTOR], expected);
        }
    }

    fn unique_temp_file(label: &str) -> PathBuf {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        std::env::temp_dir().join(format!("holodisc-{label}-{}-{nanos}.bin", std::process::id()))
    }

    #[test]
    fn cd_iso_stream_preserves_volume_descriptors_and_extent() {
        let clusters = 16;
        let spec = minimal_stream_spec("cdr700", clusters, Some("CD ETCH TEST".into()),
                                       Some("cdR700".into()), Some(12.0),
                                       vec![0, 255, 24, 180], 2, 2);
        let mut reader = HologramIsoReader::new(spec).unwrap();
        let mut image = Vec::new();
        reader.read_to_end(&mut image).unwrap();
        assert_eq!(image.len(), clusters as usize * PAYLOAD_BYTES_PER_CLUSTER);

        let sector = |lba| &image[lba * BYTES_PER_SECTOR..(lba + 1) * BYTES_PER_SECTOR];
        let pvd = sector(16);
        assert_eq!(&pvd[..7], b"\x01CD001\x01");
        assert_eq!(&sector(17)[..7], b"\x02CD001\x01");
        assert_eq!(&sector(18)[..7], b"\xffCD001\x01");
        let u32le = |b: &[u8], i| u32::from_le_bytes(b[i..i + 4].try_into().unwrap());
        let u32be = |b: &[u8], i| u32::from_be_bytes(b[i..i + 4].try_into().unwrap());
        assert_eq!(u32le(pvd, 80), clusters as u32 * SECTORS_PER_CLUSTER as u32);
        assert_eq!(u32le(pvd, 80), u32be(pvd, 84));
        assert_eq!(&pvd[128..132], &[0, 8, 8, 0]);
        let root = sector(u32le(pvd, 158) as usize);
        let dot_dot = root[0] as usize;
        let record = dot_dot + root[dot_dot] as usize;
        let name = &root[record + 33..record + 33 + root[record + 32] as usize];
        assert_eq!(name, b"HOLO0000.BIN;1");
        let extent = u32le(root, record + 2);
        assert_eq!(extent, u32be(root, record + 6));
        let size = u32le(root, record + 10);
        assert_eq!(size, u32be(root, record + 14));
        assert_eq!(extent * BYTES_PER_SECTOR as u32 + size, image.len() as u32);
        // Adjacent sectors can land in the same uniformly lit cell.
        let first = extent as usize;
        let end = image.len() / BYTES_PER_SECTOR;
        assert!(((first + 1)..end).any(|lba| sector(lba) != sector(first)));
    }

    #[test]
    fn bd_scrambler_table_matches_bitwise_and_c_fast_reference() {
        let tables = BdStep8Tables::new();
        for &psn in &[0x0010_0000u32, 0x0010_0020, 0x0015_4320, 0x00C8_0000] {
            let mut fast = [0u8; BYTES_PER_SECTOR];
            tables.fill_sector_key(psn, &mut fast);
            let c_key = sector_keystream_fast(psn);
            let mut state = bd_scrambler_seed(psn);
            for (i, &b) in fast.iter().enumerate() {
                assert_eq!(b, (state & 0xff) as u8, "mismatch at PSN 0x{psn:X} byte {i}");
                assert_eq!(b, c_key[i], "C fast keystream mismatch at PSN 0x{psn:X} byte {i}");
                for _ in 0..8 {
                    state = bd_scrambler_step(state);
                }
            }
        }
    }

    #[test]
    fn dvd_scrambler_presets_match_ecma267() {
        let keys = build_dvd_keystreams();
        assert_eq!(keys[0][0], 0x01);
        assert_eq!(keys[1][0], 0x00);
        assert_eq!(keys[15][0], 0x05);
    }

    #[test]
    fn reader_streams_exact_size_and_preserves_cluster0() {
        let mut c0 = vec![0u8; PAYLOAD_BYTES_PER_CLUSTER];
        c0[16 * BYTES_PER_SECTOR..16 * BYTES_PER_SECTOR + 6].copy_from_slice(b"\x01CD001");
        let spec = HologramStreamSpec {
            format: "bdr".to_string(),
            total_clusters: 8,
            radial_bins: 16,
            angular_bins: 32,
            r_min_mm: 24.0,
            r_max_mm: 58.0,
            r_cov0_mm: 24.0,
            r_cov1_mm: 58.0,
            uses_direct_physical_radius: false,
            cd_calibration: Default::default(),
            carrier_bytes: vec![0xAA],
            filler_bytes: vec![0x00],
            field_u8: vec![180u8; 16 * 32],
            metadata_cluster0: c0.clone(),
            cell_kind: None,
            cell_byte: None,
            cell_step: None,
            cell_carrier_offset: None,
            cell_carrier_len: None,
            carrier_pool: None,
            anim_carrier_count: None,
            anim_pattern_count: None,
            anim_pattern_index: None,
            anim_pattern_weights: None,
            anim_carrier_offsets: None,
            anim_carrier_lens: None,
            anim_carrier_pool: None,
            anim_carrier_periods_um: None,
            use_viterbi_trellis: None,
            stereo_cosine_warp: None,
            stereo_sector_count: None,
            stereo_sector_center_rad: None,
            trellis_dark_period_um: None,
            trellis_block_group: None,
            stereo_max_base_period_um: None,
            media_preset: None,
            spiral_shear_trim_deg: None,
            volume_id: None,
            mixtape_files: None,
            media_position: None,
        };
        let mut reader = HologramIsoReader::new(spec).unwrap();
        let mut all = Vec::new();
        reader.read_to_end(&mut all).unwrap();
        assert_eq!(all.len(), 8 * PAYLOAD_BYTES_PER_CLUSTER);
        assert_eq!(&all[..PAYLOAD_BYTES_PER_CLUSTER], &c0[..]);
        assert!(all[PAYLOAD_BYTES_PER_CLUSTER..].iter().any(|&b| b != 0));
    }

    #[test]
    fn streams_hybrid_mixtape_from_disk_inner_and_outer_with_valid_iso9660() {
        let f1_path = unique_temp_file("mixtape-track1");
        let payload1: Vec<u8> = (0..5000usize).map(|i| ((i * 37 + 11) & 0xFF) as u8).collect();
        fs::write(&f1_path, &payload1).unwrap();

        for position in ["inner", "outer"] {
            let mut spec = minimal_stream_spec(
                "bdr",
                6,
                Some("COSMO_MIXTAPE".to_string()),
                Some("cmcmagBA5".to_string()),
                Some(0.0),
                vec![200u8; 8 * 16],
                8,
                16,
            );
            spec.mixtape_files = Some(vec![MixtapeDiskFile {
                path: f1_path.display().to_string(),
                iso_name: "Track 01.flac".to_string(),
                size_bytes: payload1.len() as u64,
            }]);
            spec.media_position = Some(position.to_string());

            let mut reader = HologramIsoReader::new(spec).unwrap();
            let mut iso = Vec::new();
            reader.read_to_end(&mut iso).unwrap();
            assert_eq!(iso.len(), 6 * PAYLOAD_BYTES_PER_CLUSTER);

            // Check ISO-9660 PVD at LBA 16, Joliet SVD at LBA 17, Terminator at LBA 18
            assert_eq!(&iso[16 * 2048..16 * 2048 + 6], b"\x01CD001");
            assert_eq!(&iso[17 * 2048..17 * 2048 + 6], b"\x02CD001");
            assert_eq!(&iso[18 * 2048..18 * 2048 + 6], b"\xFFCD001");

            // Expected file start LBA: cluster 1 (LBA 32) for inner, cluster 5 (LBA 160) for outer
            let expected_lba = if position == "inner" { 32usize } else { 5 * 32 };
            let start = expected_lba * 2048;
            assert_eq!(&iso[start..start + payload1.len()], &payload1[..]);
            // Final partial sector padded with zeros
            let padded_end = ((payload1.len() + 2047) / 2048) * 2048;
            assert!(iso[start + payload1.len()..start + padded_end]
                .iter()
                .all(|&b| b == 0));
        }

        let _ = fs::remove_file(&f1_path);
    }

    #[test]
    fn manual_bd_stock_uses_measured_geometry_and_rejects_malformed_pairs() {
        let mut spec = minimal_stream_spec("bdr", 4, None, None, None, vec![0; 128], 8, 16);
        assert!(BluRayMediaPreset::matching_media_id("VERBAT IMe").is_none());
        for raw in ["verbatIMeBX6A031", "23.985465,57.972866"] {
            spec.media_preset = Some(raw.into());
            let plan = build_bd_optical_plan(&spec).unwrap();
            assert_eq!(plan.spiral.r0, 23.985465);
            assert_eq!(plan.spiral.r1, 57.972866);
        }
        for raw in ["24,58", "23.9,57.9", "24.100000000,58.100000000"] {
            assert!(BluRayMediaPreset::custom(raw).is_some());
        }
        for raw in ["typo", "dvdR47", "24.1,58.2", "23.899999999,58", "24.,58", "24,58,",
                    "24, 58", "24,NaN", "24,5.8e1", "24,58.0000000001", " 24,58"] {
            spec.media_preset = Some(raw.into());
            assert!(build_bd_optical_plan(&spec).is_err(), "{raw}");
        }
    }

    #[test]
    fn bdr_multicarrier_and_anim_lut_encodes_cleanly() {
        let mut spec = minimal_stream_spec(
            "bdr",
            4,
            Some("ANIM_TEST".to_string()),
            Some("verbatimHTL".to_string()),
            Some(-2.5),
            Vec::new(),
            8,
            16,
        );
        let n = 8 * 16;
        spec.cell_kind = Some(vec![HD_CELL_ANIM; n]);
        spec.cell_byte = Some(vec![0x00; n]);
        spec.cell_step = Some(vec![0u32; n]);
        spec.anim_carrier_count = Some(2);
        spec.anim_pattern_count = Some(2);
        spec.anim_pattern_index = Some(vec![1u16; n]);
        spec.anim_pattern_weights = Some(vec![0.0, 0.0, 0.6, 0.4]);
        spec.anim_carrier_offsets = Some(vec![0, 1]);
        spec.anim_carrier_lens = Some(vec![1, 2]);
        spec.anim_carrier_pool = Some(vec![0xAA, 0xCC, 0x33]);

        let mut reader = HologramIsoReader::new(spec).unwrap();
        let mut iso = Vec::new();
        reader.read_to_end(&mut iso).unwrap();
        assert_eq!(iso.len(), 4 * PAYLOAD_BYTES_PER_CLUSTER);
        assert!(iso[PAYLOAD_BYTES_PER_CLUSTER..].iter().any(|&b| b != 0));
    }

    /// 3-cluster DVD-R spec whose sectors land mid-field (`frac` ≈ 0.5), so the radial shear
    /// twist is large enough to move samples across the 16 angular bins. Every radial row has
    /// the same mirror-asymmetric angular pattern (bins 1, 2, 3, 6 and 10 bright).
    fn dvd_parity_spec(shear_trim_deg: Option<f64>) -> HologramStreamSpec {
        let (radial, angular) = (4usize, 16usize);
        let mut field = vec![0u8; radial * angular];
        for ri in 0..radial {
            for ai in [1usize, 2, 3, 6, 10] {
                field[ri * angular + ai] = 255;
            }
        }
        let mut spec = minimal_stream_spec(
            "dvdr",
            3,
            Some("DVD_PARITY".to_string()),
            Some("dvdR47".to_string()),
            shear_trim_deg,
            field,
            radial,
            angular,
        );
        // Map the 24.000-24.003 mm physical band of 3 clusters to r_design ≈ 41 mm
        // inside the 24..58 mm field.
        spec.r_cov0_mm = 23.0;
        spec.r_cov1_mm = 25.0;
        spec
    }

    fn encode_dvd(spec: HologramStreamSpec) -> (HologramIsoReader, Vec<u8>) {
        let mut reader = HologramIsoReader::new(spec).unwrap();
        let mut iso = Vec::new();
        reader.read_to_end(&mut iso).unwrap();
        assert_eq!(iso.len(), 3 * PAYLOAD_BYTES_PER_CLUSTER);
        (reader, iso)
    }

    #[test]
    fn dvd_spiral_angle_increases_with_radius_like_macos_writer() {
        let geom =
            DvdSpiralGeometry::new(DVD_INNER_RADIUS_MM, DVD_TRACK_PITCH_MM, DVD_SECTOR_LENGTH_MM);
        let (r_start, theta_start) = geom.locate_sector(0);
        assert!((r_start - DVD_INNER_RADIUS_MM).abs() < 1e-12);
        assert!(theta_start.abs() < 1e-12);

        // About 29 sectors per turn at r = 24 mm, so LBA 1..=20 stay on the first revolution.
        let (mut prev_r, mut prev_theta) = (r_start, theta_start);
        for lba in 1..=20u64 {
            let (r, theta) = geom.locate_sector(lba);
            let winding = (r - DVD_INNER_RADIUS_MM) / geom.b;
            assert!(r > prev_r, "LBA {lba}: radius must grow outward");
            assert!(
                winding > 0.0 && winding < 2.0 * PI,
                "LBA {lba}: expected the first turn, winding {winding}"
            );
            // macOS HybridISOWriter DVD-R branch: rawTheta = +(rPhys - r0) / b.
            assert!(
                (theta - winding).abs() < 1e-12,
                "LBA {lba}: theta {theta} must equal +(r - r0) / b = {winding}"
            );
            assert!(theta > prev_theta, "LBA {lba}: DVD-R angle must increase with radius");
            // The angle advances by +arc / r along the track (the old sign gave 2π - arc / r).
            let arc_mm = (lba as f64) * DVD_SECTOR_LENGTH_MM;
            assert!(
                (theta - arc_mm / DVD_INNER_RADIUS_MM).abs() < 1e-3,
                "LBA {lba}: theta {theta} vs arc / r0 {}",
                arc_mm / DVD_INNER_RADIUS_MM
            );
            prev_r = r;
            prev_theta = theta;
        }
    }

    fn assert_dvd_sector(reader: &HologramIsoReader, iso: &[u8], lba: usize, expected: &[u8; 16]) {
        let start = lba * BYTES_PER_SECTOR;
        let key = &reader.dvd_keys[((0x30000 + lba) >> 4) & 15];
        for i in 0..BYTES_PER_SECTOR {
            assert_eq!(iso[start + i] ^ key[i], expected[i / 128], "LBA {lba}, byte {i}");
        }
    }

    #[test]
    fn dvd_midpoints_follow_positive_winding_and_radial_shear() {
        for trim_deg in [0.0_f64, 30.0, -17.5] {
            let (reader, iso) = encode_dvd(dvd_parity_spec(Some(trim_deg)));
            for lba in 32..96 {
                // Independent of the fast sector frame, solve the exact spiral at
                // all 16 chunk centers and look up the asymmetric test pattern.
                let expected = std::array::from_fn(|ch| {
                    let arc = (lba as f64 + (ch as f64 + 0.5) / 16.0) * DVD_SECTOR_LENGTH_MM;
                    let (r, _) = reader.dvd_geometry.locate_arc(arc);
                    let frac = (r - 23.0) / 2.0;
                    let theta = (r - 24.0) / reader.dvd_geometry.b + trim_deg.to_radians() * frac;
                    let bin = (theta.rem_euclid(2.0 * PI) / (2.0 * PI) * 16.0) as usize;
                    if matches!(bin, 1 | 2 | 3 | 6 | 10) { 0xAA } else { 0 }
                });
                assert_dvd_sector(&reader, &iso, lba, &expected);
            }
        }
    }

    #[test]
    fn dvd_uses_efmplus_grays_even_with_stale_bluray_carriers() {
        let geom =
            DvdSpiralGeometry::new(DVD_INNER_RADIUS_MM, DVD_TRACK_PITCH_MM, DVD_SECTOR_LENGTH_MM);
        let levels = vec![0, 12, 13, 25, 76, 77, 102, 127, 128, 153, 178, 179, 204, 229, 230, 255];
        let expected = [
            0, 0, 1, 1, 1, 0x11, 0x11, 0x11, 0x33, 0x33, 0x33, 0x55, 0x55, 0x55, 0xAA, 0xAA,
        ];
        for format in ["dvdr", "dvdR47", "DVD-R", "DVD+R"] {
            for direct in [true, false] {
                let mut spec = minimal_stream_spec(format, 3, None, None, None, levels.clone(), 16, 1);
                spec.carrier_bytes = vec![0x44, 0x77];
                spec.filler_bytes = vec![0xAA];
                spec.cell_kind = Some(vec![HD_CELL_CONST_BYTE; 16]);
                spec.cell_byte = Some(vec![0x44; 16]);
                spec.metadata_cluster0 = vec![0xA5; PAYLOAD_BYTES_PER_CLUSTER];
                spec.uses_direct_physical_radius = direct;
                // Fit exactly 16 radial rows into a single sector. Neighboring
                // sectors must remain dark, even next to the brightest row.
                let lo = geom.locate_sector(48).0;
                let hi = geom.locate_sector(49).0;
                if direct {
                    spec.r_min_mm = lo;
                    spec.r_max_mm = hi;
                } else {
                    spec.r_cov0_mm = lo;
                    spec.r_cov1_mm = hi;
                }
                let (reader, iso) = encode_dvd(spec);
                assert!(iso[..PAYLOAD_BYTES_PER_CLUSTER].iter().all(|&b| b == 0xA5));
                assert_dvd_sector(&reader, &iso, 47, &[0; 16]);
                assert_dvd_sector(&reader, &iso, 48, &expected);
                assert_dvd_sector(&reader, &iso, 49, &[0; 16]);
            }
        }
    }

    #[test]
    fn dvd_preserves_generated_metadata_and_file_sectors() {
        let path = unique_temp_file("dvd-track");
        let data = vec![0x4D; BYTES_PER_SECTOR + 37];
        fs::write(&path, &data).unwrap();
        let mut spec = dvd_parity_spec(None);
        spec.mixtape_files = Some(vec![MixtapeDiskFile {
            path: path.display().to_string(),
            iso_name: "Track.bin".into(),
            size_bytes: data.len() as u64,
        }]);
        let (reader, iso) = encode_dvd(spec);
        drop(reader);
        fs::remove_file(path).unwrap();
        let pvd = 16 * BYTES_PER_SECTOR;
        assert_eq!(&iso[pvd..pvd + 7], b"\x01CD001\x01");
        let start = PAYLOAD_BYTES_PER_CLUSTER;
        assert_eq!(&iso[start..start + data.len()], &data);
        assert!(iso[start + data.len()..start + 2 * BYTES_PER_SECTOR].iter().all(|&b| b == 0));
    }

    #[test]
    fn dvd_zero_shear_trim_leaves_output_unchanged() {
        assert_eq!(dvd_shear_trim_rad(None), 0.0);
        assert_eq!(dvd_shear_trim_rad(Some(0.0)), 0.0);
        assert_eq!(dvd_shear_trim_rad(Some(f64::NAN)), 0.0);
        assert_eq!(dvd_shear_trim_rad(Some(f64::INFINITY)), 0.0);
        let (_, untrimmed) = encode_dvd(dvd_parity_spec(None));
        for zero in [0.0_f64, -0.0] {
            let (_, iso) = encode_dvd(dvd_parity_spec(Some(zero)));
            assert!(iso == untrimmed, "trim {zero} deg must not change the DVD-R image");
        }
    }

    #[test]
    fn dvd_shear_trim_rotates_samples_by_trim_times_radial_fraction() {
        let trim_deg = 30.0_f64;
        let (flat_reader, flat_iso) = encode_dvd(dvd_parity_spec(Some(0.0)));
        let (trim_reader, trim_iso) = encode_dvd(dvd_parity_spec(Some(trim_deg)));
        assert!(flat_iso != trim_iso, "a non-zero trim must move DVD-R hologram samples");

        for lba in [0u64, 33, 47, 64, 95] {
            let flat = flat_reader.dvd_sector_frame(lba);
            let trimmed = trim_reader.dvd_sector_frame(lba);
            for arc_mm in [0.0, 2.0, DVD_SECTOR_LENGTH_MM] {
                let (frac, theta) = flat.sample_at(arc_mm);
                let (trimmed_frac, trimmed_theta) = trimmed.sample_at(arc_mm);
                assert_eq!(frac, trimmed_frac, "LBA {lba}: the trim must not move rows");
                assert!(frac > 0.49 && frac < 0.51, "LBA {lba}: frac {frac}");
                let twist = trimmed_theta - theta;
                let expected = trim_deg.to_radians() * frac;
                assert!(
                    (twist - expected).abs() < 1e-9,
                    "LBA {lba}, arc {arc_mm} mm: twist {twist} rad, expected {expected} rad"
                );
            }
        }

        // Out-of-range trims clamp to the ±60° calibration range.
        assert!((dvd_shear_trim_rad(Some(90.0)) - 60.0 * PI / 180.0).abs() < 1e-15);
        assert!((dvd_shear_trim_rad(Some(-90.0)) + 60.0 * PI / 180.0).abs() < 1e-15);
    }

    #[test]
    fn dvd_rejects_empty_field_band() {
        let mut spec = dvd_parity_spec(None);
        spec.r_max_mm = spec.r_min_mm;
        assert!(HologramIsoReader::new(spec).is_err());
    }
}
