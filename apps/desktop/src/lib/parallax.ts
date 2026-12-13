import { placeModelLayersMm, MACOS_STEREO_PARALLAX_GAIN, usesFullBandLighting } from "./stereoProjector";
import { getBuiltInShapeMesh } from "./studioEngine";
import type { StudioDocument, StudioLayer } from "./studioTypes";

// Use the same placed geometry as the burn. Rotation, cover zoom and depth
// scale affect the front plane. Repeated copies only rotate around the disc.
function modelBounds(doc: StudioDocument, layer: StudioLayer) {
  const [placed] = placeModelLayersMm(
    { ...doc, layers: [{ ...layer, groupId: undefined, zOffsetMm: 0, symmetryMode: "none", repeatCount: 1 }] },
    l => l.customMesh ?? getBuiltInShapeMesh(l.modelId ?? "star"),
  );
  if (!placed) return null;
  let lo = Infinity, hi = -Infinity;
  for (let i = 2; i < placed.triPositions.length; i += 3) {
    lo = Math.min(lo, placed.triPositions[i]);
    hi = Math.max(hi, placed.triPositions[i]);
  }
  return Number.isFinite(lo) && Number.isFinite(hi) ? { lo, hi } : null;
}

// A face at z=0 has zero lateral shear between neighboring carriers. Move
// only the selected model, within the Float Depth range, on explicit request.
export function focusFrontFace(doc: StudioDocument, layer: StudioLayer): StudioLayer {
  if (!usesFullBandLighting(doc) || layer.kind !== "model3D" || !layer.isVisible) return layer;
  const bounds = modelBounds(doc, layer);
  if (!bounds) return layer;
  const zOffsetMm = Math.max(-15, Math.min(15, -bounds.hi));
  return Math.abs(layer.zOffsetMm - zOffsetMm) < 1e-6 ? layer : { ...layer, zOffsetMm };
}

// Only call for newly inserted geometry, or when the user explicitly requests a refit.
export function fitParallax(doc: StudioDocument, layer: StudioLayer): StudioLayer {
  if (doc.format !== "bdr" || doc.renderStyle !== "stereoParallax3D" || layer.kind !== "model3D") return layer;
  const bounds = modelBounds(doc, { ...layer, depthScale: 1 });
  if (!bounds) return layer;
  const { lo, hi } = bounds;
  if (!(hi-lo > 0.001)) return layer;
  const target = layer.fillMode === "cover" ? 10 : Math.min(10, layer.scale);
  return { ...layer, depthScale: Math.min(4.5, Math.max(0.05, target/(hi-lo))) };
}

export interface ParallaxReport {
  active: number;
  travel: number;
  changed: number;
  warning: boolean;
}

// Direct full-band coding maps one carrier to each pose. Exclude faint outliers and
// measure how many lit cells actually appear or disappear between the outer views.
export function auditParallax(ids: Uint16Array, weights: Float32Array, depths: Float32Array[], angles: number[]): ParallaxReport {
  const energy = new Float64Array(8);
  const bins = new Uint32Array(2001); // 0.1 mm bins, centered on the disc
  let samples=0, changed=0, union=0;
  for (let i=0; i<ids.length; i++) {
    if (!ids[i]) continue;
    const base=ids[i]*8;
    const left=weights[base]>0, right=weights[base+7]>0;
    if (left || right) union++;
    if (left !== right) changed++;
    for (let v=0; v<8; v++) {
      const w=weights[base+v], z=depths[v][i];
      if (!(w>0) || !Number.isFinite(z) || Math.abs(z)>100) continue;
      energy[v]+=w;
      bins[Math.round(z*10)+1000]++;
      samples++;
    }
  }
  const percentile = (q:number) => {
    let count=0;
    for (let i=0;i<bins.length;i++) if ((count+=bins[i])>=samples*q) return i/10;
    return 0;
  };
  const peak=Math.max(...energy);
  const active=energy.filter(w=>w>peak*0.05).length;
  const depth=percentile(.995)-percentile(.005);
  const slope=(a:number)=>Math.tan(a*Math.PI/180)*MACOS_STEREO_PARALLAX_GAIN;
  const travel=depth*(slope(angles[7])-slope(angles[0]));
  const fraction=changed/Math.max(1,union);
  return { active, travel, changed:fraction, warning:active<8 || travel<3 || depth>12 || fraction<.01 };
}

export function parallaxSummary(r: ParallaxReport) {
  const advice = r.active < 8 ? "Some views are dim. Try Neutral color."
    : r.travel > 12 * 2 * Math.tan(15.75 * Math.PI / 180) * MACOS_STEREO_PARALLAX_GAIN
      ? "Reduce depth so the edges are sharp."
      : r.warning ? "Weak parallax. Add depth or rotate the model to see its sides." : "";
  return `${r.active} of 8 views active · ${r.travel.toFixed(1)} mm estimated movement. ${advice}`.trim();
}
