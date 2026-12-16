import { parallaxSummary, type ParallaxReport } from "../lib/parallax";
import { lazy, Suspense, useEffect, useMemo, useRef, useState } from "react";
import { tintWaveShiftNm, wavelengthToRgb } from "../lib/spectralTint";
import type { ComposedStudioField } from "../lib/studioEngine";
import type { StudioDocument } from "../lib/studioTypes";
import { IconClose, IconSettings, IconSparkles } from "./Icons";
import { loadReviewCouncilPrefs, loadStoredApiKeys, redactSecret } from "./SettingsModal";

const FullParallax = lazy(() => import("./FullParallax").then(module => ({ default: module.FullParallax })));

export interface MultiAgentReviewModalProps {
  parallax?: ParallaxReport;
  open: boolean;
  document: StudioDocument;
  field: ComposedStudioField;
  onOpenSettings?: () => void;
  onOpenDesigner?: (fixPrompt: string) => void;
  onClose: () => void;
}

type AuditTone = "pass" | "warn" | "fail";

interface OpticalAuditCheck {
  id: string;
  label: string;
  value: string;
  tone: AuditTone;
  detail: string;
}

interface OpticalAuditReport {
  overallScore: number; // 0..10
  verdict: "GO" | "CONDITIONAL" | "NO-GO";
  checks: OpticalAuditCheck[];
  suggestedFixPrompt: string | null;
  darkFieldPct: number;
  depthSpanMm: number;
  contrastScore: number;
}

interface AiReviewerVerdict {
  provider: "OpenAI" | "Anthropic" | "Gemini";
  status: "running" | "done" | "error";
  score?: number;
  verdict?: string;
  summary?: string;
  blockers?: string[];
  error?: string;
}

function sampleFieldAt(
  field: ComposedStudioField,
  xMm: number,
  yMm: number,
): { brightness: number; depthMm: number; tintCode: number } {
  const rMm = Math.hypot(xMm, yMm);
  if (rMm < field.rMinMm || rMm > field.rMaxMm) {
    return { brightness: 0, depthMm: 0, tintCode: 0 };
  }
  const R = field.radialBins;
  const A = field.angularBins;
  const rSpan = Math.max(1e-6, field.rMaxMm - field.rMinMm);
  const rNorm = (rMm - field.rMinMm) / rSpan;
  const rf = Math.max(0, Math.min(R - 1.001, rNorm * (R - 1)));
  const r0 = Math.floor(rf);
  const r1 = Math.min(R - 1, r0 + 1);
  const tr = rf - r0;

  let theta = Math.atan2(yMm, xMm);
  if (theta < 0) theta += Math.PI * 2;
  const af = (theta / (Math.PI * 2)) * A;
  const a0 = Math.floor(af) % A;
  const a1 = (a0 + 1) % A;
  const ta = af - Math.floor(af);

  const c00 = r0 * A + a0;
  const c01 = r0 * A + a1;
  const c10 = r1 * A + a0;
  const c11 = r1 * A + a1;

  const b0 = field.field[c00] * (1 - ta) + field.field[c01] * ta;
  const b1 = field.field[c10] * (1 - ta) + field.field[c11] * ta;
  const brightness = b0 * (1 - tr) + b1 * tr;

  const z0 = (field.depthMap[c00] ?? 0) * (1 - ta) + (field.depthMap[c01] ?? 0) * ta;
  const z1 = (field.depthMap[c10] ?? 0) * (1 - ta) + (field.depthMap[c11] ?? 0) * ta;
  const depthMm = z0 * (1 - tr) + z1 * tr;

  const nearest = (tr < 0.5 ? r0 : r1) * A + (ta < 0.5 ? a0 : a1);
  return { brightness, depthMm, tintCode: field.tintMap[nearest] ?? 0 };
}

/** Panel 1: 4 viewing tilts (-20°, -8°, +8°, +20°) rendered side-by-side. */
function renderMultiAngleStrip(
  canvas: HTMLCanvasElement,
  field: ComposedStudioField,
  doc: StudioDocument,
): void {
  const tilts = [-20, -8, 8, 20];
  const cell = 164;
  const gap = 8;
  const pad = 8;
  const labelH = 22;
  const totalW = pad * 2 + cell * 4 + gap * 3;
  const totalH = pad * 2 + cell + labelH;
  canvas.width = totalW;
  canvas.height = totalH;
  const ctx = canvas.getContext("2d");
  if (!ctx) return;

  ctx.fillStyle = "#08090d";
  ctx.fillRect(0, 0, totalW, totalH);

  const azRad = (doc.lightAzimuthDeg * Math.PI) / 180;
  const outerPx = cell * 0.465;
  const mmPerPx = 60 / outerPx;

  tilts.forEach((tiltDeg, idx) => {
    const ox = pad + idx * (cell + gap);
    const oy = pad;
    const img = ctx.createImageData(cell, cell);
    const out = img.data;
    const cx = cell / 2;
    const cy = cell / 2;
    const tiltFactor = tiltDeg / 30;

    for (let y = 0; y < cell; y++) {
      const dy = y - cy;
      for (let x = 0; x < cell; x++) {
        const dx = x - cx;
        const rMm = Math.hypot(dx, dy) * mmPerPx;
        const p4 = (y * cell + x) * 4;
        if (rMm > 60 || rMm < 7.5) {
          out[p4] = 8;
          out[p4 + 1] = 9;
          out[p4 + 2] = 13;
          out[p4 + 3] = 255;
          continue;
        }
        if (rMm < 22.8) {
          const s = rMm < 14.8 ? 48 : 24;
          out[p4] = s;
          out[p4 + 1] = s + 2;
          out[p4 + 2] = s + 6;
          out[p4 + 3] = 255;
          continue;
        }

        const xMm = dx * mmPerPx;
        const yMm = -dy * mmPerPx;
        const theta = Math.atan2(yMm, xMm);
        const rel = theta - azRad;

        let rCol = doc.format === "dvdr" ? 26 : 21;
        let gCol = doc.format === "dvdr" ? 27 : 23;
        let bCol = doc.format === "dvdr" ? 38 : 33;

        // Parallax shift along the active stereo projection axis (clockwise tangent for 360° Radial,
        // 6-sector upright for sector6, global +X for Top Arc).
        const baseSample = sampleFieldAt(field, xMm, yMm);
        const shiftMag = ((tiltDeg * Math.PI) / 180) * baseSample.depthMm * 0.42;
        let hx = 1;
        let hy = 0;
        if (doc.stereoProjection === "tangential") {
          const pr = Math.hypot(xMm, yMm);
          if (pr > 1e-6) {
            hx = yMm / pr;
            hy = -xMm / pr;
          }
        } else if (doc.stereoProjection === "sector6") {
          const step = Math.PI / 3;
          const anchor = Math.PI / 2;
          const angleC = anchor + Math.round((theta - anchor) / step) * step;
          hx = Math.sin(angleC);
          hy = -Math.cos(angleC);
        }
        const sample =
          Math.abs(shiftMag) > 0.05
            ? sampleFieldAt(field, xMm - hx * shiftMag, yMm - hy * shiftMag)
            : baseSample;

        if (sample.brightness > 0.015) {
          const tang = Math.pow(Math.abs(Math.sin(rel)), 0.52);
          const wave =
            462 +
            Math.sin(rel * 1.15 + tiltFactor * 1.45 + sample.depthMm * 0.045) * 95 +
            ((rMm - 24) / 34) * 42 +
            tintWaveShiftNm(sample.tintCode);
          const [sr, sg, sb] = wavelengthToRgb(Math.max(400, Math.min(690, wave)));
          const gain = sample.brightness * (0.56 + 0.82 * tang);
          const whiteMix = sample.tintCode === 0 ? 0.36 : 0.14;
          rCol += (sr * (1 - whiteMix) + whiteMix) * gain * 238;
          gCol += (sg * (1 - whiteMix) + whiteMix) * gain * 238;
          bCol += (sb * (1 - whiteMix) + whiteMix) * gain * 246;
        }

        if (rMm >= 58.6) {
          rCol += 72;
          gCol += 76;
          bCol += 84;
        }

        out[p4] = Math.max(0, Math.min(255, Math.round(rCol)));
        out[p4 + 1] = Math.max(0, Math.min(255, Math.round(gCol)));
        out[p4 + 2] = Math.max(0, Math.min(255, Math.round(bCol)));
        out[p4 + 3] = 255;
      }
    }

    ctx.putImageData(img, ox, oy);
    ctx.fillStyle = "rgba(242, 242, 245, 0.78)";
    ctx.font = "600 11px Inter, Segoe UI, sans-serif";
    ctx.textAlign = "center";
    ctx.fillText(`Tilt ${tiltDeg > 0 ? `+${tiltDeg}` : tiltDeg}°`, ox + cell / 2, oy + cell + 15);
  });
}

/** Panel 2: Red-Cyan Stereo L/R Anaglyph computed along the active stereo projection axis. */
function renderAnaglyphPanel(
  canvas: HTMLCanvasElement,
  field: ComposedStudioField,
  doc: StudioDocument,
): void {
  const size = 280;
  canvas.width = size;
  canvas.height = size;
  const ctx = canvas.getContext("2d");
  if (!ctx) return;

  const img = ctx.createImageData(size, size);
  const out = img.data;
  const cx = size / 2;
  const cy = size / 2;
  const outerPx = size * 0.46;
  const mmPerPx = 60 / outerPx;

  for (let y = 0; y < size; y++) {
    const dy = y - cy;
    for (let x = 0; x < size; x++) {
      const dx = x - cx;
      const rMm = Math.hypot(dx, dy) * mmPerPx;
      const p4 = (y * size + x) * 4;

      if (rMm > 60 || rMm < 7.5) {
        out[p4] = 8;
        out[p4 + 1] = 9;
        out[p4 + 2] = 13;
        out[p4 + 3] = 255;
        continue;
      }

      if (rMm < 22.8) {
        out[p4] = 24;
        out[p4 + 1] = 26;
        out[p4 + 2] = 32;
        out[p4 + 3] = 255;
        continue;
      }

      const xMm = dx * mmPerPx;
      const yMm = -dy * mmPerPx;
      const center = sampleFieldAt(field, xMm, yMm);
      // Stereo baseline disparity proportional to Z-depth (mm) along active projection axis
      const dispMm = Math.max(-2.6, Math.min(2.6, center.depthMm * 0.28));
      let hx = 1;
      let hy = 0;
      if (doc.stereoProjection === "tangential") {
        const pr = Math.hypot(xMm, yMm);
        if (pr > 1e-6) {
          hx = yMm / pr;
          hy = -xMm / pr;
        }
      } else if (doc.stereoProjection === "sector6") {
        const step = Math.PI / 3;
        const anchor = Math.PI / 2;
        const angleC = anchor + Math.round((Math.atan2(yMm, xMm) - anchor) / step) * step;
        hx = Math.sin(angleC);
        hy = -Math.cos(angleC);
      }
      const leftEye = sampleFieldAt(field, xMm - hx * dispMm, yMm - hy * dispMm);
      const rightEye = sampleFieldAt(field, xMm + hx * dispMm, yMm + hy * dispMm);

      const base = 18;
      const redCh = Math.min(255, Math.round(base + leftEye.brightness * 235));
      const cyanCh = Math.min(255, Math.round(base + rightEye.brightness * 235));

      out[p4] = redCh;
      out[p4 + 1] = cyanCh;
      out[p4 + 2] = Math.min(255, Math.round(cyanCh * 1.03));
      out[p4 + 3] = 255;
    }
  }

  ctx.putImageData(img, 0, 0);

  // Subtle rim circle
  ctx.strokeStyle = "rgba(255, 255, 255, 0.16)";
  ctx.lineWidth = 1;
  ctx.beginPath();
  ctx.arc(cx, cy, outerPx, 0, Math.PI * 2);
  ctx.stroke();
}

/** Panel 3: Z-Depth & Safe-Zone Map (color-coded depth + 24 mm hub & 58 mm rim rings). */
function renderDepthSafeZonePanel(canvas: HTMLCanvasElement, field: ComposedStudioField): void {
  const size = 280;
  canvas.width = size;
  canvas.height = size;
  const ctx = canvas.getContext("2d");
  if (!ctx) return;

  const img = ctx.createImageData(size, size);
  const out = img.data;
  const cx = size / 2;
  const cy = size / 2;
  const outerPx = size * 0.46;
  const mmPerPx = 60 / outerPx;

  let minZ = 0;
  let maxZ = 4;
  for (let i = 0; i < field.field.length; i++) {
    if (field.field[i] > 0.04) {
      const z = field.depthMap[i] ?? 0;
      if (z < minZ) minZ = z;
      if (z > maxZ) maxZ = z;
    }
  }
  const zSpan = Math.max(1.5, maxZ - minZ);

  for (let y = 0; y < size; y++) {
    const dy = y - cy;
    for (let x = 0; x < size; x++) {
      const dx = x - cx;
      const rMm = Math.hypot(dx, dy) * mmPerPx;
      const p4 = (y * size + x) * 4;

      if (rMm > 60 || rMm < 7.5) {
        out[p4] = 8;
        out[p4 + 1] = 9;
        out[p4 + 2] = 13;
        out[p4 + 3] = 255;
        continue;
      }

      if (rMm < 24.0 || rMm > 58.0) {
        // Out-of-safe-zone tint
        out[p4] = 36;
        out[p4 + 1] = 22;
        out[p4 + 2] = 28;
        out[p4 + 3] = 255;
        continue;
      }

      const sample = sampleFieldAt(field, dx * mmPerPx, -dy * mmPerPx);
      if (sample.brightness < 0.03) {
        out[p4] = 14;
        out[p4 + 1] = 16;
        out[p4 + 2] = 24;
        out[p4 + 3] = 255;
        continue;
      }

      const t = Math.max(0, Math.min(1, (sample.depthMm - minZ) / zSpan));
      // Deep blue (recessed) -> Cyan/Emerald (disc plane) -> Warm amber/white (floating)
      const r = t < 0.5 ? 25 + t * 90 : 70 + (t - 0.5) * 370;
      const g = t < 0.5 ? 60 + t * 320 : 220 + (t - 0.5) * 65;
      const b = t < 0.5 ? 225 - t * 60 : 195 - (t - 0.5) * 280;
      const gain = 0.45 + 0.55 * sample.brightness;
      out[p4] = Math.max(0, Math.min(255, Math.round(r * gain)));
      out[p4 + 1] = Math.max(0, Math.min(255, Math.round(g * gain)));
      out[p4 + 2] = Math.max(0, Math.min(255, Math.round(b * gain)));
      out[p4 + 3] = 255;
    }
  }

  ctx.putImageData(img, 0, 0);

  // Dashed 24 mm hub & 58 mm rim clearance rings
  const hubPx = (24 / 60) * outerPx;
  const rimPx = (58 / 60) * outerPx;

  ctx.save();
  ctx.setLineDash([4, 3]);
  ctx.lineWidth = 1.3;

  ctx.strokeStyle = "rgba(251, 191, 36, 0.85)";
  ctx.beginPath();
  ctx.arc(cx, cy, hubPx, 0, Math.PI * 2);
  ctx.stroke();

  ctx.strokeStyle = "rgba(52, 211, 153, 0.85)";
  ctx.beginPath();
  ctx.arc(cx, cy, rimPx, 0, Math.PI * 2);
  ctx.stroke();
  ctx.setLineDash([]);

  ctx.font = "600 10px Inter, Segoe UI, sans-serif";
  ctx.textAlign = "center";
  ctx.fillStyle = "rgba(251, 191, 36, 0.95)";
  ctx.fillText("24 mm hub", cx, cy - hubPx + 12);
  ctx.fillStyle = "rgba(52, 211, 153, 0.95)";
  ctx.fillText("58 mm rim", cx, cy - rimPx + 12);
  ctx.restore();
}

function computeOpticalAudit(field: ComposedStudioField, doc: StudioDocument, parallax?: ParallaxReport): OpticalAuditReport {
  const total = field.field.length;
  const darkFieldPct = field.darkFieldRatio * 100;

  let litCount = 0;
  let sumLit = 0;
  let maxBright = 0;
  let minZ = Infinity;
  let maxZ = -Infinity;
  let innerEdgeHot = 0;
  let outerEdgeHot = 0;

  const R = field.radialBins;
  const A = field.angularBins;
  const innerEdgeBins = Math.max(1, Math.round(R * 0.05));
  const outerEdgeStart = Math.max(0, R - innerEdgeBins);

  for (let ri = 0; ri < R; ri++) {
    for (let ai = 0; ai < A; ai++) {
      const idx = ri * A + ai;
      const b = field.field[idx];
      if (b > 0.05) {
        litCount++;
        sumLit += b;
        if (b > maxBright) maxBright = b;
        const z = field.depthMap[idx] ?? 0;
        if (z < minZ) minZ = z;
        if (z > maxZ) maxZ = z;
      }
      if (ri < innerEdgeBins && b > 0.25) innerEdgeHot++;
      if (ri >= outerEdgeStart && b > 0.25) outerEdgeHot++;
    }
  }

  const hasContent = litCount > 0;
  const meanLit = hasContent ? sumLit / litCount : 0;
  const depthSpanMm = hasContent ? Math.max(0, maxZ - minZ) : 0;
  const edgeRatio = (innerEdgeHot + outerEdgeHot) / Math.max(1, innerEdgeBins * A * 2);

  // 1. Dark Field %
  const darkTone: AuditTone =
    !hasContent
      ? "fail"
      : darkFieldPct >= 48 && darkFieldPct <= 92
        ? "pass"
        : darkFieldPct >= 30
          ? "warn"
          : "fail";

  // 2. Hub / Rim Clearance
  const clearanceTone: AuditTone =
    edgeRatio < 0.06 ? "pass" : edgeRatio < 0.16 ? "warn" : "fail";

  // 3. Z-Depth Focus Envelope
  const depthTone: AuditTone =
    !hasContent
      ? "fail"
      : depthSpanMm <= 12 && (doc.renderStyle !== "stereoParallax3D" || depthSpanMm >= 0.4)
        ? "pass"
        : depthSpanMm > 14
          ? "warn"
          : "warn";

  // 4. 3D Stereo Readiness
  const stereoReady =
    hasContent && !field.blurWarning && (doc.renderStyle !== "stereoParallax3D" || depthSpanMm >= 0.35);
  const stereoTone: AuditTone = !hasContent ? "fail" : stereoReady ? "pass" : "warn";

  // 5. Text / Layer Contrast Score (/10)
  const visibleLayers = doc.layers.filter((l) => l.isVisible);
  const rawContrast = !hasContent
    ? 1.0
    : Math.min(
        10,
        Math.max(
          2.0,
          (meanLit * 5.2 + maxBright * 2.8 + (darkTone === "pass" ? 2.0 : darkTone === "warn" ? 1.0 : 0.2)),
        ),
      );
  const contrastScore = Math.round(rawContrast * 10) / 10;
  const contrastTone: AuditTone = contrastScore >= 7.5 ? "pass" : contrastScore >= 5.5 ? "warn" : "fail";

  const checks: OpticalAuditCheck[] = [
    {
      id: "darkField",
      label: "Dark Field Headroom",
      value: `${darkFieldPct.toFixed(1)}%`,
      tone: darkTone,
      detail:
        darkTone === "pass"
          ? "Strong polycarbonate contrast around luminous glints."
          : darkFieldPct > 92
            ? "Very sparse artwork — scale up centerpiece or add text."
            : "Low dark field washes out diffraction contrast. Aim for 50–88%.",
    },
    {
      id: "clearance",
      label: "Hub (24 mm) & Rim (58 mm) Clearance",
      value: edgeRatio < 0.06 ? "Clear" : `${Math.round(edgeRatio * 100)}% edge energy`,
      tone: clearanceTone,
      detail:
        clearanceTone === "pass"
          ? "Artwork stays cleanly inside the 24–58 mm burnable annulus."
          : "Bright pixels crowd the clamping hub or outer bevel — inset radius by 1–2 mm.",
    },
    {
      id: "depth",
      label: "Z-Depth Focus Envelope",
      value: hasContent ? `${minZ.toFixed(1)} to +${maxZ.toFixed(1)} mm` : "No signal",
      tone: depthTone,
      detail:
        depthTone === "pass"
          ? `Clean ${depthSpanMm.toFixed(1)} mm optical relief envelope.`
          : depthSpanMm > 12
            ? "Extreme Z-depth can introduce angular blur under wide LEDs."
            : "Flat Z profile — increase Depth Scale or Z-Offset for binocular pop.",
    },
    {
      id: "stereo",
      label: "3D Stereo Readiness",
      value: parallax ? `${parallax.active} / 8` : field.blurWarning ? `${field.views} views (blur risk)` : `${field.views} views · OK`,
      tone: parallax?.warning && stereoTone === "pass" ? "warn" : stereoTone,
      detail: parallax ? parallaxSummary(parallax) : field.blurWarning
        ? `View count (${field.views}) exceeds sharp glint budget; lower to ≤24.`
        : `Crosstalk ratio ${field.crosstalk.toFixed(2)}× across ${doc.renderStyle}.`,
    },
    {
      id: "contrast",
      label: "Text & Layer Contrast Score",
      value: `${contrastScore.toFixed(1)} / 10`,
      tone: contrastTone,
      detail:
        visibleLayers.length === 0
          ? "No visible layers on disc."
          : `${visibleLayers.length} active layer${visibleLayers.length === 1 ? "" : "s"} · mean lit brightness ${Math.round(meanLit * 100)}%.`,
    },
  ];

  const tonePts = (t: AuditTone) => (t === "pass" ? 2.0 : t === "warn" ? 1.25 : 0.3);
  const overallScore = Math.round(
    (checks.reduce((acc, c) => acc + tonePts(c.tone), 0) * 0.6 + contrastScore * 0.4) * 10,
  ) / 10;

  const hasFail = checks.some((c) => c.tone === "fail");
  const hasWarn = checks.some((c) => c.tone === "warn");
  const verdict: "GO" | "CONDITIONAL" | "NO-GO" = hasFail
    ? "NO-GO"
    : hasWarn || overallScore < 7.8
      ? "CONDITIONAL"
      : "GO";

  const issues = checks.filter((c) => c.tone !== "pass").map((c) => `${c.label}: ${c.detail}`);
  const suggestedFixPrompt =
    issues.length > 0
      ? `Refine "${doc.title}" to resolve these pre-burn optical findings: ${issues.join(" ")}`
      : null;

  void total;
  return {
    overallScore,
    verdict,
    checks,
    suggestedFixPrompt,
    darkFieldPct,
    depthSpanMm,
    contrastScore,
  };
}

function composeProofPackPng(
  stripCanvas: HTMLCanvasElement,
  anaglyphCanvas: HTMLCanvasElement,
  depthCanvas: HTMLCanvasElement,
  doc: StudioDocument,
  audit: OpticalAuditReport,
): string {
  const out = document.createElement("canvas");
  const w = 720;
  const h = 620;
  out.width = w;
  out.height = h;
  const ctx = out.getContext("2d");
  if (!ctx) return "";

  ctx.fillStyle = "#0b0c10";
  ctx.fillRect(0, 0, w, h);

  ctx.fillStyle = "#f2f2f5";
  ctx.font = "600 16px Inter, Segoe UI, sans-serif";
  ctx.fillText(`HoloDisc Pre-Burn Optical Proof · ${doc.title}`, 20, 30);
  ctx.fillStyle = "#9898a2";
  ctx.font = "500 12px Inter, Segoe UI, sans-serif";
  ctx.fillText(
    `${doc.format.toUpperCase()} · ${doc.renderStyle} · Audit ${audit.verdict} (${audit.overallScore.toFixed(1)}/10) · Dark Field ${audit.darkFieldPct.toFixed(1)}%`,
    20,
    50,
  );

  // Panel 1: Multi-Angle Optical Strip
  ctx.drawImage(stripCanvas, 20, 66, w - 40, 190);

  // Panel 2: Anaglyph
  ctx.fillStyle = "#9898a2";
  ctx.font = "600 12px Inter, Segoe UI, sans-serif";
  ctx.fillText("Red-Cyan Stereo L/R Anaglyph", 20, 278);
  ctx.drawImage(anaglyphCanvas, 20, 286, 280, 280);

  // Panel 3: Z-Depth & Safe-Zone
  ctx.fillText("Z-Depth & Safe-Zone Map (24 mm / 58 mm)", 320, 278);
  ctx.drawImage(depthCanvas, 320, 286, 280, 280);

  ctx.fillStyle = "#9898a2";
  ctx.font = "500 11px Inter, Segoe UI, sans-serif";
  ctx.fillText(
    `Depth span: ${audit.depthSpanMm.toFixed(1)} mm · Contrast: ${audit.contrastScore.toFixed(1)}/10 · Generated by HoloDisc Desktop v2.2.6`,
    20,
    596,
  );

  return out.toDataURL("image/png");
}

async function runVisionReviewer(
  provider: "OpenAI" | "Anthropic" | "Gemini",
  apiKey: string,
  proofPngDataUrl: string,
  doc: StudioDocument,
  audit: OpticalAuditReport,
  signal: AbortSignal,
): Promise<{ score: number; verdict: string; summary: string; blockers: string[] }> {
  const b64 = proofPngDataUrl.split(",")[1] ?? "";
  const promptText = `Review this HoloDisc pre-burn optical proof pack for "${doc.title}" (${doc.format}, ${doc.renderStyle}).
Telemetry: Dark Field ${audit.darkFieldPct.toFixed(1)}%, Depth Span ${audit.depthSpanMm.toFixed(1)} mm, Contrast ${audit.contrastScore.toFixed(1)}/10, Automated Verdict ${audit.verdict}.
Return STRICT JSON only: {"score": 8.4, "verdict": "GO"|"CONDITIONAL"|"NO-GO", "summary": "2 concise sentences on readability, symmetry, and stereo depth.", "blockers": ["short issue if any"]}`;

  let rawText = "";

  if (provider === "OpenAI") {
    const res = await fetch("https://api.openai.com/v1/chat/completions", {
      method: "POST",
      signal,
      headers: {
        Authorization: `Bearer ${apiKey}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        model: "gpt-4o-mini",
        temperature: 0.2,
        response_format: { type: "json_object" },
        messages: [
          {
            role: "user",
            content: [
              { type: "text", text: promptText },
              { type: "image_url", image_url: { url: proofPngDataUrl } },
            ],
          },
        ],
      }),
    });
    if (!res.ok) {
      const t = await res.text().catch(() => "");
      throw new Error(redactSecret(`OpenAI ${res.status}: ${t.slice(0, 140)}`, apiKey));
    }
    const json = (await res.json()) as { choices?: Array<{ message?: { content?: string } }> };
    rawText = json.choices?.[0]?.message?.content ?? "";
  } else if (provider === "Anthropic") {
    const res = await fetch("https://api.anthropic.com/v1/messages", {
      method: "POST",
      signal,
      headers: {
        "x-api-key": apiKey,
        "anthropic-version": "2023-06-01",
        "anthropic-dangerous-direct-browser-access": "true",
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        model: "claude-sonnet-4-5",
        max_tokens: 450,
        messages: [
          {
            role: "user",
            content: [
              {
                type: "image",
                source: { type: "base64", media_type: "image/png", data: b64 },
              },
              { type: "text", text: promptText },
            ],
          },
        ],
      }),
    });
    if (!res.ok) {
      const t = await res.text().catch(() => "");
      throw new Error(redactSecret(`Anthropic ${res.status}: ${t.slice(0, 140)}`, apiKey));
    }
    const json = (await res.json()) as { content?: Array<{ type?: string; text?: string }> };
    rawText = json.content?.find((c) => c.type === "text")?.text ?? "";
  } else {
    const url = `https://generativelanguage.googleapis.com/v1beta/models/gemini-3.5-flash-lite:generateContent?key=${encodeURIComponent(apiKey)}`;
    const res = await fetch(url, {
      method: "POST",
      signal,
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        contents: [
          {
            parts: [
              { text: promptText },
              { inline_data: { mime_type: "image/png", data: b64 } },
            ],
          },
        ],
        generationConfig: { responseMimeType: "application/json", temperature: 0.2 },
      }),
    });
    if (!res.ok) {
      const t = await res.text().catch(() => "");
      throw new Error(redactSecret(`Gemini ${res.status}: ${t.slice(0, 140)}`, apiKey));
    }
    const json = (await res.json()) as {
      candidates?: Array<{ content?: { parts?: Array<{ text?: string }> } }>;
    };
    rawText = json.candidates?.[0]?.content?.parts?.[0]?.text ?? "";
  }

  const match = rawText.match(/\{[\s\S]*\}/);
  if (!match) throw new Error("Unreadable JSON response from reviewer.");
  const parsed = JSON.parse(match[0]) as {
    score?: number;
    verdict?: string;
    summary?: string;
    blockers?: string[];
  };

  return {
    score: Math.max(0, Math.min(10, Number(parsed.score ?? audit.overallScore))),
    verdict: parsed.verdict || audit.verdict,
    summary: parsed.summary || "Optical review completed.",
    blockers: Array.isArray(parsed.blockers) ? parsed.blockers.map(String) : [],
  };
}

export function MultiAgentReviewModal({
  parallax,
  open,
  document: doc,
  field,
  onOpenSettings,
  onOpenDesigner,
  onClose,
}: MultiAgentReviewModalProps) {
  const stripCanvasRef = useRef<HTMLCanvasElement | null>(null);
  const anaglyphCanvasRef = useRef<HTMLCanvasElement | null>(null);
  const depthCanvasRef = useRef<HTMLCanvasElement | null>(null);
  const abortRef = useRef<AbortController | null>(null);

  const [verdicts, setVerdicts] = useState<AiReviewerVerdict[]>([]);
  const [aiBusy, setAiBusy] = useState(false);

  const audit = useMemo(() => computeOpticalAudit(field, doc, parallax), [field, doc, parallax]);

  useEffect(() => {
    if (!open) {
      abortRef.current?.abort();
      return;
    }
    if (stripCanvasRef.current) renderMultiAngleStrip(stripCanvasRef.current, field, doc);
    if (anaglyphCanvasRef.current) renderAnaglyphPanel(anaglyphCanvasRef.current, field, doc);
    if (depthCanvasRef.current) renderDepthSafeZonePanel(depthCanvasRef.current, field);
  }, [open, field, doc]);

  useEffect(() => {
    if (!open) return;
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.key === "Escape") onClose();
    };
    window.addEventListener("keydown", onKeyDown);
    return () => window.removeEventListener("keydown", onKeyDown);
  }, [open, onClose]);

  if (!open) return null;

  const storedKeys = loadStoredApiKeys();
  const councilPrefs = loadReviewCouncilPrefs();
  const configuredReviewers: Array<{ provider: "OpenAI" | "Anthropic" | "Gemini"; key: string }> = [];
  if (storedKeys.openai && councilPrefs.enabledProviders.openai) {
    configuredReviewers.push({ provider: "OpenAI", key: storedKeys.openai });
  }
  if (storedKeys.anthropic && councilPrefs.enabledProviders.anthropic) {
    configuredReviewers.push({ provider: "Anthropic", key: storedKeys.anthropic });
  }
  if (storedKeys.gemini && councilPrefs.enabledProviders.gemini) {
    configuredReviewers.push({ provider: "Gemini", key: storedKeys.gemini });
  }

  const handleDownloadProof = () => {
    if (!stripCanvasRef.current || !anaglyphCanvasRef.current || !depthCanvasRef.current) return;
    const dataUrl = composeProofPackPng(
      stripCanvasRef.current,
      anaglyphCanvasRef.current,
      depthCanvasRef.current,
      doc,
      audit,
    );
    if (!dataUrl) return;
    const link = document.createElement("a");
    const safeTitle = (doc.title || "holodisc").toLowerCase().replace(/[^a-z0-9]+/g, "-");
    link.download = `${safeTitle}-optical-proof.png`;
    link.href = dataUrl;
    link.click();
  };

  const handleRunAiCouncil = async () => {
    if (configuredReviewers.length === 0 || aiBusy) return;
    if (!stripCanvasRef.current || !anaglyphCanvasRef.current || !depthCanvasRef.current) return;

    const proofUrl = composeProofPackPng(
      stripCanvasRef.current,
      anaglyphCanvasRef.current,
      depthCanvasRef.current,
      doc,
      audit,
    );

    abortRef.current?.abort();
    const ctrl = new AbortController();
    abortRef.current = ctrl;
    setAiBusy(true);
    setVerdicts(
      configuredReviewers.map((r) => ({
        provider: r.provider,
        status: "running",
      })),
    );

    await Promise.all(
      configuredReviewers.map(async (r) => {
        try {
          const out = await runVisionReviewer(r.provider, r.key, proofUrl, doc, audit, ctrl.signal);
          setVerdicts((prev) =>
            prev.map((item) =>
              item.provider === r.provider
                ? {
                    provider: r.provider,
                    status: "done",
                    score: out.score,
                    verdict: out.verdict,
                    summary: out.summary,
                    blockers: out.blockers,
                  }
                : item,
            ),
          );
        } catch (err) {
          if ((err as Error).name === "AbortError") return;
          const msg = err instanceof Error ? err.message : "Reviewer failed.";
          setVerdicts((prev) =>
            prev.map((item) =>
              item.provider === r.provider ? { provider: r.provider, status: "error", error: msg } : item,
            ),
          );
        }
      }),
    );

    setAiBusy(false);
  };

  const verdictColor =
    audit.verdict === "GO"
      ? "var(--success)"
      : audit.verdict === "CONDITIONAL"
        ? "var(--warn)"
        : "var(--danger)";

  const toneColor = (tone: AuditTone) =>
    tone === "pass" ? "var(--success)" : tone === "warn" ? "var(--warn)" : "var(--danger)";

  return (
    <div
      className="modal-backdrop"
      role="dialog"
      aria-modal="true"
      aria-label="Pre-Burn Optical Review Pack"
      onMouseDown={(e) => {
        if (e.target === e.currentTarget) onClose();
      }}
    >
      <div
        className="modal-card"
        style={{
          width: "min(860px, 95vw)",
          maxHeight: "92vh",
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
            gap: 12,
            flexShrink: 0,
          }}
        >
          <div style={{ display: "flex", alignItems: "center", gap: 10 }}>
            <h2 style={{ margin: 0, fontSize: 15, fontWeight: 600 }}>Pre-Burn Optical Review</h2>
            <span
              style={{
                padding: "2px 8px",
                borderRadius: 999,
                fontSize: 11.5,
                fontWeight: 700,
                background: "var(--surface-subtle)",
                color: verdictColor,
                border: `1px solid ${verdictColor}`,
                fontVariantNumeric: "tabular-nums",
              }}
            >
              {audit.verdict} · {audit.overallScore.toFixed(1)} / 10
            </span>
          </div>

          <div style={{ display: "flex", alignItems: "center", gap: 8 }}>
            <button type="button" className="icon-btn" onClick={onClose} aria-label="Close">
              <IconClose />
            </button>
          </div>
        </div>

        {/* Scrollable Review Pack Body */}
        <div
          style={{
            padding: 16,
            display: "flex",
            flexDirection: "column",
            gap: 14,
            overflowY: "auto",
          }}
        >
          {parallax && (
            <Suspense fallback={null}><FullParallax doc={doc} /></Suspense>
          )}
          {/* Panel 1: Multi-Angle Optical Strip */}
          <div
            style={{
              padding: 12,
              borderRadius: 10,
              background: "var(--panel-2)",
              border: "1px solid var(--border)",
              display: "flex",
              flexDirection: "column",
              gap: 8,
            }}
          >
            <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center" }}>
              <strong style={{ fontSize: 12.5 }}>Multi-Angle Optical Strip</strong>
              <span style={{ fontSize: 11.5, color: "var(--muted)" }}>
                Viewing tilts −20°, −8°, +8°, +20°
              </span>
            </div>
            <canvas
              ref={stripCanvasRef}
              style={{
                width: "100%",
                height: "auto",
                borderRadius: 8,
                background: "#08090d",
                border: "1px solid var(--border)",
                display: "block",
              }}
            />
          </div>

          {/* Panels 2 & 3 Side-by-Side */}
          <div style={{ display: "grid", gridTemplateColumns: "1fr 1fr", gap: 12 }}>
            <div
              style={{
                padding: 12,
                borderRadius: 10,
                background: "var(--panel-2)",
                border: "1px solid var(--border)",
                display: "flex",
                flexDirection: "column",
                gap: 8,
              }}
            >
              <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center" }}>
                <strong style={{ fontSize: 12.5 }}>Red-Cyan Stereo L/R Anaglyph</strong>
                <span style={{ fontSize: 11, color: "var(--muted)" }}>Depth disparity</span>
              </div>
              <canvas
                ref={anaglyphCanvasRef}
                width={280}
                height={280}
                style={{
                  width: "100%",
                  maxWidth: 280,
                  margin: "0 auto",
                  borderRadius: 8,
                  background: "#08090d",
                  border: "1px solid var(--border)",
                  display: "block",
                }}
              />
            </div>

            <div
              style={{
                padding: 12,
                borderRadius: 10,
                background: "var(--panel-2)",
                border: "1px solid var(--border)",
                display: "flex",
                flexDirection: "column",
                gap: 8,
              }}
            >
              <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center" }}>
                <strong style={{ fontSize: 12.5 }}>Z-Depth &amp; Safe-Zone Map</strong>
                <span style={{ fontSize: 11, color: "var(--muted)" }}>24 mm hub · 58 mm rim</span>
              </div>
              <canvas
                ref={depthCanvasRef}
                width={280}
                height={280}
                style={{
                  width: "100%",
                  maxWidth: 280,
                  margin: "0 auto",
                  borderRadius: 8,
                  background: "#08090d",
                  border: "1px solid var(--border)",
                  display: "block",
                }}
              />
            </div>
          </div>

          {/* Automated Optical Audit Checklist */}
          <div
            style={{
              padding: 12,
              borderRadius: 10,
              background: "var(--panel-2)",
              border: "1px solid var(--border)",
              display: "flex",
              flexDirection: "column",
              gap: 8,
            }}
          >
            <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center" }}>
              <strong style={{ fontSize: 13 }}>Optical Audit Checklist</strong>
              {audit.suggestedFixPrompt && onOpenDesigner && (
                <button
                  type="button"
                  className="btn btn-compact"
                  onClick={() => onOpenDesigner(audit.suggestedFixPrompt!)}
                >
                  <IconSparkles size={12} className="accent-icon" />
                  <span>Fix in AI Designer</span>
                </button>
              )}
            </div>

            <div style={{ display: "flex", flexDirection: "column", gap: 6 }}>
              {audit.checks.map((check) => (
                <div
                  key={check.id}
                  style={{
                    display: "flex",
                    alignItems: "flex-start",
                    justifyContent: "space-between",
                    gap: 12,
                    padding: "8px 10px",
                    borderRadius: 8,
                    background: "var(--surface-input, var(--panel-2))",
                    border: "1px solid var(--border)",
                  }}
                >
                  <div style={{ display: "flex", flexDirection: "column", gap: 2 }}>
                    <div style={{ display: "flex", alignItems: "center", gap: 7 }}>
                      <span
                        style={{
                          width: 7,
                          height: 7,
                          borderRadius: "50%",
                          background: toneColor(check.tone),
                          flexShrink: 0,
                        }}
                      />
                      <span style={{ fontSize: 12.5, fontWeight: 600 }}>{check.label}</span>
                    </div>
                    <span style={{ fontSize: 11.5, color: "var(--muted)", paddingLeft: 14 }}>
                      {check.detail}
                    </span>
                  </div>
                  <strong
                    style={{
                      fontSize: 12,
                      color: toneColor(check.tone),
                      whiteSpace: "nowrap",
                      fontVariantNumeric: "tabular-nums",
                    }}
                  >
                    {check.value}
                  </strong>
                </div>
              ))}
            </div>
          </div>

          {/* Optional AI Vision Review Council */}
          <div
            style={{
              padding: 12,
              borderRadius: 10,
              background: "var(--panel-2)",
              border: "1px solid var(--border)",
              display: "flex",
              flexDirection: "column",
              gap: 10,
            }}
          >
            <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between", gap: 10 }}>
              <div style={{ display: "flex", flexDirection: "column", gap: 2 }}>
                <strong style={{ fontSize: 13 }}>AI Vision Council Critique</strong>
                <span style={{ fontSize: 11.5, color: "var(--muted)" }}>
                  {configuredReviewers.length > 0
                    ? `Ready with ${configuredReviewers.map((r) => r.provider).join(", ")}`
                    : "Optional — add an OpenAI, Anthropic, or Gemini key in Settings for vision critique."}
                </span>
              </div>

              {configuredReviewers.length > 0 ? (
                <button
                  type="button"
                  className="btn btn-primary btn-compact"
                  disabled={aiBusy}
                  onClick={() => void handleRunAiCouncil()}
                >
                  <IconSparkles size={12} />
                  <span>{aiBusy ? "Reviewing…" : "Run AI Review"}</span>
                </button>
              ) : (
                onOpenSettings && (
                  <button type="button" className="btn btn-compact" onClick={onOpenSettings}>
                    <IconSettings size={12} />
                    <span>Configure AI Keys</span>
                  </button>
                )
              )}
            </div>

            {verdicts.length > 0 && (
              <div style={{ display: "flex", flexDirection: "column", gap: 8 }}>
                {verdicts.map((v) => (
                  <div
                    key={v.provider}
                    style={{
                      padding: 10,
                      borderRadius: 8,
                      background: "var(--surface-input, var(--panel-2))",
                      border: "1px solid var(--border)",
                      display: "flex",
                      flexDirection: "column",
                      gap: 5,
                    }}
                  >
                    <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center" }}>
                      <strong style={{ fontSize: 12.5 }}>{v.provider}</strong>
                      <span style={{ fontSize: 12, color: "var(--muted)", fontVariantNumeric: "tabular-nums" }}>
                        {v.status === "running"
                          ? "Inspecting optical proof…"
                          : v.status === "error"
                            ? "Error"
                            : `${v.verdict} · ${(v.score ?? 0).toFixed(1)} / 10`}
                      </span>
                    </div>
                    {v.error && <span style={{ fontSize: 11.5, color: "var(--warn)" }}>{v.error}</span>}
                    {v.summary && <span style={{ fontSize: 12, lineHeight: 1.45 }}>{v.summary}</span>}
                    {v.blockers && v.blockers.length > 0 && (
                      <div style={{ display: "flex", flexDirection: "column", gap: 2 }}>
                        {v.blockers.map((b, i) => (
                          <span key={i} style={{ fontSize: 11.5, color: "var(--warn)" }}>
                            • {b}
                          </span>
                        ))}
                      </div>
                    )}
                  </div>
                ))}
              </div>
            )}
          </div>
        </div>

        {/* Footer */}
        <div
          style={{
            display: "flex",
            alignItems: "center",
            justifyContent: "flex-end",
            padding: "12px 16px",
            borderTop: "1px solid var(--border)",
            gap: 8,
            flexShrink: 0,
          }}
        >
          <button type="button" className="btn" onClick={handleDownloadProof}>
            Download Proof PNG
          </button>
          <button type="button" className="btn btn-primary" onClick={onClose}>
            Done
          </button>
        </div>
      </div>
    </div>
  );
}
