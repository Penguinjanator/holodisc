import { useEffect, useRef, useState } from "react";
import type { StudioDocument } from "../lib/studioTypes";
import { getBuiltInShapeMesh } from "../lib/studioEngine";
import { placeModelLayersMm } from "../lib/stereoProjector";

export function FullParallax({ doc }: { doc: StudioDocument }) {
  const [open, setOpen] = useState(false);
  const [failed, setFailed] = useState(false);
  const [pose, setPose] = useState([0, 0]);
  const canvas = useRef<HTMLCanvasElement>(null);
  const worker = useRef<Worker | null>(null);
  useEffect(() => {
    if (!open) return;
    setFailed(false);
    const renderer = new Worker(new URL("./pupil.worker.ts", import.meta.url), { type: "module" });
    worker.current = renderer;
    renderer.onerror = () => setFailed(true);
    renderer.onmessage = ({ data }: MessageEvent<Uint8Array>) => {
      const ctx = canvas.current?.getContext("2d");
      if (!ctx) return;
      const frame = ctx.createImageData(400, 400);
      for (let i = 0; i < data.length; i++) {
        const r = Math.hypot((i % 400) - 199.5, Math.floor(i / 400) - 199.5) * 0.3;
        const value = r < 24 || r > 58 ? 0 : data[i] || 18;
        frame.data.fill(value, i * 4, i * 4 + 3);
        frame.data[i * 4 + 3] = 255;
      }
      ctx.putImageData(frame, 0, 0);
    };
    const meshes = placeModelLayersMm(
      doc,
      (l) => l.customMesh ?? getBuiltInShapeMesh(l.modelId ?? "star"),
      true,
    ).map(({ triPositions }) => ({ triPositions }));
    renderer.postMessage(
      { meshes },
      meshes.map((m) => m.triPositions.buffer),
    );
    return () => {
      renderer.terminate();
      worker.current = null;
    };
  }, [open, doc]);
  useEffect(() => {
    if (open) worker.current?.postMessage({ pose });
  }, [open, doc, pose]);
  return (
    <details onToggle={(e) => setOpen(e.currentTarget.open)}>
      <summary style={{ cursor: "pointer" }}>Full parallax preview</summary>
      {open && (
        <div style={{ textAlign: "center", paddingTop: 10 }}>
          {failed ? (
            "Preview unavailable"
          ) : (
            <canvas
              ref={canvas}
              width={400}
              height={400}
              tabIndex={0}
              aria-label="Full parallax simulation"
              style={{
                width: "min(100%, 400px)",
                touchAction: "none",
                cursor: "crosshair",
                borderRadius: 10,
              }}
              onKeyDown={(e) => {
                const dx = Number(e.key === "ArrowRight") - Number(e.key === "ArrowLeft");
                const dy = Number(e.key === "ArrowUp") - Number(e.key === "ArrowDown");
                if (dx || dy) {
                  e.preventDefault();
                  setPose(([x, y]) => [clamp(x + dx), clamp(y + dy)]);
                }
              }}
              onPointerDown={(e) => e.currentTarget.setPointerCapture(e.pointerId)}
              onPointerMove={(e) => {
                if (!e.currentTarget.hasPointerCapture(e.pointerId)) return;
                const box = e.currentTarget.getBoundingClientRect();
                setPose([
                  clamp((16 * (e.clientX - box.left)) / box.width - 8),
                  clamp(8 - (16 * (e.clientY - box.top)) / box.height),
                ]);
              }}
            />
          )}
          <div>
            {pose[0]}° × {pose[1]}° · 53 cm · Model layers only
          </div>
          <p>
            Drag to look around the 3D model. This simulation shows horizontal and vertical movement. Standard
            burns encode one axis.
          </p>
        </div>
      )}
    </details>
  );
}
function clamp(angle: number) {
  return Math.max(-8, Math.min(8, Math.round(angle)));
}
