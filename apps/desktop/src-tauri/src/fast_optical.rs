//! Safe Rust FFI bindings and exact ISO/IEC 30190 optical geometry for `CHoloDiscFast`.
//!
//! Mirrors macOS `HoloDiscCore/BDParams.swift` and `CHoloDiscFast/include/holodisc_fast.h`:
//! - Exact 304×216 LDC recording-frame payload interleaver (`BluRayPayloadLayout`).
//! - Clockwise data-side Archimedean spiral (`theta = -(r - r0) / b`) with calibrated
//!   per-stock media presets (`BluRayMediaPreset`) and per-spindle `spiral_shear_trim_deg`.
//! - Safe wrapper over `hd_design_and_scramble_cluster_neon` and `hd_trellis_design_cluster`.

use serde::{Deserialize, Serialize};
use std::f64::consts::PI;
use std::ptr;
use std::sync::OnceLock;

pub const HD_BYTES_PER_SECTOR: usize = 2048;
pub const HD_DATA_FRAME_BYTES: usize = 2052;
pub const HD_SECTORS_PER_CLUSTER: usize = 32;
pub const HD_CLUSTER_BYTES: usize = 65_536;
pub const HD_RECORDING_FRAMES: usize = 432;
pub const HD_CHANNEL_BITS_PER_RUB: f64 = 962_136.0;
pub const HD_CHANNEL_BIT_LENGTH_MM: f64 = 74.5e-6;
pub const HD_RUN_IN_CHANNEL_BITS: f64 = 2760.0;
pub const HD_CHANNEL_BITS_PER_FRAME: f64 = 1932.0;
pub const HD_FRAME_SYNC_CHANNEL_BITS: f64 = 30.0;

pub const BD_CLUSTERS_PER_LAYER: u64 = 381_856;
pub const BD_TOTAL_TRACK_LENGTH_MM: f64 =
    (BD_CLUSTERS_PER_LAYER as f64) * HD_CHANNEL_BITS_PER_RUB * HD_CHANNEL_BIT_LENGTH_MM;

pub const DVD_INNER_RADIUS_MM: f64 = 24.0;
pub const DVD_OUTER_RADIUS_MM: f64 = 58.0;
pub const DVD_CLUSTERS_PER_LAYER: u64 = 71_722;
pub const DVD_CHANNEL_BIT_LENGTH_MM: f64 = 133.333_333_333_333_34e-6;
pub const DVD_CLUSTER_PAIR_TRACK_LENGTH_MM: f64 = 2.0 * 619_008.0 * DVD_CHANNEL_BIT_LENGTH_MM;
pub const DVD_TOTAL_TRACK_LENGTH_MM: f64 =
    (DVD_CLUSTERS_PER_LAYER as f64) * DVD_CLUSTER_PAIR_TRACK_LENGTH_MM;

pub const HD_CELL_DARK: u8 = 0;
pub const HD_CELL_CONST_BYTE: u8 = 1;
pub const HD_CELL_DITHER_SINGLE: u8 = 2;
pub const HD_CELL_CONST_MULTI: u8 = 3;
pub const HD_CELL_DITHER_MULTI: u8 = 4;
pub const HD_CELL_ANIM: u8 = 5;

/// Default deep-UV dark field period for 17PP Viterbi trellis synthesis (6.00T = 0.4470 µm).
pub const DEFAULT_TRELLIS_DARK_PERIOD_UM: f64 = 0.4470;

// =========================================================================
// Media Presets & Clockwise Spiral Calibration
// =========================================================================

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum BluRayMediaPreset {
    VerbatimHTL,
    #[serde(rename = "verbatIMeBX6A031")]
    VerbatIMeBX6A031,
    Custom(f64, f64),
    CmcmagBA5,
    Standard,
    VerbatimMKM,
    RitekHTL,
    DvdR47,
}

impl BluRayMediaPreset {
    pub fn is_dvd_format(raw: &str) -> bool {
        matches!(raw.trim().to_ascii_lowercase().as_str(), "dvdr47" | "dvd-r" | "dvdr" | "dvd+r")
    }

    /// Keep a full pair within the 25 bytes available after HD_STK_ in the PVD.
    pub fn custom(raw: &str) -> Option<Self> {
        fn radius(text: &str) -> Option<f64> {
            let (whole, fraction) = text.split_once('.').unwrap_or((text, ""));
            if whole.len() != 2 || !whole.bytes().all(|b| b.is_ascii_digit())
                || text.ends_with('.') || fraction.len() > 9
                || !fraction.bytes().all(|b| b.is_ascii_digit())
            {
                return None;
            }
            text.parse().ok()
        }
        let (inner, outer) = raw.split_once(',')?;
        let (r0, r1) = (radius(inner)?, radius(outer)?);
        ((23.9..=24.1).contains(&r0) && (57.9..=58.1).contains(&r1))
            .then_some(Self::Custom(r0, r1))
    }

    pub fn parse_bd(raw: &str) -> Result<Self, String> {
        if raw.contains(',') {
            return Self::custom(raw).ok_or_else(||
                "Use an inner radius of 23.9–24.1 mm and an outer radius of 57.9–58.1 mm.".into()
            );
        }
        Ok(match raw.trim().to_ascii_lowercase().as_str() {
            "verbatimhtl" | "verbatim_htl" | "verbatim-htl" => Self::VerbatimHTL,
            "verbatimebx6a031" => Self::VerbatIMeBX6A031,
            "cmcmagba5" | "cmcmag_ba5" | "cmcmag-ba5" | "cmc" => Self::CmcmagBA5,
            "verbatimmkm" | "verbatim_mkm" | "verbatim-mkm" | "mkm" => Self::VerbatimMKM,
            "ritekhtl" | "ritek_htl" | "ritek-htl" | "ritek" => Self::RitekHTL,
            "standard" | "sonybd" | "sony_bd" => Self::Standard,
            _ => return Err("Unknown disc preset. Select a supported disc or enter both radii in millimeters.".into()),
        })
    }

    /// Maps an optical BD-R Media ID string (from MMC READ DISC STRUCTURE, e.g.
    /// `"CMCMAG BA5"`, `"VERBAT IMf"`, `"RITEK BR3"`) to its calibrated spiral stock preset.
    pub fn matching_media_id(media_id: &str) -> Option<Self> {
        let norm = media_id.to_ascii_uppercase().replace(['-', '_', '/'], " ");
        let mut parts: Vec<_> = norm.split_whitespace().collect();
        if parts.starts_with(&["CMC", "MAG"]) {
            parts.remove(0);
            parts[0] = "CMCMAG";
        }
        if parts.len() == 3 && parts[2].bytes().all(|b| b.is_ascii_digit()) {
            parts.pop();
        }
        match parts.as_slice() {
            ["CMCMAG", "BA5"] => Some(Self::CmcmagBA5),
            ["MKM", "003"] => Some(Self::VerbatimMKM),
            ["VERBAT", "IMF"] => Some(Self::VerbatimHTL),
            ["RITEK", "BR3"] => Some(Self::RitekHTL),
            _ => None,
        }
    }

    pub fn is_dvd(self) -> bool {
        self == Self::DvdR47
    }

    pub fn inner_radius_mm(self) -> f64 {
        match self {
            Self::VerbatIMeBX6A031 => 23.985_465,
            Self::Custom(inner, _) => inner,
            Self::VerbatimHTL => 23.987_042_157_339_335,
            Self::CmcmagBA5 => 23.986_982,
            Self::Standard => 24.0,
            Self::VerbatimMKM => 23.962_489_434_873_689,
            Self::RitekHTL => 23.988_051_132_988_176,
            Self::DvdR47 => DVD_INNER_RADIUS_MM,
        }
    }

    pub fn outer_radius_mm(self) -> f64 {
        match self {
            Self::VerbatIMeBX6A031 => 57.972_866,
            Self::Custom(_, outer) => outer,
            Self::VerbatimHTL => 57.987_960_341_783_236,
            Self::CmcmagBA5 => 57.987_900,
            Self::Standard => 58.0,
            Self::VerbatimMKM => 57.932_193_309_676_293,
            Self::RitekHTL => 58.022_403_484_851_93,
            Self::DvdR47 => DVD_OUTER_RADIUS_MM,
        }
    }

    pub fn total_track_length_mm(self) -> f64 {
        if self.is_dvd() {
            DVD_TOTAL_TRACK_LENGTH_MM
        } else {
            BD_TOTAL_TRACK_LENGTH_MM
        }
    }

    pub fn channel_bit_length_mm(self) -> f64 {
        if self.is_dvd() {
            DVD_CHANNEL_BIT_LENGTH_MM
        } else {
            HD_CHANNEL_BIT_LENGTH_MM
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct SpiralCalibration {
    pub preset: BluRayMediaPreset,
    pub shear_trim_deg: f64,
    pub r0_mm: f64,
    pub r1_mm: f64,
    pub delta_r1_um: f64,
    pub b_mm_per_rad: f64,
    pub track_pitch_um: f64,
}

/// Clockwise data-side Archimedean spiral (`theta = -(r - r0) / b`) fitted to a
/// calibrated media preset plus optional per-spindle shear trim.
#[derive(Debug, Clone, Copy)]
pub struct BluRaySpiralGeometry {
    pub r0: f64,
    pub r1: f64,
    pub b: f64,
    pub track_length_mm: f64,
    pub channel_bit_length_mm: f64,
    pub inner_primitive: f64,
    pub shear_trim_deg: f64,
}

impl BluRaySpiralGeometry {
    pub const CALIBRATION_INNER_RADIUS_MM: f64 = 35.0;
    pub const CALIBRATION_OUTER_RADIUS_MM: f64 = 45.0;
    pub const CALIBRATION_REF_RADIUS_MM: f64 = 40.0;

    #[inline]
    pub fn primitive(r: f64, b: f64) -> f64 {
        (r * (r * r + b * b).sqrt() + b * b * (r / b).asinh()) / (2.0 * b)
    }

    pub fn solve_b(r0: f64, r1: f64, track_length_mm: f64) -> f64 {
        let mut lo = 1e-15_f64;
        let mut hi = 1e-1_f64;
        for _ in 0..80 {
            let mid = 0.5 * (lo + hi);
            let arc = Self::primitive(r1, mid) - Self::primitive(r0, mid);
            if arc > track_length_mm {
                lo = mid;
            } else {
                hi = mid;
            }
        }
        0.5 * (lo + hi)
    }

    pub fn from_radii(
        r0: f64,
        r1: f64,
        track_length_mm: f64,
        channel_bit_length_mm: f64,
        shear_trim_deg: f64,
    ) -> Self {
        let b = Self::solve_b(r0, r1, track_length_mm);
        let inner_primitive = Self::primitive(r0, b);
        Self {
            r0,
            r1,
            b,
            track_length_mm,
            channel_bit_length_mm,
            inner_primitive,
            shear_trim_deg,
        }
    }

    pub fn solved_calibration(preset: BluRayMediaPreset, shear_trim_deg: f64) -> SpiralCalibration {
        let clamped_shear = if shear_trim_deg.is_finite() {
            shear_trim_deg.clamp(-60.0, 60.0)
        } else {
            0.0
        };
        let r0 = preset.inner_radius_mm();
        let r1_nom = preset.outer_radius_mm();
        let track_length_mm = preset.total_track_length_mm();
        let cbit_mm = preset.channel_bit_length_mm();
        let b_nom = Self::solve_b(r0, r1_nom, track_length_mm);

        if clamped_shear.abs() < 1e-12 {
            return SpiralCalibration {
                preset,
                shear_trim_deg: 0.0,
                r0_mm: r0,
                r1_mm: r1_nom,
                delta_r1_um: 0.0,
                b_mm_per_rad: b_nom,
                track_pitch_um: b_nom * 2.0 * PI * 1000.0,
            };
        }

        let inner_prim_nom = Self::primitive(r0, b_nom);
        let arc_lo = Self::primitive(Self::CALIBRATION_INNER_RADIUS_MM, b_nom) - inner_prim_nom;
        let arc_hi = Self::primitive(Self::CALIBRATION_OUTER_RADIUS_MM, b_nom) - inner_prim_nom;
        let bit_lo = arc_lo / cbit_mm;
        let bit_hi = arc_hi / cbit_mm;

        let nom_geom = Self::from_radii(r0, r1_nom, track_length_mm, cbit_mm, 0.0);
        let d_theta_nom =
            nom_geom.point_at_channel_bit(bit_hi).1 - nom_geom.point_at_channel_bit(bit_lo).1;

        let delta_r = Self::CALIBRATION_OUTER_RADIUS_MM - Self::CALIBRATION_INNER_RADIUS_MM;
        let target_drift_rad =
            -(delta_r / Self::CALIBRATION_REF_RADIUS_MM) * (clamped_shear * PI / 180.0).tan();

        let drift = |d_r1_mm: f64| -> f64 {
            let g = Self::from_radii(r0, r1_nom + d_r1_mm, track_length_mm, cbit_mm, 0.0);
            let d_theta = g.point_at_channel_bit(bit_hi).1 - g.point_at_channel_bit(bit_lo).1;
            d_theta - d_theta_nom
        };

        let mut lo = -0.002_f64;
        let mut hi = 0.002_f64;
        while drift(lo) > target_drift_rad {
            lo *= 2.0;
        }
        while drift(hi) < target_drift_rad {
            hi *= 2.0;
        }

        let mut best_delta_mm = 0.0_f64;
        for _ in 0..28 {
            let mid = 0.5 * (lo + hi);
            let val = drift(mid);
            best_delta_mm = mid;
            if (val - target_drift_rad).abs() < 1e-12 {
                break;
            }
            if val < target_drift_rad {
                lo = mid;
            } else {
                hi = mid;
            }
        }

        let r1_adj = r1_nom + best_delta_mm;
        let b_adj = Self::solve_b(r0, r1_adj, track_length_mm);
        SpiralCalibration {
            preset,
            shear_trim_deg: clamped_shear,
            r0_mm: r0,
            r1_mm: r1_adj,
            delta_r1_um: best_delta_mm * 1000.0,
            b_mm_per_rad: b_adj,
            track_pitch_um: b_adj * 2.0 * PI * 1000.0,
        }
    }

    pub fn from_preset(preset: BluRayMediaPreset, shear_trim_deg: f64) -> Self {
        let cal = Self::solved_calibration(preset, shear_trim_deg);
        let inner_primitive = Self::primitive(cal.r0_mm, cal.b_mm_per_rad);
        Self {
            r0: cal.r0_mm,
            r1: cal.r1_mm,
            b: cal.b_mm_per_rad,
            track_length_mm: preset.total_track_length_mm(),
            channel_bit_length_mm: preset.channel_bit_length_mm(),
            inner_primitive,
            shear_trim_deg: cal.shear_trim_deg,
        }
    }

    pub fn track_pitch_um(&self) -> f64 {
        self.b * 2.0 * PI * 1000.0
    }

    /// Physical radius (mm) and clockwise data-side angle (rad, `-(r - r0) / b`)
    /// at a given channel bit counted from the start of the data zone.
    #[inline]
    pub fn point_at_channel_bit(&self, channel_bit: f64) -> (f64, f64) {
        let arc_mm = channel_bit * self.channel_bit_length_mm;
        let mut r = (self.r0 * self.r0 + 2.0 * self.b * arc_mm).sqrt();
        for _ in 0..3 {
            let root = (r * r + self.b * self.b).sqrt();
            let f = Self::primitive(r, self.b) - self.inner_primitive - arc_mm;
            let d = root / self.b;
            r -= f / d;
        }
        r = r.clamp(self.r0, self.r1);
        (r, -(r - self.r0) / self.b)
    }
}

// =========================================================================
// Exact ISO/IEC 30190 LDC Interleaver (BluRayPayloadLayout)
// =========================================================================

pub struct BluRayPayloadLayout {
    pub frame_start: [i32; HD_RECORDING_FRAMES + 1],
    pub frame_base_arc_mm: [f64; HD_RECORDING_FRAMES],
    pub frame_first_bit: [f64; HD_RECORDING_FRAMES],
    pub frame_last_bit: [f64; HD_RECORDING_FRAMES],
    pub payload_offsets: Box<[u16; HD_CLUSTER_BYTES]>,
    pub bit_in_frame: Box<[f64; HD_CLUSTER_BYTES]>,
}

impl BluRayPayloadLayout {
    /// Exact ISO/IEC 30190 recording frame (0..432) and LDC column (0..152) of a user byte.
    #[inline]
    pub fn ldc_position(sector: usize, byte: usize) -> (usize, usize) {
        let serial = sector * HD_DATA_FRAME_BYTES + byte;
        let col = serial / 216;
        let row = serial % 216;
        let frame = 2 * row + (col & 1);
        let ldc_col = (col / 2 + 152 - (row * 3) % 152) % 152;
        (frame, ldc_col)
    }

    /// Channel-bit midpoint offset of an LDC column inside its recording frame (after 30-bit sync).
    #[inline]
    pub fn bit_in_frame_for_col(ldc_col: usize) -> f64 {
        let ecc_col = ldc_col + ldc_col / 38;
        let midpoint = ecc_col * 8 + 4;
        let dc = if midpoint < 25 {
            0
        } else {
            1 + (midpoint - 25) / 45
        };
        ((midpoint + dc) as f64) * 1.5
    }

    pub fn global() -> &'static Self {
        static LAYOUT: OnceLock<BluRayPayloadLayout> = OnceLock::new();
        LAYOUT.get_or_init(Self::build)
    }

    fn build() -> Self {
        let mut frames: Vec<Vec<(u16, f64)>> = vec![Vec::with_capacity(152); HD_RECORDING_FRAMES];
        for i in 0..HD_CLUSTER_BYTES {
            let (frame, ldc_col) = Self::ldc_position(i >> 11, i & 2047);
            frames[frame].push((i as u16, Self::bit_in_frame_for_col(ldc_col)));
        }

        let mut frame_start = [0i32; HD_RECORDING_FRAMES + 1];
        let mut frame_base_arc_mm = [0.0f64; HD_RECORDING_FRAMES];
        let mut frame_first_bit = [0.0f64; HD_RECORDING_FRAMES];
        let mut frame_last_bit = [0.0f64; HD_RECORDING_FRAMES];
        let mut payload_offsets = vec![0u16; HD_CLUSTER_BYTES].into_boxed_slice();
        let mut bit_in_frame = vec![0.0f64; HD_CLUSTER_BYTES].into_boxed_slice();

        let mut cursor = 0usize;
        for f in 0..HD_RECORDING_FRAMES {
            frames[f].sort_by(|a, b| a.1.total_cmp(&b.1));
            frame_start[f] = cursor as i32;
            frame_base_arc_mm[f] = (HD_RUN_IN_CHANNEL_BITS
                + (f as f64) * HD_CHANNEL_BITS_PER_FRAME
                + HD_FRAME_SYNC_CHANNEL_BITS)
                * HD_CHANNEL_BIT_LENGTH_MM;
            if let Some(first) = frames[f].first() {
                frame_first_bit[f] = first.1;
            }
            if let Some(last) = frames[f].last() {
                frame_last_bit[f] = last.1;
            }
            for &(off, bit) in &frames[f] {
                payload_offsets[cursor] = off;
                bit_in_frame[cursor] = bit;
                cursor += 1;
            }
        }
        frame_start[HD_RECORDING_FRAMES] = cursor as i32;
        assert_eq!(cursor, HD_CLUSTER_BYTES);

        Self {
            frame_start,
            frame_base_arc_mm,
            frame_first_bit,
            frame_last_bit,
            payload_offsets: payload_offsets.try_into().expect("65536 u16"),
            bit_in_frame: bit_in_frame.try_into().expect("65536 f64"),
        }
    }
}

// =========================================================================
// Raw C FFI Structs & Functions (`c_fast/holodisc_fast.h`)
// =========================================================================

#[repr(C)]
#[derive(Debug, Clone, Copy, Default)]
pub struct BdPlanStats {
    pub ok: i32,
    pub score: f32,
    pub nonrobust: u32,
    pub fail_or: u8,
    pub memo_hits: u64,
    pub memo_misses: u64,
}

#[repr(C)]
pub struct HdClusterPlan {
    pub frame_start: *const i32,
    pub frame_base_arc_mm: *const f64,
    pub frame_first_bit: *const f64,
    pub frame_last_bit: *const f64,
    pub payload_offsets: *const u16,
    pub bit_in_frame: *const f64,

    pub radial_bins: i32,
    pub angular_bins: i32,
    pub cell_kind: *const u8,
    pub cell_byte: *const u8,
    pub cell_step: *const u32,
    pub cell_carrier_offset: *const u32,
    pub cell_carrier_len: *const u16,
    pub carrier_pool: *const u8,
    pub row_uniform_byte: *const i16,

    pub has_animation: i32,
    pub anim_carrier_count: i32,
    pub anim_pattern_count: i32,
    pub anim_pattern_index: *const u16,
    pub anim_pattern_weights: *const f32,
    pub anim_carrier_offsets: *const u32,
    pub anim_carrier_lens: *const u16,
    pub anim_carrier_pool: *const u8,

    pub spiral_r0: f64,
    pub spiral_r1: f64,
    pub spiral_b: f64,
    pub spiral_inner_primitive: f64,
    pub covered_lo: f64,
    pub covered_hi: f64,
    pub r_min: f64,
    pub r_max: f64,
    pub r_design_scale: f64,
    pub r_design_offset: f64,
    pub filler: u8,

    pub use_viterbi_trellis: i32,
    pub anim_carrier_periods_um: *const f64,
    pub stereo_cosine_warp: i32,
    pub stereo_sector_count: i32,
    pub stereo_sector_center_rad: f64,
    pub trellis_dark_period_um: f64,
    pub trellis_block_group: i32,
    pub stereo_max_base_period_um: f64,
}

extern "C" {
    fn hd_sector_keystream_fast(psn: u32, out_2052: *mut u8);

    fn hd_spiral_eval_offset(
        r0_c: f64,
        theta0_c: f64,
        spiral_r0: f64,
        spiral_r1: f64,
        spiral_b: f64,
        arc_delta_mm: f64,
        out_r: *mut f64,
        out_theta: *mut f64,
    );

    fn hd_design_and_scramble_cluster_neon(
        plan: *const HdClusterPlan,
        cluster_index: u32,
        first_psn: u32,
        r0_c: f64,
        theta0_c: f64,
        holo_sector_mask: u32,
        scratch_plain_65536: *mut u8,
        dst_65536: *mut u8,
    );

    fn hd_trellis_design_cluster(
        plan: *const HdClusterPlan,
        cluster_index: u32,
        first_psn: u32,
        r0_c: f64,
        theta0_c: f64,
        holo_sector_mask: u32,
        scratch_user_65536: *mut u8,
        dst_65536: *mut u8,
    ) -> BdPlanStats;
}

/// Safe wrapper for the 8-way GF(2) table-driven ISO/IEC 30190 §13.4 LFSR keystream.
pub fn sector_keystream_fast(psn: u32) -> [u8; HD_DATA_FRAME_BYTES] {
    let mut out = [0u8; HD_DATA_FRAME_BYTES];
    unsafe {
        hd_sector_keystream_fast(psn, out.as_mut_ptr());
    }
    out
}

/// Safe wrapper for `hd_spiral_eval_offset`.
pub fn spiral_eval_offset(
    r0_c: f64,
    theta0_c: f64,
    spiral: &BluRaySpiralGeometry,
    arc_delta_mm: f64,
) -> (f64, f64) {
    let mut out_r = 0.0;
    let mut out_theta = 0.0;
    unsafe {
        hd_spiral_eval_offset(
            r0_c,
            theta0_c,
            spiral.r0,
            spiral.r1,
            spiral.b,
            arc_delta_mm,
            &mut out_r,
            &mut out_theta,
        );
    }
    (out_r, out_theta)
}

// =========================================================================
// Owned Safe Cluster Plan Wrapper
// =========================================================================

pub struct PreparedOpticalPlan {
    pub radial_bins: usize,
    pub angular_bins: usize,
    pub cell_kind: Vec<u8>,
    pub cell_byte: Vec<u8>,
    pub cell_step: Vec<u32>,
    pub cell_carrier_offset: Option<Vec<u32>>,
    pub cell_carrier_len: Option<Vec<u16>>,
    pub carrier_pool: Option<Vec<u8>>,
    pub row_uniform_byte: Vec<i16>,

    pub has_animation: bool,
    pub anim_carrier_count: usize,
    pub anim_pattern_count: usize,
    pub anim_pattern_index: Option<Vec<u16>>,
    pub anim_pattern_weights: Option<Vec<f32>>,
    pub anim_carrier_offsets: Option<Vec<u32>>,
    pub anim_carrier_lens: Option<Vec<u16>>,
    pub anim_carrier_pool: Option<Vec<u8>>,

    pub spiral: BluRaySpiralGeometry,
    pub covered_lo: f64,
    pub covered_hi: f64,
    pub r_min: f64,
    pub r_max: f64,
    pub r_design_scale: f64,
    pub r_design_offset: f64,
    pub filler: u8,

    pub use_viterbi_trellis: bool,
    pub anim_carrier_periods_um: Option<Vec<f64>>,
    pub stereo_cosine_warp: bool,
    pub stereo_sector_count: i32,
    pub stereo_sector_center_rad: f64,
    pub trellis_dark_period_um: f64,
    pub trellis_block_group: i32,
    pub stereo_max_base_period_um: f64,
}

impl PreparedOpticalPlan {
    pub fn compute_row_uniform_bytes(
        radial_bins: usize,
        angular_bins: usize,
        cell_kind: &[u8],
        cell_byte: &[u8],
        filler: u8,
    ) -> Vec<i16> {
        let mut rows = vec![-1i16; radial_bins];
        for ri in 0..radial_bins {
            let base = ri * angular_bins;
            let mut uniform_val: Option<i16> = None;
            let mut is_uniform = true;
            for ai in 0..angular_bins {
                let cell = base + ai;
                let eff = match cell_kind[cell] {
                    HD_CELL_DARK => Some(filler as i16),
                    HD_CELL_CONST_BYTE => Some(cell_byte[cell] as i16),
                    _ => None,
                };
                match eff {
                    Some(v) => match uniform_val {
                        None => uniform_val = Some(v),
                        Some(prev) if prev == v => {}
                        Some(_) => {
                            is_uniform = false;
                            break;
                        }
                    },
                    None => {
                        is_uniform = false;
                        break;
                    }
                }
            }
            if is_uniform {
                if let Some(v) = uniform_val {
                    rows[ri] = v;
                }
            }
        }
        rows
    }

    fn as_c_plan(&self) -> HdClusterPlan {
        let layout = BluRayPayloadLayout::global();
        HdClusterPlan {
            frame_start: layout.frame_start.as_ptr(),
            frame_base_arc_mm: layout.frame_base_arc_mm.as_ptr(),
            frame_first_bit: layout.frame_first_bit.as_ptr(),
            frame_last_bit: layout.frame_last_bit.as_ptr(),
            payload_offsets: layout.payload_offsets.as_ptr(),
            bit_in_frame: layout.bit_in_frame.as_ptr(),

            radial_bins: self.radial_bins as i32,
            angular_bins: self.angular_bins as i32,
            cell_kind: self.cell_kind.as_ptr(),
            cell_byte: self.cell_byte.as_ptr(),
            cell_step: self.cell_step.as_ptr(),
            cell_carrier_offset: self
                .cell_carrier_offset
                .as_ref()
                .map_or(ptr::null(), |v| v.as_ptr()),
            cell_carrier_len: self
                .cell_carrier_len
                .as_ref()
                .map_or(ptr::null(), |v| v.as_ptr()),
            carrier_pool: self
                .carrier_pool
                .as_ref()
                .map_or(ptr::null(), |v| v.as_ptr()),
            row_uniform_byte: self.row_uniform_byte.as_ptr(),

            has_animation: i32::from(self.has_animation),
            anim_carrier_count: self.anim_carrier_count as i32,
            anim_pattern_count: self.anim_pattern_count as i32,
            anim_pattern_index: self
                .anim_pattern_index
                .as_ref()
                .map_or(ptr::null(), |v| v.as_ptr()),
            anim_pattern_weights: self
                .anim_pattern_weights
                .as_ref()
                .map_or(ptr::null(), |v| v.as_ptr()),
            anim_carrier_offsets: self
                .anim_carrier_offsets
                .as_ref()
                .map_or(ptr::null(), |v| v.as_ptr()),
            anim_carrier_lens: self
                .anim_carrier_lens
                .as_ref()
                .map_or(ptr::null(), |v| v.as_ptr()),
            anim_carrier_pool: self
                .anim_carrier_pool
                .as_ref()
                .map_or(ptr::null(), |v| v.as_ptr()),

            spiral_r0: self.spiral.r0,
            spiral_r1: self.spiral.r1,
            spiral_b: self.spiral.b,
            spiral_inner_primitive: self.spiral.inner_primitive,
            covered_lo: self.covered_lo,
            covered_hi: self.covered_hi,
            r_min: self.r_min,
            r_max: self.r_max,
            r_design_scale: self.r_design_scale,
            r_design_offset: self.r_design_offset,
            filler: self.filler,

            use_viterbi_trellis: i32::from(self.use_viterbi_trellis),
            anim_carrier_periods_um: self
                .anim_carrier_periods_um
                .as_ref()
                .map_or(ptr::null(), |v| v.as_ptr()),
            stereo_cosine_warp: i32::from(self.stereo_cosine_warp),
            stereo_sector_count: self.stereo_sector_count,
            stereo_sector_center_rad: self.stereo_sector_center_rad,
            trellis_dark_period_um: self.trellis_dark_period_um,
            trellis_block_group: self.trellis_block_group,
            stereo_max_base_period_um: self.stereo_max_base_period_um,
        }
    }

    /// Safe wrapper around `hd_design_and_scramble_cluster_neon` (or `hd_trellis_design_cluster`
    /// when `self.use_viterbi_trellis` is true).
    pub fn design_and_scramble_cluster(
        &self,
        cluster_index: u32,
        first_psn: u32,
        holo_sector_mask: u32,
        scratch_plain: &mut [u8],
        dst: &mut [u8],
    ) -> Option<BdPlanStats> {
        assert!(scratch_plain.len() >= HD_CLUSTER_BYTES);
        assert!(dst.len() >= HD_CLUSTER_BYTES);
        let (r0_c, theta0_c) = self
            .spiral
            .point_at_channel_bit((cluster_index as f64) * HD_CHANNEL_BITS_PER_RUB);
        let c_plan = self.as_c_plan();
        if self.use_viterbi_trellis {
            let stats = unsafe {
                hd_trellis_design_cluster(
                    &c_plan,
                    cluster_index,
                    first_psn,
                    r0_c,
                    theta0_c,
                    holo_sector_mask,
                    scratch_plain.as_mut_ptr(),
                    dst.as_mut_ptr(),
                )
            };
            Some(stats)
        } else {
            unsafe {
                hd_design_and_scramble_cluster_neon(
                    &c_plan,
                    cluster_index,
                    first_psn,
                    r0_c,
                    theta0_c,
                    holo_sector_mask,
                    scratch_plain.as_mut_ptr(),
                    dst.as_mut_ptr(),
                );
            }
            None
        }
    }

    /// Multi-threaded batch renderer for `holo_masks.len()` consecutive BD-R clusters.
    /// Produces byte-for-byte identical output to calling `design_and_scramble_cluster`
    /// sequentially while saturating all available CPU cores for 17PP Viterbi trellis burns.
    pub fn design_and_scramble_batch(
        &self,
        start_cluster: u32,
        first_layer0_psn: u32,
        holo_masks: &[u32],
        dst_batch: &mut [u8],
    ) {
        let count = holo_masks.len();
        if count == 0 {
            return;
        }
        assert!(dst_batch.len() >= count * HD_CLUSTER_BYTES);

        let workers = std::thread::available_parallelism()
            .map(|n| {
                // Leave a logical processor for the Windows guest, UI and storage driver.
                if cfg!(windows) { n.get().saturating_sub(1).max(1) } else { n.get() }
            })
            .unwrap_or(1)
            .min(count)
            .min(8);

        if workers <= 1 {
            let mut scratch = vec![0u8; HD_CLUSTER_BYTES];
            for (idx, &mask) in holo_masks.iter().enumerate() {
                if mask == 0 {
                    continue;
                }
                let c = start_cluster.wrapping_add(idx as u32);
                let first_psn = first_layer0_psn.wrapping_add(c.wrapping_mul(32));
                let off = idx * HD_CLUSTER_BYTES;
                self.design_and_scramble_cluster(
                    c,
                    first_psn,
                    mask,
                    &mut scratch,
                    &mut dst_batch[off..off + HD_CLUSTER_BYTES],
                );
            }
            return;
        }

        let per_worker = count.div_ceil(workers);
        std::thread::scope(|scope| {
            for (wi, chunk) in dst_batch[..count * HD_CLUSTER_BYTES]
                .chunks_mut(per_worker * HD_CLUSTER_BYTES)
                .enumerate()
            {
                let base_idx = wi * per_worker;
                let chunk_clusters = chunk.len() / HD_CLUSTER_BYTES;
                let masks_slice = &holo_masks[base_idx..base_idx + chunk_clusters];
                scope.spawn(move || {
                    let mut scratch = vec![0u8; HD_CLUSTER_BYTES];
                    for (local_i, &mask) in masks_slice.iter().enumerate() {
                        if mask == 0 {
                            continue;
                        }
                        let c = start_cluster.wrapping_add((base_idx + local_i) as u32);
                        let first_psn = first_layer0_psn.wrapping_add(c.wrapping_mul(32));
                        let off = local_i * HD_CLUSTER_BYTES;
                        self.design_and_scramble_cluster(
                            c,
                            first_psn,
                            mask,
                            &mut scratch,
                            &mut chunk[off..off + HD_CLUSTER_BYTES],
                        );
                    }
                });
            }
        });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ldc_payload_layout_covers_all_65536_bytes_bijectively() {
        let layout = BluRayPayloadLayout::global();
        assert_eq!(layout.frame_start[0], 0);
        assert_eq!(layout.frame_start[HD_RECORDING_FRAMES], HD_CLUSTER_BYTES as i32);

        let mut seen = vec![false; HD_CLUSTER_BYTES];
        for f in 0..HD_RECORDING_FRAMES {
            let s = layout.frame_start[f] as usize;
            let e = layout.frame_start[f + 1] as usize;
            assert!(e > s, "frame {f} must have payload bytes");
            assert!((layout.frame_first_bit[f] - layout.bit_in_frame[s]).abs() < 1e-12);
            assert!((layout.frame_last_bit[f] - layout.bit_in_frame[e - 1]).abs() < 1e-12);
            for k in s..e {
                let off = layout.payload_offsets[k] as usize;
                assert!(!seen[off], "duplicate payload offset {off}");
                seen[off] = true;
                if k > s {
                    assert!(
                        layout.bit_in_frame[k] > layout.bit_in_frame[k - 1],
                        "frame {f} bit_in_frame not strictly ascending"
                    );
                }
            }
        }
        assert!(seen.into_iter().all(|b| b));

        // Spot-check ISO/IEC 30190 LDC formula against BDParams.swift
        assert_eq!(BluRayPayloadLayout::ldc_position(0, 0), (0, 0));
        assert_eq!(BluRayPayloadLayout::ldc_position(0, 1), (2, 149));
        assert!((BluRayPayloadLayout::bit_in_frame_for_col(0) - 6.0).abs() < 1e-9);
    }

    #[test]
    fn clockwise_spiral_and_presets_match_macos_calibration() {
        let std_geom = BluRaySpiralGeometry::from_preset(BluRayMediaPreset::Standard, 0.0);
        let (r_start, th_start) = std_geom.point_at_channel_bit(0.0);
        assert!((r_start - 24.0).abs() < 1e-9);
        assert!(th_start.abs() < 1e-9);

        let (r_mid, th_mid) = std_geom.point_at_channel_bit(100_000.0 * HD_CHANNEL_BITS_PER_RUB);
        assert!(r_mid > 30.0 && r_mid < 50.0);
        // Clockwise spiral on data side has negative theta = -(r - r0) / b
        assert!(th_mid < 0.0);
        assert!((th_mid + (r_mid - std_geom.r0) / std_geom.b).abs() < 1e-9);

        let cal_pos = BluRaySpiralGeometry::solved_calibration(BluRayMediaPreset::CmcmagBA5, 20.0);
        assert!(cal_pos.delta_r1_um < 0.0, "positive CW shear should tighten r1");

        assert_eq!(BluRayMediaPreset::matching_media_id("VERBAT IMe"), None);
        assert_eq!(BluRayMediaPreset::matching_media_id("CMCMAG BA3"), None);
        assert_eq!(BluRayMediaPreset::matching_media_id("CMCMAG/BA5/0"), Some(BluRayMediaPreset::CmcmagBA5));
        assert_eq!(
            BluRayMediaPreset::matching_media_id("CMCMAG BA5"),
            Some(BluRayMediaPreset::CmcmagBA5)
        );
        assert_eq!(
            BluRayMediaPreset::matching_media_id("VERBAT IMf"),
            Some(BluRayMediaPreset::VerbatimHTL)
        );
        assert_eq!(
            BluRayMediaPreset::matching_media_id("RITEK BR3"),
            Some(BluRayMediaPreset::RitekHTL)
        );
    }

    #[test]
    fn c_fast_keystream_and_cluster_design_ffi_works() {
        let key = sector_keystream_fast(0x0010_0000);
        // First byte of PSN 0x0010_0000 -> seed 0x8000 -> low byte 0x00
        assert_eq!(key[0], 0x00);

        let radial_bins = 8usize;
        let angular_bins = 16usize;
        let n = radial_bins * angular_bins;
        let mut cell_kind = vec![HD_CELL_CONST_BYTE; n];
        let cell_byte = vec![0xAAu8; n];
        let cell_step = vec![0u32; n];
        // Make half the cells dark so it runs the non-uniform LDC scatter path
        for cell in cell_kind.iter_mut().take(n / 2) {
            *cell = HD_CELL_DARK;
        }
        let row_uniform_byte =
            PreparedOpticalPlan::compute_row_uniform_bytes(radial_bins, angular_bins, &cell_kind, &cell_byte, 0x00);

        let spiral = BluRaySpiralGeometry::from_preset(BluRayMediaPreset::CmcmagBA5, 0.0);
        let plan = PreparedOpticalPlan {
            radial_bins,
            angular_bins,
            cell_kind,
            cell_byte,
            cell_step,
            cell_carrier_offset: None,
            cell_carrier_len: None,
            carrier_pool: None,
            row_uniform_byte,
            has_animation: false,
            anim_carrier_count: 0,
            anim_pattern_count: 0,
            anim_pattern_index: None,
            anim_pattern_weights: None,
            anim_carrier_offsets: None,
            anim_carrier_lens: None,
            anim_carrier_pool: None,
            spiral,
            covered_lo: spiral.r0,
            covered_hi: spiral.r1,
            r_min: 24.0,
            r_max: 58.0,
            r_design_scale: 1.0,
            r_design_offset: 0.0,
            filler: 0x00,
            use_viterbi_trellis: false,
            anim_carrier_periods_um: None,
            stereo_cosine_warp: false,
            stereo_sector_count: 1,
            stereo_sector_center_rad: PI / 2.0,
            trellis_dark_period_um: DEFAULT_TRELLIS_DARK_PERIOD_UM,
            trellis_block_group: 4,
            stereo_max_base_period_um: 0.0,
        };

        let mut scratch = vec![0u8; HD_CLUSTER_BYTES];
        let mut dst = vec![0u8; HD_CLUSTER_BYTES];
        plan.design_and_scramble_cluster(1, 0x0010_0020, 0xFFFF_FFFF, &mut scratch, &mut dst);
        // Verify scrambler XORed output differs from all-zero and all-0xAA
        assert!(dst.iter().any(|&b| b != 0x00));
        assert!(dst.iter().any(|&b| b != 0xAA));

        // Verify un-scrambling sector 0 recovers exact filler/carrier bytes
        let k1 = sector_keystream_fast(0x0010_0020);
        for i in 0..HD_BYTES_PER_SECTOR {
            let unscrambled = dst[i] ^ k1[i];
            assert!(unscrambled == 0x00 || unscrambled == 0xAA);
        }

        // Also exercise the RayInk 17PP Viterbi trellis + GF(2) EDC bridge C path
        let mut trellis_plan = plan;
        trellis_plan.use_viterbi_trellis = true;
        trellis_plan.stereo_cosine_warp = true;
        let stats = trellis_plan
            .design_and_scramble_cluster(2, 0x0010_0040, 0xFFFF_FFFF, &mut scratch, &mut dst)
            .expect("trellis stats");
        assert_eq!(stats.ok, 1, "17PP Viterbi trellis should synthesize valid cluster");
        assert!(dst.iter().any(|&b| b != 0x00));

        // Verify multi-threaded batch rendering matches single-threaded output byte-for-byte
        let batch_n = 12usize;
        let start_cluster = 4u32;
        let masks = vec![0xFFFF_FFFFu32; batch_n];
        let mut seq_out = vec![0u8; batch_n * HD_CLUSTER_BYTES];
        for i in 0..batch_n {
            let c = start_cluster + (i as u32);
            let psn = 0x0010_0000u32 + c * 32;
            trellis_plan.design_and_scramble_cluster(
                c,
                psn,
                masks[i],
                &mut scratch,
                &mut seq_out[i * HD_CLUSTER_BYTES..(i + 1) * HD_CLUSTER_BYTES],
            );
        }
        let mut batch_out = vec![0u8; batch_n * HD_CLUSTER_BYTES];
        trellis_plan.design_and_scramble_batch(start_cluster, 0x0010_0000, &masks, &mut batch_out);
        assert_eq!(
            batch_out, seq_out,
            "multi-threaded 17PP batch renderer must match single-threaded output byte-for-byte"
        );
    }
}
