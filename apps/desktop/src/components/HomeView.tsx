import { NightlyBadge } from "./NightlyBadge";
import { useEffect, useMemo, useRef, useState, type CSSProperties, type DragEvent } from "react";
import {
  type MacosStarterTemplate,
  type MacosTemplateId,
} from "../lib/opticalParity";
import { placedInstances, placeModelLayersMm } from "../lib/stereoProjector";
import { getBuiltInShapeMesh } from "../lib/studioEngine";
import type { SpectralTint, StudioDocument } from "../lib/studioTypes";
import {
  IconArrowUpRight,
  IconClose,
  IconCopy,
  IconDisc,
  IconFolderPlus,
  IconGrid,
  IconImport,
  IconList,
  IconMoreHorizontal,
  IconPen,
  IconPlus,
  IconSearch,
  IconSettings,
  IconTrash,
} from "./Icons";

export type HomeViewMode = "grid" | "list";

export interface HomeProjectEntry {
  id: string;
  title: string;
  path?: string;
  layerCount: number;
  renderStyle?: string;
  isAutosave?: boolean;
  modifiedAt: string | number | Date;
  thumbnailDataUrl?: string;
  document?: StudioDocument;
}

export interface HomeViewProps {
  templates: readonly MacosStarterTemplate[];
  projects: readonly HomeProjectEntry[];
  isTauri?: boolean;
  revealLabel?: string;
  onOpenProject: (project: HomeProjectEntry) => void;
  onRenameProject?: (project: HomeProjectEntry, nextTitle: string) => void;
  onDuplicateProject?: (project: HomeProjectEntry) => void;
  onRevealProject?: (project: HomeProjectEntry) => void;
  onDeleteProject?: (project: HomeProjectEntry) => void;
  onSelectTemplate: (templateId: MacosTemplateId, document: StudioDocument) => void;
  onNewBlankDisc: () => void;
  onOpenFile: () => void;
  onOpenFolder: () => void;
  onOpenHardware?: () => void;
  onOpenSettings: () => void;
  onDropFiles: (files: File[]) => void;
  onClose?: () => void;
}

const ACCEPTED_DROP_EXTENSIONS = new Set([
  "holodisc",
  "json",
  "obj",
  "stl",
  "glb",
  "ply",
  "splat",
  "png",
  "jpg",
  "jpeg",
  "webp",
  "svg",
  "gif",
]);

const VIEW_MODE_STORAGE_KEY = "HoloDisc.homeViewMode.v1";

const TINT_PREVIEW_COLORS: Record<SpectralTint, string> = {
  neutral: "#d9e8ff",
  warmGold: "#fbbf24",
  crimson: "#fb7185",
  emerald: "#34d399",
  electricBlue: "#38bdf8",
  prismSolar: "#f59e0b",
  prismNebula: "#a78bfa",
  prismSpectrum: "#38bdf8",
  prismMotion: "#ec4899",
};

function formatRelativeTime(value: string | number | Date): string {
  const date = value instanceof Date ? value : new Date(value);
  const ts = date.getTime();
  if (!Number.isFinite(ts)) return "";
  const diffSec = Math.round((ts - Date.now()) / 1000);
  const absSec = Math.abs(diffSec);
  const rtf =
    typeof Intl !== "undefined" && typeof Intl.RelativeTimeFormat === "function"
      ? new Intl.RelativeTimeFormat(undefined, { numeric: "auto", style: "short" })
      : null;

  const fmt = (amount: number, unit: Intl.RelativeTimeFormatUnit, fallback: string) =>
    rtf ? rtf.format(amount, unit) : fallback;

  if (absSec < 45) return "Just now";
  if (absSec < 3600) {
    const mins = Math.round(diffSec / 60);
    return fmt(mins, "minute", `${Math.abs(mins)}m ago`);
  }
  if (absSec < 86400) {
    const hrs = Math.round(diffSec / 3600);
    return fmt(hrs, "hour", `${Math.abs(hrs)}h ago`);
  }
  if (absSec < 86400 * 30) {
    const days = Math.round(diffSec / 86400);
    return fmt(days, "day", `${Math.abs(days)}d ago`);
  }
  const months = Math.round(diffSec / (86400 * 30));
  return fmt(months, "month", `${Math.abs(months)}mo ago`);
}

function formatRenderStyleLabel(style?: string): string {
  switch (style) {
    case "stereoParallax3D":
      return "3D Stereo";
    case "sculpted3D":
      return "Sculpted Relief";
    case "crispHologram":
      return "Crisp 2D";
    default:
      return "3D Stereo";
  }
}

function isAcceptedDropFile(file: File): boolean {
  if (file.type.startsWith("image/")) return true;
  const ext = file.name.split(".").pop()?.toLowerCase() ?? "";
  return ACCEPTED_DROP_EXTENSIONS.has(ext);
}

/** Native file-manager wording for the host set on <html data-platform> (main.tsx / App). */
function defaultRevealLabel(): string {
  const platform =
    typeof document !== "undefined" ? document.documentElement.dataset.platform : undefined;
  if (platform === "windows") return "Reveal in Explorer";
  if (platform === "macos") return "Reveal in Finder";
  return "Show in Files";
}

const TINT_PREVIEW_RGB: readonly [number, number, number][] = [
  [218, 232, 255], // 0 neutral
  [251, 198, 72],  // 1 warmGold
  [251, 113, 133], // 2 crimson
  [52, 211, 153],  // 3 emerald
  [56, 189, 248],  // 4 electricBlue
  [245, 178, 52],  // 5 prismSolar
  [178, 146, 252], // 6 prismNebula
  [96, 212, 252],  // 7 prismSpectrum
  [236, 108, 178], // 8 prismMotion
];

function drawCurvedArcText(
  ctx: CanvasRenderingContext2D,
  text: string,
  cx: number,
  cy: number,
  rPx: number,
  centerAngleDeg: number,
  fontPx: number,
  flipBottom: boolean,
  color: string,
) {
  const clean = text.trim();
  if (!clean) return;
  ctx.save();
  ctx.font = `600 ${Math.max(5.5, fontPx)}px Inter, -apple-system, BlinkMacSystemFont, sans-serif`;
  ctx.fillStyle = color;
  ctx.textAlign = "center";
  ctx.textBaseline = "middle";
  ctx.globalAlpha = 0.92;
  const chars = Array.from(clean);
  const trackingPx = fontPx * 0.16;
  const widths = chars.map((ch) => ctx.measureText(ch).width + trackingPx);
  const totalW = widths.reduce((a, b) => a + b, 0);
  const totalAng = Math.min(Math.PI * 0.92, totalW / Math.max(12, rPx));
  const scaleAng = totalW > 0 ? totalAng / totalW : 0;
  const a0 = (-centerAngleDeg * Math.PI) / 180;
  let acc = -totalAng * 0.5;
  for (let i = 0; i < chars.length; i++) {
    const wAng = widths[i] * scaleAng;
    const mid = acc + wAng * 0.5;
    acc += wAng;
    // Canvas Y points down; bottom arc reads left→right counter-clockwise in screen space
    const theta = flipBottom ? a0 - mid : a0 + mid;
    const x = cx + rPx * Math.cos(theta);
    const y = cy + rPx * Math.sin(theta);
    ctx.save();
    ctx.translate(x, y);
    ctx.rotate(flipBottom ? theta - Math.PI / 2 : theta + Math.PI / 2);
    ctx.fillText(chars[i], 0, 0);
    ctx.restore();
  }
  ctx.restore();
}

/** Crisp real 3D shaded canvas disc preview projecting actual placed triangle meshes onto the BD-R. */
function DiscCanvasThumb({
  doc,
  seedText,
  size = 148,
}: {
  doc?: StudioDocument;
  seedText: string;
  size?: number;
}) {
  const canvasRef = useRef<HTMLCanvasElement | null>(null);

  useEffect(() => {
    const canvas = canvasRef.current;
    if (!canvas) return;
    const dpr = Math.min(2, window.devicePixelRatio || 1);
    canvas.width = Math.round(size * dpr);
    canvas.height = Math.round(size * dpr);
    const ctx = canvas.getContext("2d");
    if (!ctx) return;

    ctx.save();
    ctx.scale(dpr, dpr);
    ctx.clearRect(0, 0, size, size);

    const cx = size * 0.5;
    const cy = size * 0.5;
    const outerR = size * 0.46;
    const innerR = outerR * (24 / 60);
    const holeR = outerR * (7.5 / 60);
    const mmToPx = outerR / 60;

    // Deterministic hue seed from title
    let hash = 2166136261;
    for (let i = 0; i < seedText.length; i++) {
      hash ^= seedText.charCodeAt(i);
      hash = Math.imul(hash, 16777619);
    }
    const baseHue = Math.abs(hash) % 360;

    // Dark polycarbonate Blu-ray platter base
    const baseGrad = ctx.createRadialGradient(cx, cy, holeR, cx, cy, outerR);
    baseGrad.addColorStop(0, "#101219");
    baseGrad.addColorStop(0.38, "#161a26");
    baseGrad.addColorStop(0.78, "#0b0e16");
    baseGrad.addColorStop(1, "#1c2130");
    ctx.beginPath();
    ctx.arc(cx, cy, outerR, 0, Math.PI * 2);
    ctx.fillStyle = baseGrad;
    ctx.fill();

    // Subtle iridescent optical diffraction sheen across the 24–58 mm data annulus.
    // Older WebKitGTK builds (Linux) lack createConicGradient; calling it there throws inside this effect
    // (no error boundary, so the app unmounts). Fall back to a radial sheen lobe with the same palette.
    const hasConicGradient = typeof ctx.createConicGradient === "function";
    const sheenAngles = [0.65, 3.79];
    for (const ang of sheenAngles) {
      ctx.save();
      ctx.beginPath();
      ctx.arc(cx, cy, outerR * 0.96, 0, Math.PI * 2);
      ctx.arc(cx, cy, innerR, 0, Math.PI * 2, true);
      ctx.clip("evenodd");

      let grad: CanvasGradient;
      if (hasConicGradient) {
        grad = ctx.createConicGradient(ang, cx, cy);
        grad.addColorStop(0, "rgba(56, 189, 248, 0)");
        grad.addColorStop(0.06, `hsla(${baseHue}, 82%, 66%, 0.18)`);
        grad.addColorStop(0.11, `hsla(${(baseHue + 52) % 360}, 86%, 64%, 0.16)`);
        grad.addColorStop(0.16, `hsla(${(baseHue + 110) % 360}, 82%, 62%, 0.10)`);
        grad.addColorStop(0.24, "rgba(56, 189, 248, 0)");
        grad.addColorStop(1, "rgba(56, 189, 248, 0)");
      } else {
        // Same sweep position as the conic wedge's brightest stop, centered on the data band.
        const peakAng = ang + Math.PI * 2 * 0.11;
        const bandMidR = (innerR + outerR * 0.96) * 0.5;
        const sx = cx + Math.cos(peakAng) * bandMidR;
        const sy = cy + Math.sin(peakAng) * bandMidR;
        grad = ctx.createRadialGradient(sx, sy, 0, sx, sy, outerR * 0.5);
        grad.addColorStop(0, `hsla(${(baseHue + 52) % 360}, 86%, 64%, 0.16)`);
        grad.addColorStop(0.5, `hsla(${baseHue}, 82%, 66%, 0.13)`);
        grad.addColorStop(0.8, `hsla(${(baseHue + 110) % 360}, 82%, 62%, 0.06)`);
        grad.addColorStop(1, "rgba(56, 189, 248, 0)");
      }
      ctx.fillStyle = grad;
      ctx.fillRect(0, 0, size, size);
      ctx.restore();
    }

    // Clip all 3D geometry cleanly inside the 24–58 mm optical disc band
    ctx.save();
    ctx.beginPath();
    ctx.arc(cx, cy, outerR * 0.98, 0, Math.PI * 2);
    ctx.arc(cx, cy, innerR * 0.96, 0, Math.PI * 2, true);
    ctx.clip("evenodd");

    if (doc) {
      const placedMeshes = placeModelLayersMm(doc, (layer) =>
        layer.customMesh ?? getBuiltInShapeMesh(layer.modelId ?? "star"),
      );

      // Collect visible front-facing triangles with centroid Z for painter's depth order
      interface ShadedTri {
        x0: number;
        y0: number;
        x1: number;
        y1: number;
        x2: number;
        y2: number;
        z: number;
        fill: string;
      }

      const tris: ShadedTri[] = [];
      const lx = -0.38;
      const ly = 0.46;
      const lz = 0.80;

      for (const pm of placedMeshes) {
        const pos = pm.triPositions;
        const nrm = pm.triNormals;
        const rgb = TINT_PREVIEW_RGB[pm.tintCode] ?? TINT_PREVIEW_RGB[0];
        const rBase = rgb[0];
        const gBase = rgb[1];
        const bBase = rgb[2];

        for (let t = 0; t < pm.triCount; t++) {
          const b = t * 9;
          const ax = pos[b];
          const ay = pos[b + 1];
          const az = pos[b + 2];
          const bx = pos[b + 3];
          const by = pos[b + 4];
          const bz = pos[b + 5];
          const cx3 = pos[b + 6];
          const cy3 = pos[b + 7];
          const cz3 = pos[b + 8];

          // Average triangle normal
          const nx = nrm[b] + nrm[b + 3] + nrm[b + 6];
          const ny = nrm[b + 1] + nrm[b + 4] + nrm[b + 7];
          const nz = nrm[b + 2] + nrm[b + 5] + nrm[b + 8];
          const nLen = Math.hypot(nx, ny, nz);
          if (nLen < 1e-6) continue;
          let unx = nx / nLen;
          let uny = ny / nLen;
          let unz = nz / nLen;
          // Support single-sided open geometry (e.g. Saturn's flat ring) while still culling true backfaces on closed sculpts
          if (unz <= -0.08) {
            if (pm.triCount > 800) continue;
            unx = -unx;
            uny = -uny;
            unz = -unz;
          }

          // Subtle Z parallax shift for 3D sculptural pop without closing fine openwork apertures
          const zParallax = pm.triCount > 1200 ? 0.05 : 0.12;
          const x0 = cx + ax * mmToPx;
          const y0 = cy - (ay + az * zParallax) * mmToPx;
          const x1 = cx + bx * mmToPx;
          const y1 = cy - (by + bz * zParallax) * mmToPx;
          const x2 = cx + cx3 * mmToPx;
          const y2 = cy - (cy3 + cz3 * zParallax) * mmToPx;

          const ndl = Math.max(0, unx * lx + uny * ly + unz * lz);
          // Blinn-Phong specular highlight + pearlescent holographic diffraction iridescence
          const hx = lx;
          const hy = ly;
          const hz = lz + 1.0;
          const hLen = Math.hypot(hx, hy, hz);
          const ndh = Math.max(0, (unx * hx + uny * hy + unz * hz) / hLen);
          const spec = Math.pow(ndh, 22) * 0.56;
          const fresnel = Math.pow(1.0 - Math.max(0, unz), 1.9);
          // Subtle holographic rainbow shift driven by surface slope + azimuth (matches macOS Metal)
          const iriPhase = unx * 3.4 - uny * 2.8 + fresnel * 3.1;
          const iriR = 195 + 55 * Math.sin(iriPhase);
          const iriG = 198 + 52 * Math.sin(iriPhase + 2.094);
          const iriB = 208 + 47 * Math.sin(iriPhase + 4.189);
          const tintMix = 0.52;
          const surfR = rBase * tintMix + iriR * (1 - tintMix);
          const surfG = gBase * tintMix + iriG * (1 - tintMix);
          const surfB = bBase * tintMix + iriB * (1 - tintMix);
          const triZ = (az + bz + cz3) / 3;
          // Atmospheric depth cue: recessed background planes dim slightly so foreground parallax pops
          const depthCue = Math.max(0.62, Math.min(1.08, 0.88 + triZ * 0.045));
          const lit = (0.22 + 0.78 * ndl + fresnel * 0.34) * depthCue;

          const rr = Math.min(255, Math.round(surfR * lit + 255 * spec * depthCue));
          const gg = Math.min(255, Math.round(surfG * lit + 255 * spec * depthCue));
          const bb = Math.min(255, Math.round(surfB * lit + 255 * spec * depthCue));

          tris.push({
            x0,
            y0,
            x1,
            y1,
            x2,
            y2,
            z: triZ,
            fill: `rgb(${rr},${gg},${bb})`,
          });
        }
      }

      tris.sort((a, b) => a.z - b.z);
      for (let i = 0; i < tris.length; i++) {
        const tr = tris[i];
        ctx.fillStyle = tr.fill;
        ctx.beginPath();
        ctx.moveTo(tr.x0, tr.y0);
        ctx.lineTo(tr.x1, tr.y1);
        ctx.lineTo(tr.x2, tr.y2);
        ctx.closePath();
        ctx.fill();
      }

      // Render curved 3D text layers cleanly along their arcs
      const textLayers = doc.layers.filter((l) => l.isVisible && l.kind === "curvedText3D" && l.text?.text);
      for (const layer of textLayers) {
        const spec = layer.text!;
        const color = TINT_PREVIEW_COLORS[layer.spectralTint] ?? "#d9e8ff";
        const rPx = layer.radiusMm * mmToPx;
        const fontPx = spec.fontSizeMm * mmToPx * 1.15;
        for (const inst of placedInstances(layer)) {
          drawCurvedArcText(ctx, spec.text, cx, cy, rPx, inst.angleDeg, fontPx,
            inst.flipArc !== Boolean(spec.flipForBottomArc), color);
        }
      }
    }
    ctx.restore();

    // Fine optical track guide rings & outer polycarbonate rim
    ctx.strokeStyle = "rgba(255, 255, 255, 0.16)";
    ctx.lineWidth = 0.85;
    ctx.beginPath();
    ctx.arc(cx, cy, outerR, 0, Math.PI * 2);
    ctx.stroke();

    ctx.strokeStyle = "rgba(255, 255, 255, 0.13)";
    ctx.lineWidth = 0.65;
    ctx.beginPath();
    ctx.arc(cx, cy, innerR, 0, Math.PI * 2);
    ctx.stroke();

    // Transparent hub & spindle cutout
    ctx.beginPath();
    ctx.arc(cx, cy, holeR * 1.8, 0, Math.PI * 2);
    ctx.strokeStyle = "rgba(255, 255, 255, 0.14)";
    ctx.lineWidth = 0.75;
    ctx.stroke();

    ctx.beginPath();
    ctx.arc(cx, cy, holeR, 0, Math.PI * 2);
    ctx.fillStyle = "#08080b";
    ctx.fill();
    ctx.strokeStyle = "rgba(255, 255, 255, 0.22)";
    ctx.lineWidth = 0.85;
    ctx.stroke();

    ctx.restore();
  }, [doc, seedText, size]);

  return (
    <canvas
      ref={canvasRef}
      style={{ width: size, height: size, display: "block" }}
      aria-hidden="true"
    />
  );
}

export function HomeView({
  templates,
  projects,
  isTauri = true,
  revealLabel = defaultRevealLabel(),
  onOpenProject,
  onRenameProject,
  onDuplicateProject,
  onRevealProject,
  onDeleteProject,
  onSelectTemplate,
  onNewBlankDisc,
  onOpenFile,
  onOpenFolder,
  onOpenHardware,
  onOpenSettings,
  onDropFiles,
  onClose,
}: HomeViewProps) {
  const [viewMode, setViewMode] = useState<HomeViewMode>(() => {
    if (typeof window === "undefined") return "grid";
    const saved = window.localStorage.getItem(VIEW_MODE_STORAGE_KEY);
    return saved === "list" ? "list" : "grid";
  });
  const [searchQuery, setSearchQuery] = useState("");
  const [hoveredId, setHoveredId] = useState<string | null>(null);
  const [openMenuId, setOpenMenuId] = useState<string | null>(null);
  const [confirmDeleteId, setConfirmDeleteId] = useState<string | null>(null);
  const [renamingId, setRenamingId] = useState<string | null>(null);
  const [renameDraft, setRenameDraft] = useState("");
  const [isDropTargeted, setIsDropTargeted] = useState(false);
  const dragDepthRef = useRef(0);

  useEffect(() => {
    if (typeof window !== "undefined") {
      window.localStorage.setItem(VIEW_MODE_STORAGE_KEY, viewMode);
    }
  }, [viewMode]);

  useEffect(() => {
    if (!openMenuId) return;
    const handleOutside = () => setOpenMenuId(null);
    window.addEventListener("click", handleOutside);
    return () => window.removeEventListener("click", handleOutside);
  }, [openMenuId]);

  const templateDocs = useMemo(() => {
    const map = new Map<MacosTemplateId, StudioDocument>();
    for (const tpl of templates) {
      map.set(tpl.id, tpl.createDocument());
    }
    return map;
  }, [templates]);

  const query = searchQuery.trim().toLowerCase();

  const filteredProjects = useMemo(() => {
    if (!query) return projects;
    return projects.filter(
      (p) =>
        p.title.toLowerCase().includes(query) ||
        (p.path?.toLowerCase().includes(query) ?? false) ||
        formatRenderStyleLabel(p.renderStyle).toLowerCase().includes(query),
    );
  }, [projects, query]);

  const filteredTemplates = useMemo(() => {
    if (!query) return templates;
    return templates.filter(
      (t) =>
        t.title.toLowerCase().includes(query) ||
        t.subtitle.toLowerCase().includes(query) ||
        t.id.toLowerCase().includes(query),
    );
  }, [query, templates]);

  const startInlineRename = (entry: HomeProjectEntry) => {
    setOpenMenuId(null);
    setConfirmDeleteId(null);
    setRenamingId(entry.id);
    setRenameDraft(entry.title);
  };

  const commitInlineRename = (entry: HomeProjectEntry) => {
    const cleaned = renameDraft.trim();
    setRenamingId(null);
    if (cleaned && cleaned !== entry.title) {
      onRenameProject?.(entry, cleaned);
    }
  };

  const handleDragEnter = (e: DragEvent<HTMLDivElement>) => {
    e.preventDefault();
    dragDepthRef.current += 1;
    setIsDropTargeted(true);
  };

  const handleDragOver = (e: DragEvent<HTMLDivElement>) => {
    e.preventDefault();
    e.dataTransfer.dropEffect = "copy";
    if (!isDropTargeted) setIsDropTargeted(true);
  };

  const handleDragLeave = (e: DragEvent<HTMLDivElement>) => {
    e.preventDefault();
    dragDepthRef.current = Math.max(0, dragDepthRef.current - 1);
    if (dragDepthRef.current === 0) setIsDropTargeted(false);
  };

  const handleDrop = (e: DragEvent<HTMLDivElement>) => {
    e.preventDefault();
    dragDepthRef.current = 0;
    setIsDropTargeted(false);
    const files = Array.from(e.dataTransfer.files ?? []).filter(isAcceptedDropFile);
    if (files.length > 0) {
      onDropFiles(files);
    }
  };

  const handleTemplatePick = (tpl: MacosStarterTemplate) => {
    const doc = tpl.createDocument();
    onSelectTemplate(tpl.id, doc);
  };

  const renderProjectMenu = (entry: HomeProjectEntry) => {
    if (openMenuId !== entry.id) return null;
    return (
      <div
        role="menu"
        className="menu-popover"
        onClick={(e) => e.stopPropagation()}
        style={{
          position: "absolute",
          top: 34,
          right: 8,
          zIndex: 30,
          minWidth: 168,
        }}
      >
        <button
          type="button"
          role="menuitem"
          className="menu-item"
          onClick={() => {
            setOpenMenuId(null);
            onOpenProject(entry);
          }}
        >
          <IconDisc size={13} />
          <span>Open</span>
        </button>
        {onRenameProject && (
          <button
            type="button"
            role="menuitem"
            className="menu-item"
            onClick={() => startInlineRename(entry)}
          >
            <IconPen size={13} />
            <span>Rename</span>
          </button>
        )}
        {onDuplicateProject && (
          <button
            type="button"
            role="menuitem"
            className="menu-item"
            onClick={() => {
              setOpenMenuId(null);
              onDuplicateProject(entry);
            }}
          >
            <IconCopy size={13} />
            <span>Duplicate</span>
          </button>
        )}
        {onRevealProject && entry.path && (
          <button
            type="button"
            role="menuitem"
            className="menu-item"
            onClick={() => {
              setOpenMenuId(null);
              onRevealProject(entry);
            }}
          >
            <IconArrowUpRight size={13} />
            <span>{revealLabel}</span>
          </button>
        )}
        {onDeleteProject && (
          <>
            <div className="menu-sep" />
            <button
              type="button"
              role="menuitem"
              className="menu-item"
              onClick={() => {
                setOpenMenuId(null);
                setConfirmDeleteId(entry.id);
              }}
              style={{ color: "var(--danger, #f87171)" }}
            >
              <IconTrash size={13} />
              <span>Remove</span>
            </button>
          </>
        )}
      </div>
    );
  };

  return (
    <div
      onDragEnter={handleDragEnter}
      onDragOver={handleDragOver}
      onDragLeave={handleDragLeave}
      onDrop={handleDrop}
      style={{
        position: "relative",
        width: "100%",
        height: "100%",
        background: "var(--panel)",
        color: "var(--text)",
        overflowY: "auto",
        userSelect: "none",
      }}
    >
      <div
        style={{
          maxWidth: 840,
          margin: "0 auto",
          padding: "40px 36px 48px",
          display: "flex",
          flexDirection: "column",
          gap: 26,
        }}
      >
        {/* Top Bar (macOS HomeView.swift order: Title left; Search + View toggle + Get Hardware + Open + New Disc + Settings right) */}
        <header
          style={{
            display: "flex",
            flexWrap: "wrap",
            alignItems: "center",
            justifyContent: "space-between",
            gap: 12,
          }}
        >
          <h1 style={{ margin: 0, fontSize: 26, fontWeight: 600, letterSpacing: "-0.02em" }}>
            HoloDisc <NightlyBadge />
          </h1>

          <div style={{ display: "flex", flexWrap: "wrap", alignItems: "center", gap: 8 }}>
            {projects.length > 0 && (
              <>
                {/* Search input */}
                <div
                  style={{
                    position: "relative",
                    display: "flex",
                    alignItems: "center",
                    width: 184,
                  }}
                >
                  <span
                    style={{
                      position: "absolute",
                      left: 10,
                      display: "inline-flex",
                      color: "var(--muted)",
                      pointerEvents: "none",
                    }}
                  >
                    <IconSearch size={13} />
                  </span>
                  <input
                    type="search"
                    value={searchQuery}
                    onChange={(e) => setSearchQuery(e.target.value)}
                    placeholder="Search projects…"
                    aria-label="Search projects"
                    className="text-input"
                    style={{
                      width: "100%",
                      height: 30,
                      padding: "0 10px 0 30px",
                      fontSize: 12,
                    }}
                  />
                </div>

                {/* Grid / List Toggle */}
                <div className="mac-seg-track" role="group" aria-label="View mode" style={{ width: 64 }}>
                  <button
                    type="button"
                    aria-label="Grid View"
                    aria-pressed={viewMode === "grid"}
                    onClick={() => setViewMode("grid")}
                    className={`mac-seg-btn ${viewMode === "grid" ? "mac-seg-active" : ""}`}
                    style={{ display: "inline-flex", alignItems: "center", justifyContent: "center", padding: 0 }}
                  >
                    <IconGrid size={13} />
                  </button>
                  <button
                    type="button"
                    aria-label="List View"
                    aria-pressed={viewMode === "list"}
                    onClick={() => setViewMode("list")}
                    className={`mac-seg-btn ${viewMode === "list" ? "mac-seg-active" : ""}`}
                    style={{ display: "inline-flex", alignItems: "center", justifyContent: "center", padding: 0 }}
                  >
                    <IconList size={13} />
                  </button>
                </div>
              </>
            )}

            {onOpenHardware && (
              <button type="button" className="btn btn-compact" onClick={onOpenHardware} style={{ gap: 5 }}>
                <span>Get Hardware</span>
                <IconArrowUpRight size={11} />
              </button>
            )}

            <button
              type="button"
              className="btn btn-compact"
              onClick={onOpenFile}
              title="Open .holodisc or project.json file"
              style={{ gap: 5 }}
            >
              <IconImport size={13} />
              <span>Open…</span>
            </button>

            {isTauri && (
              <button
                type="button"
                className="btn btn-compact"
                onClick={onOpenFolder}
                title="Open .holodisc project folder"
                style={{ gap: 5 }}
              >
                <IconFolderPlus size={13} />
                <span>Folder…</span>
              </button>
            )}

            <button type="button" className="btn btn-compact btn-primary" onClick={onNewBlankDisc} style={{ gap: 5 }}>
              <IconPlus size={13} />
              <span>New Disc</span>
            </button>

            <button
              type="button"
              className="icon-btn"
              onClick={onOpenSettings}
              title="Settings"
              aria-label="Settings"
            >
              <IconSettings size={15} />
            </button>

            {onClose && (
              <button
                type="button"
                className="icon-btn"
                onClick={onClose}
                title="Close Home"
                aria-label="Close Home"
              >
                <IconClose size={14} />
              </button>
            )}
          </div>
        </header>

        {/* Recent & Saved Projects */}
        <section style={{ display: "flex", flexDirection: "column", gap: 14 }}>
          <div style={{ display: "flex", alignItems: "baseline", justifyContent: "space-between" }}>
            <h2 style={{ margin: 0, fontSize: 16, fontWeight: 600, color: "var(--text, #f2f2f5)" }}>
              Recent Projects
            </h2>
            <span style={{ fontSize: 12, color: "var(--muted, #9898a2)", fontVariantNumeric: "tabular-nums" }}>
              {filteredProjects.length} {filteredProjects.length === 1 ? "disc" : "discs"}
            </span>
          </div>

          {filteredProjects.length === 0 ? (
            <div
              style={{
                padding: "36px 20px",
                borderRadius: 14,
                background: "var(--panel, #1b1b1e)",
                border: "1px dashed var(--border-strong, rgba(255,255,255,0.14))",
                display: "flex",
                flexDirection: "column",
                alignItems: "center",
                gap: 10,
                textAlign: "center",
              }}
            >
              <IconDisc size={30} style={{ color: "var(--muted, #9898a2)" }} />
              <div style={{ fontSize: 14.5, fontWeight: 500 }}>
                {query ? `No saved discs matching "${searchQuery.trim()}"` : "No saved discs yet"}
              </div>
              <div style={{ fontSize: 12.5, color: "var(--muted, #9898a2)" }}>
                Start a blank disc, pick a starter template below, or drop .holodisc, 3D models, splats, or images here.
              </div>
            </div>
          ) : viewMode === "grid" ? (
            <div
              style={{
                display: "grid",
                gridTemplateColumns: "repeat(auto-fill, minmax(204px, 1fr))",
                gap: 16,
              }}
            >
              {filteredProjects.map((entry) => {
                const isHovered = hoveredId === entry.id;
                const isConfirming = confirmDeleteId === entry.id;
                const isRenaming = renamingId === entry.id;
                const layerText = `${entry.layerCount} layer${entry.layerCount === 1 ? "" : "s"}`;
                const metaText = entry.isAutosave ? `${layerText} · Autosave` : layerText;
                const relTime = formatRelativeTime(entry.modifiedAt);

                return (
                  <div
                    key={entry.id}
                    onMouseEnter={() => setHoveredId(entry.id)}
                    onMouseLeave={() => setHoveredId((prev) => (prev === entry.id ? null : prev))}
                    style={{
                      position: "relative",
                      borderRadius: 12,
                      background:
                        isHovered || isConfirming ? "var(--panel-2, #252529)" : "var(--panel, #1b1b1e)",
                      border: `1px solid ${
                        isHovered || isConfirming
                          ? "var(--border-strong, rgba(255,255,255,0.14))"
                          : "var(--border, rgba(255,255,255,0.08))"
                      }`,
                      overflow: "visible",
                      transition: "background 120ms ease, border-color 120ms ease",
                    }}
                  >
                    {/* Thumbnail area */}
                    <div
                      role="button"
                      tabIndex={0}
                      onClick={() => {
                        if (isConfirming) setConfirmDeleteId(null);
                        else if (!isRenaming) onOpenProject(entry);
                      }}
                      onKeyDown={(e) => {
                        if (e.key === "Enter" || e.key === " ") {
                          e.preventDefault();
                          if (!isRenaming && !isConfirming) onOpenProject(entry);
                        }
                      }}
                      style={{
                        position: "relative",
                        aspectRatio: "1.18",
                        background: "rgba(0, 0, 0, 0.86)",
                        borderTopLeftRadius: 11,
                        borderTopRightRadius: 11,
                        display: "flex",
                        alignItems: "center",
                        justifyContent: "center",
                        overflow: "hidden",
                        cursor: "pointer",
                      }}
                    >
                      {entry.thumbnailDataUrl ? (
                        <img
                          src={entry.thumbnailDataUrl}
                          alt={entry.title}
                          style={{
                            width: "84%",
                            height: "84%",
                            objectFit: "contain",
                            pointerEvents: "none",
                          }}
                        />
                      ) : (
                        <DiscCanvasThumb doc={entry.document} seedText={entry.title} size={146} />
                      )}
                    </div>

                    {/* Overflow menu button */}
                    {!isConfirming && (
                      <button
                        type="button"
                        aria-label={`More actions for ${entry.title}`}
                        onClick={(e) => {
                          e.stopPropagation();
                          setOpenMenuId((prev) => (prev === entry.id ? null : entry.id));
                        }}
                        style={{
                          position: "absolute",
                          top: 8,
                          right: 8,
                          width: 26,
                          height: 26,
                          borderRadius: "50%",
                          border: "1px solid rgba(255,255,255,0.18)",
                          background: "rgba(0, 0, 0, 0.62)",
                          color: "rgba(255,255,255,0.9)",
                          display: "inline-flex",
                          alignItems: "center",
                          justifyContent: "center",
                          cursor: "pointer",
                          opacity: isHovered || openMenuId === entry.id ? 1 : 0,
                          transition: "opacity 120ms ease",
                        }}
                      >
                        <IconMoreHorizontal size={13} />
                      </button>
                    )}

                    {renderProjectMenu(entry)}

                    {/* Card footer */}
                    <div
                      style={{
                        borderTop: "1px solid var(--border, rgba(255,255,255,0.08))",
                        padding: "10px 12px",
                        minHeight: 54,
                        display: "flex",
                        flexDirection: "column",
                        justifyContent: "center",
                      }}
                    >
                      {isConfirming ? (
                        <div style={{ display: "flex", alignItems: "center", gap: 6 }}>
                          <span style={{ fontSize: 12, fontWeight: 600, color: "var(--danger, #f87171)" }}>
                            Remove?
                          </span>
                          <div style={{ flex: 1 }} />
                          <button
                            type="button"
                            onClick={() => setConfirmDeleteId(null)}
                            style={inlineMiniBtnStyle}
                          >
                            Cancel
                          </button>
                          <button
                            type="button"
                            onClick={() => {
                              setConfirmDeleteId(null);
                              onDeleteProject?.(entry);
                            }}
                            style={{
                              ...inlineMiniBtnStyle,
                              background: "var(--danger, #f87171)",
                              borderColor: "transparent",
                              color: "#ffffff",
                            }}
                          >
                            Remove
                          </button>
                        </div>
                      ) : isRenaming ? (
                        <input
                          type="text"
                          autoFocus
                          value={renameDraft}
                          onChange={(e) => setRenameDraft(e.target.value)}
                          onBlur={() => commitInlineRename(entry)}
                          onKeyDown={(e) => {
                            if (e.key === "Enter") commitInlineRename(entry);
                            else if (e.key === "Escape") setRenamingId(null);
                          }}
                          style={{
                            width: "100%",
                            height: 26,
                            padding: "0 7px",
                            borderRadius: 6,
                            background: "var(--surface-input, var(--panel-2))",
                            border: "1px solid var(--accent, #38bdf8)",
                            color: "var(--text, #f2f2f5)",
                            fontSize: 13,
                            fontWeight: 600,
                            outline: "none",
                          }}
                        />
                      ) : (
                        <div
                          onClick={() => onOpenProject(entry)}
                          onDoubleClick={() => onRenameProject && startInlineRename(entry)}
                          style={{ cursor: "pointer", display: "flex", flexDirection: "column", gap: 3 }}
                        >
                          <div
                            style={{
                              fontSize: 13,
                              fontWeight: 600,
                              color: "var(--text, #f2f2f5)",
                              whiteSpace: "nowrap",
                              overflow: "hidden",
                              textOverflow: "ellipsis",
                            }}
                          >
                            {entry.title}
                          </div>
                          <div
                            style={{
                              display: "flex",
                              alignItems: "center",
                              justifyContent: "space-between",
                              gap: 6,
                              fontSize: 11,
                              color: "var(--muted, #9898a2)",
                            }}
                          >
                            <span>{metaText}</span>
                            <span style={{ fontVariantNumeric: "tabular-nums" }}>{relTime}</span>
                          </div>
                        </div>
                      )}
                    </div>
                  </div>
                );
              })}
            </div>
          ) : (
            <div style={{ display: "flex", flexDirection: "column", gap: 6 }}>
              {filteredProjects.map((entry) => {
                const isHovered = hoveredId === entry.id;
                const isConfirming = confirmDeleteId === entry.id;
                const isRenaming = renamingId === entry.id;
                const layerText = `${entry.layerCount} layer${entry.layerCount === 1 ? "" : "s"}`;
                const metaText = entry.isAutosave
                  ? `${layerText} · Autosave`
                  : `${layerText} · ${formatRenderStyleLabel(entry.renderStyle)}`;
                const relTime = formatRelativeTime(entry.modifiedAt);

                return (
                  <div
                    key={entry.id}
                    onMouseEnter={() => setHoveredId(entry.id)}
                    onMouseLeave={() => setHoveredId((prev) => (prev === entry.id ? null : prev))}
                    style={{
                      position: "relative",
                      display: "flex",
                      alignItems: "center",
                      gap: 12,
                      padding: "8px 12px",
                      borderRadius: 10,
                      background:
                        isHovered || isConfirming ? "var(--panel-2, #252529)" : "var(--panel, #1b1b1e)",
                      border: `1px solid ${
                        isHovered || isConfirming
                          ? "var(--border-strong, rgba(255,255,255,0.14))"
                          : "var(--border, rgba(255,255,255,0.08))"
                      }`,
                    }}
                  >
                    <div
                      onClick={() => !isConfirming && !isRenaming && onOpenProject(entry)}
                      style={{
                        width: 44,
                        height: 44,
                        borderRadius: 8,
                        background: "rgba(0, 0, 0, 0.86)",
                        border: "1px solid var(--border, rgba(255,255,255,0.08))",
                        display: "flex",
                        alignItems: "center",
                        justifyContent: "center",
                        flexShrink: 0,
                        cursor: "pointer",
                        overflow: "hidden",
                      }}
                    >
                      {entry.thumbnailDataUrl ? (
                        <img
                          src={entry.thumbnailDataUrl}
                          alt={entry.title}
                          style={{ width: 38, height: 38, objectFit: "contain" }}
                        />
                      ) : (
                        <DiscCanvasThumb doc={entry.document} seedText={entry.title} size={40} />
                      )}
                    </div>

                    <div
                      onClick={() => !isConfirming && !isRenaming && onOpenProject(entry)}
                      style={{ flex: 1, minWidth: 0, cursor: "pointer" }}
                    >
                      {isRenaming ? (
                        <input
                          type="text"
                          autoFocus
                          value={renameDraft}
                          onChange={(e) => setRenameDraft(e.target.value)}
                          onBlur={() => commitInlineRename(entry)}
                          onKeyDown={(e) => {
                            if (e.key === "Enter") commitInlineRename(entry);
                            else if (e.key === "Escape") setRenamingId(null);
                          }}
                          style={{
                            width: "100%",
                            maxWidth: 280,
                            height: 26,
                            padding: "0 7px",
                            borderRadius: 6,
                            background: "var(--surface-input, var(--panel-2))",
                            border: "1px solid var(--accent, #38bdf8)",
                            color: "var(--text, #f2f2f5)",
                            fontSize: 13.5,
                            fontWeight: 600,
                            outline: "none",
                          }}
                        />
                      ) : (
                        <>
                          <div
                            style={{
                              fontSize: 13.5,
                              fontWeight: 600,
                              whiteSpace: "nowrap",
                              overflow: "hidden",
                              textOverflow: "ellipsis",
                            }}
                          >
                            {entry.title}
                          </div>
                          <div style={{ fontSize: 11.5, color: "var(--muted, #9898a2)" }}>{metaText}</div>
                        </>
                      )}
                    </div>

                    {isConfirming ? (
                      <div style={{ display: "flex", alignItems: "center", gap: 6 }}>
                        <span style={{ fontSize: 12, fontWeight: 600, color: "var(--danger, #f87171)" }}>
                          Remove?
                        </span>
                        <button
                          type="button"
                          onClick={() => setConfirmDeleteId(null)}
                          style={inlineMiniBtnStyle}
                        >
                          Cancel
                        </button>
                        <button
                          type="button"
                          onClick={() => {
                            setConfirmDeleteId(null);
                            onDeleteProject?.(entry);
                          }}
                          style={{
                            ...inlineMiniBtnStyle,
                            background: "var(--danger, #f87171)",
                            borderColor: "transparent",
                            color: "#ffffff",
                          }}
                        >
                          Remove
                        </button>
                      </div>
                    ) : (
                      <div style={{ display: "flex", alignItems: "center", gap: 8 }}>
                        <span
                          style={{
                            fontSize: 11.5,
                            color: "var(--muted, #9898a2)",
                            fontVariantNumeric: "tabular-nums",
                            whiteSpace: "nowrap",
                          }}
                        >
                          {relTime}
                        </span>
                        {onRenameProject && (
                          <button
                            type="button"
                            title="Rename"
                            aria-label={`Rename ${entry.title}`}
                            onClick={() => startInlineRename(entry)}
                            style={rowActionBtnStyle}
                          >
                            <IconPen size={12} />
                          </button>
                        )}
                        {onDuplicateProject && (
                          <button
                            type="button"
                            title="Duplicate"
                            aria-label={`Duplicate ${entry.title}`}
                            onClick={() => onDuplicateProject(entry)}
                            style={rowActionBtnStyle}
                          >
                            <IconCopy size={12} />
                          </button>
                        )}
                        {onRevealProject && entry.path && (
                          <button
                            type="button"
                            title={revealLabel}
                            aria-label={`${revealLabel}: ${entry.title}`}
                            onClick={() => onRevealProject(entry)}
                            style={rowActionBtnStyle}
                          >
                            <IconArrowUpRight size={12} />
                          </button>
                        )}
                        {onDeleteProject && (
                          <button
                            type="button"
                            title="Delete"
                            aria-label={`Delete ${entry.title}`}
                            onClick={() => setConfirmDeleteId(entry.id)}
                            style={{ ...rowActionBtnStyle, color: "var(--danger, #f87171)" }}
                          >
                            <IconTrash size={12} />
                          </button>
                        )}
                      </div>
                    )}
                  </div>
                );
              })}
            </div>
          )}
        </section>

        {/* Starter Templates Gallery (Curated 9 macOS-Parity 3D Templates — 3×3 Grid) */}
        <section style={{ display: "flex", flexDirection: "column", gap: 14 }}>
          <div style={{ display: "flex", alignItems: "baseline", justifyContent: "space-between" }}>
            <h2 style={{ margin: 0, fontSize: 16, fontWeight: 600, color: "var(--text, #f2f2f5)" }}>
              Starter Templates
            </h2>
            <span style={{ fontSize: 12, color: "var(--muted, #9898a2)", fontVariantNumeric: "tabular-nums" }}>
              {templates.length ? `${filteredTemplates.length} templates` : <progress aria-label="Starter Templates" />}
            </span>
          </div>

          <div
            style={{
              display: "grid",
              gridTemplateColumns: "repeat(auto-fill, minmax(260px, 1fr))",
              gap: 16,
            }}
          >
            {filteredTemplates.map((tpl) => {
              const previewDoc = templateDocs.get(tpl.id);
              return (
                <button
                  key={tpl.id}
                  type="button"
                  className="template-card"
                  onClick={() => handleTemplatePick(tpl)}
                  style={{
                    textAlign: "left",
                    padding: 0,
                    overflow: "hidden",
                    display: "flex",
                    flexDirection: "column",
                    cursor: "pointer",
                    color: "var(--text)",
                  }}
                >
                  <div
                    style={{
                      width: "100%",
                      height: 156,
                      background: "radial-gradient(circle at 50% 48%, #161e2c 0%, #06070a 72%)",
                      display: "flex",
                      alignItems: "center",
                      justifyContent: "center",
                    }}
                  >
                    <DiscCanvasThumb doc={previewDoc} seedText={tpl.title} size={142} />
                  </div>
                  <div
                    style={{
                      padding: "10px 12px",
                      borderTop: "1px solid var(--border)",
                      fontSize: 13,
                      fontWeight: 600,
                      width: "100%",
                    }}
                  >
                    {tpl.title}
                  </div>
                </button>
              );
            })}
          </div>
        </section>
      </div>

      {/* Native Drag-and-Drop Overlay (border, panel tint, blur and text colors come from
          .drop-overlay-frosted so the overlay reads in light and dark themes on every platform) */}
      {isDropTargeted && (
        <div
          className="drop-overlay-frosted"
          style={{
            position: "fixed",
            inset: 18,
            zIndex: 60,
            borderRadius: 16,
            pointerEvents: "none",
            display: "flex",
            flexDirection: "column",
            alignItems: "center",
            justifyContent: "center",
            gap: 8,
            textAlign: "center",
          }}
        >
          <IconDisc size={36} style={{ color: "var(--accent, #38bdf8)" }} />
          <div className="drop-overlay-title" style={{ fontSize: 17, fontWeight: 600 }}>
            Drop to Open or Import into HoloDisc
          </div>
          <div className="drop-overlay-subtitle" style={{ fontSize: 12.5 }}>
            Supports .holodisc, .obj, .stl, .glb, .ply, .splat, and PNG/JPG/WebP/SVG images
          </div>
        </div>
      )}
    </div>
  );
}

const inlineMiniBtnStyle: CSSProperties = {
  height: 24,
  padding: "0 9px",
  borderRadius: 6,
  border: "1px solid var(--border-strong, rgba(255,255,255,0.14))",
  background: "var(--panel-3, #303036)",
  color: "var(--text, #f2f2f5)",
  fontSize: 11.5,
  fontWeight: 500,
  cursor: "pointer",
};

const rowActionBtnStyle: CSSProperties = {
  width: 26,
  height: 26,
  borderRadius: 6,
  border: "1px solid var(--border, rgba(255,255,255,0.08))",
  background: "var(--panel-3, #303036)",
  color: "var(--muted, #9898a2)",
  display: "inline-flex",
  alignItems: "center",
  justifyContent: "center",
  cursor: "pointer",
  padding: 0,
};
