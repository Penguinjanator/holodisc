import type { BdStock } from "@holodisc/optical/bdStock";
import { CD_EFFECT_DESCRIPTION } from "@holodisc/optical/cd";
import type { DiscFormat } from "@holodisc/optical/dvd";
import type { AnimationConfig, AnimationMode } from "./opticalParity";
import type { Mesh } from "@holodisc/optical/multiview";

export type ShapeId =
  | "star"
  | "crystal"
  | "torus"
  | "heart"
  | "crescent"
  | "saturn"
  | "cubeCrystal"
  | "sealRing"
  | "lightningBolt"
  | "tetrahedron"
  | "cube"
  | "octahedron"
  | "dodecahedron"
  | "icosahedron";

export type RenderStyle = "stereoParallax3D" | "sculpted3D" | "crispHologram";
export type MediaPreset = Exclude<BdStock, "standard"> | "sonyBD" | "dvdR47" | "cdR700";
export type StereoViewPreset = "continuousFullBand8" | "ultraBrightPair" | "balancedStereo4" | "narrowband532";
// The project format names the number of views. The Studio control names the light.
export function parseStereoViewPreset(value: unknown): StereoViewPreset | undefined {
  switch (value) {
    case "continuousFullBand8":
    case "ultraBrightPair":
    case "balancedStereo4":
    case "narrowband532": return value;
    case "narrowband8": return "narrowband532";
    default: return undefined;
  }
}

export function serializeStereoViewPreset(preset: StereoViewPreset) {
  return preset === "narrowband532" ? "narrowband8" : preset;
}

export type StereoProjectionMode = "uprightTopArc" | "sector6" | "tangential";
export type SpanOption = "lab" | "band" | "track" | "quickRing" | "halfDisc" | "full";
export type LayerKind = "model3D" | "curvedText3D" | "design2D";
export type FillMode = "ring" | "cover";
export type SymmetryMode = "none" | "mirrorX" | "mirrorY" | "quad" | "radial" | "kaleidoscope";
export type CameraAxisLock = "free" | "horizontalOnly" | "verticalOnly" | "locked";
export type StereoEyePreview = "left" | "center" | "right";
export type SpectralTint =
  | "neutral"
  | "warmGold"
  | "crimson"
  | "emerald"
  | "electricBlue"
  | "prismSolar"
  | "prismNebula"
  | "prismSpectrum"
  | "prismMotion";

export type ViewingConfigurationPreset =
  | "benchDefault"
  | "bdWideStereo"
  | "bdTurntable360"
  | "bdNearAxis360"
  | "dvdStereo";

export interface ViewingPresetSpec {
  id: ViewingConfigurationPreset;
  label: string;
  shortLabel: string;
  viewingGuide: string;
  showsBowtieGuide: boolean;
  darkWedgeHalfAngleDeg: number;
  lightAzimuthDeg: number;
  lightElevationDeg: number;
  tiltDeg: number;
  cameraPitchDeg: number;
}

export const VIEWING_PRESETS: readonly ViewingPresetSpec[] = [
  {
    id: "benchDefault",
    label: "3D Studio",
    shortLabel: "Studio",
    viewingGuide:
      "Hold a point flashlight at ~35° elevation, or close to your head/disc axis to widen the bright sweet spot, and tilt gently.",
    showsBowtieGuide: false,
    darkWedgeHalfAngleDeg: 0,
    lightAzimuthDeg: 225,
    lightElevationDeg: 35,
    tiltDeg: 0,
    cameraPitchDeg: 86,
  },
  {
    id: "bdWideStereo",
    label: "BD Wide Stereo (0.32 µm)",
    shortLabel: "BD Stereo",
    viewingGuide:
      "Place a point light to the right (3:00) at 28° elevation (~62° from normal) and view from directly overhead (0°). Illuminates the 12:00/6:00 bowtie across a 48° stereo sweep.",
    showsBowtieGuide: true,
    darkWedgeHalfAngleDeg: 30,
    lightAzimuthDeg: 0,
    lightElevationDeg: 28,
    tiltDeg: 0,
    cameraPitchDeg: 82,
  },
  {
    id: "bdTurntable360",
    label: "BD 360° Turntable (0.32 µm)",
    shortLabel: "BD 360°",
    viewingGuide:
      "Place a point light on the left (9:00) at 21° elevation and look from 6:00 at 34° elevation while spinning 360° (~73% continuous visibility).",
    showsBowtieGuide: false,
    darkWedgeHalfAngleDeg: 0,
    lightAzimuthDeg: 178,
    lightElevationDeg: 21,
    tiltDeg: 8,
    cameraPitchDeg: 42,
  },
  {
    id: "bdNearAxis360",
    label: "BD Near-Axis 360° (0.32 µm)",
    shortLabel: "Near-Axis",
    viewingGuide:
      "Hold a phone LED or overhead pin LED close to the disc's rotation axis (~12° from normal) to widen the bright sweet spot; spinning on a motorized turntable sweeps the visible window around the full 360° disc (binocular 3D stereo peaks at 12:00/6:00).",
    showsBowtieGuide: false,
    darkWedgeHalfAngleDeg: 0,
    lightAzimuthDeg: 0,
    lightElevationDeg: 78,
    tiltDeg: 0,
    cameraPitchDeg: 78,
  },
  {
    id: "dvdStereo",
    label: "DVD still (0.74 µm)",
    shortLabel: "DVD still",
    viewingGuide:
      "Place a point light to the right (3:00) at 59° elevation (~31° from normal) and view from overhead.",
    showsBowtieGuide: true,
    darkWedgeHalfAngleDeg: 24,
    lightAzimuthDeg: 0,
    lightElevationDeg: 59,
    tiltDeg: 0,
    cameraPitchDeg: 82,
  },
] as const;

export const SHAPE_LABELS: Record<ShapeId, string> = {
  star: "Star",
  crystal: "Crystal",
  torus: "Torus",
  heart: "Heart",
  crescent: "Crescent",
  saturn: "Saturn + Ring",
  cubeCrystal: "Cube & Crystal",
  sealRing: "Seal Ring",
  lightningBolt: "Lightning Bolt",
  tetrahedron: "Tetrahedron",
  cube: "Cube",
  octahedron: "Octahedron",
  dodecahedron: "Dodecahedron",
  icosahedron: "Icosahedron",
};

export const SPECTRAL_TINT_LABELS: Record<SpectralTint, string> = {
  neutral: "Silver (Neutral)",
  warmGold: "Warm Gold",
  crimson: "Crimson Red",
  emerald: "Emerald",
  electricBlue: "Electric Blue",
  prismSolar: "Prism Solar",
  prismNebula: "Prism Nebula",
  prismSpectrum: "Prism Spectrum",
  prismMotion: "Prism Motion",
};

export const FONT_FAMILIES = [
  "Segoe UI",
  "Inter",
  "Helvetica Neue",
  "Georgia",
  "Consolas",
  "Impact",
  // Linux desktop system fonts (GNOME / Ubuntu); other hosts fall back to Segoe UI / sans-serif.
  "Adwaita Sans",
  "Cantarell",
  "Ubuntu",
] as const;

export const FONT_WEIGHTS = [
  { label: "Light", value: "300" },
  { label: "Regular", value: "400" },
  { label: "Medium", value: "500" },
  { label: "Semibold", value: "600" },
  { label: "Bold", value: "700" },
  { label: "Heavy", value: "800" },
] as const;

export interface CurvedTextSpecPayload {
  text: string;
  fontFamily: string;
  fontStyle?: string;
  fontSizeMm: number;
  trackingEm: number;
  extrusionDepthMm: number;
  bevelMm?: number;
  arcSpanDeg?: number;
  flipForBottomArc: boolean;
}

export interface ProjectRelief {
  threshold: number;
  invert: boolean;
  reliefHeight: number;
  baseThickness: number;
  resolution: number;
  softness: number;
}

export interface StudioLayer {
  id: string;
  name: string;
  kind: LayerKind;
  isVisible: boolean;
  fillMode: FillMode;
  radiusMm: number;
  angleDeg: number;
  scale: number;
  rotationDeg: number;
  yaw3DDeg: number;
  pitch3DDeg: number;
  roll3DDeg: number;
  depthScale: number;
  zOffsetMm: number;
  curveAroundDisc: boolean;
  curveStrength: number;
  carrierPeriodUm: number;
  spectralTint: SpectralTint;
  /** 8-bit stereo view visibility mask (0xFF = all views, 0x03 = warm views 0–1, 0xC0 = cool views 6–7). */
  stereoViewMask?: number;
  groupId?: string;
  groupRepeatCount?: number;
  groupSpacing?: number;
  symmetryMode: SymmetryMode;
  repeatCount: number;
  symmetrySpacing: number;
  coverZoom: number;
  coverOffsetXMm: number;
  coverOffsetYMm: number;
  // Kind-specific payloads
  modelId?: ShapeId;
  customMesh?: Mesh & { normals?: Float32Array };
  objText?: string;
  text?: CurvedTextSpecPayload;
  imageDataUrl?: string;
  imageAlpha?: Uint8Array;
  imageLuma?: Uint8Array;
  imageWidth?: number;
  imageHeight?: number;
  imageThreshold?: number;
  imageReliefHeightMm?: number;
  imageInvert?: boolean;
  /** Preserve normalized Mac relief and its original Desktop height across an unedited round trip. */
  sourceRelief?: ProjectRelief;
  sourceHeightMm?: number;
  /** Imported image 3D conversion mode ("extrude3D" for logos/SVG silhouettes, "photoDepth" for photos). */
  image3DMode?: "extrude3D" | "photoDepth";
  extrudeThickness?: number;
  extrudeBevel?: number;
  cutoutDataUrl?: string;
  cutoutBackend?: "nativeAlpha" | "solidBackdrop" | "biRefNetLite";
}

export type TileRegistrationPlacement = "innerRing" | "outerRim" | "none";

export interface TileGridConfig {
  enabled: boolean;
  /** Number of horizontal discs (1..12). */
  cols: number;
  /** Number of vertical discs (1..12). */
  rows: number;
  /** Physical spacing between adjacent 120 mm disc outer edges in mm (0..30). */
  gapMm: number;
  /** Currently selected / active tile column (0-indexed). */
  activeCol: number;
  /** Currently selected / active tile row (0-indexed). */
  activeRow: number;
  /** Etch subtle 12:00 alignment tick + coordinate code (A1..L12) onto each disc. */
  registrationMarks: TileRegistrationPlacement;
  /** Compensate per-tile light azimuth/elevation toward a single overhead gallery spotlight. */
  spotlightConvergence: boolean;
  /** Distance from wall center to overhead gallery spotlight (mm). */
  spotlightDistanceMm: number;
  /** Height of gallery spotlight above wall center (mm). */
  spotlightElevationMm: number;
  /** Persisted burn checklist per tile label ("A1", "B4", ...): "burned" | "skipped". */
  tileStatus: Record<string, "burned" | "skipped">;
}

export interface StudioDocument {
  animation?: AnimationConfig;
  title: string;
  format: DiscFormat;
  mediaPreset: MediaPreset;
  renderStyle: RenderStyle;
  stereoViewPreset: StereoViewPreset;
  stereoProjection?: StereoProjectionMode;
  smartTrimOuterBlank?: boolean;
  twinOrders?: boolean;
  dvdGlare?: boolean;
  views: number;
  lightElevationDeg: number;
  lightAzimuthDeg: number;
  spiralShearTrimDeg: number;
  span: SpanOption;
  tileGrid?: TileGridConfig;
  layers: StudioLayer[];
}

export type TemplateId = "starter" | "stereo_showcase" | "rotating_3d" | "calibration" | "blank";

export interface TemplateMeta {
  id: TemplateId;
  title: string;
  summary: string;
}

export const STUDIO_TEMPLATES: readonly TemplateMeta[] = [
  {
    id: "starter",
    title: "Starter Disc",
    summary: "3D sculpted star with curved top-arc typography",
  },
  {
    id: "stereo_showcase",
    title: "3D Stereo Showcase",
    summary: "Cube & Crystal floating in the 12:00 binocular stereo window",
  },
  {
    id: "rotating_3d",
    title: "Rotating 3D Turntable",
    summary: "6-way radial 3D crystals arrayed around the full disc",
  },
  {
    id: "calibration",
    title: "Spiral Calibration",
    summary: "12 clock spokes and concentric rings for shear-trim alignment",
  },
  {
    id: "blank",
    title: "Blank Disc",
    summary: "Clean dark-field canvas ready for your own 3D models and text",
  },
];

export function viewingInstructionFor(doc: StudioDocument, mode: AnimationMode = "static3D"): string {
  if (doc.format === "cdr700") return CD_EFFECT_DESCRIPTION;
  if (doc.format === "dvdr") {
    return "Hold a single point LED ~30° off normal (or close to your head) and tilt gently; DVD-R shows a rainbow carrier shimmer behind the hologram.";
  }
  if (mode === "static3D" && doc.renderStyle === "stereoParallax3D") {
    switch (doc.stereoViewPreset) {
      case "continuousFullBand8":
        return "Hold the disc about 35 cm away and look straight at it. Put one small white LED about 55° to the left of your line of sight. Rotate the logo to the top of the disc. If edges look doubled, try moving the disc closer.";
      case "ultraBrightPair":
        return "Hold the disc about 35 cm away. Use one small white light about 40° to the left.";
      case "balancedStereo4":
        return "Use one white point light and tilt the disc slowly.";
      case "narrowband532":
        return "Use a 532 nm light and tilt the disc slowly.";
    }
  }
  return "Shine a single point light (phone LED held close to your head/disc axis) onto the data side and tilt slowly.";
}
