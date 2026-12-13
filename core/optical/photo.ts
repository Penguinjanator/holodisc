// The drive test uses five groups that lean by different amounts. Work in
// polar coordinates so the slope of a stroke measures its drift from a ray.
// Keep this module free of browser and Node dependencies for JavaScriptCore.
const trims = [-12, -6, -3, 0, 6];
const tau = 2 * Math.PI;
const bins = 2048;
const samples = 21;
const spacing = 0.075;
const index = (angle: number) => Math.round((angle * bins) / tau) & (bins - 1);
const rad = tau / bins;
const mean = (v: number[]) => v.reduce((sum, n) => sum + n, 0) / v.length;

function polar(pixels: Uint8Array, size: number, radius: number) {
  const values = new Float32Array(bins);
  const c = (size - 1) / 2;
  const r = (radius * size) / 120;
  for (let i = 0; i < bins; i++) {
    const x = c + r * Math.cos(i * rad);
    const y = c + r * Math.sin(i * rad);
    const a = Math.floor(x),
      b = Math.floor(y);
    const offset = b * size + a;
    const dx = x - a,
      dy = y - b;
    values[i] =
      (1 - dy) * ((1 - dx) * pixels[offset] + dx * pixels[offset + 1]) +
      dy * ((1 - dx) * pixels[offset + size] + dx * pixels[offset + size + 1]);
  }
  // Each stroke is 0.02775 radians wide. Compare its core with the
  // adjacent gaps. This removes slow lighting gradients and vignetting.
  const response = new Float32Array(bins);
  for (let i = 0; i < bins; i++) {
    const at = (d: number) => values[(i + d) & (bins - 1)];
    for (let j = -3; j <= 3; j++) response[i] += (at(j) - 0.5 * (at(j - 10) + at(j + 10))) / 7;
  }
  return response;
}

function groupValue(row: Float32Array, angle: number, group: number) {
  let total = 0;
  for (let j = 0; j <= group; j++) total += row[index(angle + (j - group / 2) * spacing)];
  // Penalize an extra stroke on either side. A subset of a five-bar
  // target must not be identified as the four-bar target.
  const flank = spacing * (1 + group / 2);
  return total / (group + 1) - 0.5 * (row[index(angle + flank)] + row[index(angle - flank)]);
}

function locate(profile: Float32Array) {
  let best = -Infinity,
    phase = 0,
    direction = 1,
    polarity = 1;
  // At 34.75 mm, the nominal phase shifts in the encoded pattern are
  // approximately 0.132 * tan(trim). The remaining rotation is arbitrary.
  for (const sign of [-1, 1]) {
    const offsets = trims.map((t, i) => sign * ((i * tau) / 5 + 0.132 * Math.tan((t * Math.PI) / 180)));
    for (let i = 0; i < bins; i++) {
      let score = 0;
      for (let g = 0; g < 5; g++) score += groupValue(profile, i * rad + offsets[g], g);
      if (Math.abs(score) > best) {
        best = Math.abs(score);
        phase = i * rad;
        direction = sign;
        polarity = Math.sign(score);
      }
    }
  }
  return { direction, polarity, phase };
}

function track(row: Float32Array, center: number, group: number, polarity: number) {
  let peak = -Infinity,
    offset = 0;
  for (let j = -11; j <= 11; j++) {
    const value = polarity * groupValue(row, center + j * rad, group);
    if (value > peak) {
      peak = value;
      offset = j;
    }
  }
  // Subpixel localization matters here. The difference between the two
  // nearest trims is only about one pixel at the minimum input size.
  let mass = 0,
    moment = 0;
  for (let j = offset - 6; j <= offset + 6; j++) {
    const w = Math.max(0, polarity * groupValue(row, center + j * rad, group));
    mass += w;
    moment += w * j * rad;
  }
  return { shift: mass ? moment / mass : 0, peak };
}

function unreliable(): never {
  throw new Error(
    "Cannot identify a clear trim. Center the disc and show all five spoke groups under even light.",
  );
}

/**
 * Input is tightly packed 8-bit grayscale. Photograph the disc straight on
 * and crop a square tangent to its outer rim. Rotation and mirroring are OK.
 * Confidence is a fit quality score, not a probability of a successful burn.
 */
export function analyzeDrivePhoto(pixels: Uint8Array, width: number, height: number) {
  if (!Number.isSafeInteger(width) || width !== height || width < 640 || pixels.length !== width * height)
    throw new Error("Use a square crop of the full disc at least 640 pixels wide.");
  const rows = Array.from({ length: samples }, (_, i) =>
    polar(pixels, width, 31 + (7.5 * i) / (samples - 1)),
  );
  const profile = new Float32Array(bins);
  for (const row of rows) for (let i = 0; i < bins; i++) profile[i] += row[i] / samples;

  const { direction, phase, polarity } = locate(profile);
  // Between 31 and 38.5 mm, the calibrated geometry changes by
  // 0.153 * tan(trim) radians relative to a zero-trim spiral.
  const expected = trims.map((t) => 0.153 * Math.tan((t * Math.PI) / 180));
  const angles = trims.map(
    (t, g) => phase + direction * ((g * tau) / 5 + 0.132 * Math.tan((t * Math.PI) / 180)),
  );
  const x = rows.map((_, i) => i / (samples - 1) - 0.5);
  const variance = mean(x.map((n) => n * n));
  const groups = angles.map((angle, g) => {
    const traces = rows.map((row) => track(row, angle, g, polarity));
    const shifts = traces.map((t) => direction * t.shift);
    const intercept = mean(shifts);
    const slope = mean(shifts.map((s, i) => x[i] * s)) / variance;
    const error = Math.sqrt(mean(shifts.map((s, i) => (s - intercept - slope * x[i]) ** 2)));
    const peaks = traces.map((t) => t.peak).sort((a, b) => a - b);
    if (peaks[4] < 18 || error > 0.004 || Math.abs(intercept) > 0.019) unreliable();
    return { slope, contrast: peaks[10] / 255, error };
  });

  // A small error in the crop center adds a sinusoidal drift around the
  // disc. Remove that first harmonic, retaining the common spiral error.
  const residuals = groups.map((group, i) => group.slope - expected[i]);
  const common = mean(residuals);
  const corrected = residuals.map(
    (v, i) => v - 2 * mean(residuals.map((r, j) => r * Math.cos(((i - j) * tau) / 5))),
  );
  const fit = Math.sqrt(mean(corrected.map((v) => (v - common) ** 2)));
  const noise = mean(groups.map((g) => g.error));
  if (fit > 0.0025 || Math.abs(common) > 0.04) unreliable();
  const ranking = corrected
    .map((v, i) => ({ i, drift: Math.abs(v + expected[i]) }))
    .sort((a, b) => a.drift - b.drift);
  const margin = ranking[1].drift - ranking[0].drift;
  if (margin < Math.max(0.002, 2 * fit, 2 * noise) || ranking[0].drift > 0.009) unreliable();
  const winner = ranking[0].i;
  const contrast = Math.min(1, groups[winner].contrast);
  const confidence = Math.min(1, contrast / 0.25, margin / 0.006) * (1 - (fit + noise) / 0.008);
  if (confidence < 0.3) unreliable();
  // Use all five slopes to resolve intermediate corrections. The group count
  // is a visual cross-check, not a reason to round a −10° fit to −12°.
  const degrees = Math.round((Math.atan(-common / 0.153) * 180) / Math.PI);
  const fittedTrimDegrees = Math.max(trims[0], Math.min(trims[4], degrees)) || 0;
  return { bars: winner + 1, trimDegrees: trims[winner], fittedTrimDegrees, confidence, contrast };
}
