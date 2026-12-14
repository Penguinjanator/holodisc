//! ECMA-130 Mode 1 payload shaping for CD-R and CD-RW.
//!
//! The drive adds sector framing, EDC/ECC, CIRC parity, subcode and EFM merge bits.
//! We choose only the data symbols whose source is a writable ISO payload byte.

use std::{f64::consts::TAU, sync::LazyLock};

use serde::{Deserialize, Serialize};

pub const INNER_RADIUS_MM: f64 = 25.0;
pub const OUTER_RADIUS_MM: f64 = 58.0;
pub const SECTORS_PER_DISC: u64 = 359_840;
pub const FRAMES_PER_SECTOR: usize = 98;
const TRACK_PITCH_UM: f64 = 1.6;
const RECORDER_PHASE_COUNT: usize = 6;
pub const PAYLOAD_BYTES: usize = 2048;
pub const EFFECT_LABEL: &str = "2D Reflective Etching";
pub const EFFECT_DESCRIPTION: &str = "CDs have a nominal 1.6 µm track pitch. HoloDisc uses track reflectance for flat images and line art.";
pub const CALIBRATION_SPOKE: &str = "CD-RW Calibration Spoke";

/// Match sampleCdCalibrationSpoke in the optical core at the actual CD frame,
/// including the half-open 35–45 mm band and the 0.6 mm arc width.
pub(crate) fn calibration_spoke(radius_mm: f64, theta: f64) -> u8 {
    let step = TAU / 12.0;
    let offset = theta - (theta / step).round() * step;
    if (35.0..45.0).contains(&radius_mm) && offset.abs() * radius_mm < 0.3 {
        255
    } else {
        0
    }
}

pub fn clusters_to_radius(radius: f64) -> u64 {
    let fraction = (radius.powi(2) - INNER_RADIUS_MM.powi(2))
        / (OUTER_RADIUS_MM.powi(2) - INNER_RADIUS_MM.powi(2));
    (fraction * SECTORS_PER_DISC as f64 / 32.0).ceil() as u64
}

pub fn radius_after_clusters(clusters: u64) -> f64 {
    let fraction = clusters as f64 * 32.0 / SECTORS_PER_DISC as f64;
    (INNER_RADIUS_MM.powi(2) + fraction * (OUTER_RADIUS_MM.powi(2) - INNER_RADIUS_MM.powi(2))).sqrt()
}

// Annex D. Between transitions, 0x47 has three 3T runs and 0x39 has one 10T run.
pub const HIGH_TRANSITION: u8 = 0x47;
pub const LOW_TRANSITION: u8 = 0x39;

// Systematic data word order in Annex C, Fig. C.4. C2 parity occupies slots 12–15.
const WORD_ORDER: [usize; 12] = [0, 4, 8, 1, 5, 9, 2, 6, 10, 3, 7, 11];

#[derive(Clone, Copy)]
struct Placement {
    frame: usize,
    slot: usize,
    scramble: u8,
}

static PLACEMENT: LazyLock<[Vec<Placement>; RECORDER_PHASE_COUNT]> = LazyLock::new(|| {
    let scramble = scramble_mask();
    std::array::from_fn(|phase| {
        (0..PAYLOAD_BYTES).map(|byte| {
            let raw = byte + 16; // sync (12) + header (4)
            let frame_byte = raw + 4 * phase; // §16 places sector byte 0 at frame byte 4n.
            let f1 = (frame_byte % 24) ^ 1;
            let pair = WORD_ORDER.iter().position(|&word| word == f1 / 2).unwrap();
            let slot = 2 * pair + f1 % 2 + if pair >= 6 { 4 } else { 0 };
            let first = if pair < 6 { 2 } else { 0 };
            let last = if slot % 2 == 0 { 1 } else { 0 };
            Placement {
                frame: frame_byte / 24 + first + 4 * slot + last,
                slot,
                scramble: scramble[raw - 12],
            }
        }).collect()
    })
});

pub const LOOKAHEAD_FRAMES: usize = 108;

/// Annex B, x^15 + x + 1, reset to 1 after the sync of each sector. Bits are LSB first.
fn scramble_mask() -> [u8; 2340] {
    let mut state = 1u16;
    std::array::from_fn(|_| {
        let mut byte = 0;
        for bit in 0..8 {
            byte |= ((state & 1) as u8) << bit;
            let feedback = (state ^ (state >> 1)) & 1;
            state = (state >> 1) | (feedback << 14);
        }
        byte
    })
}

/// Undo Annex C's placement, §16's byte swap and Annex B's XOR for one data sector.
/// The callback addresses absolute F2 frames and their byte slots, across sector boundaries.
pub fn write_payload(
    lba: u64,
    recorder_phase: usize,
    out: &mut [u8],
    mut target: impl FnMut(u64, usize) -> u8,
) {
    debug_assert_eq!(out.len(), PAYLOAD_BYTES);
    let start_frame = lba * FRAMES_PER_SECTOR as u64;
    for (byte, placement) in out.iter_mut().zip(&PLACEMENT[recorder_phase]) {
        *byte = target(start_frame + placement.frame as u64, placement.slot) ^ placement.scramble;
    }
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct CdCalibration {
    pub track_pitch_um: f64,
    pub sector_track_length_mm: Option<f64>,
    pub recorder_phase: usize,
}

impl Default for CdCalibration {
    fn default() -> Self {
        Self { track_pitch_um: TRACK_PITCH_UM, sector_track_length_mm: None, recorder_phase: 0 }
    }
}

#[derive(Clone, Copy)]
pub struct CdSpiral {
    pub covered_radius_mm: f64,
    pub recorder_phase: usize,
    b: f64,
    sector_track_length_mm: f64,
    shear: f64,
}

impl CdSpiral {
    pub fn new(sectors: u64, shear_trim_deg: f64, calibration: CdCalibration) -> Result<Self, String> {
        let b = calibration.track_pitch_um / 1000.0 / TAU;
        if !b.is_finite() || b <= 0.0 {
            return Err("CD track pitch must be finite and positive".into());
        }
        // Without a measured sector length, fit the data band at the calibrated pitch.
        let sector_track_length_mm = calibration.sector_track_length_mm.unwrap_or_else(|| {
            (OUTER_RADIUS_MM.powi(2) - INNER_RADIUS_MM.powi(2)) / (2.0 * b * SECTORS_PER_DISC as f64)
        });
        if !sector_track_length_mm.is_finite() || sector_track_length_mm <= 0.0 {
            return Err("CD sector track length must be finite and positive".into());
        }
        if calibration.recorder_phase >= RECORDER_PHASE_COUNT {
            return Err("CD recorder phase must be in 0..=5".into());
        }
        let shear = if shear_trim_deg.is_finite() {
            shear_trim_deg.clamp(-60.0, 60.0).to_radians().tan()
        } else {
            0.0
        };
        Ok(Self {
            covered_radius_mm: Self::point(sectors as f64 * sector_track_length_mm, b).0,
            recorder_phase: calibration.recorder_phase,
            b,
            sector_track_length_mm,
            shear,
        })
    }

    fn point(arc: f64, b: f64) -> (f64, f64) {
        // The arc approximation changes the calculated radius by less than a nanometer.
        let radius = (INNER_RADIUS_MM * INNER_RADIUS_MM + 2.0 * b * arc).sqrt();
        (radius, -2.0 * arc / (radius + INNER_RADIUS_MM))
    }

    pub fn position(&self, frame: u64) -> (f64, f64) {
        let arc = (frame as f64 + 0.5) * (self.sector_track_length_mm / FRAMES_PER_SECTOR as f64);
        let (radius, theta) = Self::point(arc, self.b);
        let theta = theta - (radius - 40.0) / 40.0 * self.shear;
        (radius, theta.rem_euclid(TAU))
    }
}

/// A deterministic per-frame threshold prevents visible dither seams at sector and batch boundaries.
pub fn contrast(frame: u64, level: u8) -> u8 {
    let mut hash = (frame as u32).wrapping_mul(0x9E37_79B9);
    hash ^= hash >> 16;
    hash = hash.wrapping_mul(0x85EB_CA6B);
    hash ^= hash >> 13;
    if level == 255 || (hash >> 24) < u32::from(level) {
        HIGH_TRANSITION
    } else {
        LOW_TRANSITION
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::BTreeMap;

    #[test]
    fn annex_b_known_answer() {
        assert_eq!(
            &scramble_mask()[..16],
            &[
                0x01, 0x80, 0x00, 0x60, 0x00, 0x28, 0x00, 0x1e, 0x80, 0x08, 0x60, 0x06, 0xa8, 0x02,
                0xfe, 0x81,
            ]
        );
    }

    #[test]
    fn forward_sector_scramble_swap_and_circ_recover_every_target_symbol() {
        // Annex C Fig. C.4 lists these F1 positions and delays in F2 output order.
        let f1_positions = [
            0, 1, 8, 9, 16, 17, 2, 3, 10, 11, 18, 19, 4, 5, 12, 13, 20, 21, 6, 7, 14, 15, 22, 23,
        ];
        let delays = [
            3, 6, 11, 14, 19, 22, 27, 30, 35, 38, 43, 46, 65, 68, 73, 76, 81, 84, 89, 92, 97, 100,
            105, 108,
        ];
        let target = |frame, slot| contrast(frame, ((frame * 23 + slot as u64 * 11) % 256) as u8);
        // Forward Annex B from the polynomial's output-bit recurrence.
        let mut sequence = [0u8; 2340 * 8];
        sequence[0] = 1;
        for i in 15..sequence.len() {
            sequence[i] = sequence[i - 15] ^ sequence[i - 14];
        }
        let scramble = |byte: usize| {
            sequence[byte * 8..byte * 8 + 8]
                .iter()
                .enumerate()
                .fold(0, |mask, (bit, &value)| mask | (value << bit))
        };
        for phase in 0..RECORDER_PHASE_COUNT {
            let mut recovered = BTreeMap::new();
            for lba in 31..35 {
                let mut payload = [0; PAYLOAD_BYTES];
                write_payload(lba, phase, &mut payload, target);
                let mut raw = [None; 2352 + 24];
                for (p, value) in payload.into_iter().enumerate() {
                    raw[4 * phase + p + 16] = Some(value ^ scramble(p + 4));
                }
                for (frame, f1) in raw.chunks_exact_mut(24).enumerate() {
                    for pair in f1.chunks_exact_mut(2) {
                        pair.swap(0, 1);
                    }
                    for (i, (&index, &delay)) in f1_positions.iter().zip(&delays).enumerate() {
                        if let Some(value) = f1[index] {
                            let time = lba * FRAMES_PER_SECTOR as u64 + frame as u64 + delay;
                            let slot = i + if i >= 12 { 4 } else { 0 };
                            assert_eq!(value, target(time, slot));
                            assert!(recovered.insert((time, slot), value).is_none());
                        }
                    }
                }
            }
            assert_eq!(recovered.len(), 4 * PAYLOAD_BYTES);
            assert!(recovered.keys().any(|&(frame, _)| frame >= 35 * 98));
            assert!(recovered.values().any(|&v| v == HIGH_TRANSITION));
            assert!(recovered.values().any(|&v| v == LOW_TRANSITION));
            assert!(PLACEMENT[phase]
                .iter()
                .all(|p| p.frame < FRAMES_PER_SECTOR + LOOKAHEAD_FRAMES));
        }
    }

    #[test]
    fn annex_d_contrast_words_have_short_and_long_runs() {
        let runs = |codeword| {
            let transitions: Vec<i32> = (0..14).filter(|i| codeword & (1u16 << i) != 0).collect();
            transitions
                .windows(2)
                .map(|p| p[1] - p[0])
                .collect::<Vec<_>>()
        };
        assert_eq!(HIGH_TRANSITION, 0x47);
        assert_eq!(LOW_TRANSITION, 0x39);
        assert_eq!(runs(0b00100100100100u16), vec![3, 3, 3]);
        assert_eq!(runs(0b10000000001000u16), vec![10]);
    }

    #[test]
    fn geometry_and_calibration_preserve_radius() {
        let reference = CdSpiral::new(SECTORS_PER_DISC, 0.0, CdCalibration::default()).unwrap();
        let trimmed = CdSpiral::new(SECTORS_PER_DISC, 20.0, CdCalibration::default()).unwrap();
        assert!((reference.covered_radius_mm - OUTER_RADIUS_MM).abs() < 1e-12);
        let (r, theta) = reference.position(20_000_000);
        let (r2, theta2) = trimmed.position(20_000_000);
        assert_eq!(r, r2);
        let delta = (theta2 - theta + TAU / 2.0).rem_euclid(TAU) - TAU / 2.0;
        assert!((delta + (r - 40.0) / 40.0 * 20f64.to_radians().tan()).abs() < 1e-10);
    }

    #[test]
    fn calibrated_pitch_has_no_relative_turn_drift_across_the_band() {
        for (pitch_um, sector_length) in [(1.6, None), (1.52, Some(17.8)), (1.68, Some(16.4))] {
            let calibration = match sector_length {
                None => CdCalibration::default(),
                Some(length) => CdCalibration {
                    track_pitch_um: pitch_um,
                    sector_track_length_mm: Some(length),
                    ..CdCalibration::default()
                },
            };
            let spiral = CdSpiral::new(SECTORS_PER_DISC, 0.0, calibration).unwrap();
            let pitch_mm = pitch_um / 1000.0;
            let length = sector_length.unwrap_or(
                std::f64::consts::PI * (58.0_f64.powi(2) - 25.0_f64.powi(2))
                    / (SECTORS_PER_DISC as f64 * pitch_mm),
            );
            let mut offsets = Vec::new();
            for radius_mm in [35.0_f64, 40.0, 45.0] {
                let arc = std::f64::consts::PI * (radius_mm.powi(2) - 25.0_f64.powi(2)) / pitch_mm;
                let frame = (arc * FRAMES_PER_SECTOR as f64 / length).floor() as u64;
                let (radius, theta) = spiral.position(frame);
                let sampled_arc = (frame as f64 + 0.5) * length / FRAMES_PER_SECTOR as f64;
                let expected_radius = (25.0_f64.powi(2) + pitch_mm * sampled_arc / std::f64::consts::PI).sqrt();
                let expected_theta = -TAU * (expected_radius - 25.0) / pitch_mm;
                assert!((radius - expected_radius).abs() < 1e-12);
                let angular_error = (theta - expected_theta + TAU / 2.0).rem_euclid(TAU) - TAU / 2.0;
                assert!(angular_error.abs() < 1e-9);
                let (_, unwrapped) = CdSpiral::point(sampled_arc, spiral.b);
                offsets.push(unwrapped / TAU + (radius - 25.0) / pitch_mm);
            }
            assert!((offsets[2] - offsets[0]).abs() < 1e-10);
        }
    }
}
