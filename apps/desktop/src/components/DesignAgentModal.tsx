import { useEffect, useRef, useState } from "react";
import { createCurvedTextLayer, createShapeLayer } from "../lib/studioEngine";
import {
  SHAPE_LABELS,
  SPECTRAL_TINT_LABELS,
  type RenderStyle,
  type ShapeId,
  type SpectralTint,
  type StudioDocument,
  type StudioLayer,
  type SymmetryMode,
} from "../lib/studioTypes";
import { IconArrowUp, IconClose, IconSettings, IconSparkles } from "./Icons";
import { loadReviewCouncilPrefs, loadStoredApiKeys, redactSecret } from "./SettingsModal";

export interface DesignAgentProposal {
  id: string;
  summary: string;
  sourceLabel: string;
  isOfflineFallback: boolean;
  title: string;
  renderStyle: RenderStyle;
  layers: StudioLayer[];
  highlights: string[];
}

export interface DesignAgentModalProps {
  open: boolean;
  document: StudioDocument;
  initialPrompt?: string;
  onApplyProposal: (patch: {
    title: string;
    renderStyle: RenderStyle;
    layers: StudioLayer[];
  }) => void;
  onOpenSettings?: () => void;
  onClose: () => void;
}

interface ChatTurn {
  id: string;
  role: "user" | "assistant";
  text: string;
  proposal?: DesignAgentProposal;
  error?: string;
}

type ProviderChoice = "auto" | "openai" | "anthropic" | "gemini";

interface RawAiBlueprint {
  summary?: string;
  title?: string;
  renderStyle?: RenderStyle;
  topText?: {
    text: string;
    fontFamily?: string;
    fontSizeMm?: number;
    spectralTint?: SpectralTint;
  } | null;
  bottomText?: {
    text: string;
    fontFamily?: string;
    fontSizeMm?: number;
    spectralTint?: SpectralTint;
  } | null;
  centerpiece?: {
    shapeId: ShapeId;
    name?: string;
    scale?: number;
    radiusMm?: number;
    angleDeg?: number;
    yaw3DDeg?: number;
    pitch3DDeg?: number;
    roll3DDeg?: number;
    zOffsetMm?: number;
    spectralTint?: SpectralTint;
    symmetryMode?: SymmetryMode;
    repeatCount?: number;
  } | null;
  accentLayer?: {
    shapeId: ShapeId;
    name?: string;
    scale?: number;
    radiusMm?: number;
    angleDeg?: number;
    spectralTint?: SpectralTint;
    symmetryMode?: SymmetryMode;
    repeatCount?: number;
  } | null;
}

const VALID_SHAPES: readonly ShapeId[] = [
  "star",
  "crystal",
  "torus",
  "heart",
  "crescent",
  "saturn",
  "cubeCrystal",
  "sealRing",
];

const VALID_TINTS: readonly SpectralTint[] = [
  "neutral",
  "warmGold",
  "crimson",
  "emerald",
  "electricBlue",
  "prismSolar",
  "prismNebula",
];

const VALID_SYMMETRY: readonly SymmetryMode[] = [
  "none",
  "mirrorX",
  "mirrorY",
  "quad",
  "radial",
  "kaleidoscope",
];

const VALID_STYLES: readonly RenderStyle[] = ["stereoParallax3D", "sculpted3D", "crispHologram"];

const QUICK_IDEAS: readonly string[] = [
  "Architectural Zen Disc",
  "Cyberpunk Vinyl Mixtape",
  "Botanical Relief Medallion",
  "Celestial Astrolabe 360°",
  "Minimalist Swiss Typography",
];

function sanitizeShape(v: unknown, fallback: ShapeId = "cubeCrystal"): ShapeId {
  return VALID_SHAPES.includes(v as ShapeId) ? (v as ShapeId) : fallback;
}

function sanitizeTint(v: unknown, fallback: SpectralTint = "neutral"): SpectralTint {
  return VALID_TINTS.includes(v as SpectralTint) ? (v as SpectralTint) : fallback;
}

function sanitizeSymmetry(v: unknown, fallback: SymmetryMode = "none"): SymmetryMode {
  return VALID_SYMMETRY.includes(v as SymmetryMode) ? (v as SymmetryMode) : fallback;
}

function sanitizeRenderStyle(v: unknown, fallback: RenderStyle = "stereoParallax3D"): RenderStyle {
  return VALID_STYLES.includes(v as RenderStyle) ? (v as RenderStyle) : fallback;
}

function clampNum(v: unknown, min: number, max: number, fallback: number): number {
  const n = Number(v);
  if (!Number.isFinite(n)) return fallback;
  return Math.max(min, Math.min(max, n));
}

function compileBlueprintToProposal(
  raw: RawAiBlueprint,
  sourceLabel: string,
  isOfflineFallback: boolean,
): DesignAgentProposal {
  const title = (raw.title || "HOLODISC STUDIO").trim().slice(0, 48);
  const renderStyle = sanitizeRenderStyle(raw.renderStyle, "stereoParallax3D");
  const layers: StudioLayer[] = [];
  const highlights: string[] = [];

  highlights.push(
    renderStyle === "stereoParallax3D"
      ? "Stereo Parallax 3D"
      : renderStyle === "sculpted3D"
        ? "Sculpted 3D"
        : "Crisp Hologram",
  );

  if (raw.topText?.text?.trim()) {
    const tint = sanitizeTint(raw.topText.spectralTint, "neutral");
    const txt = raw.topText.text.trim().slice(0, 38);
    layers.push(
      createCurvedTextLayer(txt, {
        radiusMm: 51.0,
        angleDeg: 90,
        spectralTint: tint,
        zOffsetMm: 0.4,
        text: {
          text: txt,
          fontFamily: raw.topText.fontFamily || "Segoe UI",
          fontStyle: "700",
          fontSizeMm: clampNum(raw.topText.fontSizeMm, 3.2, 6.5, 4.8),
          trackingEm: 0.16,
          extrusionDepthMm: 0.45,
          bevelMm: 0.06,
          flipForBottomArc: false,
        },
      }),
    );
    highlights.push(`Top Arc: "${txt}"`);
  }

  if (raw.bottomText?.text?.trim()) {
    const tint = sanitizeTint(raw.bottomText.spectralTint, "warmGold");
    const txt = raw.bottomText.text.trim().slice(0, 38);
    layers.push(
      createCurvedTextLayer(txt, {
        radiusMm: 51.2,
        angleDeg: 270,
        spectralTint: tint,
        zOffsetMm: 0.2,
        text: {
          text: txt,
          fontFamily: raw.bottomText.fontFamily || "Segoe UI",
          fontStyle: "600",
          fontSizeMm: clampNum(raw.bottomText.fontSizeMm, 3.0, 5.8, 4.0),
          trackingEm: 0.18,
          extrusionDepthMm: 0.4,
          bevelMm: 0.05,
          flipForBottomArc: true,
        },
      }),
    );
    highlights.push(`Bottom Arc: "${txt}"`);
  }

  if (raw.centerpiece) {
    const shapeId = sanitizeShape(raw.centerpiece.shapeId, "cubeCrystal");
    const tint = sanitizeTint(raw.centerpiece.spectralTint, "neutral");
    const sym = sanitizeSymmetry(raw.centerpiece.symmetryMode, "none");
    const repeat = Math.round(clampNum(raw.centerpiece.repeatCount, 1, 12, sym === "radial" ? 6 : 1));
    layers.push(
      createShapeLayer(shapeId, {
        name: raw.centerpiece.name || SHAPE_LABELS[shapeId],
        radiusMm: clampNum(raw.centerpiece.radiusMm, 30, 48, 40.5),
        angleDeg: clampNum(raw.centerpiece.angleDeg, 0, 360, 90),
        scale: clampNum(raw.centerpiece.scale, 5, 16, 10.5),
        yaw3DDeg: clampNum(raw.centerpiece.yaw3DDeg, -180, 180, 24),
        pitch3DDeg: clampNum(raw.centerpiece.pitch3DDeg, -180, 180, 18),
        roll3DDeg: clampNum(raw.centerpiece.roll3DDeg, -180, 180, 0),
        zOffsetMm: clampNum(raw.centerpiece.zOffsetMm, -8, 8, -2.5),
        spectralTint: tint,
        symmetryMode: sym,
        repeatCount: repeat,
      }),
    );
    highlights.push(
      `${SHAPE_LABELS[shapeId]} · ${SPECTRAL_TINT_LABELS[tint]}${sym !== "none" ? ` · ${sym}` : ""}`,
    );
  }

  if (raw.accentLayer) {
    const shapeId = sanitizeShape(raw.accentLayer.shapeId, "sealRing");
    const tint = sanitizeTint(raw.accentLayer.spectralTint, "electricBlue");
    const sym = sanitizeSymmetry(raw.accentLayer.symmetryMode, "none");
    const repeat = Math.round(clampNum(raw.accentLayer.repeatCount, 1, 12, sym === "radial" ? 6 : 1));
    layers.push(
      createShapeLayer(shapeId, {
        name: raw.accentLayer.name || SHAPE_LABELS[shapeId],
        radiusMm: clampNum(raw.accentLayer.radiusMm, 28, 48, 36),
        angleDeg: clampNum(raw.accentLayer.angleDeg, 0, 360, 270),
        scale: clampNum(raw.accentLayer.scale, 4, 14, 7.2),
        spectralTint: tint,
        symmetryMode: sym,
        repeatCount: repeat,
      }),
    );
    highlights.push(`Accent: ${SHAPE_LABELS[shapeId]}`);
  }

  if (layers.length === 0) {
    layers.push(createShapeLayer("cubeCrystal", { radiusMm: 40.5, angleDeg: 90, scale: 10.5 }));
  }

  return {
    id: `prop-${Date.now().toString(36)}`,
    summary: raw.summary?.trim() || "Configured optical layout balanced for high dark-field contrast.",
    sourceLabel,
    isOfflineFallback,
    title,
    renderStyle,
    layers,
    highlights,
  };
}

/** Deterministic offline blueprint generator when no cloud API key is configured. */
function buildOfflineBlueprint(promptText: string): DesignAgentProposal {
  const q = promptText.toLowerCase();

  if (q.includes("zen") || q.includes("architectural") || q.includes("minimal")) {
    return compileBlueprintToProposal(
      {
        summary:
          "Paired a sculpted open-frame Cube & Crystal centerpiece with serene neutral silver optics and restrained Swiss-spaced top/bottom arcs, keeping >75% dark polycarbonate field for razor-sharp glint contrast.",
        title: "ZEN ARCHITECTURAL",
        renderStyle: "stereoParallax3D",
        topText: { text: "STILLNESS · FORM", fontFamily: "Helvetica Neue", fontSizeMm: 4.4, spectralTint: "neutral" },
        bottomText: { text: "EDITION 01 · 2026", fontFamily: "Helvetica Neue", fontSizeMm: 3.4, spectralTint: "neutral" },
        centerpiece: {
          shapeId: "cubeCrystal",
          name: "Monolith Cube & Crystal",
          radiusMm: 40.5,
          angleDeg: 90,
          scale: 10.8,
          yaw3DDeg: 32,
          pitch3DDeg: 22,
          roll3DDeg: 0,
          zOffsetMm: -3.5,
          spectralTint: "neutral",
          symmetryMode: "none",
        },
        accentLayer: {
          shapeId: "sealRing",
          name: "Zen Seal Ring",
          radiusMm: 39.5,
          angleDeg: 270,
          scale: 8.6,
          spectralTint: "warmGold",
          symmetryMode: "none",
        },
      },
      "Offline Blueprint",
      true,
    );
  }

  if (q.includes("cyberpunk") || q.includes("vinyl") || q.includes("mixtape") || q.includes("neon")) {
    return compileBlueprintToProposal(
      {
        summary:
          "Dialed in a high-energy Cyberpunk Mixtape layout with Prism Nebula radial crystals around the turntable band, electric-blue top lettering, and crimson track marker typography.",
        title: "NEON MIXTAPE VOL. 1",
        renderStyle: "sculpted3D",
        topText: { text: "NIGHT DRIVE · MIXTAPE", fontFamily: "Impact", fontSizeMm: 5.0, spectralTint: "electricBlue" },
        bottomText: { text: "SIDE A · OPTICAL MASTER", fontFamily: "Consolas", fontSizeMm: 3.6, spectralTint: "crimson" },
        centerpiece: {
          shapeId: "torus",
          name: "Cyber Torus Core",
          radiusMm: 40.0,
          angleDeg: 90,
          scale: 11.0,
          yaw3DDeg: 26,
          pitch3DDeg: 34,
          roll3DDeg: 12,
          zOffsetMm: -2.0,
          spectralTint: "prismNebula",
          symmetryMode: "mirrorY",
        },
        accentLayer: {
          shapeId: "crystal",
          name: "6× Synth Shards",
          radiusMm: 41.0,
          angleDeg: 30,
          scale: 5.8,
          spectralTint: "electricBlue",
          symmetryMode: "radial",
          repeatCount: 6,
        },
      },
      "Offline Blueprint",
      true,
    );
  }

  if (q.includes("botanical") || q.includes("medallion") || q.includes("flora") || q.includes("emerald")) {
    return compileBlueprintToProposal(
      {
        summary:
          "Arranged a 6-fold emerald & warm-gold botanical medallion using kaleidoscope crystal symmetry ringed by classic serif inscription arcs.",
        title: "BOTANICAL MEDALLION",
        renderStyle: "sculpted3D",
        topText: { text: "HERBARIUM · SOLSTICE", fontFamily: "Georgia", fontSizeMm: 4.5, spectralTint: "warmGold" },
        bottomText: { text: "RELIEF ARCHIVE", fontFamily: "Georgia", fontSizeMm: 3.5, spectralTint: "emerald" },
        centerpiece: {
          shapeId: "crystal",
          name: "6× Botanical Petals",
          radiusMm: 40.0,
          angleDeg: 90,
          scale: 8.8,
          yaw3DDeg: 18,
          pitch3DDeg: 14,
          roll3DDeg: 0,
          zOffsetMm: -1.5,
          spectralTint: "emerald",
          symmetryMode: "kaleidoscope",
          repeatCount: 6,
        },
        accentLayer: {
          shapeId: "sealRing",
          name: "Medallion Wreath",
          radiusMm: 40.0,
          angleDeg: 270,
          scale: 7.4,
          spectralTint: "warmGold",
          symmetryMode: "none",
        },
      },
      "Offline Blueprint",
      true,
    );
  }

  if (q.includes("celestial") || q.includes("astrolabe") || q.includes("saturn") || q.includes("moon") || q.includes("360")) {
    return compileBlueprintToProposal(
      {
        summary:
          "Built a 360° Celestial Astrolabe pairing Saturn in the 12:00 binocular window with a crescent counterweight and radial prism-solar star markers.",
        title: "CELESTIAL ASTROLABE",
        renderStyle: "stereoParallax3D",
        topText: { text: "CELESTIAL · ASTROLABE", fontFamily: "Georgia", fontSizeMm: 4.6, spectralTint: "warmGold" },
        bottomText: { text: "360° ORBITAL OPTICS", fontFamily: "Consolas", fontSizeMm: 3.5, spectralTint: "prismSolar" },
        centerpiece: {
          shapeId: "saturn",
          name: "Orbital Saturn",
          radiusMm: 40.5,
          angleDeg: 90,
          scale: 11.2,
          yaw3DDeg: 22,
          pitch3DDeg: 18,
          roll3DDeg: -12,
          zOffsetMm: -3.0,
          spectralTint: "prismSolar",
          symmetryMode: "none",
        },
        accentLayer: {
          shapeId: "crescent",
          name: "Lunar Crescent",
          radiusMm: 40.0,
          angleDeg: 270,
          scale: 9.0,
          spectralTint: "neutral",
          symmetryMode: "none",
        },
      },
      "Offline Blueprint",
      true,
    );
  }

  if (q.includes("swiss") || q.includes("typography") || q.includes("type")) {
    return compileBlueprintToProposal(
      {
        summary:
          "Composed a Crisp Hologram Swiss typographic master with high-tracking geometric lettering on both opposing arcs and a clean precision seal ring.",
        title: "SWISS EDITION 01",
        renderStyle: "crispHologram",
        topText: { text: "HOLODISC · SWISS 01", fontFamily: "Helvetica Neue", fontSizeMm: 5.2, spectralTint: "neutral" },
        bottomText: { text: "ZÜRICH · 120MM OPTICAL", fontFamily: "Consolas", fontSizeMm: 3.6, spectralTint: "crimson" },
        centerpiece: {
          shapeId: "sealRing",
          name: "Precision Ring",
          radiusMm: 39.5,
          angleDeg: 90,
          scale: 9.8,
          yaw3DDeg: 0,
          pitch3DDeg: 0,
          roll3DDeg: 0,
          zOffsetMm: 0,
          spectralTint: "neutral",
          symmetryMode: "mirrorY",
        },
      },
      "Offline Blueprint",
      true,
    );
  }

  // Generic keyword-driven offline blueprint
  const inferredShape: ShapeId = q.includes("heart") || q.includes("love")
    ? "heart"
    : q.includes("star")
      ? "star"
      : q.includes("ring") || q.includes("seal")
        ? "sealRing"
        : q.includes("torus") || q.includes("donut")
          ? "torus"
          : q.includes("moon") || q.includes("crescent")
            ? "crescent"
            : q.includes("planet") || q.includes("space")
              ? "saturn"
              : "crystal";

  const inferredTint: SpectralTint = q.includes("gold") || q.includes("warm")
    ? "warmGold"
    : q.includes("red") || q.includes("crimson")
      ? "crimson"
      : q.includes("green") || q.includes("emerald")
        ? "emerald"
        : q.includes("blue") || q.includes("ice")
          ? "electricBlue"
          : q.includes("nebula") || q.includes("purple")
            ? "prismNebula"
            : q.includes("solar") || q.includes("rainbow")
              ? "prismSolar"
              : "neutral";

  const shortHeading =
    promptText
      .trim()
      .toUpperCase()
      .replace(/[^A-Z0-9 ·-]/g, "")
      .slice(0, 24) || "HOLODISC CUSTOM";

  return compileBlueprintToProposal(
    {
      summary: `Generated an offline optical blueprint for "${promptText.trim()}" using a ${SHAPE_LABELS[inferredShape]} centerpiece in ${SPECTRAL_TINT_LABELS[inferredTint]} with balanced dark-field headroom.`,
      title: shortHeading,
      renderStyle: "stereoParallax3D",
      topText: { text: shortHeading, fontFamily: "Segoe UI", fontSizeMm: 4.8, spectralTint: inferredTint },
      bottomText: { text: "HOLODISC · 2026", fontFamily: "Segoe UI", fontSizeMm: 3.6, spectralTint: "neutral" },
      centerpiece: {
        shapeId: inferredShape,
        name: SHAPE_LABELS[inferredShape],
        radiusMm: 40.5,
        angleDeg: 90,
        scale: 10.8,
        yaw3DDeg: 24,
        pitch3DDeg: 18,
        roll3DDeg: 0,
        zOffsetMm: -2.5,
        spectralTint: inferredTint,
        symmetryMode: q.includes("radial") ? "radial" : "none",
        repeatCount: q.includes("radial") ? 6 : 1,
      },
    },
    "Offline Blueprint",
    true,
  );
}

const SYSTEM_PROMPT = `You are HoloDisc AI Disc Designer for optical BD-R/DVD-R laser-diffraction holograms (disc active ring 24mm–58mm; keep >50% dark field for high contrast).
Return STRICT JSON only (no markdown fences) matching this schema:
{
  "summary": "1-2 concise sentences describing the optical composition",
  "title": "SHORT TITLE",
  "renderStyle": "stereoParallax3D" | "sculpted3D" | "crispHologram",
  "topText": { "text": "UPPER ARC", "fontFamily": "Segoe UI"|"Helvetica Neue"|"Georgia"|"Consolas"|"Impact", "fontSizeMm": 4.6, "spectralTint": "neutral"|"warmGold"|"crimson"|"emerald"|"electricBlue"|"prismSolar"|"prismNebula" } | null,
  "bottomText": { "text": "LOWER ARC", "fontFamily": "Segoe UI", "fontSizeMm": 3.8, "spectralTint": "warmGold" } | null,
  "centerpiece": { "shapeId": "star"|"crystal"|"torus"|"heart"|"crescent"|"saturn"|"cubeCrystal"|"sealRing", "name": "Layer Name", "scale": 10.5, "radiusMm": 40.5, "angleDeg": 90, "yaw3DDeg": 24, "pitch3DDeg": 18, "roll3DDeg": 0, "zOffsetMm": -2.5, "spectralTint": "neutral", "symmetryMode": "none"|"mirrorX"|"mirrorY"|"quad"|"radial"|"kaleidoscope", "repeatCount": 6 } | null,
  "accentLayer": { "shapeId": "sealRing", "name": "Accent", "scale": 7.5, "radiusMm": 39, "angleDeg": 270, "spectralTint": "warmGold", "symmetryMode": "none", "repeatCount": 1 } | null
}`;

async function requestAiBlueprint(
  provider: "openai" | "anthropic" | "gemini",
  apiKey: string,
  userPrompt: string,
  doc: StudioDocument,
  signal: AbortSignal,
): Promise<DesignAgentProposal> {
  const contextLine = `Current disc: title="${doc.title}", format=${doc.format}, renderStyle=${doc.renderStyle}, layers=${doc.layers.length}. User request: ${userPrompt}`;
  let rawText = "";

  if (provider === "openai") {
    const res = await fetch("https://api.openai.com/v1/chat/completions", {
      method: "POST",
      signal,
      headers: {
        Authorization: `Bearer ${apiKey}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        model: "gpt-4o-mini",
        temperature: 0.4,
        response_format: { type: "json_object" },
        messages: [
          { role: "system", content: SYSTEM_PROMPT },
          { role: "user", content: contextLine },
        ],
      }),
    });
    if (!res.ok) {
      const txt = await res.text().catch(() => "");
      throw new Error(redactSecret(`OpenAI returned ${res.status}: ${txt.slice(0, 160)}`, apiKey));
    }
    const json = (await res.json()) as {
      choices?: Array<{ message?: { content?: string } }>;
    };
    rawText = json.choices?.[0]?.message?.content ?? "";
  } else if (provider === "anthropic") {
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
        max_tokens: 900,
        system: SYSTEM_PROMPT,
        messages: [{ role: "user", content: contextLine }],
      }),
    });
    if (!res.ok) {
      const txt = await res.text().catch(() => "");
      throw new Error(redactSecret(`Anthropic returned ${res.status}: ${txt.slice(0, 160)}`, apiKey));
    }
    const json = (await res.json()) as {
      content?: Array<{ type?: string; text?: string }>;
    };
    rawText = json.content?.find((c) => c.type === "text")?.text ?? "";
  } else {
    const url = `https://generativelanguage.googleapis.com/v1beta/models/gemini-3.5-flash-lite:generateContent?key=${encodeURIComponent(apiKey)}`;
    const res = await fetch(url, {
      method: "POST",
      signal,
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        contents: [{ parts: [{ text: `${SYSTEM_PROMPT}\n\n${contextLine}` }] }],
        generationConfig: {
          responseMimeType: "application/json",
          temperature: 0.4,
        },
      }),
    });
    if (!res.ok) {
      const txt = await res.text().catch(() => "");
      throw new Error(redactSecret(`Gemini returned ${res.status}: ${txt.slice(0, 160)}`, apiKey));
    }
    const json = (await res.json()) as {
      candidates?: Array<{ content?: { parts?: Array<{ text?: string }> } }>;
    };
    rawText = json.candidates?.[0]?.content?.parts?.[0]?.text ?? "";
  }

  const match = rawText.match(/\{[\s\S]*\}/);
  if (!match) {
    throw new Error("AI response did not contain valid blueprint JSON.");
  }
  const parsed = JSON.parse(match[0]) as RawAiBlueprint;
  const label = provider === "openai" ? "OpenAI" : provider === "anthropic" ? "Anthropic" : "Gemini";
  return compileBlueprintToProposal(parsed, label, false);
}

export function DesignAgentModal({
  open,
  document: doc,
  initialPrompt,
  onApplyProposal,
  onOpenSettings,
  onClose,
}: DesignAgentModalProps) {
  const [prompt, setPrompt] = useState("");
  const [providerChoice, setProviderChoice] = useState<ProviderChoice>("auto");
  const [turns, setTurns] = useState<ChatTurn[]>([]);
  const [busy, setBusy] = useState(false);
  const [appliedId, setAppliedId] = useState<string | null>(null);
  const [keysSnapshot, setKeysSnapshot] = useState(() => loadStoredApiKeys());

  const abortRef = useRef<AbortController | null>(null);
  const listEndRef = useRef<HTMLDivElement | null>(null);

  useEffect(() => {
    if (open) {
      setKeysSnapshot(loadStoredApiKeys());
      setProviderChoice(loadReviewCouncilPrefs().preferredDesignerProvider);
      if (initialPrompt) setPrompt(initialPrompt);
    } else {
      abortRef.current?.abort();
    }
  }, [open, initialPrompt]);

  useEffect(() => {
    if (!open) return;
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.key === "Escape") onClose();
    };
    window.addEventListener("keydown", onKeyDown);
    return () => window.removeEventListener("keydown", onKeyDown);
  }, [open, onClose]);

  useEffect(() => {
    listEndRef.current?.scrollIntoView({ behavior: "smooth" });
  }, [turns, busy]);

  if (!open) return null;

  const resolveActiveProvider = (): { provider: "openai" | "anthropic" | "gemini"; key: string } | null => {
    if (providerChoice !== "auto") {
      const k = keysSnapshot[providerChoice];
      return k ? { provider: providerChoice, key: k } : null;
    }
    if (keysSnapshot.openai) return { provider: "openai", key: keysSnapshot.openai };
    if (keysSnapshot.anthropic) return { provider: "anthropic", key: keysSnapshot.anthropic };
    if (keysSnapshot.gemini) return { provider: "gemini", key: keysSnapshot.gemini };
    return null;
  };

  const activeProvider = resolveActiveProvider();

  const handleSend = async (overrideText?: string) => {
    const text = (overrideText ?? prompt).trim();
    if (!text || busy) return;
    if (!overrideText) setPrompt("");

    const userTurn: ChatTurn = {
      id: `u-${Date.now().toString(36)}`,
      role: "user",
      text,
    };
    setTurns((prev) => [...prev, userTurn]);
    setBusy(true);

    abortRef.current?.abort();
    const ctrl = new AbortController();
    abortRef.current = ctrl;

    try {
      let proposal: DesignAgentProposal;
      if (activeProvider) {
        proposal = await requestAiBlueprint(
          activeProvider.provider,
          activeProvider.key,
          text,
          doc,
          ctrl.signal,
        );
      } else {
        // Explicit deterministic offline fallback when no API key is configured
        proposal = buildOfflineBlueprint(text);
      }

      setTurns((prev) => [
        ...prev,
        {
          id: `a-${Date.now().toString(36)}`,
          role: "assistant",
          text: proposal.summary,
          proposal,
        },
      ]);
    } catch (err) {
      if ((err as Error).name !== "AbortError") {
        const msg = err instanceof Error ? err.message : "Could not generate design.";
        const fallback = buildOfflineBlueprint(text);
        setTurns((prev) => [
          ...prev,
          {
            id: `a-${Date.now().toString(36)}`,
            role: "assistant",
            text: fallback.summary,
            proposal: fallback,
            error: `${msg} Fell back to offline blueprint generator.`,
          },
        ]);
      }
    } finally {
      setBusy(false);
    }
  };

  const handleApply = (proposal: DesignAgentProposal) => {
    onApplyProposal({
      title: proposal.title,
      renderStyle: proposal.renderStyle,
      layers: proposal.layers,
    });
    setAppliedId(proposal.id);
  };

  return (
    <div
      className="modal-backdrop"
      role="dialog"
      aria-modal="true"
      aria-label="AI Disc Designer"
      onMouseDown={(e) => {
        if (e.target === e.currentTarget) onClose();
      }}
    >
      <div
        className="modal-card"
        style={{
          width: "min(640px, 94vw)",
          height: "min(620px, 88vh)",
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
            gap: 10,
            flexShrink: 0,
          }}
        >
          <div style={{ display: "flex", alignItems: "center", gap: 8 }}>
            <IconSparkles size={15} className="accent-icon" />
            <h2 style={{ margin: 0, fontSize: 15, fontWeight: 600 }}>AI Disc Designer</h2>
          </div>

          <div style={{ display: "flex", alignItems: "center", gap: 8 }}>
            <select
              aria-label="AI Provider"
              value={providerChoice}
              onChange={(e) => setProviderChoice(e.target.value as ProviderChoice)}
              style={{ width: 142, height: 28, fontSize: 12 }}
            >
              <option value="auto">
                {activeProvider ? `Auto (${activeProvider.provider})` : "Offline Blueprint"}
              </option>
              <option value="openai">OpenAI {keysSnapshot.openai ? "✓" : "(No key)"}</option>
              <option value="anthropic">Anthropic {keysSnapshot.anthropic ? "✓" : "(No key)"}</option>
              <option value="gemini">Gemini {keysSnapshot.gemini ? "✓" : "(No key)"}</option>
            </select>
            {onOpenSettings && (
              <button
                type="button"
                className="icon-btn"
                title="AI & API Keys Settings"
                aria-label="Open Settings"
                onClick={onOpenSettings}
              >
                <IconSettings size={14} />
              </button>
            )}
            <button type="button" className="icon-btn" onClick={onClose} aria-label="Close">
              <IconClose />
            </button>
          </div>
        </div>

        {/* Mode Banner when offline */}
        {!activeProvider && (
          <div
            style={{
              padding: "8px 16px",
              background: "rgba(56, 189, 248, 0.08)",
              borderBottom: "1px solid var(--border)",
              display: "flex",
              alignItems: "center",
              justifyContent: "space-between",
              gap: 10,
              fontSize: 12,
              color: "var(--muted)",
              flexShrink: 0,
            }}
          >
            <span>
              Offline Blueprint Mode active — add an OpenAI, Anthropic, or Gemini key for live AI
              design generation.
            </span>
            {onOpenSettings && (
              <button type="button" className="btn btn-compact" onClick={onOpenSettings}>
                Add API Key
              </button>
            )}
          </div>
        )}

        {/* Transcript Area */}
        <div
          style={{
            flex: 1,
            minHeight: 0,
            overflowY: "auto",
            padding: 16,
            display: "flex",
            flexDirection: "column",
            gap: 12,
          }}
        >
          {turns.length === 0 ? (
            <div
              style={{
                display: "flex",
                flexDirection: "column",
                gap: 14,
                padding: "10px 4px",
              }}
            >
              <div style={{ display: "flex", flexDirection: "column", gap: 4 }}>
                <strong style={{ fontSize: 14 }}>Describe the hologram disc you want to burn</strong>
                <span style={{ fontSize: 12.5, color: "var(--muted)", lineHeight: 1.45 }}>
                  Generates an optical layout with curved arc typography, a sculpted 3D centerpiece,
                  spectral tinting, and symmetry ready for 1-click application.
                </span>
              </div>

              <div style={{ display: "flex", flexWrap: "wrap", gap: 8 }}>
                {QUICK_IDEAS.map((idea) => (
                  <button
                    key={idea}
                    type="button"
                    className="btn"
                    style={{ height: 32 }}
                    onClick={() => void handleSend(idea)}
                  >
                    <IconSparkles size={12} className="accent-icon" />
                    <span>{idea}</span>
                  </button>
                ))}
              </div>
            </div>
          ) : (
            turns.map((turn) => (
              <div
                key={turn.id}
                style={{
                  alignSelf: turn.role === "user" ? "flex-end" : "stretch",
                  maxWidth: turn.role === "user" ? "82%" : "100%",
                  display: "flex",
                  flexDirection: "column",
                  gap: 8,
                }}
              >
                {turn.role === "user" ? (
                  <div
                    style={{
                      padding: "9px 12px",
                      borderRadius: 10,
                      background: "var(--selected-row)",
                      border: "1px solid rgba(56, 189, 248, 0.3)",
                      fontSize: 13,
                      lineHeight: 1.4,
                    }}
                  >
                    {turn.text}
                  </div>
                ) : (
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
                    {turn.error && <div className="notice notice-warn">{turn.error}</div>}
                    <p style={{ margin: 0, fontSize: 12.5, lineHeight: 1.5 }}>{turn.text}</p>

                    {turn.proposal && (
                      <div
                        style={{
                          padding: 10,
                          borderRadius: 8,
                          background: "var(--surface-input, var(--panel-2))",
                          border: "1px solid var(--border)",
                          display: "flex",
                          flexDirection: "column",
                          gap: 8,
                        }}
                      >
                        <div
                          style={{
                            display: "flex",
                            alignItems: "center",
                            justifyContent: "space-between",
                            gap: 8,
                          }}
                        >
                          <div style={{ display: "flex", alignItems: "center", gap: 8 }}>
                            <strong style={{ fontSize: 13 }}>{turn.proposal.title}</strong>
                            <span style={{ fontSize: 11, color: "var(--muted)" }}>
                              {turn.proposal.sourceLabel} · {turn.proposal.layers.length} layers
                            </span>
                          </div>
                          <button
                            type="button"
                            className={`btn btn-compact ${
                              appliedId === turn.proposal.id ? "" : "btn-primary"
                            }`}
                            onClick={() => handleApply(turn.proposal!)}
                          >
                            {appliedId === turn.proposal.id ? "Applied ✓" : "Apply to Disc"}
                          </button>
                        </div>

                        <div style={{ display: "flex", flexWrap: "wrap", gap: 6 }}>
                          {turn.proposal.highlights.map((item, i) => (
                            <span
                              key={i}
                              style={{
                                fontSize: 11,
                                color: "var(--text)",
                                background: "var(--panel-2)",
                                border: "1px solid var(--border)",
                                borderRadius: 6,
                                padding: "3px 7px",
                              }}
                            >
                              {item}
                            </span>
                          ))}
                        </div>
                      </div>
                    )}
                  </div>
                )}
              </div>
            ))
          )}

          {busy && (
            <div
              style={{
                padding: "10px 12px",
                borderRadius: 10,
                background: "var(--panel-2)",
                border: "1px solid var(--border)",
                fontSize: 12.5,
                color: "var(--muted)",
              }}
            >
              Composing optical disc layout…
            </div>
          )}
          <div ref={listEndRef} />
        </div>

        {/* Prompt Bar */}
        <div
          style={{
            padding: "12px 16px",
            borderTop: "1px solid var(--border)",
            display: "flex",
            flexDirection: "column",
            gap: 8,
            flexShrink: 0,
          }}
        >
          {turns.length > 0 && (
            <div style={{ display: "flex", gap: 6, overflowX: "auto", paddingBottom: 2 }}>
              {QUICK_IDEAS.slice(0, 3).map((idea) => (
                <button
                  key={idea}
                  type="button"
                  className="btn btn-compact"
                  disabled={busy}
                  onClick={() => void handleSend(idea)}
                >
                  {idea}
                </button>
              ))}
            </div>
          )}

          <div style={{ display: "flex", gap: 8 }}>
            <input
              type="text"
              className="text-input"
              disabled={busy}
              placeholder="Ask for a disc concept, typography change, symmetry, or spectral tint…"
              value={prompt}
              onChange={(e) => setPrompt(e.target.value)}
              onKeyDown={(e) => {
                if (e.key === "Enter" && !e.shiftKey) {
                  e.preventDefault();
                  void handleSend();
                }
              }}
              style={{ flex: 1, height: 34 }}
            />
            <button
              type="button"
              className="btn btn-primary"
              disabled={busy || !prompt.trim()}
              onClick={() => void handleSend()}
              style={{ height: 34, padding: "0 14px" }}
            >
              <IconArrowUp size={13} />
              <span>Design</span>
            </button>
          </div>
        </div>
      </div>
    </div>
  );
}
