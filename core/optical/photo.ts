// The drive test uses five groups that lean by different amounts. Work in
// polar coordinates so the slope of a stroke measures its drift from a ray.
// Keep this module free of browser and Node dependencies for JavaScriptCore.
import { driveTestTrims as trims, spokeSpacing as spacing, spokeHalfWidth } from "./drivePattern";
const tau = 2 * Math.PI;
const bins = 2048;
const samples = 21;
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
  const result = inspectDrivePhoto(pixels, width, height);
  if ("status" in result) throw new Error(result.message);
  return result;
}

export function inspectDrivePhoto(pixels: Uint8Array, width: number, height: number) {
  if (!Number.isSafeInteger(width) || width !== height || width < 640 || pixels.length !== width * height)
    throw new Error("Use a square crop of the full disc at least 640 pixels wide.");
  return fitPrintedGroups(pixels, width) ?? measureWideDrift(pixels, width);
}

function fitPrintedGroups(pixels: Uint8Array, width: number) {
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
  let valid = true;
  const groups = angles.map((angle, g) => {
    const traces = rows.map((row) => track(row, angle, g, polarity));
    const shifts = traces.map((t) => direction * t.shift);
    const intercept = mean(shifts);
    const slope = mean(shifts.map((s, i) => x[i] * s)) / variance;
    const error = Math.sqrt(mean(shifts.map((s, i) => (s - intercept - slope * x[i]) ** 2)));
    const peaks = traces.map((t) => t.peak).sort((a, b) => a - b);
    if (peaks[4] < 18 || error > 0.004 || Math.abs(intercept) > 0.019) valid = false;
    return { slope, contrast: peaks[10] / 255, error };
  });

  if (!valid) return null;

  // A small error in the crop center adds a sinusoidal drift around the
  // disc. Remove that first harmonic, retaining the common spiral error.
  const residuals = groups.map((group, i) => group.slope - expected[i]);
  const common = mean(residuals);
  const corrected = residuals.map(
    (v, i) => v - 2 * mean(residuals.map((r, j) => r * Math.cos(((i - j) * tau) / 5))),
  );
  const fit = Math.sqrt(mean(corrected.map((v) => (v - common) ** 2)));
  const noise = mean(groups.map((g) => g.error));
  if (fit > 0.0025 || Math.abs(common) > 0.04) return null;
  const ranking = corrected
    .map((v, i) => ({ i, drift: Math.abs(v + expected[i]) }))
    .sort((a, b) => a.drift - b.drift);
  const margin = ranking[1].drift - ranking[0].drift;
  if (margin < Math.max(0.002, 2 * fit, 2 * noise) || ranking[0].drift > 0.009) return null;
  const winner = ranking[0].i;
  const contrast = Math.min(1, groups[winner].contrast);
  const confidence = Math.min(1, contrast / 0.25, margin / 0.006) * (1 - (fit + noise) / 0.008);
  if (confidence < 0.3) return null;
  // Use all five slopes to resolve intermediate corrections. The group count
  // is a visual cross-check, not a reason to round a −10° fit to −12°.
  const degrees = Math.round((Math.atan(-common / 0.153) * 180) / Math.PI);
  // Never turn an extrapolation into a recommendation at an endpoint.
  if (degrees < trims[0] || degrees > trims[4]) return null;
  const fittedTrimDegrees = degrees || 0;
  return { bars: winner + 1, trimDegrees: trims[winner], fittedTrimDegrees, confidence, contrast };
}

// Compare the SAME strokes at two radii. Follow the peak one row at a time
// so a large turn doesn't alias to the next bar (24.4 bins away). The
// search radius must stay below half that spacing, even for dark bars.
function register(template: Float32Array, row: Float32Array, start: number, count: number, near: number) {
  const first = Math.round(near) - 9;
  const scores = [];
  let best = 0;
  for (let d = first; d <= first + 18; d++) {
    let cross = 0, left = 0, right = 0;
    for (let j = start; j < start + count; j++) {
      const a = template[j & (bins - 1)];
      const b = row[(j + d) & (bins - 1)];
      cross += a * b;
      left += a * a;
      right += b * b;
    }
    const score = cross / Math.sqrt(1 + left * right);
    if (!scores.length || score > scores[best]) best = scores.length;
    scores.push(score);
  }
  // Interpolate the correlation peak instead of rounding every row to a pixel.
  const peak = scores[best], before = scores[best - 1] ?? peak, after = scores[best + 1] ?? peak;
  const offset = (after - before) / (2 * peak - before - after + 1e-8) / 2;
  return { shift: first + best + offset, peak };
}

function slope(x: number[], y: number[]) {
  const center = mean(x);
  return mean(x.map((v, i) => (v - center) * y[i])) / mean(x.map((v) => (v - center) ** 2));
}

// A pitch change at fixed arc length changes the angle in proportion to
// (r - r0)^2 / r to first order. Normalize at 35–45 mm just like bdGeometry.
// All supported stocks start within 0.04 mm of 24. Across 31.5–38.5 mm
// the coefficient is ~0.145, NOT the 0.153 for the longer standard fit.
function pitchResponse(radius: number) {
  const shape = (r: number) => (r - 24) ** 2 / r;
  return 0.25 * shape(radius) / (shape(45) - shape(35));
}

const toDegrees = (value: number) => value * 180 / Math.PI;
const tangent = (trim: number) => Math.tan(trim * Math.PI / 180);

// For a large common drift, averaging unregistered rows erases the pattern.
// Align the rows first, then identify the direction from the increasing
// angular widths of the five groups. Reject an ambiguous or missing group.
// This path can only report a diagnostic. It cannot recommend a saved trim.
function measureWideDrift(pixels: Uint8Array, size: number) {
  const mid = (samples - 1) / 2;
  const radii = Array.from({ length: samples }, (_, i) => 31.5 + 7 * i / (samples - 1));
  const rows = radii.map((radius) => polar(pixels, size, radius));
  // Limit the influence of a specular highlight or a single bright group.
  for (const row of rows)
    for (let i = 0; i < bins; i++) row[i] = Math.max(-45, Math.min(45, row[i]));
  const shifts = rows.map(() => 0);
  for (const step of [-1, 1]) {
    for (let i = mid + step; i >= 0 && i < samples; i += step) {
      const match = register(rows[mid], rows[i], 0, bins, shifts[i - step]);
      if (match.peak < 0.35) unreliable();
      shifts[i] = match.shift;
    }
  }

  // The fifth harmonic locates the sectors without knowing camera rotation.
  const profile = new Float32Array(bins);
  let cos = 0, sin = 0;
  for (let i = 0; i < bins; i++) {
    for (let j = 0; j < samples; j++)
      profile[i] += rows[j][(i + Math.round(shifts[j])) & (bins - 1)] / samples;
    const w = Math.max(0, Math.abs(profile[i]) - 7);
    cos += w * Math.cos(5 * i * rad);
    sin += w * Math.sin(5 * i * rad);
  }
  const phase = Math.atan2(sin, cos) / 5;
  const sectors = trims.map((_, g) => {
    const center = index(phase + g * tau / 5);
    // Allow ±14° around each group, including perspective and crop error.
    const half = Math.round(14 * bins / 360);
    let mass = 0, moment = 0, second = 0, peak = 0;
    for (let j = -half; j <= half; j++) {
      const value = Math.abs(profile[(center + j) & (bins - 1)]);
      const w = Math.max(0, value - 7);
      mass += w;
      moment += j * w;
      second += j * j * w;
      peak = Math.max(peak, value);
    }
    if (peak < 18 || mass < 100 || Math.abs(moment / mass) * rad > 0.09) unreliable();
    const width = Math.sqrt(Math.max(0, second / mass - (moment / mass) ** 2)) * rad;
    return { center, width };
  });
  const orders = sectors.flatMap((_, first) => [-1, 1].map((direction) => {
    const ordered = sectors.map((_, i) => sectors[(first + direction * i + 5) % 5]);
    // Standard deviation of n equally spaced strokes plus the filter width.
    const error = mean(ordered.map(({ width }, i) => {
      const expected = Math.sqrt(spacing ** 2 * ((i + 1) ** 2 - 1) / 12 + 0.024 ** 2);
      return (width - expected) ** 2;
    }));
    return { ordered, direction, error };
  })).sort((a, b) => a.error - b.error);
  const { ordered, direction, error } = orders[0];
  if (Math.sqrt(error) > 0.022 || orders[1].error - error < 0.00045) unreliable();

  const response = radii.map(pitchResponse);
  const curves = ordered.map(({ center }, group) => {
    const trace = rows.map((row, i) => register(profile, row, center - 80, 160, shifts[i]));
    if (trace.filter(({ peak }) => peak >= 0.6).length < samples - 3) unreliable();
    return trace.map(({ shift }, i) => direction * shift * rad - response[i] * tangent(trims[group]));
  });
  const common = radii.map((_, i) => mean(curves.map((curve) => curve[i])));
  const residuals = curves.map((curve) => 7 * slope(radii, curve.map((v, i) => v - common[i])));
  if (Math.sqrt(mean(residuals.map((v) => v * v))) > 0.012) unreliable();

  const estimate = (start: number, end: number) =>
    Math.round(toDegrees(Math.atan(-slope(response.slice(start, end), common.slice(start, end)))));
  const degrees = estimate(0, samples);
  if (degrees >= trims[0] && degrees <= trims[4]) unreliable();
  // Agreement between groups is insufficient if the bend reverses or the
  // pitch model misses the common curve by more than half a stroke.
  const innerEstimateDegrees = estimate(0, mid + 1);
  const outerEstimateDegrees = estimate(mid, samples);
  const fitted = slope(response, common);
  const errors = common.map((value, i) => value - fitted * response[i]);
  const intercept = mean(errors);
  const noise = Math.sqrt(mean(errors.map((value) => (value - intercept) ** 2)));
  if (innerEstimateDegrees * outerEstimateDegrees <= 0 || noise > spokeHalfWidth) unreliable();
  const candidate = Math.abs(degrees) <= 60 ? degrees : null;
  // Preview the actual rounded setting. Compare each held-out group against
  // a fit to the other four so a single bright patch cannot drive a trial.
  const span = (values: number[]) => toDegrees(Math.max(...values) - Math.min(...values));
  const before = span(common);
  const corrected = (curve: number[], trim: number) =>
    curve.map((value, i) => value + response[i] * tangent(trim));
  const after = candidate === null ? null : span(corrected(common, candidate));
  const stable = candidate !== null && after !== null && after < before / 2 &&
    curves.every(curve => {
      const others = common.map((value, i) => (5 * value - curve[i]) / 4);
      const fit = toDegrees(Math.atan(-slope(response, others)));
      return Math.abs(fit - candidate) <= 2 && span(corrected(curve, candidate)) < span(curve);
    });
  const trial = stable && after !== null ? {
    trimDegrees: degrees, beforeDegrees: +before.toFixed(2), afterDegrees: +after.toFixed(2),
  } : null;
  const message = candidate === null
    ? "The spokes curve beyond the ±60° encoder range. Leave the profile unsaved. Check the media preset before another burn."
    : `All five groups curve together. The measured band suggests about ${candidate}°, outside the −12° to +6° test. Leave the profile unsaved. Check six bars with --verify-shear ${candidate} before a full burn.`;
  return {
    status: "outside-sweep" as const,
    measuredRadiusMm: [radii[0], radii[samples - 1]],
    groupDriftDegrees: curves.map((curve, g) =>
      Math.round(toDegrees(7 * slope(radii, curve.map((v, i) => v + response[i] * tangent(trims[g])))) * 10) / 10),
    estimatedTrimDegrees: candidate,
    trial,
    innerEstimateDegrees,
    outerEstimateDegrees,
    message,
  };
}

export { calibrationStep } from "./calibrationAgent";
