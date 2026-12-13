import { normalizeGroups, withoutGroup } from "./layerGroups";
/**
 * macOS-parity Multi-Turn AI Disc Designer (`DiscDesignAgentClient.swift` port).
 *
 * Supports all 14 macOS disc-design operations (`setProject`, `addCurvedText`, `addShape`,
 * `addCustomSVG`, `generateDepth3D`, `generatePrismLayers`, `generateMeshy3D`, `updateLayer`,
 * `duplicateLayer`, `mirrorLayer`, `reorderLayer`, `removeLayer`, `arrangeRing`, `applyTemplate`)
 * via Gemini or OpenAI/ChatGPT backends, with starter chips, follow-up chips, and optical
 * snapshot context matching macOS `DesignAgentView.swift`.
 */

import { lookupMacosTemplateByName, createCdCalibrationDocument } from "./opticalParity";
import { fitParallax } from "./parallax";
import {
  createCurvedTextLayer,
  createShapeLayer,
  nextLayerId,
  rasterizeImageDataUrl,
} from "./studioEngine";
import type {
  RenderStyle,
  ShapeId,
  SpanOption,
  SpectralTint,
  StereoViewPreset,
  StudioDocument,
  StudioLayer,
  SymmetryMode,
} from "./studioTypes";

export interface DesignAgentQuickAction {
  id: string;
  title: string;
  prompt: string;
}

export const DESIGN_AGENT_STARTER_ACTIONS: DesignAgentQuickAction[] = [
  {
    id: "vinyl",
    title: "Vinyl Edition",
    prompt:
      "Design a classic vinyl-style hologram disc with curved top and bottom rim titles, a scalloped seal ring centerpiece, and distinct spectral carrier periods.",
  },
  {
    id: "mandala",
    title: "Celestial Mandala",
    prompt:
      "Clear existing layers and build a 3-ring celestial mandala using stars, crescents, and crystals with radial and kaleidoscope symmetry across the 28–54 mm band.",
  },
  {
    id: "svg-crest",
    title: "SVG Crest",
    prompt:
      "Draw a bold custom inline SVG geometric emblem relief in the center band and frame it with curved top and bottom rim text.",
  },
  {
    id: "tilt-emblem",
    title: "Tilt Emblem",
    prompt:
      "Create an animated 4-frame tilt flipbook disc with a spinning lightning bolt centerpiece, an outer crystal border ring, and a bold title arc.",
  },
  {
    id: "arrange-ring",
    title: "Arrange Ring",
    prompt:
      "Arrange all current non-text layers evenly in a balanced ring at 41 mm radius so none overlap.",
  },
  {
    id: "sculpt-3d",
    title: "Sculpt 3D",
    prompt:
      "Create a sculpted centerpiece with depth relief or 3D generation and frame it with curved top and bottom rim text.",
  },
];

export const DESIGN_AGENT_FOLLOW_UP_ACTIONS: DesignAgentQuickAction[] = [
  {
    id: "balance",
    title: "Balance Ring",
    prompt: "Arrange the non-text layers cleanly in a balanced ring with generous breathing room.",
  },
  {
    id: "symmetry",
    title: "Add Symmetry",
    prompt: "Add radial or kaleidoscope symmetry to the accent shapes for a richer diffraction pattern.",
  },
  {
    id: "bottom-arc",
    title: "Bottom Arc",
    prompt: "Add a complementary curved bottom-arc subtitle at 48 mm radius.",
  },
  {
    id: "dual-state",
    title: "Dual-State Reveal",
    prompt:
      "Add a second hidden tilt-reveal accent layer masked to cool views (stereoViewMask 192) opposite a warm-view layer (stereoViewMask 3).",
  },
];

export interface DesignAgentDeferredRequest {
  kind: "depth3D" | "prismLayers" | "meshy3D";
  name: string;
  prompt: string;
  framing: "subject" | "discMandala";
  studioHologramFraming: boolean;
  reliefDepth: number;
  backgroundCutoff: number;
  placement: Partial<StudioLayer>;
}

export interface DesignAgentResponse {
  summary: string;
  operations: Array<Record<string, unknown>>;
}

export interface DesignAgentTurnMessage {
  id: string;
  role: "user" | "assistant";
  content: string;
  appliedCount?: number;
  deferredCount?: number;
  error?: string;
}

export const DESIGN_AGENT_SYSTEM_PROMPT = `You are HoloDisc's AI Disc Designer and optical hologram engineer. HoloDisc burns a 120 mm Blu-ray (BD-R) whose data band (r = 24.0..58.0 mm) is a physical diffractive 3D hologram.

Default new 3D artwork to continuousFullBand8, neutral tint, mask 255. Prefer solid geometry with visible side walls and overlapping depth planes. Keep logos flat-faced without decorative bevels. Leave depthScale unset for automatic fitting. Preserve explicit user choices.

Disc rules:
- Printable annulus: radiusMm 24.0..58.0 (keep >=25.5 mm from hub, <=56.5 mm from rim).
- Polar angleDeg: CCW from +X (90 = 12 o'clock top, 270 = 6 o'clock bottom, 0 = 3 o'clock right, 180 = 9 o'clock left).
- Best stereo sweet spots: 12:00 (90°) and 6:00 (270°). Keep dark negative space 45–80% for dramatic contrast.
- stereoViewMask: 255 (0xFF) = all views; 3 (0x03) = warm State A views 0-1; 192 (0xC0) = cool State B views 6-7.
- spectralTint: "neutral" | "warmGold" | "crimson" | "emerald" | "electricBlue" | "prismSolar" | "prismNebula" | "prismSpectrum" | "prismMotion".
- Symmetry modes: "none" | "mirrorX" | "mirrorY" | "quad" | "radial" | "kaleidoscope".

Reply with ONE JSON object ONLY (no Markdown fences, no prose):
{
  "summary": "1-2 concise sentences explaining what you designed or changed.",
  "operations": [ { "op": "<operation>", ... } ]
}

Supported operations:
1. setProject: title, renderStyle ("stereoParallax3D"|"sculpted3D"|"crispHologram"), stereoViewPreset ("continuousFullBand8"|"ultraBrightPair"|"balancedStereo4"|"narrowband8"), discSpan ("full"|"halfDisc"|"quickRing"), lightElevationDeg, lightAzimuthDeg, clearExisting (bool).
2. addCurvedText: name, text, arc ("top"|"bottom"), fontSizeMm, trackingEm, extrusionDepthMm, bevelMm, radiusMm, angleDeg, zOffsetMm, spectralTint, stereoViewMask, curveAroundDisc, curveStrength, symmetryMode, repeatCount.
3. addShape: name, shape ("star"|"heart"|"crescent"|"saturn"|"crystal"|"torus"|"lightningBolt"|"sealRing"|"cubeCrystal"|"tetrahedron"|"cube"|"octahedron"|"dodecahedron"|"icosahedron"), fillMode ("ring"|"cover"), coverZoom, radiusMm, angleDeg, scale, rotationDeg, yaw3DDeg, pitch3DDeg, roll3DDeg, depthScale, zOffsetMm, spectralTint, stereoViewMask, curveAroundDisc, curveStrength, symmetryMode, repeatCount.
4. addCustomSVG: name, svgMarkup (<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 256 256">...</svg>), reliefHeight, threshold, invert, fillMode, radiusMm, angleDeg, scale, zOffsetMm, spectralTint, stereoViewMask.
5. generateDepth3D: name, prompt, framing ("subject"|"discMandala"), studioHologramFraming, reliefDepth, backgroundCutoff, fillMode, radiusMm, angleDeg, scale, zOffsetMm, spectralTint, stereoViewMask.
6. generatePrismLayers: name, prompt, framing ("subject"|"discMandala"), studioHologramFraming, reliefDepth, backgroundCutoff.
7. generateMeshy3D: name, prompt, framing ("subject"|"discMandala"), fillMode, radiusMm, angleDeg, scale, zOffsetMm, spectralTint, stereoViewMask.
8. updateLayer: layerId or layerName, plus any fields to update.
9. duplicateLayer: layerId or layerName, optional name/angleDeg/radiusMm/zOffsetMm/spectralTint/stereoViewMask overrides.
10. mirrorLayer: layerId or layerName.
11. reorderLayer: layerId or layerName, position ("front"|"back"|"up"|"down") or index.
12. removeLayer: layerId or layerName.
13. arrangeRing: layerNames (optional), radiusMm, startAngleDeg, scale.
14. applyTemplate: template ("moonlitCat"|"cyberValkyrie"|"celestialDragon"|"twinKoi"|"animatedTiltEmblem"|"merkabaMandala"|"metatronCube"|"celestialMandala"|"rotating3DDepth").`;

function summarizeDocumentSnapshot(doc: StudioDocument): string {
  return JSON.stringify(
    {
      title: doc.title,
      format: doc.format,
      renderStyle: doc.renderStyle,
      stereoViewPreset: doc.stereoViewPreset,
      span: doc.span,
      lightElevationDeg: doc.lightElevationDeg,
      lightAzimuthDeg: doc.lightAzimuthDeg,
      layers: doc.layers.map((l) => ({
        id: l.id,
        name: l.name,
        kind: l.kind,
        isVisible: l.isVisible,
        fillMode: l.fillMode,
        radiusMm: l.radiusMm,
        angleDeg: l.angleDeg,
        scale: l.scale,
        zOffsetMm: l.zOffsetMm,
        depthScale: l.depthScale,
        spectralTint: l.spectralTint,
        stereoViewMask: l.stereoViewMask ?? 0xff,
        curveAroundDisc: l.curveAroundDisc,
        curveStrength: l.curveStrength,
        symmetryMode: l.symmetryMode,
        repeatCount: l.repeatCount,
        modelId: l.modelId,
        text: l.text?.text,
      })),
    },
    null,
    2,
  );
}

function extractJsonObject(raw: string): DesignAgentResponse {
  const trimmed = raw.trim().replace(/^```(?:json)?\s*/i, "").replace(/\s*```$/i, "").trim();
  const start = trimmed.indexOf("{");
  const end = trimmed.lastIndexOf("}");
  if (start < 0 || end <= start) {
    throw new Error("AI Disc Designer did not return a JSON object.");
  }
  const parsed = JSON.parse(trimmed.slice(start, end + 1)) as Partial<DesignAgentResponse>;
  return {
    summary: typeof parsed.summary === "string" && parsed.summary.trim() ? parsed.summary.trim() : "Updated disc design.",
    operations: Array.isArray(parsed.operations)
      ? parsed.operations.filter((o): o is Record<string, unknown> => Boolean(o && typeof o === "object"))
      : [],
  };
}

export async function runDiscDesignAgentTurn(params: {
  prompt: string;
  doc: StudioDocument;
  history: DesignAgentTurnMessage[];
  backend: "gemini" | "openai" | "anthropic";
  apiKey: string;
  capabilities: { depth3D: boolean; meshy3D: boolean };
}): Promise<DesignAgentResponse> {
  const { prompt, doc, history, backend, apiKey, capabilities } = params;
  const userPayload = `Current disc state (JSON):\n${summarizeDocumentSnapshot(doc)}\n\nAvailable async generators: depth3D=${capabilities.depth3D}, meshy3D=${capabilities.meshy3D}\n\nUser request:\n${prompt.trim()}`;

  if (backend === "gemini") {
    const recent = history.slice(-6).map((m) => ({
      role: m.role === "assistant" ? "model" : "user",
      parts: [{ text: m.content }],
    }));
    const endpoint = `https://generativelanguage.googleapis.com/v1beta/models/gemini-3.5-flash-lite:generateContent?key=${encodeURIComponent(apiKey.trim())}`;
    const res = await fetch(endpoint, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        system_instruction: { parts: [{ text: DESIGN_AGENT_SYSTEM_PROMPT }] },
        contents: [...recent, { role: "user", parts: [{ text: userPayload }] }],
        generationConfig: {
          temperature: 0.4,
          responseMimeType: "application/json",
        },
      }),
    });
    if (!res.ok) {
      const txt = await res.text().catch(() => "");
      throw new Error(`Gemini Designer HTTP ${res.status}: ${txt.slice(0, 200)}`);
    }
    const json = (await res.json()) as {
      candidates?: Array<{ content?: { parts?: Array<{ text?: string }> } }>;
    };
    const text = json.candidates?.[0]?.content?.parts?.map((p) => p.text ?? "").join("\n") ?? "";
    return extractJsonObject(text);
  }

  if (backend === "anthropic") {
    const messages = [
      ...history.slice(-6).map((m) => ({
        role: m.role === "assistant" ? "assistant" : "user",
        content: m.content,
      })),
      { role: "user", content: userPayload },
    ];
    const res = await fetch("https://api.anthropic.com/v1/messages", {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        "x-api-key": apiKey.trim(),
        "anthropic-version": "2023-06-01",
        "anthropic-dangerous-direct-browser-access": "true",
      },
      body: JSON.stringify({
        model: "claude-sonnet-4-5",
        max_tokens: 1800,
        temperature: 0.4,
        system: DESIGN_AGENT_SYSTEM_PROMPT,
        messages,
      }),
    });
    if (!res.ok) {
      const txt = await res.text().catch(() => "");
      throw new Error(`Anthropic Designer HTTP ${res.status}: ${txt.slice(0, 200)}`);
    }
    const json = (await res.json()) as {
      content?: Array<{ type?: string; text?: string }>;
    };
    const text = json.content?.find((c) => c.type === "text")?.text ?? "";
    return extractJsonObject(text);
  }

  // OpenAI / ChatGPT backend
  const messages = [
    { role: "system", content: DESIGN_AGENT_SYSTEM_PROMPT },
    ...history.slice(-6).map((m) => ({ role: m.role, content: m.content })),
    { role: "user", content: userPayload },
  ];
  const res = await fetch("https://api.openai.com/v1/chat/completions", {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      Authorization: `Bearer ${apiKey.trim()}`,
    },
    body: JSON.stringify({
      model: "gpt-4.1-mini",
      temperature: 0.4,
      response_format: { type: "json_object" },
      messages,
    }),
  });
  if (!res.ok) {
    const txt = await res.text().catch(() => "");
    throw new Error(`OpenAI Designer HTTP ${res.status}: ${txt.slice(0, 200)}`);
  }
  const json = (await res.json()) as {
    choices?: Array<{ message?: { content?: string } }>;
  };
  const text = json.choices?.[0]?.message?.content ?? "";
  return extractJsonObject(text);
}

const VALID_SHAPES = new Set<ShapeId>([
  "star",
  "crystal",
  "torus",
  "heart",
  "crescent",
  "saturn",
  "cubeCrystal",
  "sealRing",
  "lightningBolt",
  "tetrahedron",
  "cube",
  "octahedron",
  "dodecahedron",
  "icosahedron",
]);

const VALID_TINTS = new Set<SpectralTint>([
  "neutral",
  "warmGold",
  "crimson",
  "emerald",
  "electricBlue",
  "prismSolar",
  "prismNebula",
  "prismSpectrum",
  "prismMotion",
]);

const VALID_SYMMETRY = new Set<SymmetryMode>([
  "none",
  "mirrorX",
  "mirrorY",
  "quad",
  "radial",
  "kaleidoscope",
]);

function parseMask(v: unknown): number | undefined {
  if (typeof v === "number" && Number.isFinite(v)) return Math.max(0, Math.min(255, Math.round(v)));
  if (typeof v === "string") {
    const n = Number.parseInt(v.trim(), v.trim().startsWith("0x") ? 16 : 10);
    if (Number.isFinite(n)) return Math.max(0, Math.min(255, n));
  }
  return undefined;
}

function num(v: unknown): number | undefined {
  return typeof v === "number" && Number.isFinite(v) ? v : undefined;
}

function extractPlacementPatch(op: Record<string, unknown>): Partial<StudioLayer> {
  const patch: Partial<StudioLayer> = {};
  if (op.fillMode === "cover" || op.fillMode === "ring") patch.fillMode = op.fillMode;
  if (num(op.radiusMm) !== undefined) patch.radiusMm = Math.max(24, Math.min(58, num(op.radiusMm)!));
  if (num(op.angleDeg) !== undefined) patch.angleDeg = num(op.angleDeg)!;
  if (num(op.scale) !== undefined) patch.scale = Math.max(2, Math.min(48, num(op.scale)!));
  if (num(op.rotationDeg) !== undefined) patch.rotationDeg = num(op.rotationDeg)!;
  if (num(op.yaw3DDeg) !== undefined) patch.yaw3DDeg = num(op.yaw3DDeg)!;
  if (num(op.pitch3DDeg) !== undefined) patch.pitch3DDeg = num(op.pitch3DDeg)!;
  if (num(op.roll3DDeg) !== undefined) patch.roll3DDeg = num(op.roll3DDeg)!;
  if (num(op.depthScale) !== undefined) patch.depthScale = Math.max(0.05, Math.min(4.5, num(op.depthScale)!));
  if (num(op.zOffsetMm) !== undefined) patch.zOffsetMm = Math.max(-35, Math.min(25, num(op.zOffsetMm)!));
  if (typeof op.curveAroundDisc === "boolean") patch.curveAroundDisc = op.curveAroundDisc;
  if (num(op.curveStrength) !== undefined) patch.curveStrength = Math.max(0, Math.min(1, num(op.curveStrength)!));
  if (num(op.carrierPeriodUm) !== undefined) patch.carrierPeriodUm = Math.max(0.5, Math.min(1.4, num(op.carrierPeriodUm)!));
  if (typeof op.spectralTint === "string" && VALID_TINTS.has(op.spectralTint as SpectralTint)) {
    patch.spectralTint = op.spectralTint as SpectralTint;
  }
  const mask = parseMask(op.stereoViewMask);
  if (mask !== undefined) patch.stereoViewMask = mask;
  if (typeof op.symmetryMode === "string" && VALID_SYMMETRY.has(op.symmetryMode as SymmetryMode)) {
    patch.symmetryMode = op.symmetryMode as SymmetryMode;
  }
  if (num(op.repeatCount) !== undefined) patch.repeatCount = Math.max(1, Math.min(12, Math.round(num(op.repeatCount)!)));
  if (num(op.coverZoom) !== undefined) patch.coverZoom = Math.max(0.25, Math.min(2.5, num(op.coverZoom)!));
  if (num(op.coverOffsetXMm) !== undefined) patch.coverOffsetXMm = Math.max(-45, Math.min(45, num(op.coverOffsetXMm)!));
  if (num(op.coverOffsetYMm) !== undefined) patch.coverOffsetYMm = Math.max(-45, Math.min(45, num(op.coverOffsetYMm)!));
  if (typeof op.isVisible === "boolean") patch.isVisible = op.isVisible;
  if (typeof op.name === "string" && op.name.trim()) patch.name = op.name.trim();
  return patch;
}

function findLayerIndex(layers: StudioLayer[], op: Record<string, unknown>): number {
  if (typeof op.layerId === "string") {
    const idx = layers.findIndex((l) => l.id === op.layerId);
    if (idx >= 0) return idx;
  }
  if (typeof op.layerName === "string") {
    const target = op.layerName.trim().toLowerCase();
    const idx = layers.findIndex((l) => l.name.trim().toLowerCase() === target);
    if (idx >= 0) return idx;
  }
  return -1;
}

/**
 * Execute all 14 macOS AI Disc Designer operations against `currentDoc`.
 * Synchronous layer mutations are returned immediately in `nextDoc`; async AI asset requests
 * (`generateDepth3D`, `generatePrismLayers`, `generateMeshy3D`) are returned in `deferred`.
 */
export async function applyDesignAgentOperations(
  currentDoc: StudioDocument,
  operations: Array<Record<string, unknown>>,
): Promise<{
  nextDoc: StudioDocument;
  appliedCount: number;
  deferred: DesignAgentDeferredRequest[];
}> {
  let doc: StudioDocument = { ...currentDoc, layers: currentDoc.layers.map((l) => ({ ...l })) };
  let appliedCount = 0;
  const deferred: DesignAgentDeferredRequest[] = [];

  for (const op of operations) {
    const kind = String(op.op ?? "");
    if (!kind) continue;

    if (kind === "setProject") {
      if (typeof op.title === "string" && op.title.trim()) doc.title = op.title.trim();
      if (op.renderStyle === "stereoParallax3D" || op.renderStyle === "sculpted3D" || op.renderStyle === "crispHologram") {
        doc.renderStyle = op.renderStyle as RenderStyle;
      }
      if (
        op.stereoViewPreset === "continuousFullBand8" ||
        op.stereoViewPreset === "ultraBrightPair" ||
        op.stereoViewPreset === "balancedStereo4" ||
        op.stereoViewPreset === "narrowband8"
      ) {
        doc.stereoViewPreset = op.stereoViewPreset as StereoViewPreset;
      }
      if (op.discSpan === "full" || op.discSpan === "halfDisc" || op.discSpan === "quickRing") {
        doc.span = op.discSpan as SpanOption;
      }
      if (num(op.lightElevationDeg) !== undefined) {
        doc.lightElevationDeg = Math.max(5, Math.min(85, num(op.lightElevationDeg)!));
      }
      if (num(op.lightAzimuthDeg) !== undefined) {
        doc.lightAzimuthDeg = ((num(op.lightAzimuthDeg)! % 360) + 360) % 360;
      }
      if (op.clearExisting === true) {
        doc.layers = [];
      }
      appliedCount++;
    } else if (kind === "applyTemplate" && typeof op.template === "string") {
      const resolvedId = lookupMacosTemplateByName(op.template);
      if (resolvedId) {
        doc = resolvedId === "cdRWCalibrationSpoke" ? createCdCalibrationDocument()
          : (await import("./starterTemplates")).createDocumentFromMacosTemplate(resolvedId);
        appliedCount++;
      }
    } else if (kind === "addShape") {
      const rawShape = String(op.shape ?? "star") as ShapeId;
      const shape: ShapeId = VALID_SHAPES.has(rawShape) ? rawShape : "star";
      const patch = extractPlacementPatch(op);
      const layer = createShapeLayer(shape, patch);
      doc.layers.push(patch.depthScale === undefined ? fitParallax(doc, layer) : layer);
      appliedCount++;
    } else if (kind === "addCurvedText") {
      const textStr = String(op.text ?? "HOLODISC").slice(0, 80);
      const isBottom = op.arc === "bottom" || op.flipForBottomArc === true;
      const patch = extractPlacementPatch(op);
      doc.layers.push(
        createCurvedTextLayer(textStr, {
          radiusMm: isBottom ? 49.0 : 50.5,
          angleDeg: isBottom ? 270 : 90,
          ...patch,
          text: {
            text: textStr,
            fontFamily: typeof op.fontFamily === "string" ? op.fontFamily : "Segoe UI",
            fontStyle: typeof op.fontStyle === "string" ? op.fontStyle : "600",
            fontSizeMm: Math.max(2.5, Math.min(14, num(op.fontSizeMm) ?? 5.0)),
            trackingEm: Math.max(-0.1, Math.min(0.6, num(op.trackingEm) ?? 0.14)),
            extrusionDepthMm: Math.max(0.25, Math.min(4, num(op.extrusionDepthMm) ?? 1.0)),
            bevelMm: Math.max(0, Math.min(0.5, num(op.bevelMm) ?? 0.12)),
            flipForBottomArc: isBottom,
          },
        }),
      );
      appliedCount++;
    } else if (kind === "addCustomSVG" && typeof op.svgMarkup === "string") {
      const rawSvg = op.svgMarkup.trim();
      // Reject scripts or external refs for safety
      if (rawSvg.startsWith("<svg") && !/<script|javascript:|http:/i.test(rawSvg)) {
        const dataUrl = `data:image/svg+xml;base64,${btoa(unescape(encodeURIComponent(rawSvg)))}`;
        const patch = extractPlacementPatch(op);
        let rasterized: { width: number; height: number; luma: Uint8Array; alpha: Uint8Array } | null = null;
        if (typeof document !== "undefined") {
          try {
            rasterized = await rasterizeImageDataUrl(dataUrl, 256);
          } catch {
            rasterized = null;
          }
        }
        doc.layers.push({
          id: nextLayerId(),
          name: typeof op.name === "string" && op.name.trim() ? op.name.trim() : "SVG Emblem",
          kind: "design2D",
          isVisible: true,
          fillMode: "ring",
          radiusMm: 41,
          angleDeg: 90,
          scale: 12,
          rotationDeg: 0,
          yaw3DDeg: 0,
          pitch3DDeg: 0,
          roll3DDeg: 0,
          depthScale: 1,
          zOffsetMm: 0.4,
          curveAroundDisc: false,
          curveStrength: 0,
          carrierPeriodUm: 1.19,
          spectralTint: "neutral",
          stereoViewMask: 0xff,
          symmetryMode: "none",
          repeatCount: 1,
          symmetrySpacing: 1,
          coverZoom: 1,
          coverOffsetXMm: 0,
          coverOffsetYMm: 0,
          imageDataUrl: dataUrl,
          imageWidth: rasterized?.width,
          imageHeight: rasterized?.height,
          imageLuma: rasterized?.luma,
          imageAlpha: rasterized?.alpha,
          imageThreshold: num(op.threshold) ?? 0.2,
          imageReliefHeightMm: num(op.reliefHeight) ?? 1.2,
          imageInvert: op.invert === true,
          ...patch,
        });
        appliedCount++;
      }
    } else if (kind === "updateLayer") {
      const idx = findLayerIndex(doc.layers, op);
      if (idx >= 0) {
        const patch = extractPlacementPatch(op);
        const existing = doc.layers[idx];
        const nextText =
          existing.text &&
          (typeof op.text === "string" || num(op.fontSizeMm) !== undefined || num(op.trackingEm) !== undefined)
            ? {
                ...existing.text,
                ...(typeof op.text === "string" ? { text: op.text.slice(0, 80) } : {}),
                ...(num(op.fontSizeMm) !== undefined ? { fontSizeMm: num(op.fontSizeMm)! } : {}),
                ...(num(op.trackingEm) !== undefined ? { trackingEm: num(op.trackingEm)! } : {}),
                ...(num(op.extrusionDepthMm) !== undefined ? { extrusionDepthMm: num(op.extrusionDepthMm)! } : {}),
              }
            : existing.text;
        doc.layers[idx] = { ...existing, ...patch, text: nextText };
        appliedCount++;
      }
    } else if (kind === "duplicateLayer") {
      const idx = findLayerIndex(doc.layers, op);
      if (idx >= 0) {
        const patch = extractPlacementPatch(op);
        const copy: StudioLayer = {
          ...withoutGroup(doc.layers[idx]),
          ...patch,
          id: nextLayerId(),
          name: typeof op.name === "string" && op.name.trim() ? op.name.trim() : `${doc.layers[idx].name} Copy`,
        };
        doc.layers.push(copy);
        appliedCount++;
      }
    } else if (kind === "mirrorLayer") {
      const idx = findLayerIndex(doc.layers, op);
      if (idx >= 0) {
        const l = doc.layers[idx];
        doc.layers[idx] = {
          ...l,
          angleDeg: ((180 - l.angleDeg) % 360 + 360) % 360,
          coverOffsetXMm: -l.coverOffsetXMm,
        };
        appliedCount++;
      }
    } else if (kind === "reorderLayer") {
      const idx = findLayerIndex(doc.layers, op);
      if (idx >= 0 && doc.layers.length > 1) {
        const [item] = doc.layers.splice(idx, 1);
        const pos = String(op.position ?? "");
        if (pos === "front") doc.layers.push(item);
        else if (pos === "back") doc.layers.unshift(item);
        else if (pos === "up") doc.layers.splice(Math.min(doc.layers.length, idx + 1), 0, item);
        else if (pos === "down") doc.layers.splice(Math.max(0, idx - 1), 0, item);
        else if (num(op.index) !== undefined) {
          doc.layers.splice(Math.max(0, Math.min(doc.layers.length, Math.round(num(op.index)!))), 0, item);
        } else {
          doc.layers.splice(idx, 0, item);
        }
        appliedCount++;
      }
    } else if (kind === "removeLayer") {
      const idx = findLayerIndex(doc.layers, op);
      if (idx >= 0) {
        doc.layers.splice(idx, 1);
        appliedCount++;
      }
    } else if (kind === "arrangeRing") {
      const rMm = Math.max(26, Math.min(54, num(op.radiusMm) ?? 41));
      const startDeg = num(op.startAngleDeg) ?? 90;
      const targetScale = num(op.scale);
      const filterNames = Array.isArray(op.layerNames)
        ? new Set(op.layerNames.map((n) => String(n).toLowerCase()))
        : null;
      const targets = doc.layers
        .map((l, i) => ({ l, i }))
        .filter(({ l }) =>
          filterNames
            ? filterNames.has(l.name.toLowerCase())
            : l.kind !== "curvedText3D" && l.fillMode !== "cover",
        );
      if (targets.length > 0) {
        const step = 360 / targets.length;
        targets.forEach(({ i }, k) => {
          doc.layers[i] = {
            ...doc.layers[i],
            fillMode: "ring",
            radiusMm: rMm,
            angleDeg: (startDeg + k * step) % 360,
            ...(targetScale !== undefined ? { scale: Math.max(2, Math.min(24, targetScale)) } : {}),
          };
        });
        appliedCount++;
      }
    } else if (kind === "generateDepth3D" || kind === "generatePrismLayers" || kind === "generateMeshy3D") {
      const reqKind =
        kind === "generateDepth3D"
          ? "depth3D"
          : kind === "generatePrismLayers"
            ? "prismLayers"
            : "meshy3D";
      deferred.push({
        kind: reqKind,
        name: typeof op.name === "string" && op.name.trim() ? op.name.trim() : "AI Sculpt",
        prompt: String(op.prompt ?? ""),
        framing: op.framing === "discMandala" ? "discMandala" : "subject",
        studioHologramFraming: op.studioHologramFraming !== false,
        reliefDepth: num(op.reliefDepth) ?? 0.45,
        backgroundCutoff: num(op.backgroundCutoff) ?? 0.18,
        placement: extractPlacementPatch(op),
      });
    }
  }

  doc.layers = normalizeGroups(doc.layers);
  // Auto-switch to 360° Radial stereo projection when AI operations introduce a 3+ radial or kaleidoscope 3D array
  if (
    (doc.stereoProjection ?? "uprightTopArc") === "uprightTopArc" &&
    doc.layers.some(
      (l) =>
        l.isVisible &&
        l.kind !== "curvedText3D" &&
        l.fillMode !== "cover" &&
        (l.symmetryMode === "kaleidoscope" ||
          (l.symmetryMode === "radial" && (l.repeatCount ?? 1) >= 3)),
    )
  ) {
    doc.stereoProjection = "tangential";
  }

  return { nextDoc: doc, appliedCount, deferred };
}
