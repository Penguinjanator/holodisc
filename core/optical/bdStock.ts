import { BluRayTrackGeometry, CLUSTER_TRACK_LENGTH_MM, CLUSTERS_PER_LAYER } from "./params";

// Endpoints and shear convention match BluRaySpiralGeometry on macOS and Rust.
const endpoints = {
  standard: [24, 58],
  cmcmagBA5: [23.986982, 57.9879],
  verbatimHTL: [23.987042157339335, 57.987960341783236],
  verbatimMKM: [23.962489434873689, 57.932193309676293],
  ritekHTL: [23.988051132988176, 58.02240348485193],
} as const;
export type BdStock = keyof typeof endpoints;

export function parseStock(raw: string): BdStock {
  if (!Object.hasOwn(endpoints, raw)) throw new Error("Expected --stock " + Object.keys(endpoints).join("|"));
  return raw as BdStock;
}

export function matchMediaId(raw: string) {
  const parts = raw
    .trim()
    .toUpperCase()
    .split(/[-_/\s]+/);
  if (parts[0] === "CMC" && parts[1] === "MAG") parts.splice(0, 2, "CMCMAG");
  if (parts.length === 3 && /^\d+$/.test(parts[2])) parts.pop();
  const id = parts.join(" ");
  switch (id) {
    case "CMCMAG BA5":
      return "cmcmagBA5";
    case "VERBAT IMF":
      return "verbatimHTL";
    case "MKM 003":
      return "verbatimMKM";
    case "RITEK BR3":
      return "ritekHTL";
    default:
      return null;
  }
}

export function bdGeometry(stock: BdStock = "standard", shear = 0) {
  if (!Number.isFinite(shear) || Math.abs(shear) > 60) throw new RangeError("BD-R shear must be within ±60°");
  const [innerRadiusMm, outer] = endpoints[stock];
  function fit(radius: number) {
    let lo = 0.3,
      hi = 0.34;
    for (let n = 0; n < 48; n++) {
      const trackPitchUm = (lo + hi) / 2;
      const g = new BluRayTrackGeometry({ innerRadiusMm, trackPitchUm });
      if (g.arcLengthAtRadius(radius) > CLUSTERS_PER_LAYER * CLUSTER_TRACK_LENGTH_MM) lo = trackPitchUm;
      else hi = trackPitchUm;
    }
    return new BluRayTrackGeometry({ innerRadiusMm, trackPitchUm: (lo + hi) / 2 });
  }
  const nominal = fit(outer);
  if (!shear) return nominal;
  const start = nominal.arcLengthAtRadius(35),
    end = nominal.arcLengthAtRadius(45);
  const target = -10 / nominal.b - 0.25 * Math.tan((shear * Math.PI) / 180);
  let lo = -0.002,
    hi = 0.002;
  for (let i = 0; i < 28; i++) {
    const mid = (lo + hi) / 2;
    const g = fit(outer + mid);
    const drift = (g.radiusAtArc(start).radiusMm - g.radiusAtArc(end).radiusMm) / g.b;
    if (drift < target) lo = mid;
    else hi = mid;
  }
  return fit(outer + (lo + hi) / 2);
}
