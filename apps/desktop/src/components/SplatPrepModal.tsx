import { useEffect, useMemo, useRef, useState } from "react";
import { normalizeMesh, type Mesh } from "@holodisc/optical/multiview";
import {
  IconCheck,
  IconClose,
  IconCube,
  IconFlipVertical,
  IconPlusCircle,
  IconRefresh,
  IconReset,
  IconRotateClockwise,
} from "./Icons";

export type TriangleMesh = Mesh;

export interface SplatPrepModalProps {
  open: boolean;
  mesh: TriangleMesh | null;
  meshName?: string;
  isEditingExistingLayer?: boolean;
  onApply: (transformedMesh: TriangleMesh) => void;
  onClose: () => void;
}

interface CropBox {
  minX: number;
  maxX: number;
  minY: number;
  maxY: number;
  minZ: number;
  maxZ: number;
  radialRadius: number;
}

const DEFAULT_CROP: CropBox = {
  minX: -1,
  maxX: 1,
  minY: -1,
  maxY: 1,
  minZ: -1,
  maxZ: 1,
  radialRadius: 1.8,
};

function wrapAngle(deg: number): number {
  let a = ((deg + 180) % 360 + 360) % 360 - 180;
  if (a === -180 && deg > 0) a = 180;
  return Math.round(a);
}

function rotatePointEuler(
  x: number,
  y: number,
  z: number,
  yawDeg: number,
  pitchDeg: number,
  rollDeg: number,
): [number, number, number] {
  const yaw = (yawDeg * Math.PI) / 180;
  const pitch = (pitchDeg * Math.PI) / 180;
  const roll = (rollDeg * Math.PI) / 180;
  const cy = Math.cos(yaw), sy = Math.sin(yaw);
  const cp = Math.cos(pitch), sp = Math.sin(pitch);
  const cr = Math.cos(roll), sr = Math.sin(roll);

  // Yaw (Y)
  const x1 = x * cy + z * sy;
  const z1 = -x * sy + z * cy;
  // Pitch (X)
  const y2 = y * cp - z1 * sp;
  const z2 = y * sp + z1 * cp;
  // Roll (Z)
  const x3 = x1 * cr - y2 * sr;
  const y3 = x1 * sr + y2 * cr;
  return [x3, y3, z2];
}

function isInsideCrop(x: number, y: number, z: number, crop: CropBox): boolean {
  if (x < crop.minX || x > crop.maxX) return false;
  if (y < crop.minY || y > crop.maxY) return false;
  if (z < crop.minZ || z > crop.maxZ) return false;
  if (crop.radialRadius < 1.75) {
    if (Math.hypot(x, y, z) > crop.radialRadius) return false;
  }
  return true;
}

function percentile(sorted: Float32Array, q: number): number {
  if (sorted.length === 0) return 0;
  const idx = Math.min(sorted.length - 1, Math.max(0, Math.floor(q * (sorted.length - 1))));
  return sorted[idx];
}

/**
 * Compute robust 2.5%–97.5% vertex bounds after current rotation to trim background
 * floaters / splat outliers automatically.
 */
function computeOutlierCropBounds(
  normalized: TriangleMesh,
  yawDeg: number,
  pitchDeg: number,
  rollDeg: number,
): CropBox {
  const vCount = Math.floor(normalized.positions.length / 3);
  if (vCount < 12) return { ...DEFAULT_CROP };
  const xs = new Float32Array(vCount);
  const ys = new Float32Array(vCount);
  const zs = new Float32Array(vCount);
  for (let i = 0; i < vCount; i++) {
    const [rx, ry, rz] = rotatePointEuler(
      normalized.positions[i * 3],
      normalized.positions[i * 3 + 1],
      normalized.positions[i * 3 + 2],
      yawDeg,
      pitchDeg,
      rollDeg,
    );
    xs[i] = rx;
    ys[i] = ry;
    zs[i] = rz;
  }
  xs.sort();
  ys.sort();
  zs.sort();

  const clampBound = (v: number) => Math.max(-1, Math.min(1, Number(v.toFixed(2))));
  const minX = clampBound(percentile(xs, 0.035));
  const maxX = Math.max(minX + 0.12, clampBound(percentile(xs, 0.965)));
  const minY = clampBound(percentile(ys, 0.035));
  const maxY = Math.max(minY + 0.12, clampBound(percentile(ys, 0.965)));
  const minZ = clampBound(percentile(zs, 0.035));
  const maxZ = Math.max(minZ + 0.12, clampBound(percentile(zs, 0.965)));

  return {
    minX,
    maxX: Math.min(1, maxX),
    minY,
    maxY: Math.min(1, maxY),
    minZ,
    maxZ: Math.min(1, maxZ),
    radialRadius: 1.8,
  };
}

function applyTransformAndCrop(
  normalized: TriangleMesh,
  yawDeg: number,
  pitchDeg: number,
  rollDeg: number,
  crop: CropBox,
): TriangleMesh {
  const vCount = Math.floor(normalized.positions.length / 3);
  const rotPos = new Float32Array(vCount * 3);
  for (let i = 0; i < vCount; i++) {
    const [rx, ry, rz] = rotatePointEuler(
      normalized.positions[i * 3],
      normalized.positions[i * 3 + 1],
      normalized.positions[i * 3 + 2],
      yawDeg,
      pitchDeg,
      rollDeg,
    );
    rotPos[i * 3] = rx;
    rotPos[i * 3 + 1] = ry;
    rotPos[i * 3 + 2] = rz;
  }

  const remap = new Int32Array(vCount).fill(-1);
  const outPos: number[] = [];
  const outIdx: number[] = [];

  const getVert = (vi: number): number => {
    const existing = remap[vi];
    if (existing >= 0) return existing;
    const nextId = outPos.length / 3;
    remap[vi] = nextId;
    outPos.push(rotPos[vi * 3], rotPos[vi * 3 + 1], rotPos[vi * 3 + 2]);
    return nextId;
  };

  for (let t = 0; t < normalized.indices.length; t += 3) {
    const ia = normalized.indices[t];
    const ib = normalized.indices[t + 1];
    const ic = normalized.indices[t + 2];
    const cx = (rotPos[ia * 3] + rotPos[ib * 3] + rotPos[ic * 3]) / 3;
    const cy = (rotPos[ia * 3 + 1] + rotPos[ib * 3 + 1] + rotPos[ic * 3 + 1]) / 3;
    const cz = (rotPos[ia * 3 + 2] + rotPos[ib * 3 + 2] + rotPos[ic * 3 + 2]) / 3;
    if (!isInsideCrop(cx, cy, cz, crop)) continue;
    outIdx.push(getVert(ia), getVert(ib), getVert(ic));
  }

  if (outIdx.length < 3) {
    return normalized;
  }

  return normalizeMesh({
    name: normalized.name,
    positions: Float32Array.from(outPos),
    indices: Uint32Array.from(outIdx),
  });
}

export function SplatPrepModal({
  open,
  mesh,
  meshName,
  isEditingExistingLayer = false,
  onApply,
  onClose,
}: SplatPrepModalProps) {
  const [yawDeg, setYawDeg] = useState(0);
  const [pitchDeg, setPitchDeg] = useState(0);
  const [rollDeg, setRollDeg] = useState(0);
  const [crop, setCrop] = useState<CropBox>({ ...DEFAULT_CROP });
  const [camYaw, setCamYaw] = useState(26);
  const [camPitch, setCamPitch] = useState(18);
  const [wireframe, setWireframe] = useState(false);

  const canvasRef = useRef<HTMLCanvasElement | null>(null);
  const dragRef = useRef<{ x: number; y: number; yaw: number; pitch: number } | null>(null);

  const normalizedMesh = useMemo(() => {
    if (!mesh || mesh.indices.length < 3) return null;
    return normalizeMesh(mesh);
  }, [mesh]);

  useEffect(() => {
    if (open) {
      setYawDeg(0);
      setPitchDeg(0);
      setRollDeg(0);
      setCrop({ ...DEFAULT_CROP });
      setCamYaw(26);
      setCamPitch(18);
    }
  }, [open, mesh]);

  useEffect(() => {
    if (!open) return;
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.key === "Escape") onClose();
    };
    window.addEventListener("keydown", onKeyDown);
    return () => window.removeEventListener("keydown", onKeyDown);
  }, [open, onClose]);

  const stats = useMemo(() => {
    if (!normalizedMesh) return { totalTris: 0, keptTris: 0 };
    const totalTris = Math.floor(normalizedMesh.indices.length / 3);
    let keptTris = 0;
    const p = normalizedMesh.positions;
    const idx = normalizedMesh.indices;
    for (let t = 0; t < totalTris; t++) {
      const ia = idx[t * 3] * 3;
      const ib = idx[t * 3 + 1] * 3;
      const ic = idx[t * 3 + 2] * 3;
      const [ax, ay, az] = rotatePointEuler(p[ia], p[ia + 1], p[ia + 2], yawDeg, pitchDeg, rollDeg);
      const [bx, by, bz] = rotatePointEuler(p[ib], p[ib + 1], p[ib + 2], yawDeg, pitchDeg, rollDeg);
      const [cx, cy, cz] = rotatePointEuler(p[ic], p[ic + 1], p[ic + 2], yawDeg, pitchDeg, rollDeg);
      if (isInsideCrop((ax + bx + cx) / 3, (ay + by + cy) / 3, (az + bz + cz) / 3, crop)) {
        keptTris++;
      }
    }
    return { totalTris, keptTris };
  }, [normalizedMesh, yawDeg, pitchDeg, rollDeg, crop]);

  useEffect(() => {
    const canvas = canvasRef.current;
    if (!open || !canvas || !normalizedMesh) return;

    const dpr = Math.min(2, window.devicePixelRatio || 1);
    const w = 440;
    const h = 380;
    if (canvas.width !== w * dpr || canvas.height !== h * dpr) {
      canvas.width = w * dpr;
      canvas.height = h * dpr;
    }
    const ctx = canvas.getContext("2d");
    if (!ctx) return;

    ctx.save();
    ctx.scale(dpr, dpr);
    ctx.fillStyle = "#090b10";
    ctx.fillRect(0, 0, w, h);

    const cx = w * 0.5;
    const cy = h * 0.5;
    const scale = Math.min(w, h) * 0.36;

    const project = (x: number, y: number, z: number): [number, number, number] => {
      const [vx, vy, vz] = rotatePointEuler(x, y, z, camYaw, camPitch, 0);
      const persp = 3.2 / Math.max(1.2, 3.2 - vz * 0.55);
      return [cx + vx * scale * persp, cy - vy * scale * persp, vz];
    };

    // 1. Translucent floor plane of crop box
    const fl = [
      project(crop.minX, crop.minY, crop.minZ),
      project(crop.maxX, crop.minY, crop.minZ),
      project(crop.maxX, crop.minY, crop.maxZ),
      project(crop.minX, crop.minY, crop.maxZ),
    ];
    ctx.beginPath();
    ctx.moveTo(fl[0][0], fl[0][1]);
    for (let i = 1; i < 4; i++) ctx.lineTo(fl[i][0], fl[i][1]);
    ctx.closePath();
    ctx.fillStyle = "rgba(56, 189, 248, 0.07)";
    ctx.fill();

    // 2. Origin axes (X red, Y green, Z cyan)
    const orig = project(0, 0, 0);
    const axes: Array<[[number, number, number], string]> = [
      [[0.48, 0, 0], "rgba(248, 113, 113, 0.45)"],
      [[0, 0.48, 0], "rgba(52, 211, 153, 0.45)"],
      [[0, 0, 0.48], "rgba(56, 189, 248, 0.5)"],
    ];
    ctx.lineWidth = 1.25;
    for (const [vec, col] of axes) {
      const tip = project(vec[0], vec[1], vec[2]);
      ctx.strokeStyle = col;
      ctx.beginPath();
      ctx.moveTo(orig[0], orig[1]);
      ctx.lineTo(tip[0], tip[1]);
      ctx.stroke();
    }

    // 3. Collect and depth-sort sampled triangles (cap at 5,500 tris for 60fps interaction)
    const p = normalizedMesh.positions;
    const idx = normalizedMesh.indices;
    const totalTris = Math.floor(idx.length / 3);
    const step = Math.max(1, Math.floor(totalTris / 5500));

    interface DrawTri {
      ax: number; ay: number;
      bx: number; by: number;
      cx: number; cy: number;
      depth: number;
      shade: number;
      kept: boolean;
    }

    const tris: DrawTri[] = [];
    for (let t = 0; t < totalTris; t += step) {
      const ia = idx[t * 3] * 3;
      const ib = idx[t * 3 + 1] * 3;
      const ic = idx[t * 3 + 2] * 3;

      const [rax, ray, raz] = rotatePointEuler(p[ia], p[ia + 1], p[ia + 2], yawDeg, pitchDeg, rollDeg);
      const [rbx, rby, rbz] = rotatePointEuler(p[ib], p[ib + 1], p[ib + 2], yawDeg, pitchDeg, rollDeg);
      const [rcx, rcy, rcz] = rotatePointEuler(p[ic], p[ic + 1], p[ic + 2], yawDeg, pitchDeg, rollDeg);

      const kept = isInsideCrop((rax + rbx + rcx) / 3, (ray + rby + rcy) / 3, (raz + rbz + rcz) / 3, crop);

      const e1x = rbx - rax, e1y = rby - ray, e1z = rbz - raz;
      const e2x = rcx - rax, e2y = rcy - ray, e2z = rcz - raz;
      let nx = e1y * e2z - e1z * e2y;
      let ny = e1z * e2x - e1x * e2z;
      let nz = e1x * e2y - e1y * e2x;
      const nl = Math.hypot(nx, ny, nz) || 1;
      nx /= nl; ny /= nl; nz /= nl;
      if (nz < 0) {
        nx = -nx; ny = -ny; nz = -nz;
      }
      const shade = Math.min(1, 0.24 + 0.76 * Math.max(0, nx * -0.3 + ny * 0.65 + nz * 0.7));

      const pa = project(rax, ray, raz);
      const pb = project(rbx, rby, rbz);
      const pc = project(rcx, rcy, rcz);

      tris.push({
        ax: pa[0], ay: pa[1],
        bx: pb[0], by: pb[1],
        cx: pc[0], cy: pc[1],
        depth: (pa[2] + pb[2] + pc[2]) / 3,
        shade,
        kept,
      });
    }

    tris.sort((a, b) => a.depth - b.depth);

    for (const tri of tris) {
      ctx.beginPath();
      ctx.moveTo(tri.ax, tri.ay);
      ctx.lineTo(tri.bx, tri.by);
      ctx.lineTo(tri.cx, tri.cy);
      ctx.closePath();

      if (!tri.kept) {
        ctx.strokeStyle = "rgba(248, 113, 113, 0.16)";
        ctx.lineWidth = 0.6;
        ctx.stroke();
      } else if (wireframe) {
        const g = Math.round(145 + tri.shade * 100);
        ctx.strokeStyle = `rgba(${Math.round(g * 0.75)}, ${g}, 255, 0.68)`;
        ctx.lineWidth = 0.75;
        ctx.stroke();
      } else {
        const lum = Math.round(70 + tri.shade * 175);
        ctx.fillStyle = `rgba(${Math.round(lum * 0.78)}, ${Math.round(lum * 0.92)}, ${Math.min(255, lum + 20)}, 0.88)`;
        ctx.fill();
        ctx.strokeStyle = "rgba(56, 189, 248, 0.15)";
        ctx.lineWidth = 0.5;
        ctx.stroke();
      }
    }

    // 4. 3D Crop Box Wireframe
    const corners: Array<[number, number, number]> = [
      [crop.minX, crop.minY, crop.minZ],
      [crop.maxX, crop.minY, crop.minZ],
      [crop.maxX, crop.maxY, crop.minZ],
      [crop.minX, crop.maxY, crop.minZ],
      [crop.minX, crop.minY, crop.maxZ],
      [crop.maxX, crop.minY, crop.maxZ],
      [crop.maxX, crop.maxY, crop.maxZ],
      [crop.minX, crop.maxY, crop.maxZ],
    ].map(([x, y, z]) => project(x, y, z));

    const edges: Array<[number, number]> = [
      [0, 1], [1, 2], [2, 3], [3, 0],
      [4, 5], [5, 6], [6, 7], [7, 4],
      [0, 4], [1, 5], [2, 6], [3, 7],
    ];
    ctx.strokeStyle = "rgba(56, 189, 248, 0.62)";
    ctx.lineWidth = 1.1;
    ctx.setLineDash([4, 3]);
    for (const [i, j] of edges) {
      ctx.beginPath();
      ctx.moveTo(corners[i][0], corners[i][1]);
      ctx.lineTo(corners[j][0], corners[j][1]);
      ctx.stroke();
    }
    ctx.setLineDash([]);
    ctx.restore();
  }, [open, normalizedMesh, yawDeg, pitchDeg, rollDeg, crop, camYaw, camPitch, wireframe]);

  if (!open || !normalizedMesh) return null;

  const isModified =
    yawDeg !== 0 ||
    pitchDeg !== 0 ||
    rollDeg !== 0 ||
    crop.minX !== -1 ||
    crop.maxX !== 1 ||
    crop.minY !== -1 ||
    crop.maxY !== 1 ||
    crop.minZ !== -1 ||
    crop.maxZ !== 1 ||
    crop.radialRadius < 1.75;

  const handleResetAll = () => {
    setYawDeg(0);
    setPitchDeg(0);
    setRollDeg(0);
    setCrop({ ...DEFAULT_CROP });
  };

  const handleOutlierTrim = () => {
    setCrop(computeOutlierCropBounds(normalizedMesh, yawDeg, pitchDeg, rollDeg));
  };

  const handleApply = () => {
    const transformed = applyTransformAndCrop(normalizedMesh, yawDeg, pitchDeg, rollDeg, crop);
    onApply(transformed);
    onClose();
  };

  return (
    <div
      className="modal-backdrop"
      role="dialog"
      aria-modal="true"
      aria-label="Trim and Straighten 3D Model"
      onMouseDown={(e) => {
        if (e.target === e.currentTarget) onClose();
      }}
    >
      <div
        className="modal-card"
        style={{
          width: "min(820px, 95vw)",
          maxHeight: "90vh",
        }}
      >
        {/* Header */}
        <div
          style={{
            display: "flex",
            alignItems: "center",
            justifyContent: "space-between",
            padding: "13px 16px",
            borderBottom: "1px solid var(--border)",
            flexShrink: 0,
          }}
        >
          <div style={{ display: "flex", alignItems: "center", gap: 10, minWidth: 0 }}>
            <IconCube size={16} className="accent-icon" />
            <h2 style={{ margin: 0, fontSize: 15, fontWeight: 600 }}>
              {isEditingExistingLayer ? "Trim & Straighten" : "Prepare 3D Import"}
            </h2>
            <span
              style={{
                fontSize: 12,
                color: "var(--muted)",
                overflow: "hidden",
                textOverflow: "ellipsis",
                whiteSpace: "nowrap",
              }}
            >
              {meshName ?? normalizedMesh.name}
            </span>
          </div>
          <button type="button" className="icon-btn" onClick={onClose} aria-label="Close">
            <IconClose />
          </button>
        </div>

        {/* Main 2-column content */}
        <div
          style={{
            display: "grid",
            gridTemplateColumns: "1fr 292px",
            gap: 16,
            padding: 16,
            overflowY: "auto",
            minHeight: 0,
          }}
        >
          {/* Left: Interactive 3D Orbit Canvas */}
          <div style={{ display: "flex", flexDirection: "column", gap: 10 }}>
            <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between", gap: 8 }}>
              <div style={{ display: "flex", alignItems: "center", gap: 5 }}>
                <span style={{ fontSize: 11.5, color: "var(--muted)" }}>View</span>
                {(
                  [
                    { label: "3/4", y: 26, p: 18 },
                    { label: "Front", y: 0, p: 0 },
                    { label: "Side", y: 90, p: 6 },
                    { label: "Top", y: 0, p: 82 },
                  ] as const
                ).map((preset) => (
                  <button
                    key={preset.label}
                    type="button"
                    className={`btn btn-compact ${
                      Math.abs(camYaw - preset.y) < 3 && Math.abs(camPitch - preset.p) < 3
                        ? "btn-active"
                        : ""
                    }`}
                    onClick={() => {
                      setCamYaw(preset.y);
                      setCamPitch(preset.p);
                    }}
                  >
                    {preset.label}
                  </button>
                ))}
              </div>

              <button
                type="button"
                className={`btn btn-compact ${wireframe ? "btn-active" : ""}`}
                onClick={() => setWireframe((v) => !v)}
              >
                {wireframe ? "Wireframe" : "Shaded"}
              </button>
            </div>

            <div style={{ position: "relative" }}>
              <canvas
                ref={canvasRef}
                width={440}
                height={380}
                onPointerDown={(e) => {
                  e.currentTarget.setPointerCapture(e.pointerId);
                  dragRef.current = { x: e.clientX, y: e.clientY, yaw: camYaw, pitch: camPitch };
                }}
                onPointerMove={(e) => {
                  const st = dragRef.current;
                  if (!st) return;
                  setCamYaw(wrapAngle(st.yaw + (e.clientX - st.x) * 0.55));
                  setCamPitch(Math.max(-88, Math.min(88, st.pitch + (e.clientY - st.y) * 0.55)));
                }}
                onPointerUp={() => {
                  dragRef.current = null;
                }}
                style={{
                  width: "100%",
                  height: 360,
                  borderRadius: 10,
                  background: "#090b10",
                  border: "1px solid var(--border)",
                  cursor: "grab",
                  touchAction: "none",
                  display: "block",
                }}
              />
              <div
                style={{
                  position: "absolute",
                  left: 10,
                  bottom: 10,
                  padding: "4px 10px",
                  borderRadius: 999,
                  // Floats on the always-dark #090b10 orbit canvas in both themes (macOS keeps white
                  // text on its material here), so pin light text + hairline instead of var(--text) /
                  // var(--border), which turn dark in the light theme.
                  background: "rgba(18, 18, 22, 0.82)",
                  border: "1px solid rgba(255, 255, 255, 0.08)",
                  fontSize: 11,
                  color: "#f2f2f5",
                  fontVariantNumeric: "tabular-nums",
                  pointerEvents: "none",
                }}
              >
                {stats.keptTris.toLocaleString()} / {stats.totalTris.toLocaleString()} tris kept · Drag to orbit
              </div>
            </div>

            {/* Quick 90° / 180° orientation buttons (with SF-matched icons) */}
            <div style={{ display: "grid", gridTemplateColumns: "repeat(4, 1fr)", gap: 6 }}>
              <button
                type="button"
                className="btn btn-compact"
                onClick={() => setRollDeg((v) => wrapAngle(v + 180))}
              >
                <IconFlipVertical size={12} />
                <span>Flip 180°</span>
              </button>
              <button
                type="button"
                className="btn btn-compact"
                onClick={() => setYawDeg((v) => wrapAngle(v - 90))}
              >
                <IconReset size={12} />
                <span>Yaw −90°</span>
              </button>
              <button
                type="button"
                className="btn btn-compact"
                onClick={() => setYawDeg((v) => wrapAngle(v + 90))}
              >
                <IconRefresh size={12} />
                <span>Yaw +90°</span>
              </button>
              <button
                type="button"
                className="btn btn-compact"
                onClick={() => setPitchDeg((v) => wrapAngle(v + 90))}
              >
                <IconRotateClockwise size={12} />
                <span>Pitch +90°</span>
              </button>
            </div>
          </div>

          {/* Right: Straighten & 3D Crop Box Controls */}
          <div
            style={{
              display: "flex",
              flexDirection: "column",
              gap: 12,
              overflowY: "auto",
              paddingRight: 2,
            }}
          >
            <div
              style={{
                padding: 11,
                borderRadius: 10,
                background: "var(--panel-2)",
                border: "1px solid var(--border)",
                display: "flex",
                flexDirection: "column",
                gap: 8,
              }}
            >
              <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between" }}>
                <strong style={{ fontSize: 12.5 }}>Straighten</strong>
                {(yawDeg !== 0 || pitchDeg !== 0 || rollDeg !== 0) && (
                  <button
                    type="button"
                    className="icon-ghost"
                    title="Reset orientation"
                    onClick={() => {
                      setYawDeg(0);
                      setPitchDeg(0);
                      setRollDeg(0);
                    }}
                  >
                    <IconReset size={11} />
                  </button>
                )}
              </div>

              <div className="field-row">
                <div className="field-header">
                  <span>Yaw</span>
                  <strong>{yawDeg}°</strong>
                </div>
                <input
                  type="range"
                  min={-180}
                  max={180}
                  step={1}
                  value={yawDeg}
                  onChange={(e) => setYawDeg(Number(e.target.value))}
                />
              </div>

              <div className="field-row">
                <div className="field-header">
                  <span>Pitch</span>
                  <strong>{pitchDeg}°</strong>
                </div>
                <input
                  type="range"
                  min={-180}
                  max={180}
                  step={1}
                  value={pitchDeg}
                  onChange={(e) => setPitchDeg(Number(e.target.value))}
                />
              </div>

              <div className="field-row">
                <div className="field-header">
                  <span>Roll</span>
                  <strong>{rollDeg}°</strong>
                </div>
                <input
                  type="range"
                  min={-180}
                  max={180}
                  step={1}
                  value={rollDeg}
                  onChange={(e) => setRollDeg(Number(e.target.value))}
                />
              </div>
            </div>

            <div
              style={{
                padding: 11,
                borderRadius: 10,
                background: "var(--panel-2)",
                border: "1px solid var(--border)",
                display: "flex",
                flexDirection: "column",
                gap: 8,
              }}
            >
              <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between" }}>
                <strong style={{ fontSize: 12.5 }}>3D Crop Box</strong>
                <button
                  type="button"
                  className="btn btn-compact"
                  onClick={handleOutlierTrim}
                  title="Auto-trim outer 3.5% background outliers, center, and auto-scale"
                >
                  Outlier Trim &amp; Center
                </button>
              </div>

              <div className="field-row">
                <div className="field-header">
                  <span>Radial Trim</span>
                  <strong>
                    {crop.radialRadius >= 1.75 ? "Off" : `${Math.round(crop.radialRadius * 100)}%`}
                  </strong>
                </div>
                <input
                  type="range"
                  min={0.25}
                  max={1.8}
                  step={0.05}
                  value={crop.radialRadius}
                  onChange={(e) =>
                    setCrop((prev) => ({ ...prev, radialRadius: Number(e.target.value) }))
                  }
                />
              </div>

              <div className="field-row">
                <div className="field-header">
                  <span>Min X (Left)</span>
                  <strong>{crop.minX.toFixed(2)}</strong>
                </div>
                <input
                  type="range"
                  min={-1}
                  max={0.85}
                  step={0.02}
                  value={crop.minX}
                  onChange={(e) =>
                    setCrop((prev) => ({
                      ...prev,
                      minX: Math.min(Number(e.target.value), prev.maxX - 0.08),
                    }))
                  }
                />
              </div>

              <div className="field-row">
                <div className="field-header">
                  <span>Max X (Right)</span>
                  <strong>{crop.maxX.toFixed(2)}</strong>
                </div>
                <input
                  type="range"
                  min={-0.85}
                  max={1}
                  step={0.02}
                  value={crop.maxX}
                  onChange={(e) =>
                    setCrop((prev) => ({
                      ...prev,
                      maxX: Math.max(Number(e.target.value), prev.minX + 0.08),
                    }))
                  }
                />
              </div>

              <div className="field-row">
                <div className="field-header">
                  <span>Min Y (Floor)</span>
                  <strong>{crop.minY.toFixed(2)}</strong>
                </div>
                <input
                  type="range"
                  min={-1}
                  max={0.85}
                  step={0.02}
                  value={crop.minY}
                  onChange={(e) =>
                    setCrop((prev) => ({
                      ...prev,
                      minY: Math.min(Number(e.target.value), prev.maxY - 0.08),
                    }))
                  }
                />
              </div>

              <div className="field-row">
                <div className="field-header">
                  <span>Max Y (Top)</span>
                  <strong>{crop.maxY.toFixed(2)}</strong>
                </div>
                <input
                  type="range"
                  min={-0.85}
                  max={1}
                  step={0.02}
                  value={crop.maxY}
                  onChange={(e) =>
                    setCrop((prev) => ({
                      ...prev,
                      maxY: Math.max(Number(e.target.value), prev.minY + 0.08),
                    }))
                  }
                />
              </div>

              <div className="field-row">
                <div className="field-header">
                  <span>Min Z (Back)</span>
                  <strong>{crop.minZ.toFixed(2)}</strong>
                </div>
                <input
                  type="range"
                  min={-1}
                  max={0.85}
                  step={0.02}
                  value={crop.minZ}
                  onChange={(e) =>
                    setCrop((prev) => ({
                      ...prev,
                      minZ: Math.min(Number(e.target.value), prev.maxZ - 0.08),
                    }))
                  }
                />
              </div>

              <div className="field-row">
                <div className="field-header">
                  <span>Max Z (Front)</span>
                  <strong>{crop.maxZ.toFixed(2)}</strong>
                </div>
                <input
                  type="range"
                  min={-0.85}
                  max={1}
                  step={0.02}
                  value={crop.maxZ}
                  onChange={(e) =>
                    setCrop((prev) => ({
                      ...prev,
                      maxZ: Math.max(Number(e.target.value), prev.minZ + 0.08),
                    }))
                  }
                />
              </div>
            </div>
          </div>
        </div>

        {/* Footer */}
        <div className="modal-footer burn-mac-footer">
          <button type="button" className="btn" disabled={!isModified} onClick={handleResetAll}>
            <IconReset size={12} />
            <span>Reset All</span>
          </button>

          <div className="burn-mac-footer-right">
            <button type="button" className="btn" onClick={onClose}>
              Cancel
            </button>
            <button
              type="button"
              className="btn btn-primary"
              disabled={stats.keptTris === 0}
              onClick={handleApply}
            >
              {isEditingExistingLayer ? <IconCheck size={13} /> : <IconPlusCircle size={13} />}
              <span>{isEditingExistingLayer ? "Apply Trim" : "Add to Disc"}</span>
            </button>
          </div>
        </div>
      </div>
    </div>
  );
}
