import { targetView, type TriangleSoup } from "@holodisc/optical/fullParallax";

let layers: TriangleSoup[] = [];
let latest: [number, number] = [0, 0];
let pending = false;
self.onmessage = ({ data }: MessageEvent<{ meshes?: TriangleSoup[]; pose?: [number, number] }>) => {
  if (data.meshes) layers = data.meshes;
  if (!data.pose) return;
  latest = data.pose;
  // Coalesce pointer events that arrived during the previous render.
  if (pending) return;
  pending = true;
  setTimeout(() => {
    pending = false;
    const pixels = targetView(layers, latest[0], latest[1], 400);
    self.postMessage(pixels, { transfer: [pixels.buffer] });
  }, 0);
};
