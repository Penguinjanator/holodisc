// Reference computation for the fixed BD-R carrier table. Kept off the startup path.
import type { CarrierProfile } from "./gratingSolver";
import { analyzeBytePattern, PRESET_BYTE_PATTERNS } from "./channel";
import { spectrumToCieXyzSrgb, transitionsToUm } from "./optics";
import { CHANNEL_BIT_LENGTH_NM } from "./params";

function profileOf(
  id: string,
  label: string,
  bytes: number[],
  preset: boolean,
  withSpectrum: boolean,
): CarrierProfile {
  const { waveform } = analyzeBytePattern(bytes, { frames: 1, dcControl: false });
  const counts = waveform.histogram.counts;
  const purity = waveform.histogram.total ? counts[waveform.dominantRun] / waveform.histogram.total : 0;
  const spectrum = withSpectrum
    ? spectrumToCieXyzSrgb(
        transitionsToUm(waveform.transitions),
        (waveform.channelBits.length * CHANNEL_BIT_LENGTH_NM) / 1000,
        {
          fractionSamples: 24,
        },
      )
    : null;
  const periodUm = (2 * waveform.meanRunT * CHANNEL_BIT_LENGTH_NM) / 1000;
  // Without the full spectrum, estimate: visible first order escapes when λ < Λ.
  const escapeEstimate = Math.min(1, Math.max(0, (periodUm * 1000 - 400) / 300));
  return {
    id,
    label,
    bytes,
    periodUm,
    dominantRun: waveform.dominantRun,
    purity,
    transitionDensity: waveform.transitionDensity,
    escapingFraction: spectrum ? spectrum.escapingFraction : escapeEstimate,
    tirFraction: spectrum ? spectrum.tirFraction : 1 - escapeEstimate,
    hex: spectrum ? spectrum.hex : "#000000",
    preset,
  };
}

export function computeCarrierLibrary(): CarrierProfile[] {
  const presets = PRESET_BYTE_PATTERNS.map((p) => profileOf(p.id, p.label, [...p.bytes], true, true));
  const singles: CarrierProfile[] = [];
  for (let b = 0; b < 256; b++) {
    const p = profileOf(
      `b${b.toString(16).padStart(2, "0")}`,
      `0x${b.toString(16).toUpperCase().padStart(2, "0")}`,
      [b],
      false,
      false,
    );
    if (p.purity >= 0.95) singles.push(p);
  }
  return [...presets, ...singles];
}
