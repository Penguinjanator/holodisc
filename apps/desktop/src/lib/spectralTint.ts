/**
 * Shared per-layer spectral tint tables for every Desktop preview surface (live disc canvas,
 * tile wall, pre-burn review, burn sheet visualizer and WebGL burn chamber).
 *
 * Indices are the studioEngine tint codes (`TINT_HUE_BIAS` order):
 *   0 neutral · 1 warmGold · 2 crimson · 3 emerald · 4 electricBlue ·
 *   5 prismSolar · 6 prismNebula · 7 prismSpectrum · 8 prismMotion
 * which covers all 9 macOS `LayerSpectralTint` cases.
 */

/** Wavelength offset (nm) added to the base diffraction wavelength for each tint code. */
export const TINT_WAVE_SHIFT_NM: readonly number[] = [0, 58, 105, -24, -75, 42, -52, 85, -36];

/** Wavelength offset (nm) for a tint code; unknown codes fall back to neutral (0 nm). */
export function tintWaveShiftNm(tintCode: number): number {
  return TINT_WAVE_SHIFT_NM[tintCode] ?? 0;
}

/**
 * Normalized spectral phase (0…1) per tint code, packed into the G channel of the WebGL burn
 * chamber field texture. 0.5 is neutral silver; larger values lean red, smaller values lean blue.
 */
export const TINT_PHASE_NORM: readonly number[] = [0.5, 0.68, 0.84, 0.34, 0.16, 0.62, 0.24, 0.96, 0.04];

/** Normalized spectral phase for a tint code; unknown codes fall back to neutral (0.5). */
export function tintPhaseNorm(tintCode: number): number {
  return TINT_PHASE_NORM[tintCode] ?? 0.5;
}

/** Approximate visible-spectrum RGB (each channel 0…1) for a wavelength in nanometres. */
export function wavelengthToRgb(nm: number): [number, number, number] {
  let r = 0;
  let g = 0;
  let b = 0;
  if (nm >= 380 && nm < 440) {
    r = -(nm - 440) / 60;
    b = 1;
  } else if (nm >= 440 && nm < 490) {
    g = (nm - 440) / 50;
    b = 1;
  } else if (nm >= 490 && nm < 510) {
    g = 1;
    b = -(nm - 510) / 20;
  } else if (nm >= 510 && nm < 580) {
    r = (nm - 510) / 70;
    g = 1;
  } else if (nm >= 580 && nm < 645) {
    r = 1;
    g = -(nm - 645) / 65;
  } else if (nm >= 645 && nm <= 720) {
    r = 1;
  }
  return [r, g, b];
}
