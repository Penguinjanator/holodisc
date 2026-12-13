import { FrameWriter } from "./frameWriter";
import { sampleField, type MultiviewField } from "./multiview";
import {
  type BluRayTrackGeometry,
  CHANNEL_BITS_PER_FRAME,
  CHANNEL_BIT_LENGTH_MM,
  FRAME_DATA_CHANNEL_BITS,
  FRAME_SYNC_CHANNEL_BITS,
  RUN_IN_CHANNEL_BITS,
} from "./params";

const frames = 216 * 2;
const frameArcs = Float64Array.from(
  { length: frames },
  (_, frame) =>
    (RUN_IN_CHANNEL_BITS + frame * CHANNEL_BITS_PER_FRAME + FRAME_SYNC_CHANNEL_BITS + FRAME_DATA_CHANNEL_BITS / 2) *
    CHANNEL_BIT_LENGTH_MM,
);

// A frame spans 0.144 mm. Dither in physical order, then scatter into user
// sectors before pre-inverting the scrambler. Angles are clockwise on the data side.
export function placeBdCluster(
  out: Uint8Array,
  cluster: number,
  geometry: BluRayTrackGeometry,
  field: MultiviewField,
  compressed: boolean,
  start: number,
  end: number,
  error: number,
  writer = new FrameWriter({ bright: field.cell.carrier.bytes, dark: field.cell.filler.bytes }),
  firstPsn?: number,
) {
  const r0 = geometry.radiusAtArc(cluster * geometry.clusterLengthMm).radiusMm;
  const theta0 = -(r0 - geometry.r0) / geometry.b;
  const scale = (field.rMaxMm - field.rMinMm) / (end - start);
  for (let frame = 0; frame < frames; frame++) {
    const ds = frameArcs[frame];
    const turn = (2 * ds) / (r0 + Math.sqrt(r0 * r0 + 2 * geometry.b * ds));
    const r = r0 + geometry.b * turn;
    const design = compressed ? field.rMinMm + (r - start) * scale : r;
    error += sampleField(field, design, theta0 - turn);
    const lit = error >= 0.5;
    if (lit) error--;
    writer.frames[frame] = lit ? 255 : 0;
  }
  writer.write(out, firstPsn);
  return error;
}
