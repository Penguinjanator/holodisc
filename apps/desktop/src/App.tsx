import { canGroup, duplicateMembers, groupEligible, groupFields, normalizeGroups, setGroup, withoutGroup } from "./lib/layerGroups";
import { documentHistory, newHistory } from "./lib/documentHistory";
import { isTextEntry } from "./lib/textEntry";
import { NightlyBadge } from "./components/NightlyBadge";
import { fitParallax, focusFrontFace } from "./lib/parallax";
import { fullCoverageLabel } from "./lib/burnCoverage";
import { driveForFormat } from "./lib/virtualDrive";
import { CD_EFFECT_DESCRIPTION, CD_EFFECT_LABEL } from "@holodisc/optical/cd";
import { useCallback, useEffect, useLayoutEffect, useMemo, useReducer, useRef, useState } from "react";
import type { DiscFormat } from "@holodisc/optical/dvd";
import {
  FULL_DISC_CLUSTERS,
  FULL_DVD_CLUSTERS,
  generateIsoClustersAsync,
  mediaFromBytes,
  planIso,
  type MediaFileInput,
  type MediaPosition,
} from "@holodisc/optical/isoWriter";
import { parseObjMesh, type Mesh } from "@holodisc/optical/multiview";
import { ActivityQueueDrawer, type StudioQueueJob } from "./components/ActivityQueueDrawer";
import { profileKey, type DriveProfile } from "./lib/driveProfiles";
import type { DriveTestResult } from "./components/DriveCalibration";
import { BurnSheetModal } from "./components/BurnSheetModal";
import { DepthHologramModal } from "./components/DepthHologramModal";
import { DesignAgentModal } from "./components/DesignAgentModal";
import { HomeView, type HomeProjectEntry } from "./components/HomeView";
import {
  IconArrowUp,
  IconArrowUpRight,
  IconArrowsDownUp,
  IconArrowsLeftRight,
  IconBowtie,
  IconBringForward,
  IconCamera,
  IconCheck,
  IconChevronDown,
  IconChevronLeft,
  IconChevronRight,
  IconCopy,
  IconCube,
  IconCubeTransparent,
  IconDisc,
  IconEject,
  IconEye,
  IconEyeOff,
  IconFilm,
  IconFolder,
  IconFolderOpen,
  IconFolderPlus,
  IconGuides,
  IconHelp,
  IconHome,
  IconImage,
  IconImport,
  IconLayers,
  IconListChecks,
  IconLock,
  IconMagicWand,
  IconMessageSquare,
  IconMirror,
  IconMoreCircle,
  IconPause,
  IconPen,
  IconPlay,
  IconRedo,
  IconRefresh,
  IconReset,
  IconSendBackward,
  IconSettings,
  IconSidebarLeft,
  IconSidebarRight,
  IconSnap,
  IconSnapDock,
  IconSparkles,
  IconStar,
  IconSun,
  IconSymKaleid,
  IconSymLR,
  IconSymOff,
  IconSymQuad,
  IconSymRadial,
  IconSymTB,
  IconTrash,
  IconTray,
  IconType,
  IconUndo,
  IconVinylRecord,
  MotionStyleIcon,
  ShapeIcon,
  TemplateIcon,
  ViewingPresetIcon,
} from "./components/Icons";
import { DesignAgentPanel } from "./components/DesignAgentPanel";
import { InspectorField } from "./components/InspectorControl";
import { MeshyModal } from "./components/MeshyModal";
import { MultiAgentReviewModal } from "./components/MultiAgentReviewModal";
import { DEFAULT_CAMERA_YAW_DEG } from "./lib/discCameraOrbit";
import { OpticalDiscCanvas } from "./components/OpticalDiscCanvas";
import { TileWallCanvas } from "./components/TileWallCanvas";
import { SavedAssetsList, type SavedAssetEntry } from "./components/SavedAssetsList";
import {
  HOLODISC_DRIVE_PREFS_STORAGE_KEY,
  HOLODISC_THEME_STORAGE_KEY,
  loadDriveSmartTrim,
  loadReviewCouncilPrefs,
  loadStoredApiKeys,
  SettingsModal,
  type McpSettingsStatus,
  type SettingsTabId,
  type StoredApiKeys,
  type ThemeMode,
} from "./components/SettingsModal";
import { SplatPrepModal } from "./components/SplatPrepModal";
import { ZoetropeDecalModal } from "./components/ZoetropeDecalModal";
import type { DesignAgentDeferredRequest } from "./lib/discDesignAgent";
import {
  DEFAULT_SILHOUETTE_EXTRUDE,
  extrudeSilhouetteTo3DMesh,
  removeBackgroundSota,
  type Image3DMode,
} from "./lib/backgroundCutout";
import {
  buildNormalGuidedReliefMesh,
  estimateDepthAndNormals,
  STANDARD_PRISM_TRIO,
} from "./lib/nanoBananaPerception";
import {
  autoClampFrameCount,
  buildOpticalLutPayload,
  computeFrameClarity,
  createCdCalibrationDocument,
  createDocumentFromMixtapeBlueprint,
  generateMixtapeBlueprint,
  GOOGLE_FONTS_CATALOG,
  loadGoogleFont,
  STARTER_CATALOG,
  type MacosStarterTemplate,
  type MacosTemplateId,
  MIXTAPE_CURATOR_PRESETS,
  parseGlbMesh,
  parsePlyMeshOrSplat,
  parseSplatFile,
  type AnimationConfig,
  type AnimationMode,
  type IlluminantKind,
  type ImportedFlipbookFrame,
  type MotionPreset,
} from "./lib/opticalParity";
import {
  composeStudioField,
  composeStudioFramePreviewField,
  composeStudioPreviewField,
  composeWallOverviewSurface,
  createCurvedTextLayer,
  createDocumentFromTemplate,
  createShapeLayer,
  getBuiltInShapeMesh,
  mediaDesignBandMm,
  meshToObjText,
  nextLayerId,
  parseMeshFile,
  rasterizeImageDataUrl,
  stereoEyePreviewTiltDeg,
} from "./lib/studioEngine";
import { studioStock, generateBrowserIsoClusters, studioTargetClusters, usesDirectCdRadius } from "./lib/studioIso";
import {
  FONT_FAMILIES,
  FONT_WEIGHTS,
  SHAPE_LABELS,
  SPECTRAL_TINT_LABELS,
  VIEWING_PRESETS,
  parseStereoViewPreset,
  serializeStereoViewPreset,
  viewingInstructionFor,
  type CameraAxisLock,
  type CurvedTextSpecPayload,
  type MediaPreset,
  type RenderStyle,
  type ShapeId,
  type SpanOption,
  type SpectralTint,
  type StereoEyePreview,
  type StereoProjectionMode,
  type StereoViewPreset,
  type StudioDocument,
  type StudioLayer,
  type SymmetryMode,
  type TileGridConfig,
  type TileRegistrationPlacement,
  type ViewingConfigurationPreset,
} from "./lib/studioTypes";
import {
  computeTileWallMetrics,
  isTileWallActive,
  normalizeTileGrid,
  renderTileWallAssemblyMapDataUrl,
  tileLabel,
} from "./lib/tileWall";
import {
  burnHologramStream,
  burnIsoFile,
  cancelBurn,
  closeIsoStream,
  confirmDiscardProject,
  createIsoStream,
  deleteSavedProject,
  detectInitialPlatform,
  duplicateSavedProject,
  ejectDrive,
  exportHologramIso,
  getHostPlatform,
  getMcpStatus,
  installMcpClient,
  isTauriRuntime,
  listDrives,
  listSavedProjects,
  loadProject,
  openExternalUrl,
  chooseDriveTest,
  pickMixtapePaths,
  pickOpenProjectPath,
  pickSaveIsoPath,
  pickSaveProjectPath,
  probeDrive,
  renameSavedProject,
  revealInFileManager,
  saveProject,
  saveProjectToLibrary,
  setNativeWindowTheme,
  writeIsoChunk,
  type BurnProgress,
  type BurnSpeed,
  type DiscProbe,
  type HologramStreamSpec,
  type HoloDiscProjectPayload,
  type HostPlatformInfo,
  type MixtapeDiskFile,
  type OpticalDrive,
  type SavedProjectSummary,
} from "./tauriBridge";

type WorkspaceMode = "design" | "animate" | "mixtape";
type RightInspectorTab = "inspector" | "agent";

const RENDER_STYLE_LABELS: Record<RenderStyle, string> = {
  stereoParallax3D: "3D Stereo",
  sculpted3D: "3D Sculpted",
  crispHologram: "2D Crisp",
};

function formatBytes(bytes: number): string {
  if (bytes >= 1024 ** 3) return `${(bytes / 1024 ** 3).toFixed(2)} GB`;
  if (bytes >= 1024 ** 2) return `${(bytes / 1024 ** 2).toFixed(1)} MB`;
  if (bytes >= 1024) return `${(bytes / 1024).toFixed(1)} KB`;
  return `${bytes} B`;
}

/** Native file-manager wording: Windows Explorer, macOS Finder, Linux Files (GNOME / KDE). */
function revealInFileManagerLabel(os: string | null | undefined): string {
  if (os === "windows") return "Reveal in Explorer";
  if (os === "macos") return "Reveal in Finder";
  if (os === "linux") return "Show in Files";
  return "Reveal in Files";
}

/**
 * New documents, templates and projects saved without the field follow Settings → Optical Drive
 * "Smart trim unused outer blank ring" (default off, like macOS). An explicit document value always wins.
 */
function withDriveSmartTrimDefault(doc: StudioDocument): StudioDocument {
  return typeof doc.smartTrimOuterBlank === "boolean"
    ? doc
    : { ...doc, smartTrimOuterBlank: loadDriveSmartTrim() };
}

/** macOS SpiralCalibrationStore parity: one spiral shear trim per media stock, kept across launches. */
const SPIRAL_SHEAR_TRIM_KEY_PREFIX = "org.holodisc.spiralShearTrimDeg.";

/** Stock that owns the trim. DVD-R is always dvdR47, as in the Media Stock select. */
function trimStockOf(doc: Pick<StudioDocument, "format" | "mediaPreset">): MediaPreset {
  return doc.format === "dvdr" ? "dvdR47" : doc.mediaPreset;
}

function clampShearTrimDeg(deg: number): number {
  return Number.isFinite(deg) ? Math.min(45, Math.max(-45, deg)) : 0;
}

function loadStockShearTrimDeg(stock: MediaPreset): number {
  try {
    const raw = localStorage.getItem(SPIRAL_SHEAR_TRIM_KEY_PREFIX + stock);
    return raw === null ? 0 : clampShearTrimDeg(Number(raw));
  } catch {
    return 0;
  }
}

function saveStockShearTrimDeg(stock: MediaPreset, deg: number): void {
  try {
    localStorage.setItem(SPIRAL_SHEAR_TRIM_KEY_PREFIX + stock, String(clampShearTrimDeg(deg)));
  } catch {
    // Storage blocked: the trim still applies to the open document.
  }
}

/** macOS StudioModel.setMediaPreset: a new stock recalls its saved trim; the same stock keeps the document trim. */
function withStockShearTrim(prev: StudioDocument, next: StudioDocument): StudioDocument {
  const stock = trimStockOf(next);
  return stock === trimStockOf(prev) ? next : { ...next, spiralShearTrimDeg: loadStockShearTrimDeg(stock) };
}

/** Studio lamp slider help (macOS InspectorView copy) plus the Alt+drag / middle-drag canvas gesture. */
const LIGHT_ELEVATION_HELP =
  "Vertical angle of the viewing lamp above the disc surface. Alt+drag or middle-drag on the disc moves the studio lamp.";
const LIGHT_AZIMUTH_HELP =
  "Compass direction of the viewing lamp around the disc. Alt+drag or middle-drag on the disc moves the studio lamp.";

const REDUCED_MOTION_QUERY = "(prefers-reduced-motion: reduce)";

/** Turntable auto-spin speed (deg/s); slower under prefers-reduced-motion. */
const AUTO_SPIN_DEG_PER_S = 28;
const AUTO_SPIN_REDUCED_DEG_PER_S = 8;
/** Auto-rock phase rate (rad/s); macOS MetalDiscView slows 0.9 → 0.25 when Reduce Motion is on. */
const AUTO_ROCK_PHASE_RATE = 1.4;
const AUTO_ROCK_REDUCED_PHASE_RATE = 0.35;

function prefersReducedMotion(): boolean {
  return (
    typeof window !== "undefined" &&
    typeof window.matchMedia === "function" &&
    window.matchMedia(REDUCED_MOTION_QUERY).matches
  );
}

/** Curved-text Arc Span limits (macOS CurvedText3D / DiscArcPlacement clamp). */
const ARC_SPAN_MIN_DEG = 20;
const ARC_SPAN_MAX_DEG = 340;

let curvedTextMeasureCtx: CanvasRenderingContext2D | null | undefined;

/**
 * Glyph advance width (mm), measured like the 3D text extruder in lib/stereoProjector.ts
 * (8 px/mm canvas, per-glyph advance + tracking), so a seeded manual Arc Span keeps the same arc.
 */
function curvedTextAdvanceMm(spec: CurvedTextSpecPayload): number {
  const chars = Array.from((spec.text ?? "").trim());
  if (chars.length === 0) return 0;
  const pxPerMm = 8;
  const fontPx = Math.max(16, (spec.fontSizeMm || 0) * pxPerMm);
  if (curvedTextMeasureCtx === undefined) {
    curvedTextMeasureCtx =
      typeof document === "undefined" ? null : document.createElement("canvas").getContext("2d");
  }
  let advancePx = 0;
  if (curvedTextMeasureCtx) {
    curvedTextMeasureCtx.font = `${spec.fontStyle ?? "600"} ${fontPx}px "${spec.fontFamily}", "Segoe UI", sans-serif`;
    for (const ch of chars) advancePx += curvedTextMeasureCtx.measureText(ch).width;
  } else {
    advancePx = chars.length * fontPx * 0.62;
  }
  advancePx += Math.max(0, chars.length - 1) * fontPx * (spec.trackingEm ?? 0.08);
  return Math.max(1, advancePx / pxPerMm);
}

/** Auto arc span (deg) like macOS CurvedText3D.autoArcSpanDeg, clamped to the 20–340° slider range. */
function autoArcSpanDeg(spec: CurvedTextSpecPayload, radiusMm: number): number {
  const deg = (curvedTextAdvanceMm(spec) / Math.max(12, radiusMm)) * (180 / Math.PI);
  if (!Number.isFinite(deg)) return 120; // macOS Arc Span fallback
  return Math.min(ARC_SPAN_MAX_DEG, Math.max(ARC_SPAN_MIN_DEG, deg));
}

const SPACE_ACTIVATED_ROLES = new Set([
  "button",
  "checkbox",
  "combobox",
  "listbox",
  "menuitem",
  "menuitemcheckbox",
  "menuitemradio",
  "option",
  "radio",
  "slider",
  "spinbutton",
  "switch",
  "tab",
  "textbox",
]);

/** True when Space already has a native meaning on the focused element (press, tick, slide, type). */
function spaceActivatesFocusedControl(target: EventTarget | null): boolean {
  if (!(target instanceof HTMLElement)) return false;
  if (target.isContentEditable) return true;
  const tag = target.tagName;
  if (
    tag === "BUTTON" ||
    tag === "INPUT" ||
    tag === "SELECT" ||
    tag === "TEXTAREA" ||
    tag === "OPTION" ||
    tag === "SUMMARY"
  ) {
    return true;
  }
  const role = target.getAttribute("role");
  return role !== null && SPACE_ACTIVATED_ROLES.has(role);
}

/** Right-aligned accelerator hint inside a `.menu-item` (Windows / GNOME menu convention). */
function MenuShortcut({ keys }: { keys: string }) {
  return (
    <span
      aria-hidden="true"
      style={{
        marginLeft: "auto",
        paddingLeft: 14,
        fontSize: 11,
        color: "var(--muted)",
        whiteSpace: "nowrap",
      }}
    >
      {keys}
    </span>
  );
}

function parseStereoProjectionMode(
  raw: string | Record<string, unknown> | null | undefined,
): StereoProjectionMode {
  if (!raw) return "uprightTopArc";
  if (typeof raw === "string") {
    if (raw === "tangential") return "tangential";
    if (raw === "sector6" || raw === "sectorUpright") return "sector6";
    return "uprightTopArc";
  }
  if ("tangential" in raw) return "tangential";
  if ("sectorUpright" in raw || "sector6" in raw) return "sector6";
  return "uprightTopArc";
}

function serializeStereoProjectionMode(
  mode: StereoProjectionMode | undefined,
): Record<string, unknown> {
  if (mode === "tangential") return { tangential: {} };
  if (mode === "sector6") return { sectorUpright: { sectorCount: 6 } };
  return { uprightTopArc: {} };
}

function serializeDocument(doc: StudioDocument): HoloDiscProjectPayload {
  return {
    schemaVersion: 1,
    title: doc.title,
    discFormat: doc.format === "cdr700" ? "cdr700" : doc.format === "dvdr" ? "dvdr47" : "bdr25",
    mediaPreset: doc.format === "dvdr" ? "dvdR47" : doc.mediaPreset,
    renderStyle: doc.renderStyle,
    discSpan: doc.span,
    lightElevationDeg: doc.lightElevationDeg,
    lightAzimuthDeg: doc.lightAzimuthDeg,
    spiralShearTrimDeg: doc.spiralShearTrimDeg,
    stereoViewPreset: serializeStereoViewPreset(doc.stereoViewPreset),
    stereoProjectionMode: serializeStereoProjectionMode(doc.stereoProjection),
    trimUnusedOuterMargin: Boolean(doc.smartTrimOuterBlank),
    tileGrid: doc.tileGrid?.enabled ? (doc.tileGrid as unknown as Record<string, unknown>) : null,
    views: doc.views,
    layers: doc.layers.map((l) => ({
      id: l.id,
      name: l.name,
      kind: l.kind,
      isVisible: l.isVisible,
      fillMode: l.fillMode,
      radiusMm: l.radiusMm,
      angleDeg: l.angleDeg,
      scale: l.scale,
      rotationDeg: l.rotationDeg,
      yaw3DDeg: l.yaw3DDeg,
      pitch3DDeg: l.pitch3DDeg,
      roll3DDeg: l.roll3DDeg,
      depthScale: l.depthScale,
      zOffsetMm: l.zOffsetMm,
      curveAroundDisc: l.curveAroundDisc,
      curveStrength: l.curveStrength,
      carrierPeriodUm: l.carrierPeriodUm,
      spectralTint: l.spectralTint,
      stereoViewMask: l.stereoViewMask ?? 0xff,
      ...groupFields(l),
      symmetryMode: l.symmetryMode,
      repeatCount: l.repeatCount,
      symmetrySpacing: l.symmetrySpacing,
      coverZoom: l.coverZoom,
      coverOffsetXMm: l.coverOffsetXMm,
      coverOffsetYMm: l.coverOffsetYMm,
      modelId: l.customMesh ? undefined : l.modelId,
      objText:
        l.objText ??
        (l.kind === "model3D"
          ? meshToObjText(l.customMesh ?? getBuiltInShapeMesh(l.modelId ?? "star"))
          : undefined),
      text: l.text,
      imageDataUrl: l.imageDataUrl,
    })),
  };
}

export function App() {
  const [{ doc, undoStack, redoStack }, dispatchDoc] = useReducer(documentHistory, undefined, () => {
    const initial = withDriveSmartTrimDefault(createDocumentFromTemplate("starter"));
    return newHistory({ ...initial, views: 8, layers: initial.layers.map(layer => fitParallax(initial, layer)) });
  });
  const setDoc = useCallback((edit: (prev: StudioDocument) => StudioDocument) => {
    dispatchDoc({ type: "update", edit });
  }, []);
  const commitDoc = useCallback((edit: (prev: StudioDocument) => StudioDocument) => {
    dispatchDoc({ type: "edit", edit });
  }, []);
  const handleUndo = useCallback(() => dispatchDoc({ type: "undo" }), []);
  const handleRedo = useCallback(() => dispatchDoc({ type: "redo" }), []);
  const [selectedLayerId, setSelectedLayerId] = useState<string | null>(
    () => doc.layers[0]?.id ?? null,
  );
  const [selectedLayerIds, setSelectedLayerIds] = useState<string[]>(() =>
    doc.layers[0]?.id ? [doc.layers[0].id] : [],
  );
  const [choosingGroup, setChoosingGroup] = useState(false);
  const [renamingLayerId, setRenamingLayerId] = useState<string | null>(null);
  const [dragLayerIndex, setDragLayerIndex] = useState<number | null>(null);
  const [dragOverLayerIndex, setDragOverLayerIndex] = useState<number | null>(null);
  const [layerContextMenu, setLayerContextMenu] = useState<{
    x: number;
    y: number;
    layerId: string;
  } | null>(null);

  // macOS-matched workspace mode, collapsible panes & inspector navigation
  const [workspaceMode, setWorkspaceMode] = useState<WorkspaceMode>("design");
  const [inspectorTab, setInspectorTab] = useState<RightInspectorTab>("inspector");
  const [showSidebar, setShowSidebar] = useState(true);
  const [showInspector, setShowInspector] = useState(true);
  const [showLayerDetails, setShowLayerDetails] = useState(false);
  const [editingTitle, setEditingTitle] = useState(false);

  // Popovers
  const [showShapeMenu, setShowShapeMenu] = useState(false);
  const [showTemplatesPopover, setShowTemplatesPopover] = useState(false);
  const [showOverflowMenu, setShowOverflowMenu] = useState(false);
  const [showLightPopover, setShowLightPopover] = useState(false);
  const [showCameraLockMenu, setShowCameraLockMenu] = useState(false);
  const [showDriveMenu, setShowDriveMenu] = useState(false);
  const [showMixtapePresets, setShowMixtapePresets] = useState(false);
  const [storedApiKeys, setStoredApiKeys] = useState<StoredApiKeys>(() => loadStoredApiKeys());

  // Hybrid mixtape files (browser RAM fallback + zero-RAM Rust disk streaming paths)
  const [mediaFiles, setMediaFiles] = useState<MediaFileInput[]>([]);
  const [diskMixtapeFiles, setDiskMixtapeFiles] = useState<MixtapeDiskFile[]>([]);
  const [mediaPosition, setMediaPosition] = useState<MediaPosition>("inner");
  const [mixtapeThemePrompt, setMixtapeThemePrompt] = useState("");

  // Real encoded Animate Mode state (Tilt Flipbook FISTA / Turntable 360°)
  const [animationConfig, setAnimationConfig] = useState<AnimationConfig>({
    mode: "static3D",
    preset: "spin",
    frameCount: 4,
    illuminant: "phoneLED",
    importedFrames: [],
  });
  const [autoRock, setAutoRock] = useState(false);
  const [activeAnimFrame, setActiveAnimFrame] = useState(0);

  // Stage & viewing bench state
  const [viewingPresetId, setViewingPresetId] = useState<ViewingConfigurationPreset>("benchDefault");
  const [showBowtieGuide, setShowBowtieGuide] = useState(false);
  const [showGridGuide, setShowGridGuide] = useState(false);
  const [showGuideOverlay, setShowGuideOverlay] = useState(false);
  const [snapEnabled, setSnapEnabled] = useState(true);
  const [cameraAxisLock, setCameraAxisLock] = useState<CameraAxisLock>("free");
  const [stereoEye, setStereoEye] = useState<StereoEyePreview>("center");
  const [referencePhotoUrl, setReferencePhotoUrl] = useState<string | null>(null);
  const [referencePhotoOpacity, setReferencePhotoOpacity] = useState(0.32);
  const [canvasDragActive, setCanvasDragActive] = useState(false);
  const [tiltDeg, setTiltDeg] = useState(0);
  const [azimuthDeg, setAzimuthDeg] = useState(225);
  const [cameraPitchDeg, setCameraPitchDeg] = useState(86);
  const [cameraYawDeg, setCameraYawDeg] = useState(DEFAULT_CAMERA_YAW_DEG);
  const [spinDeg, setSpinDeg] = useState(0);
  const [autoSpin, setAutoSpin] = useState(false);
  // macOS "Twin ±1 Orders" preview toggle (view-only, not saved with the project)
  const [twinOrders, setTwinOrders] = useState(false);
  const [wallCanvasMode, setWallCanvasMode] = useState<"wall" | "tile">("wall");
  // Live prefers-reduced-motion: auto-spin and auto-rock keep working at a slower pace.
  const [reduceMotion, setReduceMotion] = useState(prefersReducedMotion);
  // Live Alt+drag studio lamp. Like macOS render state, the lamp moves only the preview shading
  // while the pointer is down and is committed to the document (one undo step, one field
  // recomposition) when the gesture ends, so dragging stays at pointer rate on WebKitGTK.
  const [lampDraft, setLampDraft] = useState<{ az: number; el: number } | null>(null);
  const lampDraftRef = useRef<{ az: number; el: number } | null>(null);

  // Theme & Settings persistence
  const [theme, setTheme] = useState<ThemeMode>(() => {
    try {
      const saved = localStorage.getItem(HOLODISC_THEME_STORAGE_KEY);
      if (saved === "light" || saved === "dark" || saved === "system") return saved;
    } catch {
      // ignore
    }
    return "dark";
  });

  // Modals, Projects Library, MCP & Saved 3D Assets
  const [showHome, setShowHome] = useState(false);
  const [showSettings, setShowSettings] = useState(false);
  const [settingsInitialTab, setSettingsInitialTab] = useState<SettingsTabId>("opticalDrive");
  const [showBurnSheet, setShowBurnSheet] = useState(false);
  const [showZoetropeModal, setShowZoetropeModal] = useState(false);
  const [showDepthModal, setShowDepthModal] = useState(false);
  const [modelPanel, setModelPanel] = useState<"generate" | "saved" | null>(null);
  const [splatPrepTarget, setSplatPrepTarget] = useState<{
    mesh: Mesh;
    name: string;
    layerId?: string;
  } | null>(null);
  const [showDesignAgent, setShowDesignAgent] = useState(false);
  const [designAgentPrompt, setDesignAgentPrompt] = useState("");
  const [showReviewModal, setShowReviewModal] = useState(false);
  // True while Settings → Review Council "Auto-review before burn" shows the Review modal for a burn attempt.
  const reviewThenBurnRef = useRef(false);
  const [savedProjects, setSavedProjects] = useState<SavedProjectSummary[]>([]);
  const [mcpStatus, setMcpStatus] = useState<McpSettingsStatus | null>(null);
  const [savedAssets, setSavedAssets] = useState<SavedAssetEntry[]>(() => {
    try {
      const raw = localStorage.getItem("holodisc.saved3dAssets.v1");
      if (!raw) return [];
      const parsed = JSON.parse(raw);
      return Array.isArray(parsed) ? parsed : [];
    } catch {
      return [];
    }
  });

  // Drive, platform & burn state (persisted defaults)
  const [hostPlatform, setHostPlatform] = useState<HostPlatformInfo | null>(null);
  const [drives, setDrives] = useState<OpticalDrive[]>([]);
  const [driveChoice, setSelectedDriveId] = useState("virtual://bdr");
  const selectedDriveId = driveForFormat(driveChoice, doc.format);
  const userSelectedDriveRef = useRef(false);
  const handleSelectDrive = useCallback((id: string) => {
    userSelectedDriveRef.current = true;
    setSelectedDriveId(id);
  }, []);
  const [probeResult, setProbeResult] = useState<{ id: string; probe: DiscProbe } | null>(null);
  const probe = probeResult?.id === selectedDriveId ? probeResult.probe : null;
  const [speed, setSpeed] = useState<BurnSpeed>(() => {
    try {
      const raw = localStorage.getItem(HOLODISC_DRIVE_PREFS_STORAGE_KEY);
      if (raw) {
        const p = JSON.parse(raw) as { defaultSpeed?: BurnSpeed };
        if (p.defaultSpeed) return p.defaultSpeed;
      }
    } catch {
      // ignore
    }
    return "x2";
  });
  const [ejectAfter, setEjectAfter] = useState(() => {
    try {
      const raw = localStorage.getItem(HOLODISC_DRIVE_PREFS_STORAGE_KEY);
      if (raw) {
        const p = JSON.parse(raw) as { ejectAfter?: boolean };
        if (typeof p.ejectAfter === "boolean") return p.ejectAfter;
      }
    } catch {
      // ignore
    }
    return true;
  });
  const [burnProgress, setBurnProgress] = useState<BurnProgress | null>(null);
  const [driveTest, setDriveTest] = useState<DriveTestResult | null>(null);
  const [pendingTemplate, setPendingTemplate] = useState<MacosTemplateId | null>(null);
  const [templates, setTemplates] = useState<readonly MacosStarterTemplate[]>([]);
  useEffect(() => {
    if ((!showHome && (!showTemplatesPopover || !pendingTemplate)) || templates.length) return;
    let active = true;
    void import("./lib/starterTemplates").then(
      (library) => { if (active) setTemplates(library.MACOS_STARTER_TEMPLATES); },
      (error) => {
        if (!active) return;
        setShowHome(false);
        setShowTemplatesPopover(false);
        setStatusNotice({ kind: "error", text: String(error) });
      },
    );
    return () => { active = false; };
  }, [showHome, showTemplatesPopover, pendingTemplate, templates.length]);
  const [burnProjectTitle, setBurnProjectTitle] = useState<string>("");
  const [busyMessage, setBusyMessage] = useState<string | null>(null);
  const [queueJobs, setQueueJobs] = useState<StudioQueueJob[]>([]);
  const [statusNotice, setStatusNotice] = useState<{
    kind: "info" | "ok" | "error";
    text: string;
  } | null>(null);

  const enqueueJob = useCallback(
    (
      kind: StudioQueueJob["kind"],
      title: string,
      detail: string,
      customId?: string,
    ): string => {
      const id =
        customId && customId.trim().length > 0
          ? customId
          : `job-${Date.now()}-${Math.random().toString(36).slice(2, 7)}`;
      setQueueJobs((prev) => [
        {
          id,
          kind,
          title,
          detail,
          status: "running",
          progress: 15,
          createdAt: Date.now(),
        },
        ...prev.filter((j) => j.id !== id).slice(0, 19),
      ]);
      return id;
    },
    [],
  );

  const updateJob = useCallback((id: string, patch: Partial<StudioQueueJob>) => {
    setQueueJobs((prev) => prev.map((j) => (j.id === id ? { ...j, ...patch } : j)));
  }, []);

  const dismissJob = useCallback((id: string) => {
    setQueueJobs((prev) => prev.filter((j) => j.id !== id));
  }, []);

  const clearFinishedJobs = useCallback(() => {
    setQueueJobs((prev) => prev.filter((j) => j.status === "queued" || j.status === "running"));
  }, []);

  useEffect(() => {
    if (!isTauriRuntime()) return;
    let unlisten: (() => void) | null = null;
    void import("@tauri-apps/api/event").then(({ listen }) =>
      listen("burn-close-blocked", () => {
        // Only fires while a burn runs, so it shows the live session directly
        // (openBurnSheet would do the same; a stable setter keeps this listener subscribed once).
        setShowBurnSheet(true);
        setStatusNotice({
          kind: "error",
          text: "A physical optical burn is active. Cancel the burn before closing HoloDisc to avoid ruining the disc.",
        });
      }).then((fn) => {
        unlisten = fn;
      }),
    );
    return () => {
      if (unlisten) unlisten();
    };
  }, []);

  const meshInputRef = useRef<HTMLInputElement | null>(null);
  const unifiedImportRef = useRef<HTMLInputElement | null>(null);
  const mixtapeInputRef = useRef<HTMLInputElement | null>(null);
  const refPhotoInputRef = useRef<HTMLInputElement | null>(null);
  const flipbookInputRef = useRef<HTMLInputElement | null>(null);

  // Apply Dark / Light / System theme attribute, sync the native window chrome,
  // and follow live OS appearance changes while "System" is selected.
  useEffect(() => {
    const systemQuery =
      typeof window.matchMedia === "function"
        ? window.matchMedia("(prefers-color-scheme: light)")
        : null;
    const applyResolvedTheme = () => {
      document.documentElement.dataset.theme =
        theme === "system" ? (systemQuery?.matches ? "light" : "dark") : theme;
    };
    applyResolvedTheme();
    try {
      localStorage.setItem(HOLODISC_THEME_STORAGE_KEY, theme);
    } catch {
      // ignore
    }
    void setNativeWindowTheme(theme === "system" ? null : theme);
    if (theme !== "system" || !systemQuery) return;
    // Releasing a forced native theme (setTheme(null)) can also flip prefers-color-scheme,
    // so this listener re-resolves after that settles too.
    if (typeof systemQuery.addEventListener === "function") {
      systemQuery.addEventListener("change", applyResolvedTheme);
      return () => systemQuery.removeEventListener("change", applyResolvedTheme);
    }
    // Older WebKit engines only expose the legacy MediaQueryList listener API.
    systemQuery.addListener(applyResolvedTheme);
    return () => systemQuery.removeListener(applyResolvedTheme);
  }, [theme]);

  // Persist burn defaults. Merge into the stored drive prefs so Settings-only keys
  // (smartTrimOuterRing) survive; overwriting them made Smart Trim fall back to "on" at every launch.
  useEffect(() => {
    let stored: Record<string, unknown> = {};
    try {
      const parsed: unknown = JSON.parse(localStorage.getItem(HOLODISC_DRIVE_PREFS_STORAGE_KEY) ?? "null");
      if (parsed && typeof parsed === "object" && !Array.isArray(parsed)) {
        stored = parsed as Record<string, unknown>;
      }
    } catch {
      // Blocked storage or corrupt JSON: write a fresh object below.
    }
    try {
      localStorage.setItem(
        HOLODISC_DRIVE_PREFS_STORAGE_KEY,
        JSON.stringify({ ...stored, defaultFormat: doc.format, defaultSpeed: speed, ejectAfter }),
      );
    } catch {
      // ignore
    }
  }, [doc.format, speed, ejectAfter]);

  // Follow prefers-reduced-motion live (OS accessibility setting can change while the app runs).
  useEffect(() => {
    if (typeof window.matchMedia !== "function") return;
    const query = window.matchMedia(REDUCED_MOTION_QUERY);
    const sync = () => setReduceMotion(query.matches);
    sync();
    if (typeof query.addEventListener === "function") {
      query.addEventListener("change", sync);
      return () => query.removeEventListener("change", sync);
    }
    // Older WebKit engines only expose the legacy MediaQueryList listener API.
    query.addListener(sync);
    return () => query.removeListener(sync);
  }, []);

  // Auto-rock phase rate, read every frame so a live reduced-motion change keeps the sweep continuous.
  const rockPhaseRateRef = useRef(reduceMotion ? AUTO_ROCK_REDUCED_PHASE_RATE : AUTO_ROCK_PHASE_RATE);
  useEffect(() => {
    rockPhaseRateRef.current = reduceMotion ? AUTO_ROCK_REDUCED_PHASE_RATE : AUTO_ROCK_PHASE_RATE;
  }, [reduceMotion]);

  // Auto-rock preview for Animate mode (slower under prefers-reduced-motion, like macOS)
  useEffect(() => {
    if (!autoRock) return;
    let frame = 0;
    let phase = 0;
    let last = performance.now();
    const tick = (now: number) => {
      phase += ((now - last) / 1000) * rockPhaseRateRef.current;
      last = now;
      const t = Math.sin(phase) * 22;
      setTiltDeg(Number(t.toFixed(1)));
      const nFrames = Math.max(2, animationConfig.frameCount);
      setActiveAnimFrame(Math.min(nFrames - 1, Math.floor(((Math.sin(phase) + 1) * 0.5) * nFrames)));
      frame = requestAnimationFrame(tick);
    };
    frame = requestAnimationFrame(tick);
    return () => cancelAnimationFrame(frame);
  }, [autoRock, animationConfig.frameCount]);

  const refreshSavedProjects = useCallback(async () => {
    try {
      const list = await listSavedProjects();
      setSavedProjects(list);
    } catch {
      // ignore in browser mode
    }
  }, []);

  const refreshMcpStatus = useCallback(async () => {
    try {
      const rep = await getMcpStatus();
      setMcpStatus({
        executablePath: rep.binaryPath,
        clients: rep.clients.map((c) => ({
          id: c.target as "claudeCode" | "claudeDesktop" | "cursor" | "codex" | "antigravity",
          name: c.displayName,
          configPath: c.configPath,
          detected: c.isDetected,
          connected: c.isConnected,
        })),
      });
    } catch {
      // ignore in browser mode
    }
  }, []);

  useEffect(() => {
    void refreshSavedProjects();
    void refreshMcpStatus();
  }, [refreshSavedProjects, refreshMcpStatus]);

  // Sync primary selectedLayerId with multi-selection array
  const selectLayer = useCallback((id: string | null, multi = false) => {
    setLayerContextMenu(null);
    if (!id) {
      setSelectedLayerId(null);
      setSelectedLayerIds([]);
      return;
    }
    setSelectedLayerId(id);
    setSelectedLayerIds((prev) => {
      if (!multi) return [id];
      return prev.includes(id) ? prev.filter((x) => x !== id) : [...prev, id];
    });
  }, []);

  const closePopovers = useCallback(() => {
    setShowShapeMenu(false);
    setShowTemplatesPopover(false);
    setShowOverflowMenu(false);
    setShowLightPopover(false);
    setShowCameraLockMenu(false);
    setShowDriveMenu(false);
    setShowMixtapePresets(false);
    setLayerContextMenu(null);
  }, []);

  // Explicitly allow null selection so "< Disc Settings" reveals Disc Settings cleanly
  const selectedLayer = useMemo(
    () => {
      const primary = selectedLayerId && selectedLayerIds.includes(selectedLayerId) ? selectedLayerId : selectedLayerIds.at(-1);
      return doc.layers.find(l => l.id === primary) ?? null;
    },
    [doc.layers, selectedLayerId, selectedLayerIds],
  );

  const selection = useMemo(() => doc.layers.filter(l => selectedLayerIds.includes(l.id)), [doc.layers, selectedLayerIds]);
  const activeGroup = selectedLayer?.groupId && selection.every(l => l.groupId === selectedLayer.groupId)
    ? selectedLayer : null;
  const eligibleLayers = useMemo(() => doc.layers.filter(groupEligible), [doc.layers]);
  useEffect(() => {
    if (showHome || eligibleLayers.length < 2 || workspaceMode !== "design") setChoosingGroup(false);
  }, [showHome, eligibleLayers.length, workspaceMode]);
  const groupSelection = useCallback(() => {
    if (!canGroup(selection)) return;
    setChoosingGroup(false);
    setShowInspector(true);
    setInspectorTab("inspector");
    setWorkspaceMode("design");
    const groupId = nextLayerId();
    const ids = new Set(selectedLayerIds);
    commitDoc(prev => ({ ...prev, layers: setGroup(prev.layers, ids, { groupId }) }));
  }, [selection, selectedLayerIds, commitDoc]);
  const changeGroup = useCallback((patch?: Pick<StudioLayer, "groupRepeatCount" | "groupSpacing">) => {
    if (!activeGroup?.groupId) return;
    const settings = patch && { ...groupFields(activeGroup), ...patch };
    commitDoc(prev => {
      const ids = new Set(prev.layers.filter(l => l.groupId === activeGroup.groupId).map(l => l.id));
      return {
        ...prev,
        stereoProjection: (patch?.groupRepeatCount ?? 1) >= 3 && (prev.stereoProjection ?? "uprightTopArc") === "uprightTopArc"
          ? "tangential" : prev.stereoProjection,
        layers: setGroup(prev.layers, ids, settings),
      };
    });
  }, [activeGroup, commitDoc]);

  const duplicateSelection = useCallback(() => {
    const clones = duplicateMembers(doc.layers, new Set(selectedLayerIds), nextLayerId);
    if (!clones.length) return;
    commitDoc(prev => ({ ...prev, layers: [...prev.layers, ...clones] }));
    setSelectedLayerIds(clones.map(c => c.id));
    setSelectedLayerId(clones[0].id);
  }, [doc.layers, selectedLayerIds, commitDoc]);

  const updateSelectedLayer = useCallback(
    (patch: Partial<StudioLayer>) => {
      if (!selectedLayer) return;
      commitDoc((prev) => ({
        ...prev,
        layers: prev.layers.map((l) => (l.id === selectedLayer.id ? { ...l, ...patch } : l)),
      }));
    },
    [selectedLayer, commitDoc],
  );

  // Auto arc span shown by the disabled Arc Span slider while "Auto Arc Span" is on
  const selectedTextAutoArcDeg = useMemo(
    () =>
      selectedLayer?.kind === "curvedText3D" && selectedLayer.text
        ? autoArcSpanDeg(selectedLayer.text, selectedLayer.radiusMm)
        : null,
    [selectedLayer],
  );
  // Rust serializes `arc_span_deg: None` as `null`; null and undefined both mean Auto Arc Span.
  const selectedTextArcManual = typeof selectedLayer?.text?.arcSpanDeg === "number";

  const activeViewingPreset = useMemo(
    () => VIEWING_PRESETS.find((p) => p.id === viewingPresetId) ?? VIEWING_PRESETS[0],
    [viewingPresetId],
  );

  const applyViewingPreset = useCallback((id: ViewingConfigurationPreset) => {
    const spec = VIEWING_PRESETS.find((p) => p.id === id);
    if (!spec) return;
    setViewingPresetId(id);
    setAzimuthDeg(spec.lightAzimuthDeg);
    setTiltDeg(spec.tiltDeg);
    setCameraPitchDeg(spec.cameraPitchDeg);
    setCameraYawDeg(id === "bdTurntable360" ? -84 : DEFAULT_CAMERA_YAW_DEG);
    setShowBowtieGuide(spec.showsBowtieGuide);
    setDoc((prev) => ({ ...prev, lightElevationDeg: spec.lightElevationDeg }));
  }, []);

  // Smooth auto-spin turntable loop (slower under prefers-reduced-motion)
  useEffect(() => {
    if (!autoSpin) return;
    let raf = 0;
    let last = performance.now();
    const degPerSecond = reduceMotion ? AUTO_SPIN_REDUCED_DEG_PER_S : AUTO_SPIN_DEG_PER_S;
    const tick = (now: number) => {
      const dt = (now - last) / 1000;
      last = now;
      setSpinDeg((prev) => (prev + dt * degPerSecond) % 360);
      raf = requestAnimationFrame(tick);
    };
    raf = requestAnimationFrame(tick);
    return () => cancelAnimationFrame(raf);
  }, [autoSpin, reduceMotion]);

  // Compose multi-layer optical field for ISO planning, encoding, burn and review (always straight on, tilt 0)
  const staticStereo = animationConfig.mode === "static3D" && doc.format === "bdr" && doc.renderStyle === "stereoParallax3D";
  const field = useMemo(
    () => composeStudioField(doc, { radialBins: 240, angularBins: 960, staticStereo }),
    [doc, staticStereo],
  );
  const parallax = useMemo(() => {
    if ((!showBurnSheet && !showReviewModal) || doc.format !== "bdr" ||
        doc.renderStyle !== "stereoParallax3D" || doc.stereoViewPreset !== "continuousFullBand8" ||
        animationConfig.mode !== "static3D" || !doc.layers.some(l => l.isVisible && l.kind === "model3D")) return;
    return buildOpticalLutPayload(doc, field, animationConfig, {
      audit: true, radialBins: 96, angularBins: 512, rasterSize: 384,
    }).parallax;
  }, [showBurnSheet, showReviewModal, doc, field, animationConfig]);
  // Full-wall cartesian preview + per-tile occupancy analysis (only computed when Tile Wall is active)
  const wallActive = isTileWallActive(doc.tileGrid);
  const wallOverviewSurface = useMemo(
    () => (wallActive ? composeWallOverviewSurface(doc, 448, staticStereo) : null),
    [doc, wallActive, staticStereo],
  );
  // The full Tile Wall overview replaces the disc canvas on stage.
  const wallOverviewShown = wallActive && wallOverviewSurface !== null && wallCanvasMode === "wall";

  // Live canvas preview: Motion tilt-flipbook shows the doc etched for the active frame (macOS MetalDiscView
  // evaluates the solved tilt field, so each frame's tilt window shows that frame's art); other modes show
  // the selected stereo eye's parallax view. The "Spin 360°" turntable frames are not tilt windows.
  const motionPreviewFrame =
    !wallOverviewShown && workspaceMode === "animate" && animationConfig.mode === "tiltFlipbook"
      ? Math.max(0, Math.min(activeAnimFrame, animationConfig.frameCount - 1))
      : -1;
  const eyeTiltDeg = stereoEyePreviewTiltDeg(
    stereoEye,
    !staticStereo && doc.stereoViewPreset === "continuousFullBand8" ? null : doc.stereoViewPreset,
    animationConfig.illuminant,
  );
  const previewTiltDeg = wallOverviewShown || motionPreviewFrame >= 0 ? 0 : eyeTiltDeg;
  // Preview-only composition for OpticalDiscCanvas; burn output keeps using `field`.
  const previewField = useMemo(
    () =>
      motionPreviewFrame >= 0
        ? composeStudioFramePreviewField(doc, animationConfig, motionPreviewFrame, {
            radialBins: 240,
            angularBins: 960,
          })
        : previewTiltDeg === 0
          ? field
          : composeStudioPreviewField(doc, previewTiltDeg, {
              radialBins: 240,
              angularBins: 960,
              mode: animationConfig.mode,
              illuminant: animationConfig.illuminant,
            }),
    [doc, field, previewTiltDeg, motionPreviewFrame, animationConfig],
  );

  // A lamp gesture cut short by the disc canvas unmounting (Home, Wall view) never reports its end;
  // commit the lamp position the user already sees so no stale draft overrides the document later.
  useEffect(() => {
    const draft = lampDraftRef.current;
    lampDraftRef.current = null;
    setLampDraft(null);
    if (draft) {
      commitDoc((prev) => ({ ...prev, lightAzimuthDeg: draft.az, lightElevationDeg: draft.el }));
    }
  }, [showHome, wallOverviewShown, commitDoc]);

  const updateTileGrid = useCallback(
    (updater: (prev: TileGridConfig) => TileGridConfig) => {
      commitDoc((prev) => {
        const cur = normalizeTileGrid(prev.tileGrid);
        const next = normalizeTileGrid(updater(cur));
        return { ...prev, tileGrid: next };
      });
    },
    [commitDoc],
  );

  const handleExportAssemblyMap = useCallback(() => {
    if (!wallActive || !doc.tileGrid || !wallOverviewSurface) return;
    const dataUrl = renderTileWallAssemblyMapDataUrl(
      doc.title,
      doc.tileGrid,
      wallOverviewSurface.tiles,
    );
    if (!dataUrl) return;
    const a = document.createElement("a");
    a.href = dataUrl;
    a.download = `${(doc.title || "HoloDisc").replace(/[^a-zA-Z0-9_-]+/g, "_")}_${doc.tileGrid.cols}x${doc.tileGrid.rows}_assembly_map.png`;
    a.click();
    setStatusNotice({
      kind: "ok",
      text: `Exported ${doc.tileGrid.cols}×${doc.tileGrid.rows} wall assembly map PNG.`,
    });
  }, [wallActive, doc.tileGrid, doc.title, wallOverviewSurface]);

  const usesDirectPhysicalRadius = usesDirectCdRadius(doc);
  const targetClusters = useMemo(() => {
    if (doc.format === "cdr700") return studioTargetClusters(doc);
    if (doc.span === "lab") return 64;
    if (doc.span === "band") return 1024;
    if (doc.span === "track") return 2048;
    if (doc.span === "quickRing") return doc.format === "dvdr" ? 9_000 : 56_000;
    if (doc.span === "halfDisc") return doc.format === "dvdr" ? 34_000 : 190_928;
    const fullClusters = doc.format === "dvdr" ? FULL_DVD_CLUSTERS : FULL_DISC_CLUSTERS;
    if (doc.smartTrimOuterBlank) {
      // Match macOS DiscComposition.swift:713-738: trim clusters beyond outermost active artwork + 1.2 mm guard.
      let maxLitRow = -1;
      for (let ri = field.radialBins - 1; ri >= 0; ri--) {
        const rowBase = ri * field.angularBins;
        for (let ai = 0; ai < field.angularBins; ai++) {
          if (field.field[rowBase + ai] >= 0.05) {
            maxLitRow = ri;
            break;
          }
        }
        if (maxLitRow >= 0) break;
      }
      if (maxLitRow >= 0) {
        const outerArtMm =
          field.rMinMm + ((maxLitRow + 1) / field.radialBins) * (field.rMaxMm - field.rMinMm) + 1.2;
        const clampedOuter = Math.max(field.rMinMm + 4.0, Math.min(field.rMaxMm, outerArtMm));
        if (clampedOuter < field.rMaxMm - 0.5) {
          const areaFrac =
            (clampedOuter * clampedOuter - field.rMinMm * field.rMinMm) /
            (field.rMaxMm * field.rMaxMm - field.rMinMm * field.rMinMm);
          return Math.max(4096, Math.min(fullClusters, Math.ceil(fullClusters * areaFrac)));
        }
      }
    }
    return fullClusters;
  }, [doc, field]);

  const isoPlan = useMemo(() => {
    try {
      return planIso({
        ...studioStock(doc),
        mode: "hologram",
        format: doc.format,
        clusters: targetClusters,
        volumeId: doc.title,
        media: mediaFiles,
        mediaPosition,
      });
    } catch {
      return null;
    }
  }, [doc.format, doc.mediaPreset, doc.spiralShearTrimDeg, targetClusters, doc.title, mediaFiles, mediaPosition]);

  // `isoPlan` only lays out in-memory Mixtape files. Disk-streamed files (the Tauri zero-RAM path) are
  // placed by the native encoder, so plan their sizes the same way to locate the data band for the preview.
  const mediaBandPlan = useMemo(() => {
    if (mediaFiles.length > 0 || diskMixtapeFiles.length === 0) return isoPlan;
    const usedPaths = new Set<string>();
    const sizedMedia: MediaFileInput[] = diskMixtapeFiles.map((f, i) => {
      let path = f.isoName || `FILE${i}.BIN`;
      if (usedPaths.has(path)) path = `${i}_${path}`;
      usedPaths.add(path);
      return { path, sizeBytes: f.sizeBytes, readSlice: () => new Uint8Array(0) };
    });
    try {
      return planIso({
        ...studioStock(doc),
        mode: "hologram",
        format: doc.format,
        clusters: targetClusters,
        volumeId: doc.title,
        media: sizedMedia,
        mediaPosition,
      });
    } catch {
      return isoPlan;
    }
  }, [isoPlan, mediaFiles.length, diskMixtapeFiles, doc.format, doc.mediaPreset, doc.spiralShearTrimDeg, doc.title, targetClusters, mediaPosition]);

  // Mixtape data band in field design radius for the live canvas and burn chamber (macOS
  // DiscComposition.mediaDesignBand(): Smart Trim on a full disc keeps the physical radius 1:1).
  // Keyed on the field radii (not the field object) so the band keeps its identity across edits.
  const fieldRMinMm = field.rMinMm;
  const fieldRMaxMm = field.rMaxMm;
  const mediaBandMm = useMemo(
    () =>
      mediaDesignBandMm(
        mediaBandPlan,
        { rMinMm: fieldRMinMm, rMaxMm: fieldRMaxMm },
        { directPhysical: Boolean(doc.smartTrimOuterBlank) && doc.span === "full" },
      ),
    [mediaBandPlan, fieldRMinMm, fieldRMaxMm, doc.smartTrimOuterBlank, doc.span],
  );

  const refreshDrives = useCallback(async () => {
    try {
      const list = await listDrives();
      setDrives(list);
      const preferredPhysical =
        list.find(
          (d) =>
            !d.isVirtual &&
            !d.product.toUpperCase().includes("VIRTUAL") &&
            !d.displayName.toUpperCase().includes("VIRTUAL"),
        ) ?? list.find((d) => !d.isVirtual);
      if (list.length > 0) {
        setSelectedDriveId((prev) => {
          const current = list.find((d) => d.id === prev);
          if (!current) {
            return (preferredPhysical ?? list[0]).id;
          }
          if (!userSelectedDriveRef.current && current.isVirtual && preferredPhysical) {
            return preferredPhysical.id;
          }
          return prev;
        });
      }
    } catch (err) {
      setStatusNotice({ kind: "error", text: String(err) });
    }
  }, []);

  useEffect(() => {
    void getHostPlatform()
      .then((info) => {
        setHostPlatform(info);
        const override = new URLSearchParams(window.location.search).get("platform");
        if (!override && (info.os === "linux" || info.os === "windows" || info.os === "macos")) {
          document.documentElement.dataset.platform = info.os;
        }
      })
      .catch(() => {});
  }, []);

  useEffect(() => {
    void refreshDrives();
  }, [refreshDrives]);

  useEffect(() => {
    if (!selectedDriveId) return;
    let active = true;
    setProbeResult(null);
    probeDrive(selectedDriveId)
      .then((res) => {
        if (!active) return;
        setProbeResult({ id: selectedDriveId, probe: res });
      })
      .catch((err) => {
        if (!active) return;
        setStatusNotice({ kind: "error", text: String(err) });
      });
    return () => {
      active = false;
    };
  }, [selectedDriveId, drives]);

  const addLayer = useCallback(
    (layer: StudioLayer, fit = true) => {
      commitDoc((prev) => ({ ...prev, layers: [...prev.layers, fit && animationConfig.mode === "static3D" ? fitParallax(prev, layer) : layer] }));
      // Keep the multi-selection in step so Delete/Mirror act on the new layer, not the old one.
      setSelectedLayerId(layer.id);
      setSelectedLayerIds([layer.id]);
      setWorkspaceMode("design");
      setInspectorTab("inspector");
    },
    [commitDoc, animationConfig.mode],
  );

  const saveMeshAsset = useCallback((name: string, objText: string, triangles: number) => {
    // Save lightweight OBJ meshes (< 1.5 MB) to local Saved 3D Assets library
    if (objText.length < 1_500_000) {
      setSavedAssets((prev) => {
        const entry: SavedAssetEntry = {
          id: nextLayerId(),
          name,
          triangles,
          savedAt: new Date().toISOString(),
          objText,
        };
        const next = [entry, ...prev.filter((a) => a.name !== name)].slice(0, 12);
        try {
          localStorage.setItem("holodisc.saved3dAssets.v1", JSON.stringify(next));
        } catch {
          // Ignore quota errors
        }
        return next;
      });
    }
  }, []);

  const importMeshFromFile = useCallback(
    async (file: File) => {
      const jobId = enqueueJob("meshImport", `Import 3D · ${file.name}`, "Parsing geometry…");
      try {
        const buf = await file.arrayBuffer();
        const lower = file.name.toLowerCase();
        let mesh: Mesh;
        let objText: string;
        let openPrep = false;

        if (lower.endsWith(".glb")) {
          mesh = parseGlbMesh(buf, file.name);
          objText = meshToObjText(mesh);
        } else if (lower.endsWith(".ply")) {
          const parsed = parsePlyMeshOrSplat(buf, file.name);
          mesh = parsed.mesh;
          objText = meshToObjText(mesh);
          openPrep = parsed.isSplat;
        } else if (lower.endsWith(".splat")) {
          const parsed = parseSplatFile(buf, file.name);
          mesh = parsed.mesh;
          objText = meshToObjText(mesh);
          openPrep = true;
        } else {
          const parsed = parseMeshFile(file.name, buf);
          mesh = parsed.mesh;
          objText = parsed.objText;
        }

        const cleanName = file.name.replace(/\.(obj|stl|glb|ply|splat)$/i, "");
        const triCount = Math.round(mesh.indices.length / 3);
        updateJob(jobId, { status: "done", progress: 100, detail: `${triCount.toLocaleString()} tris` });

        if (openPrep) {
          setSplatPrepTarget({ mesh, name: cleanName });
          setStatusNotice({
            kind: "info",
            text: `Loaded ${cleanName} (${triCount.toLocaleString()} tris) — trim & straighten before placing.`,
          });
          return;
        }

        addLayer(
          createShapeLayer("star", {
            name: cleanName,
            customMesh: mesh,
            objText,
          }),
        );
        saveMeshAsset(cleanName, objText, triCount);
        setStatusNotice({
          kind: "ok",
          text: `Imported ${mesh.name} (${triCount.toLocaleString()} triangles).`,
        });
      } catch (err) {
        updateJob(jobId, { status: "failed", progress: 0, error: String(err) });
        setStatusNotice({ kind: "error", text: String(err) });
      }
    },
    [addLayer, enqueueJob, updateJob, saveMeshAsset],
  );

  const rebuildImageLayer3D = useCallback(
    async (
      layer: StudioLayer,
      targetMode: Image3DMode,
      opts: { forceNeuralCutout?: boolean; thickness?: number; bevel?: number } = {},
    ) => {
      const sourceUrl = opts.forceNeuralCutout
        ? (layer.imageDataUrl ?? layer.cutoutDataUrl)
        : (layer.cutoutDataUrl ?? layer.imageDataUrl);
      if (!sourceUrl) return;
      const thickness = opts.thickness ?? layer.extrudeThickness ?? DEFAULT_SILHOUETTE_EXTRUDE.thickness;
      const bevel = opts.bevel ?? layer.extrudeBevel ?? DEFAULT_SILHOUETTE_EXTRUDE.bevel;

      const jobId = enqueueJob(
        "photo3D",
        `${targetMode === "extrude3D" ? "3D Extrude" : "Photo Depth"} · ${layer.name}`,
        opts.forceNeuralCutout ? "Running BiRefNet-lite neural background cutout..." : "Rebuilding 3D geometry...",
      );
      try {
        const isSvg = sourceUrl.startsWith("data:image/svg");
        const cutout = await removeBackgroundSota(sourceUrl, {
          forceNeural: opts.forceNeuralCutout,
          isSvg,
          onProgress: (pct, detail) => updateJob(jobId, { progress: pct, detail }),
        });

        let mesh: StudioLayer["customMesh"];
        if (targetMode === "extrude3D") {
          updateJob(jobId, { progress: 90, detail: "Extruding 3D silhouette..." });
          mesh = extrudeSilhouetteTo3DMesh(
            cutout.rgba,
            cutout.width,
            cutout.height,
            { thickness, bevel, resolution: 128 },
            layer.name,
          );
        } else {
          updateJob(jobId, { progress: 75, detail: "Estimating depth & camera-space surface normals..." });
          const keys = loadStoredApiKeys();
          const perception = await estimateDepthAndNormals(cutout.cutoutDataUrl, keys.gemini || undefined, 320);
          mesh = buildNormalGuidedReliefMesh(
            perception.depth,
            perception.normalMap,
            { resolution: 144, reliefDepth: 0.48, backgroundCutoff: 0.08 },
            layer.name,
          );
        }

        const objText = mesh ? meshToObjText(mesh) : layer.objText;
        commitDoc((prev) => ({
          ...prev,
          layers: prev.layers.map((l) =>
            l.id === layer.id
              ? {
                  ...l,
                  kind: "model3D",
                  customMesh: mesh,
                  objText,
                  image3DMode: targetMode,
                  extrudeThickness: thickness,
                  extrudeBevel: bevel,
                  cutoutDataUrl: cutout.cutoutDataUrl,
                  cutoutBackend: cutout.backend,
                }
              : l,
          ),
        }));
        updateJob(jobId, {
          status: "done",
          progress: 100,
          detail:
            targetMode === "extrude3D"
              ? `3D silhouette ready (${cutout.backend})`
              : `3D photo depth relief ready (${cutout.backend})`,
        });
      } catch (err) {
        updateJob(jobId, { status: "failed", progress: 0, error: String(err) });
        setStatusNotice({ kind: "error", text: String(err) });
      }
    },
    [commitDoc, enqueueJob, updateJob],
  );

  const importImageFromFile = useCallback(
    (file: File) => {
      const isCdEtching = doc.format === "cdr700";
      const reader = new FileReader();
      reader.onload = async () => {
        const cleanName = file.name.replace(/\.[^.]+$/, "");
        const isSvg = file.name.toLowerCase().endsWith(".svg") || file.type === "image/svg+xml";
        const jobId = isCdEtching
          ? undefined
          : enqueueJob(
              "photo3D",
              `Cutout & 3D · ${cleanName}`,
              "Cutting out background & analyzing shape...",
            );
        try {
          const dataUrl = String(reader.result);
          if (isCdEtching) {
            const ras = await rasterizeImageDataUrl(dataUrl);
            addLayer({
              id: nextLayerId(),
              name: cleanName,
              kind: "design2D",
              isVisible: true,
              fillMode: "cover",
              radiusMm: 41,
              angleDeg: 90,
              scale: 12,
              rotationDeg: 0,
              yaw3DDeg: 0,
              pitch3DDeg: 0,
              roll3DDeg: 0,
              depthScale: 1.0,
              zOffsetMm: 0.0,
              curveAroundDisc: false,
              curveStrength: 0,
              carrierPeriodUm: 1.19,
              spectralTint: "neutral",
              stereoViewMask: 0xff,
              symmetryMode: "none",
              repeatCount: 1,
              symmetrySpacing: 1,
              coverZoom: 0.72,
              coverOffsetXMm: 0,
              coverOffsetYMm: 0,
              imageDataUrl: dataUrl,
              imageWidth: ras.width,
              imageHeight: ras.height,
              imageLuma: ras.luma,
              imageAlpha: ras.alpha,
            });
            setStatusNotice({ kind: "ok", text: `Imported 2D artwork ${file.name}.` });
            return;
          }

          const cutout = await removeBackgroundSota(dataUrl, {
            isSvg,
            onProgress: (pct, detail) => {
              if (jobId) updateJob(jobId, { progress: pct, detail });
            },
          });
          const mode = cutout.recommendedMode;
          const thickness = DEFAULT_SILHOUETTE_EXTRUDE.thickness;
          const bevel = DEFAULT_SILHOUETTE_EXTRUDE.bevel;

          let mesh: StudioLayer["customMesh"];
          if (mode === "extrude3D") {
            if (jobId) updateJob(jobId, { progress: 90, detail: "Extruding 3D silhouette..." });
            mesh = extrudeSilhouetteTo3DMesh(
              cutout.rgba,
              cutout.width,
              cutout.height,
              { thickness, bevel, resolution: 128 },
              cleanName,
            );
          } else {
            if (jobId) updateJob(jobId, { progress: 78, detail: "Estimating depth & camera-space normals..." });
            const keys = loadStoredApiKeys();
            const perception = await estimateDepthAndNormals(cutout.cutoutDataUrl, keys.gemini || undefined, 320);
            mesh = buildNormalGuidedReliefMesh(
              perception.depth,
              perception.normalMap,
              { resolution: 144, reliefDepth: 0.48, backgroundCutoff: 0.08 },
              cleanName,
            );
          }

          const ras = await rasterizeImageDataUrl(cutout.cutoutDataUrl);
          addLayer({
            id: nextLayerId("img3d"),
            name: cleanName,
            kind: "model3D",
            isVisible: true,
            fillMode: "cover",
            radiusMm: 41,
            angleDeg: 90,
            scale: 14,
            rotationDeg: 0,
            yaw3DDeg: mode === "extrude3D" ? -18 : 0,
            pitch3DDeg: mode === "extrude3D" ? 12 : 0,
            roll3DDeg: 0,
            depthScale: 1.0,
            zOffsetMm: 0.0,
            curveAroundDisc: false,
            curveStrength: 0,
            carrierPeriodUm: 1.19,
            spectralTint: "neutral",
            stereoViewMask: 0xff,
            symmetryMode: "none",
            repeatCount: 1,
            symmetrySpacing: 1,
            coverZoom: 0.72,
            coverOffsetXMm: 0,
            coverOffsetYMm: 0,
            ...(mesh ? { customMesh: mesh, objText: meshToObjText(mesh) } : {}),
            imageDataUrl: dataUrl,
            cutoutDataUrl: cutout.cutoutDataUrl,
            cutoutBackend: cutout.backend,
            image3DMode: mode,
            extrudeThickness: thickness,
            extrudeBevel: bevel,
            imageWidth: ras.width,
            imageHeight: ras.height,
            imageLuma: ras.luma,
            imageAlpha: ras.alpha,
          });
          if (jobId) {
            updateJob(jobId, {
              status: "done",
              progress: 100,
              detail:
                mode === "extrude3D"
                  ? `Cutout (${cutout.backend}) → 3D extrusion ready`
                  : `Cutout (${cutout.backend}) → 3D depth relief ready`,
            });
          }
          setStatusNotice({
            kind: "ok",
            text:
              mode === "extrude3D"
                ? `Cut out & extruded ${file.name} into a 3D hologram.`
                : `Cut out & converted ${file.name} into a 3D depth hologram.`,
          });
        } catch (err) {
          if (jobId) updateJob(jobId, { status: "failed", progress: 0, error: String(err) });
          setStatusNotice({ kind: "error", text: String(err) });
        }
      };
      reader.readAsDataURL(file);
    },
    [addLayer, doc.format, enqueueJob, updateJob],
  );

  const handleDesignAgentDeferred = useCallback(
    (requests: DesignAgentDeferredRequest[]) => {
      const keys = loadStoredApiKeys();
      for (const req of requests) {
        if (req.kind === "meshy3D") {
          setModelPanel("generate");
          setStatusNotice({
            kind: "info",
            text: `Opened Meshy 3D generator for "${req.name}" (${req.prompt.slice(0, 60)}).`,
          });
          continue;
        }
        if (!keys.gemini) {
          setSettingsInitialTab("aiApis");
          setShowSettings(true);
          setStatusNotice({
            kind: "error",
            text: "Add a Gemini API key in Settings to generate Nano Banana 3 depth/prism layers.",
          });
          continue;
        }
        const jobId = enqueueJob(
          "ai3D",
          `${req.kind === "prismLayers" ? "Prism Trio" : "Depth 3D"} · ${req.name}`,
          "Generating Nano Banana 3 artwork & camera-space normals...",
        );
        void (async () => {
          try {
            const framedPrompt =
              req.framing === "discMandala"
                ? `1:1 circular annular hologram mandala of ${req.prompt}, centered around a solid pitch-black (#000000) center hole (inner 41% diameter empty), luminous silver-white relief detail, pure black background, no text.`
                : `High-contrast sculptural bas-relief rendering of ${req.prompt}, centered with generous margin, smooth luminous silver-white shading on solid pitch-black (#000000) background, no text.`;
            const endpoint = `https://generativelanguage.googleapis.com/v1beta/models/gemini-3.1-flash-image:generateContent?key=${encodeURIComponent(keys.gemini)}`;
            const res = await fetch(endpoint, {
              method: "POST",
              headers: { "Content-Type": "application/json" },
              body: JSON.stringify({
                contents: [{ parts: [{ text: framedPrompt }] }],
                generationConfig: { responseModalities: ["IMAGE"] },
              }),
            });
            if (!res.ok) throw new Error(`Gemini image HTTP ${res.status}`);
            const json = (await res.json()) as {
              candidates?: Array<{
                content?: {
                  parts?: Array<{
                    inlineData?: { mimeType?: string; data?: string };
                    inline_data?: { mime_type?: string; data?: string };
                  }>;
                };
              }>;
            };
            const part = json.candidates?.[0]?.content?.parts?.find((p) => p.inlineData?.data || p.inline_data?.data);
            const inline = part?.inlineData ?? part?.inline_data;
            if (!inline?.data) throw new Error("Gemini returned no image.");
            const inlineObj = inline as { mimeType?: string; mime_type?: string; data?: string };
            const mime = inlineObj.mimeType ?? inlineObj.mime_type ?? "image/png";
            const artUrl = `data:${mime};base64,${inline.data}`;

            updateJob(jobId, { progress: 55, detail: "Estimating depth + camera-space normals..." });
            const perception = await estimateDepthAndNormals(artUrl, keys.gemini, 320);
            const mesh = buildNormalGuidedReliefMesh(
              perception.depth,
              perception.normalMap,
              {
                reliefDepth: req.reliefDepth,
                backgroundCutoff: req.backgroundCutoff,
                annularMask: req.framing === "discMandala",
                resolution: 144,
              },
              req.name,
            );
            const objText = meshToObjText(mesh);

            if (req.kind === "prismLayers") {
              for (const bp of STANDARD_PRISM_TRIO) {
                addLayer({
                  id: nextLayerId(),
                  name: `${req.name} · ${bp.name}`,
                  kind: "model3D",
                  isVisible: true,
                  fillMode: "cover",
                  radiusMm: 41,
                  angleDeg: 90,
                  scale: 14,
                  rotationDeg: 0,
                  yaw3DDeg: 0,
                  pitch3DDeg: 0,
                  roll3DDeg: 0,
                  depthScale: bp.depthScale,
                  zOffsetMm: bp.zOffsetMm,
                  curveAroundDisc: false,
                  curveStrength: 0,
                  carrierPeriodUm: 1.19,
                  spectralTint: bp.spectralTint,
                  stereoViewMask: bp.stereoViewMask,
                  symmetryMode: "none",
                  repeatCount: 1,
                  symmetrySpacing: 1,
                  coverZoom: 1,
                  coverOffsetXMm: 0,
                  coverOffsetYMm: 0,
                  customMesh: mesh,
                  objText,
                  ...req.placement,
                }, false);
              }
            } else {
              addLayer({
                id: nextLayerId(),
                name: req.name,
                kind: "model3D",
                isVisible: true,
                fillMode: req.framing === "discMandala" ? "cover" : "ring",
                radiusMm: 41,
                angleDeg: 90,
                scale: 14,
                rotationDeg: 0,
                yaw3DDeg: 0,
                pitch3DDeg: 0,
                roll3DDeg: 0,
                depthScale: 1.2,
                zOffsetMm: 0.5,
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
                customMesh: mesh,
                objText,
                ...req.placement,
              }, req.placement.depthScale === undefined);
            }
            updateJob(jobId, { status: "done", progress: 100, detail: "Added normal-baked 3D relief layer" });
          } catch (err) {
            updateJob(jobId, { status: "failed", progress: 0, error: String(err) });
          }
        })();
      }
    },
    [addLayer, enqueueJob, updateJob],
  );

  const savedDocument = useRef(doc);
  const activeDocument = useRef(doc);
  useLayoutEffect(() => { activeDocument.current = doc; }, [doc]);

  const switchProject = useCallback(async (nextDoc: StudioDocument) => {
    const current = activeDocument.current;
    try {
      if (savedDocument.current !== current && !(await confirmDiscardProject(current.title))) return false;
      // Do not discard a newer edit or switch while a confirmation was open.
      if (activeDocument.current !== current) return false;
      savedDocument.current = nextDoc;
      dispatchDoc({ type: "open", doc: nextDoc });
      return true;
    } catch (error) {
      setStatusNotice({ kind: "error", text: String(error) });
      return false;
    }
  }, []);

  const handleOpenProject = useCallback(
    async (pickFolder = false) => {
      closePopovers();
      try {
        const path = await pickOpenProjectPath(pickFolder);
        if (!path) return;
        const loaded = await loadProject(path);
        const restoredLayers: StudioLayer[] = [];
        for (const l of loaded.layers) {
          const baseLayer: StudioLayer = {
            id: l.id || nextLayerId(),
            name: l.name || "Layer",
            kind:
              l.kind === "curvedText3D"
                ? "curvedText3D"
                : l.kind === "design2D"
                  ? "design2D"
                  : "model3D",
            isVisible: l.isVisible ?? true,
            fillMode: l.fillMode === "cover" ? "cover" : "ring",
            radiusMm: l.radiusMm ?? 41,
            angleDeg: l.angleDeg ?? 90,
            scale: l.scale ?? 10,
            rotationDeg: l.rotationDeg ?? 0,
            yaw3DDeg: l.yaw3DDeg ?? 0,
            pitch3DDeg: l.pitch3DDeg ?? 0,
            roll3DDeg: l.roll3DDeg ?? 0,
            depthScale: l.depthScale ?? 1,
            zOffsetMm: l.zOffsetMm ?? 0,
            curveAroundDisc: l.curveAroundDisc ?? l.kind === "curvedText3D",
            curveStrength: l.curveStrength ?? 1,
            carrierPeriodUm: l.carrierPeriodUm ?? 1.19,
            spectralTint: (l.spectralTint as SpectralTint) || "neutral",
            stereoViewMask: l.stereoViewMask ?? 0xff,
            ...groupFields(l),
            symmetryMode: (l.symmetryMode as SymmetryMode) || "none",
            repeatCount: l.repeatCount ?? 1,
            symmetrySpacing: l.symmetrySpacing ?? 1,
            coverZoom: l.coverZoom ?? 1,
            coverOffsetXMm: l.coverOffsetXMm ?? 0,
            coverOffsetYMm: l.coverOffsetYMm ?? 0,
            modelId: (l.modelId as ShapeId) || "star",
            objText: l.objText,
            text: l.text ? { ...l.text, arcSpanDeg: l.text.arcSpanDeg ?? undefined } : undefined,
            imageDataUrl: l.imageDataUrl,
          };
          if (baseLayer.kind === "model3D" && l.objText) {
            try {
              baseLayer.customMesh = parseObjMesh(l.objText, baseLayer.name);
            } catch {
              // Fall back to starter shape
            }
          }
          if (baseLayer.kind === "design2D" && l.imageDataUrl) {
            try {
              const ras = await rasterizeImageDataUrl(l.imageDataUrl);
              baseLayer.imageWidth = ras.width;
              baseLayer.imageHeight = ras.height;
              baseLayer.imageLuma = ras.luma;
              baseLayer.imageAlpha = ras.alpha;
            } catch {
              // Ignore invalid bitmap data
            }
          }
          restoredLayers.push(baseLayer);
        }

        const nextDoc: StudioDocument = {
          title: loaded.title || "Untitled HoloDisc",
          format:
            loaded.discFormat === "cdr700" || loaded.mediaPreset === "cdR700"
              ? "cdr700"
              : loaded.discFormat === "dvdr47" || loaded.mediaPreset === "dvdR47" ? "dvdr" : "bdr",
          mediaPreset: (loaded.mediaPreset as MediaPreset) || "cmcmagBA5",
          renderStyle:
            loaded.renderStyle === "sculpted3D" || loaded.renderStyle === "crispHologram"
              ? loaded.renderStyle
              : "stereoParallax3D",
          stereoViewPreset: parseStereoViewPreset(loaded.stereoViewPreset) ?? "continuousFullBand8",
          stereoProjection: parseStereoProjectionMode(loaded.stereoProjectionMode),
          // A project without the field takes the Settings → Optical Drive Smart Trim default.
          smartTrimOuterBlank:
            typeof loaded.trimUnusedOuterMargin === "boolean"
              ? loaded.trimUnusedOuterMargin
              : loadDriveSmartTrim(),
          tileGrid: loaded.tileGrid
            ? normalizeTileGrid(loaded.tileGrid as Partial<TileGridConfig>)
            : undefined,
          views: Math.max(4, Math.min(24, loaded.views || 16)),
          lightElevationDeg: Math.max(5, Math.min(85, loaded.lightElevationDeg || 35)),
          lightAzimuthDeg: loaded.lightAzimuthDeg ?? 225,
          spiralShearTrimDeg: loaded.spiralShearTrimDeg ?? 0,
          span:
            loaded.discSpan === "lab" ||
            loaded.discSpan === "band" ||
            loaded.discSpan === "track" ||
            loaded.discSpan === "quickRing" ||
            loaded.discSpan === "halfDisc" ||
            loaded.discSpan === "full"
              ? loaded.discSpan
              : "full",
          layers: normalizeGroups(restoredLayers),
        };
        if (!(await switchProject(nextDoc))) return;
        setSelectedLayerId(restoredLayers[0]?.id ?? null);
        setSelectedLayerIds(restoredLayers[0] ? [restoredLayers[0].id] : []);
        setShowHome(false);
        setStatusNotice({
          kind: "ok",
          text: `Opened ${nextDoc.title} (${restoredLayers.length} layers).`,
        });
      } catch (err) {
        setStatusNotice({ kind: "error", text: String(err) });
      }
    },
    [closePopovers, switchProject],
  );

  const handleSaveProject = useCallback(async () => {
    closePopovers();
    try {
      const path = await pickSaveProjectPath(
        doc.title.replace(/[^A-Za-z0-9_-]+/g, "_") || "HoloDisc",
      );
      if (!path) return;
      const savedPath = await saveProject(path, serializeDocument(doc));
      if (activeDocument.current === doc) savedDocument.current = doc;
      setStatusNotice({ kind: "ok", text: `Saved project to ${savedPath}` });
    } catch (err) {
      setStatusNotice({ kind: "error", text: String(err) });
    }
  }, [doc, closePopovers]);

  const handleSaveToLibrary = useCallback(async () => {
    closePopovers();
    try {
      const saved = await saveProjectToLibrary(serializeDocument(doc));
      if (activeDocument.current === doc) savedDocument.current = doc;
      await refreshSavedProjects();
      setStatusNotice({ kind: "ok", text: `Saved "${saved.title}" to Projects Library.` });
    } catch (err) {
      setStatusNotice({ kind: "error", text: String(err) });
    }
  }, [doc, closePopovers, refreshSavedProjects]);

  const handleOpenProjectPath = useCallback(
    async (path: string) => {
      try {
        const loaded = await loadProject(path);
        const restoredLayers: StudioLayer[] = [];
        for (const l of loaded.layers) {
          const baseLayer: StudioLayer = {
            id: l.id || nextLayerId(),
            name: l.name || "Layer",
            kind:
              l.kind === "curvedText3D"
                ? "curvedText3D"
                : l.kind === "design2D"
                  ? "design2D"
                  : "model3D",
            isVisible: l.isVisible ?? true,
            fillMode: l.fillMode === "cover" ? "cover" : "ring",
            radiusMm: l.radiusMm ?? 41,
            angleDeg: l.angleDeg ?? 90,
            scale: l.scale ?? 10,
            rotationDeg: l.rotationDeg ?? 0,
            yaw3DDeg: l.yaw3DDeg ?? 0,
            pitch3DDeg: l.pitch3DDeg ?? 0,
            roll3DDeg: l.roll3DDeg ?? 0,
            depthScale: l.depthScale ?? 1,
            zOffsetMm: l.zOffsetMm ?? 0,
            curveAroundDisc: l.curveAroundDisc ?? l.kind === "curvedText3D",
            curveStrength: l.curveStrength ?? 1,
            carrierPeriodUm: l.carrierPeriodUm ?? 1.19,
            spectralTint: (l.spectralTint as SpectralTint) || "neutral",
            stereoViewMask: l.stereoViewMask ?? 0xff,
            ...groupFields(l),
            symmetryMode: (l.symmetryMode as SymmetryMode) || "none",
            repeatCount: l.repeatCount ?? 1,
            symmetrySpacing: l.symmetrySpacing ?? 1,
            coverZoom: l.coverZoom ?? 1,
            coverOffsetXMm: l.coverOffsetXMm ?? 0,
            coverOffsetYMm: l.coverOffsetYMm ?? 0,
            modelId: (l.modelId as ShapeId) || "star",
            objText: l.objText,
            text: l.text ? { ...l.text, arcSpanDeg: l.text.arcSpanDeg ?? undefined } : undefined,
            imageDataUrl: l.imageDataUrl,
          };
          if (baseLayer.kind === "model3D" && l.objText) {
            try {
              baseLayer.customMesh = parseObjMesh(l.objText, baseLayer.name);
            } catch {
              // fallback
            }
          }
          if (baseLayer.kind === "design2D" && l.imageDataUrl) {
            try {
              const ras = await rasterizeImageDataUrl(l.imageDataUrl);
              baseLayer.imageWidth = ras.width;
              baseLayer.imageHeight = ras.height;
              baseLayer.imageLuma = ras.luma;
              baseLayer.imageAlpha = ras.alpha;
            } catch {
              // ignore
            }
          }
          restoredLayers.push(baseLayer);
        }
        const nextDoc: StudioDocument = {
          title: loaded.title || "Untitled HoloDisc",
          format:
            loaded.discFormat === "cdr700" || loaded.mediaPreset === "cdR700"
              ? "cdr700"
              : loaded.discFormat === "dvdr47" || loaded.mediaPreset === "dvdR47" ? "dvdr" : "bdr",
          mediaPreset: (loaded.mediaPreset as MediaPreset) || "cmcmagBA5",
          renderStyle:
            loaded.renderStyle === "sculpted3D" || loaded.renderStyle === "crispHologram"
              ? loaded.renderStyle
              : "stereoParallax3D",
          stereoViewPreset: parseStereoViewPreset(loaded.stereoViewPreset) ?? "continuousFullBand8",
          stereoProjection: parseStereoProjectionMode(loaded.stereoProjectionMode),
          // A project without the field takes the Settings → Optical Drive Smart Trim default.
          smartTrimOuterBlank:
            typeof loaded.trimUnusedOuterMargin === "boolean"
              ? loaded.trimUnusedOuterMargin
              : loadDriveSmartTrim(),
          tileGrid: loaded.tileGrid
            ? normalizeTileGrid(loaded.tileGrid as Partial<TileGridConfig>)
            : undefined,
          views: Math.max(4, Math.min(24, loaded.views || 16)),
          lightElevationDeg: Math.max(5, Math.min(85, loaded.lightElevationDeg || 35)),
          lightAzimuthDeg: loaded.lightAzimuthDeg ?? 225,
          spiralShearTrimDeg: loaded.spiralShearTrimDeg ?? 0,
          span:
            loaded.discSpan === "lab" ||
            loaded.discSpan === "band" ||
            loaded.discSpan === "track" ||
            loaded.discSpan === "quickRing" ||
            loaded.discSpan === "halfDisc" ||
            loaded.discSpan === "full"
              ? loaded.discSpan
              : "full",
          layers: normalizeGroups(restoredLayers),
        };
        if (!(await switchProject(nextDoc))) return;
        selectLayer(restoredLayers[0]?.id ?? null, false);
        setShowHome(false);
        setStatusNotice({ kind: "ok", text: `Opened ${nextDoc.title}.` });
      } catch (err) {
        setStatusNotice({ kind: "error", text: String(err) });
      }
    },
    [selectLayer, switchProject],
  );

  const buildNativeStreamSpec = useCallback(async (overrideClusters?: number, profile?: DriveProfile): Promise<HologramStreamSpec> => {
    if (!isoPlan) throw new Error("ISO plan is unavailable.");
    // A drive profile is scoped to this burn. ISO exports and saved projects keep their own settings.
    const source = profile ? { ...doc, mediaPreset: profile.mediaPreset, spiralShearTrimDeg: profile.spiralShearTrimDeg } : doc;
    const coverage = profile ? planIso({
      ...studioStock(source), mode: "hologram", format: source.format, clusters: targetClusters,
      volumeId: source.title, mediaPosition,
    }).coveredRadiusMm : isoPlan.coveredRadiusMm;
    const effectiveClusters = overrideClusters ?? targetClusters;
    // Generate cluster 0 (64 KiB ISO-9660 volume descriptors) in <1 ms;
    // native Rust CHoloDiscFast streams clusters 1..totalClusters directly in RAM at >400 MB/s.
    let cluster0: Uint8Array | null = null;
    for await (const chunk of generateIsoClustersAsync({
      ...studioStock(source),
      mode: "hologram",
      format: doc.format,
      clusters: effectiveClusters,
      field,
      volumeId: doc.title,
      media: [],
      mediaPosition,
    })) {
      cluster0 = chunk.bytes;
      break;
    }
    if (!cluster0) throw new Error("Failed to build ISO-9660 cluster 0 metadata.");

    const lut = doc.format === "cdr700"
      ? undefined
      : buildOpticalLutPayload(source, field, animationConfig, { burnMaster: true });
    const fieldGeometry = lut ?? field;
    const fieldSource = lut?.centerBrightness ?? field.field;
    const fieldU8 = new Array<number>(fieldSource.length);
    for (let i = 0; i < fieldSource.length; i++) {
      fieldU8[i] = Math.max(0, Math.min(255, Math.round(fieldSource[i] * 255)));
    }

    const directPhysicalTrim =
      Boolean(doc.smartTrimOuterBlank) &&
      doc.span === "full" &&
      overrideClusters === undefined;
    return {
      format: doc.format,
      totalClusters: effectiveClusters,
      radialBins: fieldGeometry.radialBins,
      angularBins: fieldGeometry.angularBins,
      rMinMm: fieldGeometry.rMinMm,
      rMaxMm: fieldGeometry.rMaxMm,
      // Direct physical radius mapping when Smart Trim truncates trailing blank rings so artwork stays true-to-scale.
      rCov0Mm: directPhysicalTrim ? fieldGeometry.rMinMm : coverage[0],
      rCov1Mm: directPhysicalTrim ? fieldGeometry.rMaxMm : coverage[1],
      usesDirectPhysicalRadius,
      carrierBytes: field.cell ? [...field.cell.carrier.bytes] : [0xaa],
      fillerBytes: field.cell ? [...field.cell.filler.bytes] : [0x00],
      fieldU8,
      metadataCluster0: Array.from(cluster0),
      ...(lut ? {
        cellKind: Array.from(lut.cellKind),
        cellByte: Array.from(lut.cellByte),
        cellStep: Array.from(lut.cellStep),
        cellCarrierOffset: lut.cellCarrierOffset ? Array.from(lut.cellCarrierOffset) : undefined,
        cellCarrierLen: lut.cellCarrierLen ? Array.from(lut.cellCarrierLen) : undefined,
        carrierPool: lut.carrierPool ? Array.from(lut.carrierPool) : undefined,
        animCarrierCount: lut.hasAnimation ? lut.animCarrierCount : undefined,
        animPatternCount: lut.hasAnimation ? lut.animPatternCount : undefined,
        animPatternIndex: lut.hasAnimation ? Array.from(lut.animPatternIndex) : undefined,
        animPatternWeights: lut.hasAnimation ? Array.from(lut.animPatternWeights) : undefined,
        animCarrierOffsets: lut.hasAnimation ? Array.from(lut.animCarrierOffsets) : undefined,
        animCarrierLens: lut.hasAnimation ? Array.from(lut.animCarrierLens) : undefined,
        animCarrierPool: lut.hasAnimation ? Array.from(lut.animCarrierPool) : undefined,
        animCarrierPeriodsUm: lut.hasAnimation ? Array.from(lut.animCarrierPeriodsUm) : undefined,
        useViterbiTrellis: lut.useViterbiTrellis,
        stereoCosineWarp: lut.stereoCosineWarp,
        stereoSectorCount: lut.stereoSectorCount,
        stereoSectorCenterRad: lut.stereoSectorCenterRad,
        trellisDarkPeriodUm: lut.trellisDarkPeriodUm,
        trellisBlockGroup: lut.trellisBlockGroup,
        stereoMaxBasePeriodUm: lut.stereoMaxBasePeriodUm,
      } : {}),
      mediaPreset: source.mediaPreset,
      spiralShearTrimDeg: source.spiralShearTrimDeg,
      volumeId: doc.title || "HOLODISC",
      mixtapeFiles: diskMixtapeFiles.length > 0 ? diskMixtapeFiles : undefined,
      mediaPosition,
    };
  }, [isoPlan, doc, targetClusters, field, animationConfig, diskMixtapeFiles, mediaPosition, usesDirectPhysicalRadius]);

  const streamIsoToPath = useCallback(
    async (targetPath: string, profile?: DriveProfile): Promise<string> => {
      const openedPath = await createIsoStream(targetPath);
      try {
        let written = 0;
        const batch: Uint8Array[] = [];
        let batchBytes = 0;
        const flushBatch = async () => {
          if (batch.length === 0) return;
          const merged = new Uint8Array(batchBytes);
          let off = 0;
          for (const b of batch) {
            merged.set(b, off);
            off += b.length;
          }
          batch.length = 0;
          batchBytes = 0;
          await writeIsoChunk(openedPath, merged);
        };

        for await (const chunk of generateIsoClustersAsync({
          ...studioStock(profile ? { ...profile, format: doc.format } : doc),
          mode: "hologram",
          format: doc.format,
          clusters: targetClusters,
          field,
          volumeId: doc.title,
          radialMapping: usesDirectPhysicalRadius ? "physical" : "compressed",
          media: mediaFiles,
          mediaPosition,
        })) {
          batch.push(chunk.bytes);
          batchBytes += chunk.bytes.length;
          written++;
          if (batch.length >= 16) {
            await flushBatch();
            setBusyMessage(`Encoding optical ISO (${written} / ${targetClusters} clusters)...`);
          }
        }
        await flushBatch();
      } finally {
        await closeIsoStream(openedPath);
      }
      return openedPath;
    },
    [doc.format, doc.title, doc.mediaPreset, doc.spiralShearTrimDeg, targetClusters, field, mediaFiles, mediaPosition, usesDirectPhysicalRadius],
  );

  const handleExportIso = useCallback(async () => {
    closePopovers();
    if (!isoPlan) return;
    setStatusNotice(null);
    if (!isTauriRuntime()) {
      setBusyMessage("Generating preview ISO...");
      try {
        const chunks: ArrayBuffer[] = [];
        for await (const chunk of generateBrowserIsoClusters(doc, isoPlan.clusters, {
          field,
          media: mediaFiles,
          mediaPosition,
        })) {
          chunks.push(chunk.bytes.slice().buffer);
        }
        const blob = new Blob(chunks, { type: "application/octet-stream" });
        const url = URL.createObjectURL(blob);
        const a = document.createElement("a");
        a.href = url;
        a.download = `${doc.title.toLowerCase().replace(/[^a-z0-9]+/g, "-")}-${doc.format}.iso`;
        a.click();
        URL.revokeObjectURL(url);
        setStatusNotice({ kind: "ok", text: "Exported preview ISO." });
      } finally {
        setBusyMessage(null);
      }
      return;
    }

    try {
      const savePath = await pickSaveIsoPath(
        `${doc.title.replace(/[^A-Za-z0-9_-]+/g, "_") || "holodisc"}-${doc.format}.iso`,
      );
      if (!savePath) return;
      const jobId = enqueueJob("isoExport", `Export ISO · ${doc.title || "HOLODISC"}`, "Encoding optical spiral…");
      setBusyMessage("Writing optical ISO (native Rust encoder)...");
      try {
        const outPath =
          mediaFiles.length === 0
            ? await exportHologramIso(savePath, await buildNativeStreamSpec())
            : await streamIsoToPath(savePath);
        updateJob(jobId, { status: "done", progress: 100, detail: `Saved ${outPath}` });
        setStatusNotice({ kind: "ok", text: `Exported ISO image to ${outPath}` });
      } catch (innerErr) {
        updateJob(jobId, { status: "failed", progress: 0, error: String(innerErr) });
        throw innerErr;
      }
    } catch (err) {
      setStatusNotice({ kind: "error", text: String(err) });
    } finally {
      setBusyMessage(null);
    }
  }, [
    closePopovers,
    isoPlan,
    doc,
    field,
    mediaFiles,
    mediaPosition,
    buildNativeStreamSpec,
    streamIsoToPath,
    enqueueJob,
    updateJob,
  ]);

  const handlePickMixtapeFiles = useCallback(async () => {
    if (isTauriRuntime()) {
      try {
        const picked = await pickMixtapePaths();
        if (picked.length > 0) {
          setDiskMixtapeFiles((prev) => [...prev, ...picked]);
          setStatusNotice({
            kind: "ok",
            text: `Added ${picked.length} disk file(s) for zero-RAM Mixtape streaming.`,
          });
        }
      } catch (err) {
        setStatusNotice({ kind: "error", text: String(err) });
      }
      return;
    }
    mixtapeInputRef.current?.click();
  }, []);

  const handleDropFiles = useCallback(
    (files: File[]) => {
      for (const file of files) {
        const lower = file.name.toLowerCase();
        if (/\.(obj|stl|glb|ply|splat)$/i.test(lower)) {
          void importMeshFromFile(file);
        } else if (/\.(png|jpg|jpeg|webp|svg)$/i.test(lower)) {
          importImageFromFile(file);
        } else if (lower.endsWith(".json") || lower.endsWith(".holodisc")) {
          const reader = new FileReader();
          reader.onload = () => {
            try {
              const parsed = JSON.parse(String(reader.result)) as HoloDiscProjectPayload;
              if (parsed && Array.isArray(parsed.layers)) {
                setStatusNotice({
                  kind: "info",
                  text: `Use File → Open Project to load ${file.name} with binary mesh assets.`,
                });
              }
            } catch {
              // ignore
            }
          };
          reader.readAsText(file);
        }
      }
    },
    [importMeshFromFile, importImageFromFile],
  );

  async function handleDriveTest(burnSpeed: BurnSpeed, key: string | null) {
    const drive = drives.find((candidate) => candidate.id === selectedDriveId);
    if (doc.format !== "bdr" || !drive || drive.isVirtual ||
        !probe?.ready || !probe.isBlank || probe.profile !== 0x41 || burnSpeed === "max" || busyMessage || burnProgress) return;
    let clusters = 0;
    try {
      const chosen = await chooseDriveTest(drive.displayName, burnSpeed, key);
      if (!chosen) return;
      clusters = chosen.clusters;
      setDriveTest({ key: chosen.parallax ? null : key, mediaPreset: chosen.mediaPreset, tag: chosen.tag });
      setBurnProjectTitle(chosen.label);
      setBusyMessage("Checking the drive and disc…");
      const current = (await listDrives()).find((item) => item.id === selectedDriveId);
      const fresh = current ? await probeDrive(selectedDriveId) : null;
      if (!current || current.isVirtual || !fresh?.ready || !fresh.isBlank || fresh.profile !== 0x41 ||
          fresh.detectedFormat !== "bdr" || fresh.mediaId !== probe.mediaId ||
          current.vendor !== drive.vendor || current.product !== drive.product || current.revision !== drive.revision ||
          profileKey(current, fresh, burnSpeed) !== key) {
        throw new Error("The drive or disc changed. Refresh the drive before burning.");
      }
      const result = await burnIsoFile(selectedDriveId, chosen.path, burnSpeed, ejectAfter,
        (progress) => { setBusyMessage(null); setBurnProgress(progress); }, false, "bdr", chosen.tag, key);
      setBurnProgress(result);
    } catch (error) {
      setBurnProgress({
        stage: "failed", clustersWritten: 0, totalClusters: clusters, bytesWritten: 0,
        totalBytes: clusters * 65536, radiusMm: 24, speedMbS: 0, elapsedSecs: 0,
        usedWrite10Fallback: false, message: String(error),
      });
    } finally { setBusyMessage(null); }
  }

  // `burnSpeed` is the speed the Burn sheet shows for the selected drive (its effective speed), so
  // a speed the drive cannot use never rewrites the saved Settings default in `speed`.
  const handleStartBurn = useCallback(
    async (burnSpeed: BurnSpeed, overrideClusters?: number, profile?: DriveProfile) => {
      if (!isoPlan) return;
      setStatusNotice(null);
      setBurnProgress(null);
      setDriveTest(null);
      setBurnProjectTitle(doc.title || "HOLODISC");

      if (!isTauriRuntime()) {
        setStatusNotice({
          kind: "info",
          text: "Run inside the HoloDisc Desktop app (Windows or Linux) for direct SCSI optical burning.",
        });
        return;
      }

      try {
        if (profile) {
          setBusyMessage("Checking the drive and disc…");
          const current = (await listDrives()).find((drive) => drive.id === selectedDriveId);
          const fresh = current ? await probeDrive(selectedDriveId) : null;
          if (doc.format !== "bdr" || profileKey(current, fresh, burnSpeed) !== profile.key) {
            throw new Error("The drive or disc changed. Refresh the drive before burning.");
          }
        }
        let result: BurnProgress;
        if (mediaFiles.length === 0) {
          // Direct native Rust CHoloDiscFast + disk-streaming Mixtape into Win32 SPTI / Linux SG_IO.
          setBusyMessage("Starting optical stream...");
          const spec = await buildNativeStreamSpec(overrideClusters, profile);
          setBusyMessage(null);
          result = await burnHologramStream(
            selectedDriveId,
            spec,
            burnSpeed,
            ejectAfter,
            (progress) => setBurnProgress(progress),
            profile?.key,
          );
        } else {
          setBusyMessage("Packing Hybrid Mixtape ISO stream...");
          const tempIso = await streamIsoToPath("", profile);
          setBusyMessage(null);
          result = await burnIsoFile(
            selectedDriveId,
            tempIso,
            burnSpeed,
            ejectAfter,
            (progress) => setBurnProgress(progress),
            true,
            doc.format,
            undefined,
            profile?.key,
          );
        }
        setBurnProgress(result);
        if (result.stage === "completed" && isTileWallActive(doc.tileGrid)) {
          const doneLabel = tileLabel(doc.tileGrid.activeCol, doc.tileGrid.activeRow);
          setDoc((prev) => {
            if (!isTileWallActive(prev.tileGrid)) return prev;
            return {
              ...prev,
              tileGrid: {
                ...prev.tileGrid,
                tileStatus: {
                  ...prev.tileGrid.tileStatus,
                  [doneLabel]: "burned",
                },
              },
            };
          });
        }
        setStatusNotice({
          kind: result.stage === "completed" ? "ok" : "info",
          text: result.message,
        });
      } catch (err) {
        const msg = String(err);
        setBurnProgress((prev) => ({
          stage: "failed",
          clustersWritten: prev?.clustersWritten ?? 0,
          totalClusters: prev?.totalClusters ?? Math.floor(isoPlan.totalBytes / 65536),
          bytesWritten: prev?.bytesWritten ?? 0,
          totalBytes: prev?.totalBytes ?? isoPlan.totalBytes,
          radiusMm: prev?.radiusMm ?? 24.0,
          speedMbS: 0,
          elapsedSecs: prev?.elapsedSecs ?? 0,
          usedWrite10Fallback: prev?.usedWrite10Fallback ?? false,
          message: msg,
        }));
        setStatusNotice({ kind: "error", text: msg });
      } finally {
        setBusyMessage(null);
      }
    },
    [
      isoPlan,
      doc.title,
      mediaFiles.length,
      buildNativeStreamSpec,
      streamIsoToPath,
      selectedDriveId,
      ejectAfter,
    ],
  );

  const isBurning =
    burnProgress !== null && !["completed", "cancelled", "failed"].includes(burnProgress.stage);

  /**
   * Single entry point that opens the Burn sheet (Burn pill, drive menu, Ctrl+B, queue drawer).
   * With Settings → Review Council "Auto-review before burn" on, a new burn attempt opens the
   * Multi-Agent Review first and continues to the Burn sheet once when that review closes.
   * Viewing a running burn session never asks for a review.
   */
  const openBurnSheet = useCallback(
    (options: { viewSession?: boolean } = {}) => {
      const burnBusy = isBurning || busyMessage !== null;
      if (!options.viewSession && !burnBusy && loadReviewCouncilPrefs().autoReviewBeforeBurn) {
        reviewThenBurnRef.current = true;
        setShowBurnSheet(false);
        setShowReviewModal(true);
        return;
      }
      reviewThenBurnRef.current = false;
      setShowBurnSheet(true);
    },
    [isBurning, busyMessage],
  );

  /** Closes the Review modal; a review that gated a burn attempt continues to the Burn sheet once. */
  const closeReviewModal = useCallback((continueToBurn: boolean = true) => {
    setShowReviewModal(false);
    if (!reviewThenBurnRef.current) return;
    reviewThenBurnRef.current = false;
    if (continueToBurn) setShowBurnSheet(true);
  }, []);

  // Layer Mirror / Snap actions shared by the inspector buttons and Ctrl+Alt+M / Ctrl+Alt+R
  const mirrorSelectedLayer = useCallback(() => {
    if (!selectedLayer) return;
    if (selectedLayer.symmetryMode === "none") {
      updateSelectedLayer({ symmetryMode: "mirrorX" });
    } else {
      updateSelectedLayer({ angleDeg: (540 - selectedLayer.angleDeg) % 360 });
    }
  }, [selectedLayer, updateSelectedLayer]);

  const snapSelectedLayer = useCallback(() => {
    if (!selectedLayer) return;
    const rings = [30, 34, 41, 50];
    const snappedR = rings.reduce((best, r) =>
      Math.abs(r - selectedLayer.radiusMm) < Math.abs(best - selectedLayer.radiusMm) ? r : best,
    );
    const snappedAngle = (Math.round(selectedLayer.angleDeg / 45) * 45) % 360;
    updateSelectedLayer({ radiusMm: snappedR, angleDeg: snappedAngle });
  }, [selectedLayer, updateSelectedLayer]);

  const mirrorSelectedLayers = useCallback(() => {
    const sel = new Set(selectedLayerIds);
    if (sel.size === 0) return;
    commitDoc((prev) => ({
      ...prev,
      layers: prev.layers.map((l) =>
        sel.has(l.id) ? { ...l, angleDeg: (180 - l.angleDeg + 360) % 360 } : l,
      ),
    }));
  }, [selectedLayerIds, commitDoc]);

  const snapSelectedLayers = useCallback(() => {
    const sel = new Set(selectedLayerIds);
    if (sel.size === 0) return;
    commitDoc((prev) => ({
      ...prev,
      layers: prev.layers.map((l) =>
        sel.has(l.id)
          ? {
              ...l,
              radiusMm: Math.round(l.radiusMm / 2) * 2,
              angleDeg: Math.round(l.angleDeg / 15) * 15,
            }
          : l,
      ),
    }));
  }, [selectedLayerIds, commitDoc]);

  /** Ctrl+Alt+M (macOS ⌥⌘M): the inspector Mirror action for the current selection. */
  const mirrorSelection = useCallback(() => {
    if (selectedLayerIds.length > 1) {
      mirrorSelectedLayers();
    } else if (selectedLayer && selectedLayer.fillMode !== "cover") {
      mirrorSelectedLayer();
    }
  }, [selectedLayerIds.length, selectedLayer, mirrorSelectedLayers, mirrorSelectedLayer]);

  /** Ctrl+Alt+R (macOS ⌥⌘R): the inspector Snap to Ring action for the current selection. */
  const snapSelectionToRing = useCallback(() => {
    if (selectedLayerIds.length > 1) {
      snapSelectedLayers();
    } else if (selectedLayer && selectedLayer.fillMode !== "cover") {
      snapSelectedLayer();
    }
  }, [selectedLayerIds.length, selectedLayer, snapSelectedLayers, snapSelectedLayer]);

  // Global keyboard shortcuts matching full macOS Studio ergonomics (⌘ → Ctrl on Windows / Linux)
  useEffect(() => {
    const onKeyDown = (e: KeyboardEvent) => {
      const target = e.target as HTMLElement | null;
      const tag = target?.tagName;
      const editing =
        tag === "INPUT" || tag === "TEXTAREA" || tag === "SELECT" || Boolean(target?.isContentEditable);
      const anyModalOpen =
        showBurnSheet ||
        showHome ||
        showSettings ||
        showZoetropeModal ||
        showDepthModal ||
        modelPanel ||
        splatPrepTarget !== null ||
        showDesignAgent ||
        showReviewModal;

      if (e.key === "Escape") {
        setChoosingGroup(false);
        const transientUiOpen =
          showShapeMenu ||
          showTemplatesPopover ||
          showOverflowMenu ||
          showLightPopover ||
          showCameraLockMenu ||
          showDriveMenu ||
          showMixtapePresets ||
          layerContextMenu !== null ||
          editingTitle ||
          renamingLayerId !== null;
        closePopovers();
        setEditingTitle(false);
        setRenamingLayerId(null);
        setShowSettings(false);
        setShowHome(false);
        setShowZoetropeModal(false);
        setShowDepthModal(false);
        setModelPanel(null);
        setSplatPrepTarget(null);
        setShowDesignAgent(false);
        if (showReviewModal) {
          // The Review modal never shares the screen with the Burn sheet; a review that gated a
          // burn attempt continues to the Burn sheet once (the modal's own Escape does the same).
          closeReviewModal();
        } else if (!isBurning) {
          setShowBurnSheet(false);
        }
        // Nothing left to dismiss: clear the layer selection (macOS Design-mode Escape parity).
        // Only text entry blocks it (macOS skips only NSTextView / NSTextField). Sliders, checkboxes and
        // selects keep focus after a click in WebView2 and WebKitGTK, so they must not block it.
        if (
          !transientUiOpen &&
          !anyModalOpen &&
          !isTextEntry(target) &&
          workspaceMode === "design" &&
          (selectedLayer !== null || selectedLayerIds.length > 0)
        ) {
          selectLayer(null);
        }
        return;
      }
      const mod = e.ctrlKey || e.metaKey;
      // Autofill / IME keydown events can arrive without `key`.
      const lower = (e.key ?? "").toLowerCase();
      // Physical letter for the macOS-parity combos when Alt/Option or a non-Latin layout rewrites e.key.
      const letter = /^[a-z]$/.test(lower)
        ? lower
        : /^Key[A-Z]$/.test(e.code ?? "")
          ? e.code.slice(3).toLowerCase()
          : lower;
      // AltGr reaches the page as Ctrl+Alt on many Windows layouts; it types characters, never shortcuts.
      const altGraph = e.getModifierState?.("AltGraph") === true;

      if (mod && e.key === ",") {
        e.preventDefault();
        setShowSettings((v) => !v);
        return;
      }
      // macOS View / Layer menus: ⌃⌘S Toggle Sidebar, ⌥⌘I Toggle Inspector, ⌥⌘M Mirror, ⌥⌘R Snap to Ring
      if (
        mod &&
        e.altKey &&
        !e.shiftKey &&
        (letter === "s" || letter === "i" || letter === "m" || letter === "r")
      ) {
        if (altGraph || editing || anyModalOpen) return;
        e.preventDefault();
        if (letter === "s") setShowSidebar((v) => !v);
        else if (letter === "i") setShowInspector((v) => !v);
        else if (letter === "m") mirrorSelection();
        else snapSelectionToRing();
        return;
      }
      // macOS File / View menus: ⇧⌘S Save As, ⇧⌘D Photo → 3D, ⇧⌘G Meshy, ⇧⌘P Zoetrope, ⇧⌘R Review
      if (mod && e.shiftKey && !e.altKey) {
        if (letter === "s") {
          // Desktop "Save Project…" always asks where to save, so Save As opens the same dialog.
          e.preventDefault();
          if (isTauriRuntime()) void handleSaveProject();
          return;
        }
        if (letter === "d" || letter === "g" || letter === "p" || letter === "r") {
          if (editing || anyModalOpen) return;
          e.preventDefault();
          closePopovers();
          if (letter === "d") setShowDepthModal(true);
          else if (letter === "g") setModelPanel("generate");
          else if (letter === "p") setShowZoetropeModal(true);
          else setShowReviewModal(true);
          return;
        }
      }
      if (mod && lower === "b" && !editing && !anyModalOpen && isoPlan) {
        e.preventDefault();
        openBurnSheet();
        return;
      }
      if (mod && lower === "e" && !editing && !anyModalOpen && isoPlan) {
        e.preventDefault();
        void handleExportIso();
        return;
      }
      if (mod && lower === "j" && !editing && !anyModalOpen) {
        e.preventDefault();
        void ejectDrive(selectedDriveId);
        return;
      }
      if (mod && lower === "n" && !editing && !anyModalOpen) {
        e.preventDefault();
        const blank = withDriveSmartTrimDefault(createDocumentFromTemplate("blank"));
        void switchProject(blank).then(opened => { if (opened) selectLayer(null, false); });
        return;
      }
      if (mod && e.shiftKey && lower === "h" && !editing) {
        e.preventDefault();
        setShowHome((v) => !v);
        return;
      }
      if (mod && e.shiftKey && lower === "t" && !editing && !anyModalOpen) {
        e.preventDefault();
        addLayer(createCurvedTextLayer("HOLODISC"));
        return;
      }
      if (mod && lower === "i" && !editing && !anyModalOpen) {
        e.preventDefault();
        unifiedImportRef.current?.click();
        return;
      }
      if (mod && e.key === "0" && !editing && !anyModalOpen) {
        e.preventDefault();
        setAutoSpin(false);
        setAutoRock(false);
        setSpinDeg(0);
        setCameraAxisLock("free");
        setStereoEye("center");
        applyViewingPreset(viewingPresetId);
        return;
      }
      if (mod && !e.shiftKey && !editing && !anyModalOpen && (e.key === "1" || e.key === "2" || e.key === "3")) {
        e.preventDefault();
        setWorkspaceMode(e.key === "1" ? "design" : e.key === "2" ? "animate" : "mixtape");
        return;
      }
      if (mod && lower === "a" && !editing && !anyModalOpen) {
        e.preventDefault();
        setSelectedLayerIds(doc.layers.map((l) => l.id));
        setSelectedLayerId(doc.layers[0]?.id ?? null);
        return;
      }
      if (mod && !e.shiftKey && !e.altKey && letter === "g" && !editing && !anyModalOpen && workspaceMode === "design") {
        e.preventDefault();
        if (activeGroup) changeGroup();
        else groupSelection();
        return;
      }
      if (mod && lower === "d" && !editing && !anyModalOpen && selectedLayer) {
        e.preventDefault();
        if (selectedLayerIds.length > 1) {
          duplicateSelection();
          return;
        }
        const copy: StudioLayer = {
          ...withoutGroup(selectedLayer),
          id: nextLayerId(),
          name: `${selectedLayer.name} Copy`,
          angleDeg: (selectedLayer.angleDeg + 30) % 360,
          text: selectedLayer.text ? { ...selectedLayer.text } : undefined,
        };
        addLayer(copy, false);
        return;
      }
      if ((e.key === "Delete" || e.key === "Backspace") && !editing && !anyModalOpen && selectedLayerIds.length > 0) {
        e.preventDefault();
        const toRemove = new Set(selectedLayerIds);
        commitDoc((prev) => ({
          ...prev,
          layers: normalizeGroups(prev.layers.filter((l) => !toRemove.has(l.id))),
        }));
        selectLayer(null, false);
        return;
      }
      if (mod && (lower === "z" || lower === "y")) {
        if (anyModalOpen || isTextEntry(target)) return;
        e.preventDefault();
        if (lower === "y" || e.shiftKey) handleRedo();
        else handleUndo();
      } else if (mod && lower === "s") {
        e.preventDefault();
        if (isTauriRuntime()) void handleSaveProject();
      } else if (mod && lower === "k") {
        e.preventDefault();
        setWorkspaceMode("design");
        setInspectorTab("agent");
      } else if (mod && lower === "o") {
        e.preventDefault();
        if (isTauriRuntime()) void handleOpenProject(false);
      } else if (
        e.code === "Space" &&
        !mod &&
        !e.altKey &&
        !e.shiftKey &&
        !editing &&
        !anyModalOpen &&
        !e.defaultPrevented &&
        !spaceActivatesFocusedControl(e.target)
      ) {
        // macOS StudioModel.togglePlayback(): Motion rocks the tilt preview; Design / Files spin the turntable.
        e.preventDefault();
        if (e.repeat) return;
        if (workspaceMode === "animate") setAutoRock((r) => !r);
        else setAutoSpin((s) => !s);
      }
    };
    window.addEventListener("keydown", onKeyDown);
    return () => window.removeEventListener("keydown", onKeyDown);
  }, [
    closePopovers,
    activeGroup,
    changeGroup,
    duplicateSelection,
    groupSelection,
    handleUndo,
    handleRedo,
    handleSaveProject,
    handleOpenProject,
    switchProject,
    handleExportIso,
    commitDoc,
    selectLayer,
    addLayer,
    applyViewingPreset,
    viewingPresetId,
    selectedDriveId,
    selectedLayer,
    selectedLayerIds,
    doc.layers,
    isBurning,
    isoPlan,
    showBurnSheet,
    showHome,
    showSettings,
    showZoetropeModal,
    showDepthModal,
    modelPanel,
    splatPrepTarget,
    showDesignAgent,
    showReviewModal,
    workspaceMode,
    showShapeMenu,
    showTemplatesPopover,
    showOverflowMenu,
    showLightPopover,
    showCameraLockMenu,
    showDriveMenu,
    showMixtapePresets,
    layerContextMenu,
    editingTitle,
    renamingLayerId,
    mirrorSelection,
    snapSelectionToRing,
    openBurnSheet,
    closeReviewModal,
  ]);

  const handleSelectMacosTemplate = async (nextDoc: StudioDocument) => {
    const template = withDriveSmartTrimDefault(nextDoc);
    if (showHome) {
      if (!(await switchProject(template))) return;
    } else {
      commitDoc(() => template);
    }
    selectLayer(nextDoc.layers[0]?.id ?? null, false);
    setWorkspaceMode("design");
    setInspectorTab("inspector");
    setShowHome(false);
    setShowTemplatesPopover(false);
  };

  useEffect(() => {
    if (!pendingTemplate) return;
    if (showTemplatesPopover && !showHome) {
      const selected = templates.find((item) => item.id === pendingTemplate);
      if (!selected) return;
      handleSelectMacosTemplate(selected.createDocument());
    }
    setPendingTemplate(null);
  }, [pendingTemplate, showTemplatesPopover, showHome, templates]);

  const duplicateLayer = (layer: StudioLayer) => {
    const copy: StudioLayer = {
      ...withoutGroup(layer),
      id: nextLayerId(),
      name: `${layer.name} Copy`,
      angleDeg: (layer.angleDeg + 30) % 360,
      text: layer.text ? { ...layer.text } : undefined,
    };
    addLayer(copy, false);
  };

  const removeLayer = (id: string) => {
    const remaining = doc.layers.filter((l) => l.id !== id);
    commitDoc((prev) => ({ ...prev, layers: normalizeGroups(prev.layers.filter((l) => l.id !== id)) }));
    if (selectedLayerId === id) {
      setSelectedLayerId(remaining[0]?.id ?? null);
      setSelectedLayerIds(remaining[0] ? [remaining[0].id] : []);
    } else {
      setSelectedLayerIds((ids) => ids.filter((x) => x !== id));
    }
  };

  const moveLayer = (index: number, delta: -1 | 1) => {
    const target = index + delta;
    if (target < 0 || target >= doc.layers.length) return;
    commitDoc((prev) => {
      const next = [...prev.layers];
      const [item] = next.splice(index, 1);
      next.splice(target, 0, item);
      return { ...prev, layers: next };
    });
  };

  // Drive badge state matching macOS top-right capsule
  const selectedDrive = drives.find((d) => d.id === selectedDriveId) ?? null;
  const isPhysicalDriveReady =
    selectedDrive !== null && !selectedDrive.isVirtual && Boolean(probe?.ready) && Boolean(probe?.isBlank);
  const burnPct =
    burnProgress && burnProgress.totalClusters > 0
      ? Math.round((burnProgress.clustersWritten / burnProgress.totalClusters) * 100)
      : 0;
  const driveStatusText = isBurning
    ? `Burning ${burnPct}%`
    : selectedDrive?.isVirtual
      ? "Dry-Run Ready"
      : selectedDrive
        ? probe?.ready
          ? probe.isBlank
            ? `${probe.profileName} Ready`
            : "Disc Not Blank"
          : "Drive Empty"
        : "Drive Empty";

  // Radial disc map proportions (0 -> 60 mm physical disc)
  const coveredStartMm = isoPlan?.coveredRadiusMm[0] ?? 24;
  const coveredEndMm = isoPlan?.coveredRadiusMm[1] ?? 58;
  const mediaBytes =
    mediaFiles.reduce((acc, f) => acc + f.sizeBytes, 0) +
    diskMixtapeFiles.reduce((acc, f) => acc + f.sizeBytes, 0);
  const totalMixtapeCount = mediaFiles.length + diskMixtapeFiles.length;
  const holoWidthPct = Math.max(8, ((coveredEndMm - coveredStartMm) / 34) * 100);
  const selectedIndex = selectedLayer
    ? doc.layers.findIndex((l) => l.id === selectedLayer.id)
    : -1;
  const animClarity = computeFrameClarity(animationConfig.frameCount, animationConfig.illuminant);

  const groupIds = [...new Set(doc.layers.flatMap(layer => layer.groupId ? [layer.groupId] : []))];
  const copies = activeGroup?.groupRepeatCount ?? 1;
  const spacing = activeGroup?.groupSpacing ?? 1;
  const groupControls = activeGroup ? (
    <section className="insp-section">
      <div className="section-title-row">
        <h2>Group symmetry</h2>
        <button type="button" className="btn btn-compact" onClick={() => changeGroup()} aria-keyshortcuts="Control+G">
          Ungroup
        </button>
      </div>
      <div className="mac-seg-track" role="group" aria-label="Group symmetry">
        {(["None", "Radial"] as const).map(mode => {
          const active = (copies === 1) === (mode === "None");
          return (
            <button type="button" key={mode} className={`mac-seg-btn ${active ? "mac-seg-active" : ""}`}
              aria-pressed={active} onClick={() => !active && changeGroup({ groupRepeatCount: mode === "None" ? 1 : 6 })}>
              {mode}
            </button>
          );
        })}
      </div>
      {copies > 1 && <>
        <InspectorField label="Copies" valueLabel={`${copies}×`} canReset={copies !== 6} onReset={() => changeGroup({ groupRepeatCount: 6 })}>
          <input type="range" min={2} max={16} step={1} aria-label="Copies" value={copies}
            onChange={event => changeGroup({ groupRepeatCount: Number(event.target.value) })} />
        </InspectorField>
        <InspectorField label="Spacing" valueLabel={`${Math.round(spacing * 100)}%`} canReset={spacing !== 1} onReset={() => changeGroup({ groupSpacing: 1 })}>
          <input type="range" min={0.15} max={1} step={0.01} aria-label="Spacing" value={spacing}
            onChange={event => changeGroup({ groupSpacing: Number(event.target.value) })} />
        </InspectorField>
      </>}
    </section>
  ) : !choosingGroup && canGroup(selection) ? (
    <button type="button" className="btn btn-compact" onClick={groupSelection} aria-keyshortcuts="Control+G">
      <IconLayers size={13} /> Group
    </button>
  ) : null;

  if (showHome) {
    const homeEntries: HomeProjectEntry[] = savedProjects.map((p) => ({
      id: p.path,
      title: p.title,
      path: p.path,
      layerCount: p.layerCount,
      modifiedAt: p.savedAtMs,
      renderStyle: (p.renderStyle as RenderStyle) || "stereoParallax3D",
      format: p.discFormat === "cdr700" ? "cdr700" : p.discFormat === "dvdr47" ? "dvdr" : "bdr",
      thumbnailDataUrl: p.thumbnailDataUrl ?? undefined,
    }));
    return (
      <div className="home-fullscreen-wrap">
        <HomeView
          templates={templates}
          projects={homeEntries}
          isTauri={isTauriRuntime()}
          revealLabel={revealInFileManagerLabel(hostPlatform?.os ?? detectInitialPlatform())}
          onOpenProject={(entry) => {
            if (entry.path) void handleOpenProjectPath(entry.path);
          }}
          onRenameProject={(entry, nextTitle) => {
            if (entry.path) void renameSavedProject(entry.path, nextTitle).then(() => refreshSavedProjects());
          }}
          onDuplicateProject={(entry) => {
            if (entry.path) void duplicateSavedProject(entry.path).then(() => refreshSavedProjects());
          }}
          onRevealProject={(entry) => {
            if (entry.path) void revealInFileManager(entry.path);
          }}
          onDeleteProject={(entry) => {
            if (entry.path) void deleteSavedProject(entry.path).then(() => refreshSavedProjects());
          }}
          onSelectTemplate={(_id, nextDoc) => handleSelectMacosTemplate(nextDoc)}
          onNewBlankDisc={() => handleSelectMacosTemplate(createDocumentFromTemplate("blank"))}
          onOpenFile={() => void handleOpenProject(false)}
          onOpenFolder={() => void handleOpenProject(true)}
          onOpenHardware={() => void openExternalUrl("https://www.holodisc.app/#hardware")}
          onOpenSettings={() => {
            setShowHome(false);
            setShowSettings(true);
          }}
          onDropFiles={(files) => {
            setShowHome(false);
            handleDropFiles(files);
          }}
          onClose={() => setShowHome(false)}
        />
      </div>
    );
  }

  return (
    <div
      className={`studio-shell ${!showSidebar ? "studio-shell-no-sidebar" : ""} ${!showInspector ? "studio-shell-no-inspector" : ""}`}
      onClick={() => {
        if (
          showShapeMenu ||
          showTemplatesPopover ||
          showOverflowMenu ||
          showLightPopover ||
          showCameraLockMenu ||
          showDriveMenu ||
          showMixtapePresets ||
          layerContextMenu
        ) {
          closePopovers();
        }
      }}
    >
      {/* Hidden unified file inputs, grouped in one display:none node so the
          .studio-shell grid only lays out the toolbar, sidebar, stage and inspector. */}
      <div hidden style={{ display: "none" }}>
        <input
          ref={meshInputRef}
          type="file"
          accept=".obj,.stl,.glb,.ply,.splat"
          hidden
          onChange={(e) => {
            const file = e.target.files?.[0];
            e.target.value = "";
            if (file) void importMeshFromFile(file);
          }}
        />
        <input
          ref={unifiedImportRef}
          type="file"
          accept=".obj,.stl,.glb,.ply,.splat,.png,.jpg,.jpeg,.webp,.svg"
          hidden
          onChange={(e) => {
            const file = e.target.files?.[0];
            e.target.value = "";
            if (!file) return;
            handleDropFiles([file]);
          }}
        />
        <input
          ref={refPhotoInputRef}
          type="file"
          accept=".png,.jpg,.jpeg,.webp"
          hidden
          onChange={(e) => {
            const file = e.target.files?.[0];
            e.target.value = "";
            if (!file) return;
            const reader = new FileReader();
            reader.onload = () => setReferencePhotoUrl(String(reader.result));
            reader.readAsDataURL(file);
          }}
        />
        <input
          ref={flipbookInputRef}
          type="file"
          accept=".png,.jpg,.jpeg,.webp,.gif"
          multiple
          hidden
          onChange={async (e) => {
            const files = Array.from(e.target.files ?? []);
            e.target.value = "";
            if (files.length === 0) return;
            const frames: ImportedFlipbookFrame[] = [];
            for (const f of files.slice(0, 16)) {
              const dataUrl = await new Promise<string>((resolve) => {
                const r = new FileReader();
                r.onload = () => resolve(String(r.result));
                r.readAsDataURL(f);
              });
              const ras = await rasterizeImageDataUrl(dataUrl);
              frames.push({
                name: f.name,
                width: ras.width,
                height: ras.height,
                luma: ras.luma,
                alpha: ras.alpha,
              });
            }
            setAnimationConfig((prev) => ({
              ...prev,
              mode: prev.mode === "static3D" ? "tiltFlipbook" : prev.mode,
              frameCount: Math.max(2, Math.min(16, frames.length)),
              importedFrames: frames,
            }));
            setStatusNotice({ kind: "ok", text: `Loaded ${frames.length} flipbook frame(s).` });
          }}
        />
        <input
          ref={mixtapeInputRef}
          type="file"
          multiple
          hidden
          onChange={(e) => {
            const picked = Array.from(e.target.files ?? []);
            e.target.value = "";
            if (picked.length === 0) return;
            Promise.all(
              picked.map(async (f) => {
                const bytes = new Uint8Array(await f.arrayBuffer());
                return mediaFromBytes(f.name, bytes, new Date(f.lastModified));
              }),
            ).then((added) => setMediaFiles((prev) => [...prev, ...added]));
          }}
        />
      </div>

      {/* FULL-WIDTH UNIFIED TOP TOOLBAR (matches macOS NSWindow toolbar / Fluent 2 CommandBar) */}
      <header className="stage-header">
        <div className="stage-header-left">
          <NightlyBadge />
          <button
            type="button"
            className="stage-icon-btn"
            onClick={() => setShowSidebar((v) => !v)}
            title={showSidebar ? "Hide Sidebar (Ctrl+Alt+S)" : "Show Sidebar (Ctrl+Alt+S)"}
            aria-label={showSidebar ? "Hide Sidebar" : "Show Sidebar"}
            aria-keyshortcuts="Control+Alt+S"
          >
            <IconSidebarLeft size={14} />
          </button>
          <button
            type="button"
            className="stage-icon-btn"
            onClick={() => setShowHome(true)}
            title="Home & Templates (Ctrl+Shift+H)"
            aria-label="Home and Templates"
            aria-keyshortcuts="Control+Shift+H"
          >
            <IconHome size={14} />
          </button>
          <span className="stage-sep" />
          <button
            type="button"
            className="stage-icon-btn"
            onClick={handleUndo}
            disabled={undoStack.length === 0}
            title="Undo (Ctrl+Z)"
            aria-label="Undo"
          >
            <IconUndo size={14} />
          </button>
          <button
            type="button"
            className="stage-icon-btn"
            onClick={handleRedo}
            disabled={redoStack.length === 0}
            title="Redo (Ctrl+Shift+Z)"
            aria-label="Redo"
          >
            <IconRedo size={14} />
          </button>
          <div className="popover-anchor" onClick={(e) => e.stopPropagation()}>
            <button
              type="button"
              className="stage-icon-btn"
              onClick={() => {
                setShowShapeMenu(false);
                setShowLightPopover(false);
                setShowDriveMenu(false);
                setShowOverflowMenu((v) => !v);
              }}
              title="More Tools"
              aria-label="More Tools"
            >
              <IconMoreCircle size={15} />
            </button>
            {showOverflowMenu && (
              <div className="menu-popover overflow-popover-left">
                <button
                  type="button"
                  className="menu-item"
                  disabled={!isTauriRuntime() || isBurning}
                  onClick={() => void handleOpenProject(true)}
                >
                  <IconFolderOpen size={13} />
                  <span>Open .holodisc Folder…</span>
                </button>
                <button
                  type="button"
                  className="menu-item"
                  disabled={!isTauriRuntime() || isBurning}
                  onClick={() => void handleOpenProject(false)}
                  aria-keyshortcuts="Control+O"
                >
                  <IconImport size={13} />
                  <span>Open project.json…</span>
                  <MenuShortcut keys="Ctrl+O" />
                </button>
                <button
                  type="button"
                  className="menu-item"
                  disabled={!isTauriRuntime() || isBurning}
                  onClick={() => void handleSaveProject()}
                  title="Save Project (Ctrl+S) · Save As (Ctrl+Shift+S)"
                  aria-keyshortcuts="Control+S Control+Shift+S"
                >
                  <IconDisc size={13} />
                  <span>Save Project…</span>
                  <MenuShortcut keys="Ctrl+S" />
                </button>
                <button
                  type="button"
                  className="menu-item"
                  disabled={isBurning}
                  onClick={() => void handleSaveToLibrary()}
                >
                  <IconTray size={13} />
                  <span>Save to Projects Library</span>
                </button>
                <div className="menu-sep" />
                <button
                  type="button"
                  className="menu-item"
                  onClick={() => {
                    closePopovers();
                    setShowZoetropeModal(true);
                  }}
                  aria-keyshortcuts="Control+Shift+P"
                >
                  <IconVinylRecord size={13} />
                  <span>Zoetrope Decal Studio…</span>
                  <MenuShortcut keys="Ctrl+Shift+P" />
                </button>
                <button
                  type="button"
                  className="menu-item"
                  onClick={() => {
                    closePopovers();
                    setShowReviewModal(true);
                  }}
                  aria-keyshortcuts="Control+Shift+R"
                >
                  <IconListChecks size={13} />
                  <span>Pre-Burn Optical Review…</span>
                  <MenuShortcut keys="Ctrl+Shift+R" />
                </button>
                <button
                  type="button"
                  className="menu-item"
                  onClick={() => {
                    closePopovers();
                    setShowDesignAgent(true);
                  }}
                >
                  <IconSparkles size={13} />
                  <span>AI Disc Designer…</span>
                </button>
                <button
                  type="button"
                  className="menu-item"
                  onClick={() => {
                    closePopovers();
                    setModelPanel("generate");
                  }}
                  aria-keyshortcuts="Control+G"
                >
                  <IconCubeTransparent size={13} />
                  <span>Generate AI 3D (Meshy)…</span>
                  <MenuShortcut keys="Ctrl+Shift+G" />
                </button>
                <button
                  type="button"
                  className="menu-item"
                  onClick={() => {
                    closePopovers();
                    setShowDepthModal(true);
                  }}
                  aria-keyshortcuts="Control+Shift+D"
                >
                  <IconMagicWand size={13} />
                  <span>Photo → 3D Hologram…</span>
                  <MenuShortcut keys="Ctrl+Shift+D" />
                </button>
                <button
                  type="button"
                  className="menu-item"
                  disabled={!isoPlan || isBurning || busyMessage !== null}
                  onClick={() => void handleExportIso()}
                  aria-keyshortcuts="Control+E"
                >
                  <IconImport size={13} />
                  <span>Export .ISO Image…</span>
                  <MenuShortcut keys="Ctrl+E" />
                </button>
                <button
                  type="button"
                  className="menu-item"
                  onClick={() => {
                    closePopovers();
                    setModelPanel("saved");
                  }}
                >
                  <IconTray size={13} />
                  <span>Saved 3D Assets</span>
                </button>
                <button
                  type="button"
                  className="menu-item"
                  onClick={() => {
                    closePopovers();
                    void refreshDrives();
                  }}
                >
                  <IconRefresh size={13} />
                  <span>Refresh Optical Drives</span>
                </button>
                <div className="menu-sep" />
                <button
                  type="button"
                  className="menu-item"
                  onClick={() => {
                    closePopovers();
                    setSettingsInitialTab("agents");
                    setShowSettings(true);
                  }}
                  aria-keyshortcuts="Control+,"
                >
                  <IconSettings size={13} />
                  <span>Settings…</span>
                  <MenuShortcut keys="Ctrl+," />
                </button>
              </div>
            )}
          </div>
        </div>

        {/* Center 3-Mode Pill: Design | Motion | Files (exact macOS StudioMode parity) */}
        <div className="mode-pill" role="tablist" aria-label="Studio mode">
          <button
            type="button"
            role="tab"
            aria-selected={workspaceMode === "design"}
            className={`mode-tab ${workspaceMode === "design" ? "mode-tab-active" : ""}`}
            onClick={() => setWorkspaceMode("design")}
          >
            <IconPen size={12} className={workspaceMode === "design" ? "accent-icon" : ""} />
            <span>Design</span>
          </button>
          <button
            type="button"
            role="tab"
            aria-selected={workspaceMode === "animate"}
            className={`mode-tab ${workspaceMode === "animate" ? "mode-tab-active" : ""}`}
            onClick={() => setWorkspaceMode("animate")}
          >
            <IconFilm size={12} className={workspaceMode === "animate" ? "accent-icon" : ""} />
            <span>Motion</span>
            {animationConfig.mode !== "static3D" && <span className="mode-tab-dot" />}
          </button>
          <button
            type="button"
            role="tab"
            aria-selected={workspaceMode === "mixtape"}
            className={`mode-tab ${workspaceMode === "mixtape" ? "mode-tab-active" : ""}`}
            onClick={() => setWorkspaceMode("mixtape")}
          >
            <IconFolder size={12} className={workspaceMode === "mixtape" ? "accent-icon" : ""} />
            <span>Files{totalMixtapeCount > 0 ? ` (${totalMixtapeCount})` : ""}</span>
          </button>
        </div>

        {/* Right Drive Status + Burn Disc Pill + Inspector Toggle (exact macOS parity) */}
        <div className="stage-header-right">
          <div className="popover-anchor" onClick={(e) => e.stopPropagation()}>
            <button
              type="button"
              className="drive-pill"
              onClick={() => {
                setShowOverflowMenu(false);
                setShowDriveMenu((v) => !v);
              }}
              title="Optical drive status & actions"
            >
              <span
                className={`drive-dot ${
                  isBurning
                    ? "drive-dot-active"
                    : isPhysicalDriveReady
                      ? "drive-dot-ready"
                      : selectedDrive && !selectedDrive.isVirtual
                        ? "drive-dot-warn"
                        : ""
                }`}
              />
              <span>{driveStatusText}</span>
            </button>
            {showDriveMenu && (
              <div className="menu-popover overflow-popover" style={{ minWidth: 210 }}>
                <div className="menu-section-label">
                  {selectedDrive?.displayName ?? "No Optical Drive"}
                </div>
                <button
                  type="button"
                  className="menu-item"
                  onClick={() => {
                    setShowDriveMenu(false);
                    openBurnSheet();
                  }}
                  aria-keyshortcuts="Control+B"
                >
                  <IconDisc size={13} />
                  <span>Open Burn Sheet…</span>
                  <MenuShortcut keys="Ctrl+B" />
                </button>
                <button
                  type="button"
                  className="menu-item"
                  onClick={() => {
                    setShowDriveMenu(false);
                    void refreshDrives();
                  }}
                >
                  <IconRefresh size={13} />
                  <span>Refresh Drives</span>
                </button>
                {selectedDrive && !selectedDrive.isVirtual && (
                  <button
                    type="button"
                    className="menu-item"
                    disabled={isBurning}
                    onClick={() => {
                      setShowDriveMenu(false);
                      void ejectDrive(selectedDriveId);
                    }}
                    aria-keyshortcuts="Control+J"
                  >
                    <IconEject size={13} />
                    <span>Eject Disc</span>
                    <MenuShortcut keys="Ctrl+J" />
                  </button>
                )}
              </div>
            )}
          </div>

          <button
            type="button"
            className={`burn-pill ${isBurning ? "burn-pill-active" : isPhysicalDriveReady ? "burn-pill-ready" : ""}`}
            onClick={() => openBurnSheet()}
            disabled={!isoPlan}
          >
            <span>Burn Disc</span>
            <IconArrowUp size={12} />
          </button>

          <button
            type="button"
            className="stage-icon-btn"
            onClick={() => setShowInspector((v) => !v)}
            title={showInspector ? "Hide Inspector (Ctrl+Alt+I)" : "Show Inspector (Ctrl+Alt+I)"}
            aria-label={showInspector ? "Hide Inspector" : "Show Inspector"}
            aria-keyshortcuts="Control+Alt+I"
          >
            <IconSidebarRight size={14} />
          </button>
        </div>
      </header>

      {/* LEFT SIDEBAR — Full height, collapsible, matches macOS SidebarView.swift */}
      {showSidebar && (
      <aside className="sidebar">
        <div className="sidebar-top">
          {/* Disc Overview Card */}
          <div
            className={`disc-overview-card ${selectedLayer === null && workspaceMode === "design" ? "disc-overview-active" : ""}`}
            onClick={() => {
              selectLayer(null);
              setWorkspaceMode("design");
              setInspectorTab("inspector");
            }}
            onDoubleClick={() => setEditingTitle(true)}
            role="button"
            tabIndex={0}
            onKeyDown={(e) => {
              if (e.key === "Enter" || e.key === " ") {
                e.preventDefault();
                selectLayer(null);
                setWorkspaceMode("design");
                setInspectorTab("inspector");
              }
            }}
          >
            <div className="disc-overview-meta">
              {editingTitle ? (
                <input
                  className="disc-overview-input"
                  value={doc.title}
                  autoFocus
                  onClick={(e) => e.stopPropagation()}
                  onChange={(e) => {
                    setDoc((prev) => ({ ...prev, title: e.target.value }));
                  }}
                  onBlur={() => setEditingTitle(false)}
                  onKeyDown={(e) => {
                    if (e.key === "Enter") setEditingTitle(false);
                  }}
                  aria-label="Project title"
                />
              ) : (
                <div className="disc-overview-title">{doc.title || "Untitled Disc"}</div>
              )}
              <div className="disc-overview-sub">{RENDER_STYLE_LABELS[doc.renderStyle]}</div>
            </div>
          </div>

          {/* Add Element 2x2 + Import File */}
          <div className="quick-add-section">
            <div className="sidebar-label">Add Element</div>
            <div className="quick-add-grid">
              <button
                type="button"
                className="quick-tile"
                onClick={() => addLayer(createCurvedTextLayer("HOLODISC"))}
              >
                <IconType size={13} />
                <span>Text</span>
              </button>

              <div className="popover-anchor" onClick={(e) => e.stopPropagation()}>
                <button
                  type="button"
                  className="quick-tile quick-tile-dropdown"
                  onClick={() => {
                    setShowOverflowMenu(false);
                    setShowLightPopover(false);
                    setShowShapeMenu((v) => !v);
                  }}
                >
                  <span className="quick-tile-left">
                    <IconStar size={13} />
                    <span>Shape</span>
                  </span>
                  <IconChevronDown size={11} className="muted-icon" />
                </button>
                {showShapeMenu && (
                  <div className="menu-popover shape-popover" style={{ minWidth: 192, maxHeight: 360, overflowY: "auto" }}>
                    {(
                      [
                        "star",
                        "crystal",
                        "torus",
                        "heart",
                        "crescent",
                        "saturn",
                        "cubeCrystal",
                        "sealRing",
                        "lightningBolt",
                      ] as ShapeId[]
                    ).map((sid) => (
                      <button
                        key={sid}
                        type="button"
                        className="menu-item"
                        onClick={() => {
                          addLayer(createShapeLayer(sid));
                          setShowShapeMenu(false);
                        }}
                      >
                        <ShapeIcon shape={sid} size={13} />
                        <span>{SHAPE_LABELS[sid]}</span>
                      </button>
                    ))}
                    <div className="menu-sep" />
                    <div className="menu-section-label">Platonic Solids</div>
                    {(
                      [
                        "tetrahedron",
                        "cube",
                        "octahedron",
                        "dodecahedron",
                        "icosahedron",
                      ] as ShapeId[]
                    ).map((sid) => (
                      <button
                        key={sid}
                        type="button"
                        className="menu-item"
                        onClick={() => {
                          addLayer(createShapeLayer(sid));
                          setShowShapeMenu(false);
                        }}
                      >
                        <ShapeIcon shape={sid} size={13} />
                        <span>{SHAPE_LABELS[sid]}</span>
                      </button>
                    ))}
                  </div>
                )}
              </div>

              <button
                type="button"
                className="quick-tile"
                onClick={() => setShowDepthModal(true)}
                title="Convert a photo into a 3D depth relief hologram (Ctrl+Shift+D)"
                aria-keyshortcuts="Control+Shift+D"
              >
                <IconMagicWand size={13} />
                <span>Photo</span>
              </button>

              <button
                type="button"
                className="quick-tile"
                aria-haspopup="dialog"
                aria-keyshortcuts="Control+Shift+G"
                onClick={() => {
                  closePopovers();
                  setModelPanel("generate");
                }}
              >
                <IconCubeTransparent size={13} />
                <span>3D</span>
              </button>
            </div>

            <button
              type="button"
              className="quick-tile quick-tile-full"
              onClick={() => unifiedImportRef.current?.click()}
            >
              <IconImport size={13} />
              <span>Import File…</span>
            </button>
          </div>
        </div>

        <div className="sidebar-divider" />

        {/* Independently scrolling Layers list */}
        <div className="sidebar-layers">
          <div className="sidebar-label-row">
            <span className="sidebar-label">Layers</span>
            {doc.layers.length > 0 && (
              <span
                className="sidebar-count"
                style={selectedLayerIds.length > 1 ? { color: "var(--accent)", fontWeight: 600 } : undefined}
              >
                {selectedLayerIds.length > 1
                  ? `${selectedLayerIds.length} of ${doc.layers.length}`
                  : doc.layers.length}
              </span>
            )}
            {eligibleLayers.length > 1 && (
              <button type="button" className="group-action" aria-pressed={choosingGroup}
                onClick={() => {
                  if (choosingGroup) {
                    setChoosingGroup(false);
                  } else if (canGroup(selection)) {
                    groupSelection();
                  } else {
                    selectLayer(selectedLayer && groupEligible(selectedLayer) ? selectedLayer.id : null);
                    setWorkspaceMode("design");
                    setInspectorTab("inspector");
                    setChoosingGroup(true);
                  }
                }}>
                {choosingGroup ? "Cancel" : "Group"}
              </button>
            )}
          </div>
          {choosingGroup && eligibleLayers.length > 1 && (
            <div className="group-picker">
              <span>Select two or more ring layers.</span>
              <button type="button" className="btn btn-compact" disabled={!canGroup(selection)}
                onClick={groupSelection}>Group</button>
            </div>
          )}

          <div className="layer-list">
            {doc.layers.length === 0 ? (
              <div className="layer-empty-card">
                <div className="layer-empty-icon">
                  <IconLayers size={16} />
                </div>
                <div className="layer-empty-title">No layers yet</div>
                <div className="layer-empty-sub">
                  Add an element above or start from a template.
                </div>
                <button
                  type="button"
                  className="btn btn-compact"
                  onClick={(e) => {
                    e.stopPropagation();
                    setShowTemplatesPopover(true);
                  }}
                >
                  Browse Templates
                </button>
              </div>
            ) : (
              doc.layers.map((layer, layerIdx) => {
                const active = selectedLayerIds.includes(layer.id) || selectedLayer?.id === layer.id;
                const isFlipbookLayer =
                  layer.kind === "design2D" &&
                  animationConfig.mode !== "static3D" &&
                  (animationConfig.importedFrames?.length ?? 0) > 0;
                const symBadge =
                  layer.fillMode === "cover" && layer.kind !== "curvedText3D"
                    ? "Full"
                    : layer.symmetryMode === "mirrorX"
                      ? "L↔R"
                      : layer.symmetryMode === "mirrorY"
                        ? "T↕B"
                        : layer.symmetryMode === "quad"
                          ? "×4"
                          : layer.symmetryMode === "radial"
                            ? `×${layer.repeatCount}`
                            : layer.symmetryMode === "kaleidoscope"
                              ? `K${layer.repeatCount}`
                              : null;
                return (
                  <div key={layer.id}>
                    {dragOverLayerIndex === layerIdx && dragLayerIndex !== null && dragLayerIndex !== layerIdx && (
                      <div className="layer-drop-line" />
                    )}
                    <div
                      draggable
                      onDragStart={() => setDragLayerIndex(layerIdx)}
                      onDragOver={(e) => {
                        e.preventDefault();
                        if (dragOverLayerIndex !== layerIdx) setDragOverLayerIndex(layerIdx);
                      }}
                      onDrop={(e) => {
                        e.preventDefault();
                        if (dragLayerIndex === null || dragLayerIndex === layerIdx) {
                          setDragLayerIndex(null);
                          setDragOverLayerIndex(null);
                          return;
                        }
                        commitDoc((prev) => {
                          const next = [...prev.layers];
                          const [moved] = next.splice(dragLayerIndex, 1);
                          next.splice(layerIdx, 0, moved);
                          return { ...prev, layers: next };
                        });
                        setDragLayerIndex(null);
                        setDragOverLayerIndex(null);
                      }}
                      onDragEnd={() => {
                        setDragLayerIndex(null);
                        setDragOverLayerIndex(null);
                      }}
                      className={`layer-row hover-tools-container ${active ? "layer-row-active" : ""} ${!layer.isVisible ? "layer-row-dim" : ""}`}
                      onClick={(e) => {
                        if (choosingGroup && !groupEligible(layer)) return;
                        selectLayer(layer.id, choosingGroup || e.ctrlKey || e.metaKey || e.shiftKey);
                        setWorkspaceMode("design");
                        setInspectorTab("inspector");
                      }}
                      onDoubleClick={(e) => {
                        e.stopPropagation();
                        setRenamingLayerId(layer.id);
                      }}
                      onContextMenu={(e) => {
                        e.preventDefault();
                        e.stopPropagation();
                        if (!selectedLayerIds.includes(layer.id)) {
                          selectLayer(layer.id, false);
                        }
                        setLayerContextMenu({ x: e.clientX, y: e.clientY, layerId: layer.id });
                      }}
                      role="button"
                      tabIndex={0}
                      onKeyDown={(e) => {
                        if (e.target !== e.currentTarget || (choosingGroup && !groupEligible(layer))) return;
                        if (e.key === "Enter" || e.key === " ") {
                          e.preventDefault();
                          selectLayer(layer.id, choosingGroup || e.ctrlKey || e.metaKey || e.shiftKey);
                          setWorkspaceMode("design");
                          setInspectorTab("inspector");
                        }
                      }}
                    >
                      {choosingGroup && groupEligible(layer) && (
                        <input type="checkbox" checked={active} readOnly tabIndex={-1} aria-label={layer.name} />
                      )}
                      <span className={`layer-icon ${active ? "layer-icon-active" : ""}`}>
                        {layer.kind === "curvedText3D" ? (
                          <IconType size={13} />
                        ) : isFlipbookLayer ? (
                          <IconFilm size={13} />
                        ) : layer.kind === "design2D" ? (
                          <IconImage size={13} />
                        ) : (
                          <IconCube size={13} />
                        )}
                      </span>
                      {renamingLayerId === layer.id ? (
                        <input
                          className="layer-rename-input"
                          value={layer.name}
                          autoFocus
                          onClick={(e) => e.stopPropagation()}
                          onChange={(e) =>
                            setDoc((prev) => ({
                              ...prev,
                              layers: prev.layers.map((item) =>
                                item.id === layer.id ? { ...item, name: e.target.value } : item,
                              ),
                            }))
                          }
                          onBlur={() => setRenamingLayerId(null)}
                          onKeyDown={(e) => {
                            if (e.key === "Enter" || e.key === "Escape") setRenamingLayerId(null);
                          }}
                        />
                      ) : (
                        <span className="layer-name">{layer.name}</span>
                      )}
                      {layer.groupId && (
                        <button type="button" className="layer-badge group-select" onClick={event => {
                          event.stopPropagation();
                          setChoosingGroup(false);
                          setShowInspector(true);
                          setSelectedLayerIds(doc.layers.filter(l => l.groupId === layer.groupId).map(l => l.id));
                          setSelectedLayerId(layer.id);
                          setWorkspaceMode("design");
                          setInspectorTab("inspector");
                        }}>
                          Group {groupIds.indexOf(layer.groupId) + 1}{(layer.groupRepeatCount ?? 1) > 1 ? ` ×${layer.groupRepeatCount}` : ""}
                        </button>
                      )}
                      {symBadge && <span className="layer-badge">{symBadge}</span>}
                      <div className="layer-actions" onClick={(e) => e.stopPropagation()}>
                        <button
                          type="button"
                          className={`icon-ghost layer-eye-btn ${!layer.isVisible ? "layer-eye-btn-pinned" : ""}`}
                          title={layer.isVisible ? "Hide layer" : "Show layer"}
                          aria-label={layer.isVisible ? "Hide layer" : "Show layer"}
                          onClick={() =>
                            commitDoc((prev) => ({
                              ...prev,
                              layers: prev.layers.map((item) =>
                                item.id === layer.id ? { ...item, isVisible: !item.isVisible } : item,
                              ),
                            }))
                          }
                        >
                          {layer.isVisible ? <IconEye size={12} /> : <IconEyeOff size={12} />}
                        </button>
                      </div>
                    </div>
                  </div>
                );
              })
            )}
          </div>
        </div>

        {/* Pinned Sidebar Footer (exact 1:1 macOS SidebarView parity) */}
        <div className="sidebar-footer">
          <div className="popover-anchor" onClick={(e) => e.stopPropagation()}>
            <button
              type="button"
              className="sidebar-footer-btn"
              onClick={() => {
                setShowShapeMenu(false);
                setShowOverflowMenu(false);
                setShowTemplatesPopover((v) => !v);
              }}
              title="Load a ready-to-customize holographic disc template"
            >
              <span className="sidebar-footer-left">
                <IconSparkles size={13} className="muted-icon" />
                <span>Templates</span>
              </span>
              <IconChevronRight size={12} className="muted-icon" />
            </button>
            {showTemplatesPopover && (
              <div className="menu-popover templates-popover-rich">
                <div className="template-popover-header">Starter Templates</div>
                {STARTER_CATALOG.map((tpl) => (
                  <button
                    key={tpl.id}
                    type="button"
                    className="template-popover-row"
                    aria-busy={pendingTemplate === tpl.id}
                    onClick={() => {
                      if (tpl.id === "cdRWCalibrationSpoke") handleSelectMacosTemplate(createCdCalibrationDocument());
                      else setPendingTemplate(tpl.id);
                    }}
                  >
                    <span className="template-popover-thumb">
                      <TemplateIcon symbol={tpl.symbol} size={15} />
                    </span>
                    <span className="template-popover-copy">
                      <span className="template-popover-title">{tpl.title}</span>
                      <span className="template-popover-sub">{tpl.subtitle}</span>
                    </span>
                  </button>
                ))}
              </div>
            )}
          </div>
          <button
            type="button"
            className="sidebar-footer-btn"
            onClick={() => setModelPanel("saved")}
            title="Browse imported and generated 3D models saved for reuse"
          >
            <span className="sidebar-footer-left">
              <IconTray size={13} className="muted-icon" />
              <span>Saved 3D Assets</span>
            </span>
          </button>
          <button
            type="button"
            className="sidebar-footer-btn"
            onClick={() => void openExternalUrl("https://www.holodisc.app/#hardware")}
            title="Recommended USB BD-R burners, blank discs & viewing lights"
          >
            <span className="sidebar-footer-left">
              <IconDisc size={13} className="muted-icon" />
              <span>Hardware Guide</span>
            </span>
            <IconArrowUpRight size={11} className="muted-icon" />
          </button>
          <button
            type="button"
            className="sidebar-footer-btn"
            onClick={() => void openExternalUrl("https://github.com/blosmo/holodisc/issues")}
            title="Send feedback, ideas, or bug reports"
          >
            <span className="sidebar-footer-left">
              <IconMessageSquare size={13} className="muted-icon" />
              <span>Send Feedback</span>
            </span>
          </button>
          <button
            type="button"
            className="sidebar-footer-btn"
            onClick={() => {
              setSettingsInitialTab("agents");
              setShowSettings(true);
            }}
            title="Settings (Ctrl+,)"
          >
            <span className="sidebar-footer-left">
              <IconSettings size={13} className="muted-icon" />
              <span>Settings</span>
            </span>
          </button>
        </div>
      </aside>
      )}

      {/* CENTER STAGE — Pure obsidian canvas with floating macOS top bar & bottom control dock */}
      <main className="stage">
        {/* Unobstructed 120mm Disc Canvas with Drag-and-Drop & Direct Manipulation */}
        <div
          className={`canvas-wrap ${canvasDragActive ? "canvas-wrap-drop" : ""}`}
          onDragOver={(e) => {
            e.preventDefault();
            if (!canvasDragActive) setCanvasDragActive(true);
          }}
          onDragLeave={(e) => {
            if (e.currentTarget === e.target) setCanvasDragActive(false);
          }}
          onDrop={(e) => {
            e.preventDefault();
            setCanvasDragActive(false);
            const dropped = Array.from(e.dataTransfer.files ?? []);
            if (dropped.length > 0) handleDropFiles(dropped);
          }}
        >
          {wallActive && doc.tileGrid && (
            // Dark frosted glass on the always-dark stage (same look in Light and Dark theme).
            <div
              className="stage-glass-pill"
              style={{
                position: "absolute",
                top: 12,
                right: 16,
                zIndex: 14,
                display: "flex",
                alignItems: "center",
                gap: 4,
                padding: 3,
                borderRadius: 999,
              }}
            >
              <button
                type="button"
                className={`stage-pill-btn ${wallCanvasMode === "wall" ? "stage-pill-btn-active" : ""}`}
                aria-pressed={wallCanvasMode === "wall"}
                onClick={() => setWallCanvasMode("wall")}
              >
                Wall {doc.tileGrid.cols}×{doc.tileGrid.rows}
              </button>
              <button
                type="button"
                className={`stage-pill-btn ${wallCanvasMode === "tile" ? "stage-pill-btn-active" : ""}`}
                aria-pressed={wallCanvasMode === "tile"}
                onClick={() => setWallCanvasMode("tile")}
              >
                Tile {tileLabel(doc.tileGrid.activeCol, doc.tileGrid.activeRow)}
              </button>
            </div>
          )}

          {wallActive && doc.tileGrid && wallOverviewSurface && wallCanvasMode === "wall" ? (
            <TileWallCanvas
              surface={wallOverviewSurface}
              grid={doc.tileGrid}
              format={doc.format}
              tiltDeg={tiltDeg}
              azimuthDeg={azimuthDeg}
              cameraPitchDeg={cameraPitchDeg}
              lightElevationDeg={doc.lightElevationDeg}
              eyeTiltDeg={eyeTiltDeg}
              onCameraChange={(t, a, p) => {
                setTiltDeg(t);
                setAzimuthDeg(a);
                setCameraPitchDeg(p);
              }}
              onSelectTile={(col, row, inspectTile) => {
                updateTileGrid((g) => ({ ...g, activeCol: col, activeRow: row }));
                if (inspectTile) setWallCanvasMode("tile");
              }}
            />
          ) : (
            <OpticalDiscCanvas
              burnSheetOpen={showBurnSheet}
              field={previewField}
              format={doc.format}
              tiltDeg={tiltDeg}
              azimuthDeg={azimuthDeg}
              spinDeg={spinDeg}
              cameraPitchDeg={cameraPitchDeg}
              cameraYawDeg={cameraYawDeg}
              showBowtieGuide={showBowtieGuide}
              showGridGuide={showGridGuide}
              showGuideOverlay={showGuideOverlay}
              cameraLocked={cameraAxisLock === "locked"}
              cameraAxisLock={cameraAxisLock}
              stereoEye={stereoEye}
              snapEnabled={snapEnabled}
              layers={doc.layers}
              selectedLayerIds={selectedLayerIds}
              referencePhotoUrl={referencePhotoUrl}
              referencePhotoOpacity={referencePhotoOpacity}
              darkWedgeHalfAngleDeg={activeViewingPreset.darkWedgeHalfAngleDeg}
              spiralShearTrimDeg={doc.spiralShearTrimDeg}
              onCameraChange={(t, a, p) => {
                setTiltDeg(t);
                setAzimuthDeg(a);
                setCameraPitchDeg(p);
              }}
              onCameraOrbitChange={(yaw, pitch) => {
                setCameraYawDeg(yaw);
                setCameraPitchDeg(pitch);
              }}
              onSelectLayer={(id, multi) => selectLayer(id, multi)}
              onLayerMove={dispatchDoc}
              lightAzimuthDeg={lampDraft?.az ?? doc.lightAzimuthDeg}
              lightElevationDeg={lampDraft?.el ?? doc.lightElevationDeg}
              onLampChange={(az, el) => {
                const next = { az, el };
                lampDraftRef.current = next;
                setLampDraft(next);
              }}
              onLampChangeEnd={() => {
                const draft = lampDraftRef.current;
                lampDraftRef.current = null;
                setLampDraft(null);
                if (!draft) return;
                if (draft.az === doc.lightAzimuthDeg && draft.el === doc.lightElevationDeg) return;
                // macOS StudioModel.commitLamp(): one undo step per Alt+drag lamp gesture.
                commitDoc((prev) => ({ ...prev, lightAzimuthDeg: draft.az, lightElevationDeg: draft.el }));
              }}
              mediaBandMm={mediaBandMm}
              twinOrders={twinOrders}
            />
          )}

          {canvasDragActive && (
            <div className="canvas-drop-overlay">
              <div className="canvas-drop-card">
                <IconImport size={22} className="accent-icon" />
                <strong>Drop 3D models, Gaussian splats, or photos onto the disc</strong>
                <span>.obj · .stl · .glb · .ply · .splat · .png · .jpg · .svg</span>
              </div>
            </div>
          )}

          <ActivityQueueDrawer
            burnVisible={!showBurnSheet}
            burnProjectTitle={burnProjectTitle || doc.title}
            burnProgress={burnProgress}
            burnBusyMessage={busyMessage}
            burnDrive={selectedDrive ?? null}
            coveredEndMm={coveredEndMm}
            jobs={queueJobs}
            onOpenBurnVisualizer={() => openBurnSheet({ viewSession: true })}
            onCancelBurn={() => void cancelBurn()}
            onEjectDrive={() => void ejectDrive(selectedDriveId)}
            onDismissBurn={() => { setDriveTest(null); setBurnProgress(null); }}
            onCancelJob={(id) => updateJob(id, { status: "cancelled", detail: "Cancelled" })}
            onDismissJob={dismissJob}
            onClearFinishedJobs={clearFinishedJobs}
          />
        </div>

        {/* Transient status toast */}
        {statusNotice && (
          <div
            className={`stage-toast ${
              statusNotice.kind === "error"
                ? "notice-error"
                : statusNotice.kind === "ok"
                  ? "notice-ok"
                  : ""
            }`}
          >
            <span>{statusNotice.text}</span>
            <button
              type="button"
              className="icon-ghost"
              onClick={() => setStatusNotice(null)}
              aria-label="Dismiss notice"
            >
              ×
            </button>
          </div>
        )}

        {/* Bottom Centered Floating Glass Control Dock (mode-specific macOS Design / Motion / Files parity) */}
        <div className="stage-bottom-dock-wrap">
          <div className="stage-bottom-dock" onClick={(e) => e.stopPropagation()}>
            {workspaceMode === "design" && (
              <>
                <button
                  type="button"
                  className={`dock-icon-btn ${autoSpin ? "dock-icon-prominent" : ""}`}
                  onClick={() => setAutoSpin((s) => !s)}
                  title={autoSpin ? "Pause turntable spin (Space)" : "Spin turntable (Space)"}
                  aria-label={autoSpin ? "Pause turntable spin" : "Spin turntable"}
                  aria-keyshortcuts="Space"
                >
                  {autoSpin ? <IconPause size={12} /> : <IconPlay size={12} />}
                </button>

                <span className="dock-sep" />

                <button
                  type="button"
                  className={`dock-circle-btn ${showGridGuide ? "dock-circle-active" : ""}`}
                  onClick={() => setShowGridGuide((v) => !v)}
                  title="Show Radial Guides"
                  aria-label="Show Radial Guides"
                >
                  <IconGuides size={13} />
                </button>

                <button
                  type="button"
                  className={`dock-circle-btn ${snapEnabled ? "dock-circle-active" : ""}`}
                  onClick={() => setSnapEnabled((v) => !v)}
                  title="Snap to Guide Rings & Angles"
                  aria-label="Snap to Grid"
                >
                  <IconSnapDock size={13} />
                </button>

                <button
                  type="button"
                  className={`dock-circle-btn ${showGuideOverlay ? "dock-circle-active" : ""}`}
                  onClick={() => setShowGuideOverlay((v) => !v)}
                  title="Toggle 3D Layer Outlines"
                  aria-label="Toggle 3D Layer Outlines"
                >
                  <IconCubeTransparent size={13} />
                </button>

                <div className="popover-anchor">
                  <button
                    type="button"
                    className={`dock-circle-btn ${showLightPopover ? "dock-circle-active" : ""}`}
                    onClick={() => {
                      setShowShapeMenu(false);
                      setShowOverflowMenu(false);
                      setShowCameraLockMenu(false);
                      setShowLightPopover((v) => !v);
                    }}
                    title="Adjust Studio Lamp (Alt+drag or middle-drag on the disc moves the studio lamp)"
                    aria-label="Studio Lamp Settings"
                  >
                    <IconSun size={13} />
                  </button>

                  {showLightPopover && (
                    <div className="light-popover">
                      <div style={{ fontSize: 12, fontWeight: 600, color: "var(--text)" }}>
                        Studio Lamp
                      </div>
                      <InspectorField
                        label="Elevation"
                        valueLabel={`${Math.round(doc.lightElevationDeg)}°`}
                        canReset={doc.lightElevationDeg !== 35}
                        onReset={() => setDoc((prev) => ({ ...prev, lightElevationDeg: 35 }))}
                      >
                        <input
                          type="range"
                          min={5}
                          max={85}
                          step={1}
                          value={doc.lightElevationDeg}
                          onChange={(e) =>
                            setDoc((prev) => ({ ...prev, lightElevationDeg: Number(e.target.value) }))
                          }
                        />
                      </InspectorField>
                      <InspectorField
                        label="Azimuth"
                        valueLabel={`${Math.round(doc.lightAzimuthDeg)}°`}
                        canReset={doc.lightAzimuthDeg !== 225}
                        onReset={() => setDoc((prev) => ({ ...prev, lightAzimuthDeg: 225 }))}
                      >
                        <input
                          type="range"
                          min={0}
                          max={359}
                          step={1}
                          value={doc.lightAzimuthDeg}
                          aria-label="Light Azimuth"
                          onChange={(e) =>
                            setDoc((prev) => ({ ...prev, lightAzimuthDeg: Number(e.target.value) }))
                          }
                        />
                      </InspectorField>
                      <div style={{ fontSize: 10.5, color: "var(--muted)", lineHeight: 1.35 }}>
                        Tip: Alt+drag or middle-drag on the disc to move the studio lamp directly.
                      </div>
                    </div>
                  )}
                </div>

                <div className="dock-preset-wrap">
                  <ViewingPresetIcon preset={viewingPresetId} size={13} />
                  <select
                    className="dock-preset-select"
                    aria-label="Viewing Preset"
                    value={viewingPresetId}
                    onChange={(e) => applyViewingPreset(e.target.value as ViewingConfigurationPreset)}
                  >
                    {VIEWING_PRESETS.map((p) => (
                      <option key={p.id} value={p.id}>
                        {p.shortLabel}
                      </option>
                    ))}
                  </select>
                </div>

                <button
                  type="button"
                  className={`dock-circle-btn ${showBowtieGuide ? "dock-circle-active" : ""}`}
                  onClick={() => setShowBowtieGuide((v) => !v)}
                  title="Toggle 12:00 / 6:00 Bowtie Sweet-Spot Guide"
                  aria-label="Toggle Bowtie Guide"
                >
                  <IconBowtie size={13} />
                </button>

                <div className="dock-eye-seg" role="group" aria-label="Stereo Eye Preview">
                  {(
                    [
                      ["left", "L"],
                      ["center", "0°"],
                      ["right", "R"],
                    ] as const
                  ).map(([eye, lbl]) => (
                    <button
                      key={eye}
                      type="button"
                      className={`dock-eye-btn ${stereoEye === eye ? "dock-eye-active" : ""}`}
                      onClick={() => setStereoEye(eye)}
                      title={`Stereo preview: ${eye}`}
                    >
                      {lbl}
                    </button>
                  ))}
                </div>
              </>
            )}

            {workspaceMode === "animate" && (
              <>
                <button
                  type="button"
                  className={`dock-icon-btn ${autoRock ? "dock-icon-prominent" : ""}`}
                  onClick={() => setAutoRock((r) => !r)}
                  title={autoRock ? "Pause Auto-Rock (Space)" : "Play Auto-Rock Tilt Preview (Space)"}
                  aria-label={autoRock ? "Pause Auto-Rock" : "Play Auto-Rock"}
                  aria-keyshortcuts="Space"
                >
                  {autoRock ? <IconPause size={12} /> : <IconPlay size={12} />}
                </button>

                <span className="dock-sep" />

                <div className="dock-slider-group">
                  <span className="dock-slider-label">
                    {animationConfig.mode === "static3D"
                      ? "Motion Off"
                      : `Frame ${Math.min(activeAnimFrame + 1, animationConfig.frameCount)}/${animationConfig.frameCount}`}
                  </span>
                  <input
                    type="range"
                    className="dock-tilt-range"
                    min={-25}
                    max={25}
                    step={0.5}
                    value={tiltDeg}
                    aria-label="Disc tilt angle"
                    onChange={(e) => {
                      const nextTilt = Number(e.target.value);
                      setAutoRock(false);
                      setTiltDeg(nextTilt);
                      const nFrames = Math.max(2, animationConfig.frameCount);
                      const norm = (nextTilt + 25) / 50;
                      setActiveAnimFrame(Math.min(nFrames - 1, Math.max(0, Math.floor(norm * nFrames))));
                    }}
                  />
                  <span className="dock-slider-label" style={{ minWidth: 34, textAlign: "right" }}>
                    {tiltDeg > 0 ? "+" : ""}
                    {Math.round(tiltDeg)}°
                  </span>
                </div>

                <span className="dock-sep" />

                <div className="dock-illuminant-seg" role="group" aria-label="Viewing Light">
                  {(
                    [
                      ["phoneLED", "Phone LED"],
                      ["whiteFlashlight", "Flashlight"],
                      ["narrowband532", "532 nm"],
                    ] as [IlluminantKind, string][]
                  ).map(([kind, label]) => (
                    <button
                      key={kind}
                      type="button"
                      className={`dock-illuminant-btn ${animationConfig.illuminant === kind ? "dock-illuminant-btn-active" : ""}`}
                      onClick={() => setAnimationConfig((prev) => ({ ...prev, illuminant: kind }))}
                    >
                      {label}
                    </button>
                  ))}
                </div>
              </>
            )}

            {workspaceMode === "mixtape" && (
              <>
                <button
                  type="button"
                  className={`dock-icon-btn ${autoSpin ? "dock-icon-prominent" : ""}`}
                  onClick={() => setAutoSpin((s) => !s)}
                  title={autoSpin ? "Pause turntable spin (Space)" : "Spin turntable (Space)"}
                  aria-label={autoSpin ? "Pause turntable spin" : "Spin turntable"}
                  aria-keyshortcuts="Space"
                >
                  {autoSpin ? <IconPause size={12} /> : <IconPlay size={12} />}
                </button>

                <span className="dock-sep" />

                <button
                  type="button"
                  className="dock-action-pill"
                  onClick={() => void handlePickMixtapeFiles()}
                >
                  <IconFolderPlus size={13} />
                  <span>
                    {totalMixtapeCount > 0
                      ? `${totalMixtapeCount} ${totalMixtapeCount === 1 ? "file" : "files"} · ${(mediaBytes / (1024 * 1024)).toFixed(1)} MB`
                      : "Add Disc Files…"}
                  </span>
                </button>
              </>
            )}

            <span className="dock-sep" />

            <div className="dock-menu-anchor">
              <button
                type="button"
                className={`dock-circle-btn ${cameraAxisLock !== "free" ? "dock-circle-active" : ""}`}
                onClick={() => {
                  setShowLightPopover(false);
                  setShowCameraLockMenu((v) => !v);
                }}
                title="Camera Axis Lock"
                aria-label="Camera Axis Lock"
              >
                {cameraAxisLock === "locked" ? (
                  <IconLock size={13} />
                ) : cameraAxisLock === "horizontalOnly" ? (
                  <IconArrowsLeftRight size={13} />
                ) : cameraAxisLock === "verticalOnly" ? (
                  <IconArrowsDownUp size={13} />
                ) : (
                  <IconCamera size={13} />
                )}
              </button>
              {showCameraLockMenu && (
                <div className="menu-popover dock-popover-up">
                  {(
                    [
                      ["free", "Free Orbit", IconCamera],
                      ["horizontalOnly", "Horizontal Tilt Only", IconArrowsLeftRight],
                      ["verticalOnly", "Vertical Tilt Only", IconArrowsDownUp],
                      ["locked", "Lock Camera", IconLock],
                    ] as const
                  ).map(([lockMode, label, LockIcon]) => (
                    <button
                      key={lockMode}
                      type="button"
                      className="menu-item"
                      style={cameraAxisLock === lockMode ? { color: "var(--accent)", fontWeight: 600 } : undefined}
                      onClick={() => {
                        setCameraAxisLock(lockMode);
                        setShowCameraLockMenu(false);
                      }}
                    >
                      <LockIcon size={13} />
                      <span>{label}</span>
                    </button>
                  ))}
                </div>
              )}
            </div>

            <button
              type="button"
              className="dock-icon-btn"
              onClick={() => {
                setAutoSpin(false);
                setAutoRock(false);
                setSpinDeg(0);
                setCameraAxisLock("free");
                setStereoEye("center");
                applyViewingPreset(viewingPresetId);
              }}
              title="Reset camera & light (Ctrl+0)"
              aria-label="Reset camera"
            >
              <IconReset size={13} />
            </button>
          </div>
        </div>
      </main>

      {/* RIGHT INSPECTOR — Full height, collapsible, matches macOS InspectorView.swift */}
      {showInspector && (
      <aside className="inspector">
        <div className="inspector-top-tabs">
          <div className="mac-seg-track">
            <button
              type="button"
              className={`mac-seg-btn ${inspectorTab === "inspector" ? "mac-seg-active" : ""}`}
              onClick={() => setInspectorTab("inspector")}
            >
              Inspector
            </button>
            <button
              type="button"
              className={`mac-seg-btn ${inspectorTab === "agent" ? "mac-seg-active" : ""}`}
              onClick={() => setInspectorTab("agent")}
            >
              Designer
            </button>
          </div>
        </div>

        <div className="inspector-scroll">
          {/* MIXTAPE / FILES MODE INSPECTOR */}
          {inspectorTab === "inspector" && workspaceMode === "mixtape" && (
            <div className="inspector-stack">
              <section className="insp-section">
                <div className="section-title-row hover-tools-container">
                  <h2>Hybrid Mixtape</h2>
                  <button
                    type="button"
                    className="icon-ghost hover-only-tool"
                    title="Pack playable audio, photos, or project files onto the same ISO-9660 + Joliet disc alongside the hologram."
                    aria-label="Help: Hybrid Mixtape"
                  >
                    <IconHelp size={12} />
                  </button>
                </div>

                <button
                  type="button"
                  className="btn btn-folder-accent"
                  onClick={() => void handlePickMixtapeFiles()}
                >
                  <IconFolderPlus size={15} className="accent-folder-icon" />
                  Add Disc Files {isTauriRuntime() ? "(Zero-RAM Stream)" : ""}
                </button>

                <div className="mac-seg-track">
                  <button
                    type="button"
                    className={`mac-seg-btn ${mediaPosition === "inner" ? "mac-seg-active" : ""}`}
                    onClick={() => setMediaPosition("inner")}
                  >
                    Inner Ring
                  </button>
                  <button
                    type="button"
                    className={`mac-seg-btn ${mediaPosition === "outer" ? "mac-seg-active" : ""}`}
                    onClick={() => setMediaPosition("outer")}
                  >
                    Outer Ring
                  </button>
                </div>
              </section>

              <div className="insp-divider" />

              <section className="insp-section">
                <h2>Radial Disc Map</h2>
                <div className="radial-bar" aria-label="Radial disc band map">
                  <div className="radial-seg radial-hub" style={{ width: "22%" }}>
                    Hub
                  </div>
                  {mediaBytes > 0 && mediaPosition === "inner" && (
                    <div className="radial-seg radial-media" style={{ width: "16%" }}>
                      Media
                    </div>
                  )}
                  <div
                    className="radial-seg radial-holo"
                    style={{ width: `${Math.min(78, Math.max(36, holoWidthPct * 0.72))}%` }}
                  >
                    {coveredStartMm.toFixed(1)}–{coveredEndMm.toFixed(1)} mm
                  </div>
                  {mediaBytes > 0 && mediaPosition === "outer" && (
                    <div className="radial-seg radial-media" style={{ width: "16%" }}>
                      Media
                    </div>
                  )}
                </div>

                <div className="telemetry-grid">
                  <div className="metric-card">
                    <span className="metric-label">Attached Files</span>
                    <span className="metric-value">{totalMixtapeCount}</span>
                  </div>
                  <div className="metric-card">
                    <span className="metric-label">Media Size</span>
                    <span className="metric-value">{formatBytes(mediaBytes)}</span>
                  </div>
                </div>
              </section>

              {diskMixtapeFiles.length > 0 && (
                <>
                  <div className="insp-divider" />
                  <section className="insp-section">
                    <h2>Disk-Streamed Files ({diskMixtapeFiles.length})</h2>
                    <div className="media-list">
                      {diskMixtapeFiles.map((m, idx) => (
                        <div key={`${m.path}-${idx}`} className="media-item">
                          <span title={m.path}>
                            {m.isoName} ({formatBytes(m.sizeBytes)})
                          </span>
                          <button
                            type="button"
                            className="icon-ghost icon-danger"
                            title="Remove file"
                            onClick={() =>
                              setDiskMixtapeFiles((prev) => prev.filter((_, i) => i !== idx))
                            }
                          >
                            <IconTrash size={12} />
                          </button>
                        </div>
                      ))}
                    </div>
                  </section>
                </>
              )}

              {mediaFiles.length > 0 && (
                <>
                  <div className="insp-divider" />
                  <section className="insp-section">
                    <h2>Memory Files ({mediaFiles.length})</h2>
                    <div className="media-list">
                      {mediaFiles.map((m, idx) => (
                        <div key={`${m.path}-${idx}`} className="media-item">
                          <span title={m.path}>{m.path}</span>
                          <button
                            type="button"
                            className="icon-ghost icon-danger"
                            title="Remove file"
                            onClick={() =>
                              setMediaFiles((prev) => prev.filter((_, i) => i !== idx))
                            }
                          >
                            <IconTrash size={12} />
                          </button>
                        </div>
                      ))}
                    </div>
                  </section>
                </>
              )}

              <div className="insp-divider" />
              <section className="insp-section">
                <div className="curator-header-row">
                  <h2>Mixtape Curator</h2>
                  <div className="popover-anchor" onClick={(e) => e.stopPropagation()}>
                    <button
                      type="button"
                      className="btn btn-compact curator-presets-trigger"
                      aria-haspopup="menu"
                      aria-expanded={showMixtapePresets}
                      onClick={() => {
                        setShowShapeMenu(false);
                        setShowTemplatesPopover(false);
                        setShowOverflowMenu(false);
                        setShowLightPopover(false);
                        setShowCameraLockMenu(false);
                        setShowDriveMenu(false);
                        setShowMixtapePresets((v) => !v);
                      }}
                    >
                      <span>Presets</span>
                      <IconChevronDown size={11} className="muted-icon" />
                    </button>
                    {showMixtapePresets && (
                      <div className="menu-popover curator-presets-popover" role="menu">
                        {MIXTAPE_CURATOR_PRESETS.map((preset) => {
                          const isSelected = mixtapeThemePrompt.trim() === preset.themePrompt;
                          return (
                            <button
                              key={preset.id}
                              type="button"
                              role="menuitemradio"
                              aria-checked={isSelected}
                              className="menu-item"
                              style={isSelected ? { color: "var(--accent)", fontWeight: 600 } : undefined}
                              onClick={() => {
                                setShowMixtapePresets(false);
                                setMixtapeThemePrompt(preset.themePrompt);
                              }}
                            >
                              <IconSparkles size={13} className="muted-icon" />
                              <span style={{ flex: 1 }}>{preset.label}</span>
                              {isSelected && <IconCheck size={12} />}
                            </button>
                          );
                        })}
                      </div>
                    )}
                  </div>
                </div>
                <div className="curator-row">
                  <input
                    className="text-input"
                    placeholder="Theme (e.g. Late Night Tokyo Jazz)…"
                    value={mixtapeThemePrompt}
                    onChange={(e) => setMixtapeThemePrompt(e.target.value)}
                  />
                  <button
                    type="button"
                    className="btn btn-compact btn-primary"
                    onClick={() => {
                      const bp = generateMixtapeBlueprint(mixtapeThemePrompt || "Midnight Mixtape");
                      handleSelectMacosTemplate(createDocumentFromMixtapeBlueprint(bp));
                      setStatusNotice({
                        kind: "ok",
                        text: `Applied Mixtape Curator blueprint "${bp.volumeName}".`,
                      });
                    }}
                  >
                    Curate
                  </button>
                </div>
              </section>
            </div>
          )}

          {/* ANIMATE / MOTION MODE INSPECTOR (Real macOS Tilt Flipbook FISTA & Turntable 360° Parity) */}
          {inspectorTab === "inspector" && workspaceMode === "animate" && (
            <div className="inspector-stack">
              <section className="insp-section">
                <h2>Motion</h2>
                <div className="mac-seg-track mac-seg-3">
                  {(
                    [
                      ["static3D", "Off"],
                      ["tiltFlipbook", "Tilt"],
                      ["turntable", "Spin 360°"],
                    ] as [AnimationMode, string][]
                  ).map(([modeId, label]) => (
                    <button
                      key={modeId}
                      type="button"
                      className={`mac-seg-btn ${animationConfig.mode === modeId ? "mac-seg-active" : ""}`}
                      onClick={() => setAnimationConfig((prev) => ({ ...prev, mode: modeId }))}
                    >
                      {label}
                    </button>
                  ))}
                </div>

                {animationConfig.mode !== "static3D" && (
                  <>
                    <div className="symmetry-grid" style={{ marginTop: 4 }}>
                      {(
                        [
                          ["spin", "Spin"],
                          ["pulse", "Pulse"],
                          ["orbit", "Orbit"],
                          ["wave", "Wave"],
                          ["flip", "Flip"],
                          ["turn3D", "3D Turn"],
                        ] as [MotionPreset, string][]
                      ).map(([pid, label]) => (
                        <button
                          key={pid}
                          type="button"
                          className={`sym-tile ${animationConfig.preset === pid ? "sym-tile-active" : ""}`}
                          onClick={() =>
                            setAnimationConfig((prev) => ({ ...prev, preset: pid }))
                          }
                        >
                          <MotionStyleIcon preset={pid} size={14} />
                          <span>{label}</span>
                        </button>
                      ))}
                    </div>

                    <InspectorField
                      label="Frames"
                      valueLabel={`${animationConfig.frameCount}`}
                      canReset={animationConfig.frameCount !== 4}
                      onReset={() => setAnimationConfig((prev) => ({ ...prev, frameCount: 4 }))}
                    >
                      <input
                        type="range"
                        min={2}
                        max={16}
                        step={1}
                        value={animationConfig.frameCount}
                        onChange={(e) =>
                          setAnimationConfig((prev) => ({
                            ...prev,
                            frameCount: Number(e.target.value),
                          }))
                        }
                      />
                    </InspectorField>

                    <div className="inline-control-row">
                      <span className="inline-label">Illuminant</span>
                      <select
                        className="inline-select"
                        aria-label="Illuminant"
                        value={animationConfig.illuminant}
                        onChange={(e) =>
                          setAnimationConfig((prev) => ({
                            ...prev,
                            illuminant: e.target.value as IlluminantKind,
                          }))
                        }
                      >
                        <option value="phoneLED">Phone LED (Broadband)</option>
                        <option value="whiteFlashlight">White Flashlight</option>
                        <option value="narrowband532">532 nm Narrowband</option>
                      </select>
                    </div>

                    <div
                      className={`banner-row ${animClarity.separationPercent >= 70 ? "banner-ok" : "banner-warn"}`}
                    >
                      <span>
                        Frame Clarity: <strong>{Math.round(animClarity.separationPercent)}%</strong>{" "}
                        ({animClarity.badge} · max {animClarity.recommendedMaxFrames})
                      </span>
                      {animationConfig.frameCount > animClarity.recommendedMaxFrames && (
                        <button
                          type="button"
                          className="btn btn-compact"
                          onClick={() =>
                            setAnimationConfig((prev) => ({
                              ...prev,
                              frameCount: autoClampFrameCount(prev.frameCount, prev.illuminant),
                            }))
                          }
                        >
                          Auto-Clamp
                        </button>
                      )}
                    </div>

                    <div className="equal-row">
                      <button
                        type="button"
                        className={`btn btn-compact ${autoRock ? "btn-active" : ""}`}
                        style={{ flex: 1 }}
                        onClick={() => setAutoRock((r) => !r)}
                      >
                        {autoRock ? <IconPause size={12} /> : <IconPlay size={12} />}
                        <span>{autoRock ? "Stop Rock" : "Auto-Rock"}</span>
                      </button>
                      <button
                        type="button"
                        className="btn btn-compact"
                        style={{ flex: 1 }}
                        onClick={() => flipbookInputRef.current?.click()}
                      >
                        <IconImport size={12} />
                        <span>Import Frames…</span>
                      </button>
                    </div>

                    <InspectorField
                      label="Frame Scrubber"
                      valueLabel={`#${activeAnimFrame + 1} / ${animationConfig.frameCount}`}
                    >
                      <input
                        type="range"
                        min={0}
                        max={Math.max(1, animationConfig.frameCount - 1)}
                        step={1}
                        value={Math.min(activeAnimFrame, animationConfig.frameCount - 1)}
                        onChange={(e) => {
                          const idx = Number(e.target.value);
                          setActiveAnimFrame(idx);
                          const frac = idx / Math.max(1, animationConfig.frameCount - 1);
                          setTiltDeg(Math.round(-22 + frac * 44));
                        }}
                      />
                    </InspectorField>
                  </>
                )}
              </section>

              <div className="insp-divider" />

              <section className="insp-section">
                <h2>Turntable &amp; Viewing</h2>
                <button
                  type="button"
                  className={`btn ${autoSpin ? "btn-active" : ""}`}
                  onClick={() => setAutoSpin((s) => !s)}
                >
                  {autoSpin ? <IconPause size={13} /> : <IconPlay size={13} />}
                  {autoSpin ? "Pause Turntable" : "Start 360° Turntable"}
                </button>

                <div className="inline-control-row">
                  <span className="inline-label">Viewing Preset</span>
                  <select
                    className="inline-select"
                    aria-label="Viewing Preset"
                    value={viewingPresetId}
                    onChange={(e) =>
                      applyViewingPreset(e.target.value as ViewingConfigurationPreset)
                    }
                  >
                    {VIEWING_PRESETS.map((p) => (
                      <option key={p.id} value={p.id}>
                        {p.label}
                      </option>
                    ))}
                  </select>
                </div>

                <div className="notice">{activeViewingPreset.viewingGuide}</div>
              </section>

              <div className="insp-divider" />

              <section className="insp-section">
                <h2>Studio Point Light</h2>
                <InspectorField
                  label="Light Elevation"
                  valueLabel={`${Math.round(doc.lightElevationDeg)}°`}
                  help={LIGHT_ELEVATION_HELP}
                  canReset={doc.lightElevationDeg !== 35}
                  onReset={() => setDoc((prev) => ({ ...prev, lightElevationDeg: 35 }))}
                >
                  <input
                    type="range"
                    min={5}
                    max={85}
                    step={1}
                    value={doc.lightElevationDeg}
                    onChange={(e) =>
                      setDoc((prev) => ({ ...prev, lightElevationDeg: Number(e.target.value) }))
                    }
                  />
                </InspectorField>

                <InspectorField
                  label="Light Azimuth"
                  valueLabel={`${Math.round(doc.lightAzimuthDeg)}°`}
                  help={LIGHT_AZIMUTH_HELP}
                  canReset={doc.lightAzimuthDeg !== 225}
                  onReset={() => setDoc((prev) => ({ ...prev, lightAzimuthDeg: 225 }))}
                >
                  <input
                    type="range"
                    min={0}
                    max={359}
                    step={1}
                    value={doc.lightAzimuthDeg}
                    onChange={(e) =>
                      setDoc((prev) => ({ ...prev, lightAzimuthDeg: Number(e.target.value) }))
                    }
                  />
                </InspectorField>

                <label
                  className="checkbox-row"
                  title="Simulates both +1 and −1 diffraction reflections seen under a bright lamp."
                >
                  <input
                    type="checkbox"
                    checked={twinOrders}
                    onChange={(e) => setTwinOrders(e.target.checked)}
                  />
                  <span>Twin ±1 Orders</span>
                </label>

                <InspectorField
                  label="Disc Tilt"
                  valueLabel={`${tiltDeg >= 0 ? "+" : ""}${tiltDeg.toFixed(0)}°`}
                  canReset={tiltDeg !== 0}
                  onReset={() => setTiltDeg(0)}
                >
                  <input
                    type="range"
                    min={-25}
                    max={25}
                    step={1}
                    value={tiltDeg}
                    onChange={(e) => setTiltDeg(Number(e.target.value))}
                  />
                </InspectorField>
              </section>
            </div>
          )}

          {/* DESIGNER TAB — Accessible across Design, Motion & Files modes (macOS InspectorView parity) */}
          {inspectorTab === "agent" && (
            <DesignAgentPanel
              doc={doc}
              geminiApiKey={storedApiKeys.gemini}
              openaiApiKey={storedApiKeys.openai}
              anthropicApiKey={storedApiKeys.anthropic}
              meshyApiKey={storedApiKeys.meshy}
              onCommitDoc={(nextDoc) => commitDoc(() => withDriveSmartTrimDefault(nextDoc))}
              onDeferredRequests={handleDesignAgentDeferred}
              onOpenSettings={() => {
                setSettingsInitialTab("aiApis");
                setShowSettings(true);
              }}
              onOpenReview={() => setShowReviewModal(true)}
              onUndo={handleUndo}
              canUndo={undoStack.length > 0}
            />
          )}

          {/* DESIGN MODE -> INSPECTOR TAB (Exact macOS InspectorView.swift layout) */}
          {workspaceMode === "design" && inspectorTab === "inspector" && (
            selectedLayerIds.length > 1 ? (
              <div className="inspector-stack">
                <div className="insp-breadcrumb-row">
                  <button
                    type="button"
                    className="breadcrumb-link"
                    onClick={() => {
                      setSelectedLayerId(null);
                      setSelectedLayerIds([]);
                    }}
                  >
                    <IconChevronLeft size={13} />
                    <span>Disc Settings</span>
                  </button>
                </div>

                <div className="insp-layer-header">
                  <div className="insp-layer-identity">
                    <span className="insp-layer-icon">
                      <IconLayers size={14} />
                    </span>
                    <span style={{ fontSize: 13.5, fontWeight: 600 }}>
                      {selectedLayerIds.length} Layers Selected
                    </span>
                  </div>
                  <div className="insp-layer-header-actions">
                    <button
                      type="button"
                      className="icon-ghost"
                      title="Toggle visibility for selected layers"
                      onClick={() => {
                        const sel = new Set(selectedLayerIds);
                        const anyHidden = doc.layers.some((l) => sel.has(l.id) && !l.isVisible);
                        commitDoc((prev) => ({
                          ...prev,
                          layers: prev.layers.map((l) =>
                            sel.has(l.id) ? { ...l, isVisible: anyHidden } : l,
                          ),
                        }));
                      }}
                    >
                      <IconEye size={14} />
                    </button>
                    <button
                      type="button"
                      className="icon-ghost icon-danger"
                      title="Delete selected layers"
                      onClick={() => {
                        const sel = new Set(selectedLayerIds);
                        commitDoc((prev) => ({
                          ...prev,
                          layers: normalizeGroups(prev.layers.filter((l) => !sel.has(l.id))),
                        }));
                        setSelectedLayerId(null);
                        setSelectedLayerIds([]);
                      }}
                    >
                      <IconTrash size={14} />
                    </button>
                  </div>
                </div>

                <div className="action-trio">
                  <button
                    type="button"
                    className="trio-btn"
                    onClick={duplicateSelection}
                  >
                    <IconCopy size={12} />
                    <span>Duplicate</span>
                  </button>
                  <button
                    type="button"
                    className="trio-btn"
                    onClick={mirrorSelectedLayers}
                    title="Mirror (Ctrl+Alt+M)"
                    aria-keyshortcuts="Control+Alt+M"
                  >
                    <IconMirror size={12} />
                    <span>Mirror</span>
                  </button>
                  <button
                    type="button"
                    className="trio-btn"
                    onClick={snapSelectedLayers}
                    title="Snap to Ring (Ctrl+Alt+R)"
                    aria-keyshortcuts="Control+Alt+R"
                  >
                    <IconSnap size={12} />
                    <span>Snap</span>
                  </button>
                </div>

                <div className="insp-divider" />

                {groupControls && <>{groupControls}<div className="insp-divider" /></>}

                <section className="insp-section">
                  <h2>Shared Shimmer Tint</h2>
                  <select
                    className="inline-select"
                    aria-label="Shared Shimmer Tint"
                    value={selectedLayer?.spectralTint ?? "neutral"}
                    onChange={(e) => {
                      const nextTint = e.target.value as SpectralTint;
                      const sel = new Set(selectedLayerIds);
                      commitDoc((prev) => ({
                        ...prev,
                        layers: prev.layers.map((l) =>
                          sel.has(l.id) ? { ...l, spectralTint: nextTint } : l,
                        ),
                      }));
                    }}
                  >
                    {(Object.keys(SPECTRAL_TINT_LABELS) as SpectralTint[]).map((t) => (
                      <option key={t} value={t}>
                        {SPECTRAL_TINT_LABELS[t]}
                      </option>
                    ))}
                  </select>
                </section>

                <div className="insp-divider" />

                <section className="insp-section">
                  <h2>Selected Layers</h2>
                  <div className="layer-list">
                    {doc.layers
                      .filter((l) => selectedLayerIds.includes(l.id))
                      .map((l) => (
                        <button
                          key={l.id}
                          type="button"
                          className="layer-row"
                          style={{ border: "none", width: "100%", textAlign: "left" }}
                          onClick={() => selectLayer(l.id, false)}
                        >
                          <span className="layer-icon">
                            {l.kind === "curvedText3D" ? (
                              <IconType size={13} />
                            ) : l.kind === "design2D" ? (
                              <IconImage size={13} />
                            ) : (
                              <IconCube size={13} />
                            )}
                          </span>
                          <span className="layer-name">{l.name}</span>
                        </button>
                      ))}
                  </div>
                </section>
              </div>
            ) : selectedLayer ? (
              <div className="inspector-stack">
                {/* Breadcrumb Row: < Disc Settings */}
                <div className="insp-breadcrumb-row">
                  <button
                    type="button"
                    className="breadcrumb-link"
                    onClick={() => selectLayer(null)}
                  >
                    <IconChevronLeft size={13} />
                    <span>Disc Settings</span>
                  </button>
                </div>

                {/* Layer Identity Row + Visibility & Delete */}
                <div className="insp-layer-header">
                  <div className="insp-layer-identity">
                    <span className="insp-layer-icon">
                      {selectedLayer.kind === "curvedText3D" ? (
                        <IconType size={14} />
                      ) : selectedLayer.kind === "design2D" ? (
                        <IconImage size={14} />
                      ) : (
                        <IconCube size={14} />
                      )}
                    </span>
                    <input
                      className="insp-layer-title-input"
                      value={selectedLayer.name}
                      aria-label="Layer name"
                      onChange={(e) => updateSelectedLayer({ name: e.target.value })}
                    />
                  </div>
                  <div className="insp-layer-header-actions">
                    <button
                      type="button"
                      className="icon-ghost"
                      title={selectedLayer.isVisible ? "Hide layer" : "Show layer"}
                      onClick={() => updateSelectedLayer({ isVisible: !selectedLayer.isVisible })}
                    >
                      {selectedLayer.isVisible ? <IconEye size={14} /> : <IconEyeOff size={14} />}
                    </button>
                    <button
                      type="button"
                      className="icon-ghost icon-danger"
                      title="Delete layer"
                      onClick={() => removeLayer(selectedLayer.id)}
                    >
                      <IconTrash size={14} />
                    </button>
                  </div>
                </div>

                {/* Action Row: Duplicate | Mirror | Snap (Mirror & Snap hidden in Full Disc mode, matching macOS) */}
                <div
                  className="action-trio"
                  style={
                    selectedLayer.fillMode === "cover"
                      ? { gridTemplateColumns: "1fr" }
                      : undefined
                  }
                >
                  <button
                    type="button"
                    className="trio-btn"
                    onClick={() => duplicateLayer(selectedLayer)}
                    title="Duplicate (Ctrl+D)"
                    aria-keyshortcuts="Control+D"
                  >
                    <IconCopy size={12} />
                    <span>Duplicate</span>
                  </button>
                  {selectedLayer.fillMode !== "cover" && (
                    <>
                      <button
                        type="button"
                        className="trio-btn"
                        onClick={mirrorSelectedLayer}
                        title="Mirror (Ctrl+Alt+M)"
                        aria-keyshortcuts="Control+Alt+M"
                      >
                        <IconMirror size={12} />
                        <span>Mirror</span>
                      </button>
                      <button
                        type="button"
                        className="trio-btn"
                        onClick={snapSelectedLayer}
                        title="Snap to Ring (Ctrl+Alt+R)"
                        aria-keyshortcuts="Control+Alt+R"
                      >
                        <IconSnap size={12} />
                        <span>Snap</span>
                      </button>
                    </>
                  )}
                </div>

                <div className="insp-divider" />

                {groupControls && <>{groupControls}<div className="insp-divider" /></>}

                {/* IMAGE -> 3D EXTRUDE / PHOTO DEPTH SECTION (for imported PNG/JPG/WebP/SVG) */}
                {selectedLayer.imageDataUrl && (
                  <>
                    <section className="insp-section">
                      <h2>Image to 3D</h2>
                      <div className="mac-seg-track">
                        <button
                          type="button"
                          className={`mac-seg-btn ${(selectedLayer.image3DMode ?? "extrude3D") === "extrude3D" ? "mac-seg-active" : ""}`}
                          onClick={() => void rebuildImageLayer3D(selectedLayer, "extrude3D")}
                        >
                          3D Extrude
                        </button>
                        <button
                          type="button"
                          className={`mac-seg-btn ${selectedLayer.image3DMode === "photoDepth" ? "mac-seg-active" : ""}`}
                          onClick={() => void rebuildImageLayer3D(selectedLayer, "photoDepth")}
                        >
                          Photo Depth
                        </button>
                      </div>
                      {(selectedLayer.image3DMode ?? "extrude3D") === "extrude3D" && (
                        <>
                          <InspectorField
                            label="Thickness"
                            valueLabel={`${Math.round((selectedLayer.extrudeThickness ?? DEFAULT_SILHOUETTE_EXTRUDE.thickness) * 100)}%`}
                            canReset={(selectedLayer.extrudeThickness ?? DEFAULT_SILHOUETTE_EXTRUDE.thickness) !== DEFAULT_SILHOUETTE_EXTRUDE.thickness}
                            onReset={() =>
                              void rebuildImageLayer3D(selectedLayer, "extrude3D", {
                                thickness: DEFAULT_SILHOUETTE_EXTRUDE.thickness,
                              })
                            }
                          >
                            <input
                              type="range"
                              min={0.08}
                              max={0.65}
                              step={0.02}
                              value={selectedLayer.extrudeThickness ?? DEFAULT_SILHOUETTE_EXTRUDE.thickness}
                              onChange={(e) =>
                                void rebuildImageLayer3D(selectedLayer, "extrude3D", {
                                  thickness: Number(e.target.value),
                                })
                              }
                            />
                          </InspectorField>
                          <InspectorField
                            label="Edge Bevel"
                            valueLabel={`${Math.round((selectedLayer.extrudeBevel ?? DEFAULT_SILHOUETTE_EXTRUDE.bevel) * 1000)}`}
                            canReset={(selectedLayer.extrudeBevel ?? DEFAULT_SILHOUETTE_EXTRUDE.bevel) !== DEFAULT_SILHOUETTE_EXTRUDE.bevel}
                            onReset={() =>
                              void rebuildImageLayer3D(selectedLayer, "extrude3D", {
                                bevel: DEFAULT_SILHOUETTE_EXTRUDE.bevel,
                              })
                            }
                          >
                            <input
                              type="range"
                              min={0}
                              max={0.14}
                              step={0.005}
                              value={selectedLayer.extrudeBevel ?? DEFAULT_SILHOUETTE_EXTRUDE.bevel}
                              onChange={(e) =>
                                void rebuildImageLayer3D(selectedLayer, "extrude3D", {
                                  bevel: Number(e.target.value),
                                })
                              }
                            />
                          </InspectorField>
                        </>
                      )}
                      <button
                        type="button"
                        className="btn btn-compact"
                        style={{ width: "100%" }}
                        onClick={() =>
                          void rebuildImageLayer3D(
                            selectedLayer,
                            selectedLayer.image3DMode ?? "extrude3D",
                            { forceNeuralCutout: true },
                          )
                        }
                      >
                        Cut Out Background (BiRefNet AI)
                      </button>
                    </section>
                    <div className="insp-divider" />
                  </>
                )}

                {/* TEXT SECTION (for Curved Text layers) */}
                {selectedLayer.kind === "curvedText3D" && selectedLayer.text && (
                  <>
                    <section className="insp-section">
                      <h2>Text</h2>
                      <input
                        className="text-input"
                        value={selectedLayer.text.text}
                        onChange={(e) => {
                          const v = e.target.value;
                          updateSelectedLayer({
                            name: v || "Curved Text",
                            text: { ...selectedLayer.text!, text: v },
                          });
                        }}
                      />

                      {/* Font Family & Weight directly inside top-level Text section (macOS InspectorView parity) */}
                      <div className="font-picker-row">
                        <select
                          aria-label="Font family"
                          value={selectedLayer.text.fontFamily}
                          onChange={(e) => {
                            const fam = e.target.value;
                            void loadGoogleFont(fam);
                            updateSelectedLayer({
                              text: { ...selectedLayer.text!, fontFamily: fam },
                            });
                          }}
                        >
                          <optgroup label="System Fonts">
                            {FONT_FAMILIES.map((f) => (
                              <option key={f} value={f}>
                                {f}
                              </option>
                            ))}
                          </optgroup>
                          <optgroup label="Google Fonts">
                            {GOOGLE_FONTS_CATALOG.map((gf) => (
                              <option key={gf.family} value={gf.family}>
                                {gf.family}
                              </option>
                            ))}
                          </optgroup>
                        </select>
                        <select
                          aria-label="Font weight"
                          value={selectedLayer.text.fontStyle ?? "700"}
                          onChange={(e) =>
                            updateSelectedLayer({
                              text: { ...selectedLayer.text!, fontStyle: e.target.value },
                            })
                          }
                        >
                          {FONT_WEIGHTS.map((w) => (
                            <option key={w.value} value={w.value}>
                              {w.label}
                            </option>
                          ))}
                        </select>
                      </div>

                      <div className="mac-seg-track">
                        <button
                          type="button"
                          className={`mac-seg-btn ${!selectedLayer.text.flipForBottomArc ? "mac-seg-active" : ""}`}
                          onClick={() =>
                            updateSelectedLayer({
                              angleDeg: 90,
                              text: { ...selectedLayer.text!, flipForBottomArc: false },
                            })
                          }
                        >
                          Top Arc
                        </button>
                        <button
                          type="button"
                          className={`mac-seg-btn ${selectedLayer.text.flipForBottomArc ? "mac-seg-active" : ""}`}
                          onClick={() =>
                            updateSelectedLayer({
                              angleDeg: 270,
                              text: { ...selectedLayer.text!, flipForBottomArc: true },
                            })
                          }
                        >
                          Bottom Arc
                        </button>
                      </div>

                      <InspectorField
                        label="Font Size"
                        valueLabel={`${selectedLayer.text.fontSizeMm.toFixed(1)} mm`}
                        canReset={selectedLayer.text.fontSizeMm !== 5.6}
                        onReset={() =>
                          updateSelectedLayer({
                            text: { ...selectedLayer.text!, fontSizeMm: 5.6 },
                          })
                        }
                      >
                        <input
                          type="range"
                          min={2.2}
                          max={12}
                          step={0.1}
                          value={selectedLayer.text.fontSizeMm}
                          onChange={(e) =>
                            updateSelectedLayer({
                              text: {
                                ...selectedLayer.text!,
                                fontSizeMm: Number(e.target.value),
                              },
                            })
                          }
                        />
                      </InspectorField>
                    </section>
                    <div className="insp-divider" />
                  </>
                )}

                {/* SHAPE SECTION (for 3D Model layers) */}
                {selectedLayer.kind === "model3D" && (
                  <>
                    <section className="insp-section">
                      <h2>3D Model</h2>
                      <div className="inline-control-row">
                        <span className="inline-label">Shape</span>
                        <select
                          className="inline-select"
                          aria-label="3D Shape"
                          value={selectedLayer.customMesh ? "__custom__" : (selectedLayer.modelId ?? "star")}
                          onChange={(e) => {
                            const val = e.target.value;
                            if (val === "__custom__") return;
                            const sid = val as ShapeId;
                            updateSelectedLayer({
                              modelId: sid,
                              customMesh: undefined,
                              objText: undefined,
                              name: SHAPE_LABELS[sid],
                            });
                          }}
                        >
                          {selectedLayer.customMesh && (
                            <option value="__custom__">{selectedLayer.name} (Custom)</option>
                          )}
                          {(Object.keys(SHAPE_LABELS) as ShapeId[]).map((sid) => (
                            <option key={sid} value={sid}>
                              {SHAPE_LABELS[sid]}
                            </option>
                          ))}
                        </select>
                      </div>
                    </section>
                    <div className="insp-divider" />
                  </>
                )}

                {/* PLACEMENT SECTION */}
                <section className="insp-section">
                  <h2>Placement</h2>

                  {selectedLayer.kind !== "curvedText3D" && (
                    <div className="mac-seg-track">
                      <button
                        type="button"
                        className={`mac-seg-btn ${selectedLayer.fillMode === "ring" ? "mac-seg-active" : ""}`}
                        onClick={() => updateSelectedLayer({ fillMode: "ring" })}
                      >
                        Ring
                      </button>
                      <button
                        type="button"
                        className={`mac-seg-btn ${selectedLayer.fillMode === "cover" ? "mac-seg-active" : ""}`}
                        disabled={Boolean(selectedLayer.groupId)}
                        onClick={() => updateSelectedLayer({ fillMode: "cover" })}
                      >
                        Full Disc
                      </button>
                    </div>
                  )}

                  {selectedLayer.fillMode === "ring" || selectedLayer.kind === "curvedText3D" ? (
                    <>
                      <InspectorField
                        label="Ring Radius"
                        valueLabel={`${selectedLayer.radiusMm.toFixed(1)} mm`}
                        help="Radial position on the 24–58 mm writable optical annulus."
                        canReset={selectedLayer.radiusMm !== 50}
                        onReset={() => updateSelectedLayer({ radiusMm: 50 })}
                      >
                        <input
                          type="range"
                          min={26}
                          max={55}
                          step={snapEnabled ? 2 : 0.5}
                          value={selectedLayer.radiusMm}
                          onChange={(e) => {
                            let val = Number(e.target.value);
                            if (snapEnabled) {
                              for (const r of [30, 34, 41, 50]) {
                                if (Math.abs(val - r) <= 1.2) {
                                  val = r;
                                  break;
                                }
                              }
                            }
                            updateSelectedLayer({ radiusMm: val });
                          }}
                        />
                      </InspectorField>

                      <InspectorField
                        label="Angle"
                        valueLabel={`${Math.round(selectedLayer.angleDeg)}°`}
                        help="Polar angle CCW from 3:00 (90° = 12:00 top, 270° = 6:00 bottom)."
                        canReset={selectedLayer.angleDeg !== 90}
                        onReset={() => updateSelectedLayer({ angleDeg: 90 })}
                      >
                        <input
                          type="range"
                          min={0}
                          max={360}
                          step={snapEnabled ? 15 : 1}
                          value={selectedLayer.angleDeg}
                          onChange={(e) =>
                            updateSelectedLayer({ angleDeg: Number(e.target.value) })
                          }
                        />
                      </InspectorField>

                      {selectedLayer.kind !== "curvedText3D" && (
                        <>
                          <InspectorField
                            label="Scale"
                            valueLabel={`${selectedLayer.scale.toFixed(1)} mm`}
                            canReset={selectedLayer.scale !== 12}
                            onReset={() => updateSelectedLayer({ scale: 12 })}
                          >
                            <input
                              type="range"
                              min={2}
                              max={48}
                              step={0.5}
                              value={selectedLayer.scale}
                              onChange={(e) =>
                                updateSelectedLayer({ scale: Number(e.target.value) })
                              }
                            />
                          </InspectorField>
                          <InspectorField
                            label="Rotation"
                            valueLabel={`${Math.round(selectedLayer.rotationDeg)}°`}
                            canReset={selectedLayer.rotationDeg !== 0}
                            onReset={() => updateSelectedLayer({ rotationDeg: 0 })}
                          >
                            <input
                              type="range"
                              min={-180}
                              max={180}
                              step={1}
                              value={selectedLayer.rotationDeg}
                              onChange={(e) =>
                                updateSelectedLayer({ rotationDeg: Number(e.target.value) })
                              }
                            />
                          </InspectorField>
                        </>
                      )}
                    </>
                  ) : (
                    <>
                      {/* 2D Interactive Cover Pan Pad (macOS CoverPanPad parity) */}
                      <div
                        className="cover-pan-pad"
                        title="Drag to pan Full Disc artwork · Double-click to center"
                        onDoubleClick={() =>
                          updateSelectedLayer({ coverOffsetXMm: 0, coverOffsetYMm: 0 })
                        }
                        onPointerDown={(e) => {
                          const el = e.currentTarget;
                          el.setPointerCapture(e.pointerId);
                          const updateFromEvent = (ev: PointerEvent | React.PointerEvent) => {
                            const rect = el.getBoundingClientRect();
                            const nx = ((ev.clientX - rect.left) / rect.width) * 2 - 1;
                            const ny = -(((ev.clientY - rect.top) / rect.height) * 2 - 1);
                            const ox = Math.max(-30, Math.min(30, Math.round(nx * 30 * 2) / 2));
                            const oy = Math.max(-30, Math.min(30, Math.round(ny * 30 * 2) / 2));
                            updateSelectedLayer({ coverOffsetXMm: ox, coverOffsetYMm: oy });
                          };
                          updateFromEvent(e);
                          const onMove = (ev: PointerEvent) => updateFromEvent(ev);
                          const onUp = () => {
                            window.removeEventListener("pointermove", onMove);
                            window.removeEventListener("pointerup", onUp);
                          };
                          window.addEventListener("pointermove", onMove);
                          window.addEventListener("pointerup", onUp);
                        }}
                      >
                        {/* Guides follow the theme text color, so they read on light panels too. */}
                        <svg
                          width="100%"
                          height="100%"
                          viewBox="0 0 240 112"
                          aria-hidden="true"
                          style={{ color: "var(--text)" }}
                        >
                          <line x1="120" y1="8" x2="120" y2="104" stroke="currentColor" strokeOpacity="0.1" strokeDasharray="3 3" />
                          <line x1="20" y1="56" x2="220" y2="56" stroke="currentColor" strokeOpacity="0.1" strokeDasharray="3 3" />
                          <circle cx="120" cy="56" r="46" fill="none" stroke="var(--border-strong)" strokeWidth="1" />
                          <circle cx="120" cy="56" r="16" fill="none" stroke="currentColor" strokeOpacity="0.12" strokeDasharray="2 2" />
                          <line
                            x1="120"
                            y1="56"
                            x2={120 + (selectedLayer.coverOffsetXMm / 30) * 46}
                            y2={56 - (selectedLayer.coverOffsetYMm / 30) * 46}
                            stroke="var(--accent)"
                            strokeWidth="1.5"
                            strokeOpacity="0.65"
                          />
                          <circle
                            cx={120 + (selectedLayer.coverOffsetXMm / 30) * 46}
                            cy={56 - (selectedLayer.coverOffsetYMm / 30) * 46}
                            r="5.5"
                            fill="var(--accent)"
                            stroke="var(--accent-on, #ffffff)"
                            strokeWidth="1.5"
                          />
                        </svg>
                      </div>
                      <InspectorField
                        label="Offset X"
                        valueLabel={`${selectedLayer.coverOffsetXMm >= 0 ? "+" : ""}${selectedLayer.coverOffsetXMm.toFixed(1)} mm`}
                        canReset={selectedLayer.coverOffsetXMm !== 0}
                        onReset={() => updateSelectedLayer({ coverOffsetXMm: 0 })}
                      >
                        <input
                          type="range"
                          min={-30}
                          max={30}
                          step={0.5}
                          value={selectedLayer.coverOffsetXMm}
                          onChange={(e) =>
                            updateSelectedLayer({ coverOffsetXMm: Number(e.target.value) })
                          }
                        />
                      </InspectorField>
                      <InspectorField
                        label="Offset Y"
                        valueLabel={`${selectedLayer.coverOffsetYMm >= 0 ? "+" : ""}${selectedLayer.coverOffsetYMm.toFixed(1)} mm`}
                        canReset={selectedLayer.coverOffsetYMm !== 0}
                        onReset={() => updateSelectedLayer({ coverOffsetYMm: 0 })}
                      >
                        <input
                          type="range"
                          min={-30}
                          max={30}
                          step={0.5}
                          value={selectedLayer.coverOffsetYMm}
                          onChange={(e) =>
                            updateSelectedLayer({ coverOffsetYMm: Number(e.target.value) })
                          }
                        />
                      </InspectorField>
                      <InspectorField
                        label="Zoom"
                        valueLabel={`${selectedLayer.coverZoom.toFixed(2)}×`}
                        canReset={selectedLayer.coverZoom !== 1}
                        onReset={() => updateSelectedLayer({ coverZoom: 1 })}
                      >
                        <input
                          type="range"
                          min={0.4}
                          max={2.2}
                          step={0.05}
                          value={selectedLayer.coverZoom}
                          onChange={(e) =>
                            updateSelectedLayer({ coverZoom: Number(e.target.value) })
                          }
                        />
                      </InspectorField>
                      <InspectorField
                        label="Rotation"
                        valueLabel={`${Math.round(selectedLayer.rotationDeg)}°`}
                        canReset={selectedLayer.rotationDeg !== 0}
                        onReset={() => updateSelectedLayer({ rotationDeg: 0 })}
                      >
                        <input
                          type="range"
                          min={-180}
                          max={180}
                          step={1}
                          value={selectedLayer.rotationDeg}
                          onChange={(e) =>
                            updateSelectedLayer({ rotationDeg: Number(e.target.value) })
                          }
                        />
                      </InspectorField>
                    </>
                  )}
                </section>

                <div className="insp-divider" />

                {/* 3D DEPTH SECTION */}
                <section className="insp-section">
                  <h2>3D Depth</h2>
                  <InspectorField
                    label="Float Depth"
                    valueLabel={`${selectedLayer.zOffsetMm >= 0 ? "+" : ""}${selectedLayer.zOffsetMm.toFixed(1)} mm`}
                    help="Positive floats above the disc surface; negative recesses behind the mirror plane."
                    canReset={selectedLayer.zOffsetMm !== 0}
                    onReset={() => updateSelectedLayer({ zOffsetMm: 0 })}
                  >
                    <input
                      type="range"
                      min={-15}
                      max={15}
                      step={0.5}
                      value={selectedLayer.zOffsetMm}
                      onChange={(e) =>
                        updateSelectedLayer({ zOffsetMm: Number(e.target.value) })
                      }
                    />
                  </InspectorField>

                  {staticStereo && doc.stereoViewPreset === "continuousFullBand8" &&
                    selectedLayer.kind === "model3D" && selectedLayer.isVisible && (
                      <button
                        type="button"
                        className="btn btn-compact"
                        title="Move the front of the model toward the disc surface. This can reduce colored edges on flat logos. The model stays just as thick."
                        onClick={() => {
                          const focused = focusFrontFace(doc, selectedLayer);
                          if (focused !== selectedLayer) updateSelectedLayer({ zOffsetMm: focused.zOffsetMm });
                        }}
                      >
                        Focus front face
                      </button>
                  )}

                  <div className="inline-control-row">
                    <span className="inline-label">Shimmer Tint</span>
                    <select
                      className="inline-select"
                      aria-label="Shimmer Tint"
                      value={selectedLayer.spectralTint}
                      onChange={(e) =>
                        updateSelectedLayer({ spectralTint: e.target.value as SpectralTint })
                      }
                    >
                      {(Object.keys(SPECTRAL_TINT_LABELS) as SpectralTint[]).map((t) => (
                        <option key={t} value={t}>
                          {SPECTRAL_TINT_LABELS[t]}
                        </option>
                      ))}
                    </select>
                  </div>

                  {selectedLayer.kind === "model3D" && (
                    <>
                      <InspectorField
                        label="3D Yaw"
                        valueLabel={`${Math.round(selectedLayer.yaw3DDeg)}°`}
                        canReset={selectedLayer.yaw3DDeg !== 0}
                        onReset={() => updateSelectedLayer({ yaw3DDeg: 0 })}
                      >
                        <input
                          type="range"
                          min={-180}
                          max={180}
                          step={1}
                          value={selectedLayer.yaw3DDeg}
                          onChange={(e) =>
                            updateSelectedLayer({ yaw3DDeg: Number(e.target.value) })
                          }
                        />
                      </InspectorField>
                      <InspectorField
                        label="3D Pitch"
                        valueLabel={`${Math.round(selectedLayer.pitch3DDeg)}°`}
                        canReset={selectedLayer.pitch3DDeg !== 0}
                        onReset={() => updateSelectedLayer({ pitch3DDeg: 0 })}
                      >
                        <input
                          type="range"
                          min={-90}
                          max={90}
                          step={1}
                          value={selectedLayer.pitch3DDeg}
                          onChange={(e) =>
                            updateSelectedLayer({ pitch3DDeg: Number(e.target.value) })
                          }
                        />
                      </InspectorField>
                      <InspectorField
                        label="3D Roll"
                        valueLabel={`${Math.round(selectedLayer.roll3DDeg)}°`}
                        canReset={selectedLayer.roll3DDeg !== 0}
                        onReset={() => updateSelectedLayer({ roll3DDeg: 0 })}
                      >
                        <input
                          type="range"
                          min={-180}
                          max={180}
                          step={1}
                          value={selectedLayer.roll3DDeg}
                          onChange={(e) =>
                            updateSelectedLayer({ roll3DDeg: Number(e.target.value) })
                          }
                        />
                      </InspectorField>
                      <InspectorField
                        label="Depth Relief"
                        valueLabel={`${selectedLayer.depthScale.toFixed(2)}×`}
                        canReset={selectedLayer.depthScale !== 1}
                        onReset={() => updateSelectedLayer({ depthScale: 1 })}
                      >
                        <input
                          type="range"
                          min={0.05}
                          max={4.5}
                          step={0.05}
                          value={selectedLayer.depthScale}
                          onChange={(e) =>
                            updateSelectedLayer({ depthScale: Number(e.target.value) })
                          }
                        />
                      </InspectorField>
                      {doc.format === "bdr" && doc.renderStyle === "stereoParallax3D" && animationConfig.mode === "static3D" && (
                        <button className="btn btn-compact" type="button" onClick={() =>
                          updateSelectedLayer({depthScale: fitParallax(doc, selectedLayer).depthScale,
                            spectralTint: "neutral", stereoViewMask: 255})}>
                          Optimize depth for 3D
                        </button>
                      )}
                      {selectedLayer.customMesh && (
                        <button
                          type="button"
                          className="btn btn-compact"
                          onClick={() =>
                            setSplatPrepTarget({
                              mesh: selectedLayer.customMesh!,
                              name: selectedLayer.name,
                              layerId: selectedLayer.id,
                            })
                          }
                        >
                          Trim &amp; Straighten…
                        </button>
                      )}
                    </>
                  )}

                  {selectedLayer.kind === "design2D" && (
                    <>
                      <InspectorField
                        label="Relief Height"
                        valueLabel={`${(selectedLayer.imageReliefHeightMm ?? 3.0).toFixed(1)} mm`}
                        canReset={(selectedLayer.imageReliefHeightMm ?? 3.0) !== 3.0}
                        onReset={() => updateSelectedLayer({ imageReliefHeightMm: 3.0 })}
                      >
                        <input
                          type="range"
                          min={0.5}
                          max={10}
                          step={0.2}
                          value={selectedLayer.imageReliefHeightMm ?? 3.0}
                          onChange={(e) =>
                            updateSelectedLayer({ imageReliefHeightMm: Number(e.target.value) })
                          }
                        />
                      </InspectorField>
                      <InspectorField
                        label="Relief Threshold"
                        valueLabel={`${Math.round((selectedLayer.imageThreshold ?? 0.08) * 100)}%`}
                        canReset={(selectedLayer.imageThreshold ?? 0.08) !== 0.08}
                        onReset={() => updateSelectedLayer({ imageThreshold: 0.08 })}
                      >
                        <input
                          type="range"
                          min={0.02}
                          max={0.6}
                          step={0.02}
                          value={selectedLayer.imageThreshold ?? 0.08}
                          onChange={(e) =>
                            updateSelectedLayer({ imageThreshold: Number(e.target.value) })
                          }
                        />
                      </InspectorField>
                      <label className="checkbox-row">
                        <input
                          type="checkbox"
                          checked={Boolean(selectedLayer.imageInvert)}
                          onChange={(e) => updateSelectedLayer({ imageInvert: e.target.checked })}
                        />
                        <span>Invert Relief Polarity</span>
                      </label>
                    </>
                  )}
                </section>

                <div className="insp-divider" />

                {/* SYMMETRY 3x2 VISUAL ICON TILE GRID (hidden in Full Disc mode, matching macOS) */}
                {selectedLayer.fillMode !== "cover" && (
                <section className="insp-section">
                  <h2>Symmetry</h2>
                  <div className="symmetry-grid">
                    {(
                      [
                        ["none", "Off", IconSymOff],
                        ["mirrorX", "L↔R", IconSymLR],
                        ["mirrorY", "T↕B", IconSymTB],
                        ["quad", "Quad", IconSymQuad],
                        ["radial", "Radial", IconSymRadial],
                        ["kaleidoscope", "Kaleid", IconSymKaleid],
                      ] as const
                    ).map(([mode, label, Icon]) => {
                      const active = selectedLayer.symmetryMode === mode;
                      return (
                        <button
                          key={mode}
                          type="button"
                          className={`sym-tile ${active ? "sym-tile-active" : ""}`}
                          onClick={() => {
                            const nextCount =
                              mode === "radial" || mode === "kaleidoscope"
                                ? Math.max(2, selectedLayer.repeatCount)
                                : 1;
                            commitDoc((prev) => ({
                              ...prev,
                              stereoProjection:
                                (prev.stereoProjection ?? "uprightTopArc") === "uprightTopArc" &&
                                selectedLayer.fillMode !== "cover" &&
                                (mode === "radial" || mode === "kaleidoscope") &&
                                nextCount >= 3
                                  ? "tangential"
                                  : prev.stereoProjection,
                              layers: prev.layers.map((l) =>
                                l.id === selectedLayer.id
                                  ? {
                                      ...l,
                                      symmetryMode: mode,
                                      repeatCount: nextCount,
                                      // macOS DiscLayer.setSymmetryMode: Off resets spacing, Radial caps it at 1.0
                                      symmetrySpacing:
                                        mode === "none"
                                          ? 1
                                          : mode === "radial"
                                            ? Math.min(1, l.symmetrySpacing)
                                            : l.symmetrySpacing,
                                    }
                                  : l,
                              ),
                            }));
                          }}
                        >
                          <Icon size={15} />
                          <span>{label}</span>
                        </button>
                      );
                    })}
                  </div>

                  {(selectedLayer.symmetryMode === "radial" ||
                    selectedLayer.symmetryMode === "kaleidoscope") && (
                    <>
                      <div className="count-preset-row">
                        {(selectedLayer.symmetryMode === "kaleidoscope"
                          ? [2, 3, 4, 6, 8]
                          : [2, 3, 4, 6, 8, 12]
                        ).map((n) => (
                          <button
                            key={n}
                            type="button"
                            className={`count-preset-pill ${selectedLayer.repeatCount === n ? "count-preset-pill-active" : ""}`}
                            onClick={() =>
                              commitDoc((prev) => ({
                                ...prev,
                                stereoProjection:
                                  (prev.stereoProjection ?? "uprightTopArc") === "uprightTopArc" &&
                                  n >= 3
                                    ? "tangential"
                                    : prev.stereoProjection,
                                layers: prev.layers.map((l) =>
                                  l.id === selectedLayer.id ? { ...l, repeatCount: n } : l,
                                ),
                              }))
                            }
                          >
                            {n}
                          </button>
                        ))}
                      </div>
                      <InspectorField
                        label={selectedLayer.symmetryMode === "kaleidoscope" ? "Folds" : "Copies"}
                        valueLabel={
                          selectedLayer.symmetryMode === "kaleidoscope"
                            ? `${selectedLayer.repeatCount} folds (${selectedLayer.repeatCount * 2})`
                            : `${selectedLayer.repeatCount}×`
                        }
                        canReset={selectedLayer.repeatCount !== 6}
                        onReset={() => updateSelectedLayer({ repeatCount: 6 })}
                      >
                        <input
                          type="range"
                          min={2}
                          max={selectedLayer.symmetryMode === "kaleidoscope" ? 8 : 12}
                          step={1}
                          value={selectedLayer.repeatCount}
                          onChange={(e) => {
                            const nextCount = Number(e.target.value);
                            commitDoc((prev) => ({
                              ...prev,
                              stereoProjection:
                                (prev.stereoProjection ?? "uprightTopArc") === "uprightTopArc" &&
                                selectedLayer.fillMode !== "cover" &&
                                nextCount >= 3
                                  ? "tangential"
                                  : prev.stereoProjection,
                              layers: prev.layers.map((l) =>
                                l.id === selectedLayer.id ? { ...l, repeatCount: nextCount } : l,
                              ),
                            }));
                          }}
                        />
                      </InspectorField>
                    </>
                  )}

                  {/* Symmetry copy spacing (macOS InspectorView: radial 0.15–1.0, others DiscLayer.symmetrySpacingRange 0.15–1.5) */}
                  {selectedLayer.symmetryMode !== "none" && (
                    <InspectorField
                      label="Spacing"
                      valueLabel={`${Math.round(Math.min(selectedLayer.symmetryMode === "radial" ? 1 : 1.5, selectedLayer.symmetrySpacing) * 100)}%`}
                      help="Adjusts how close together or far apart symmetry copies sit."
                      canReset={selectedLayer.symmetrySpacing !== 1}
                      onReset={() => updateSelectedLayer({ symmetrySpacing: 1 })}
                    >
                      <input
                        type="range"
                        min={0.15}
                        max={selectedLayer.symmetryMode === "radial" ? 1 : 1.5}
                        step={0.01}
                        value={Math.min(selectedLayer.symmetryMode === "radial" ? 1 : 1.5, selectedLayer.symmetrySpacing)}
                        onChange={(e) =>
                          updateSelectedLayer({ symmetrySpacing: Number(e.target.value) })
                        }
                      />
                    </InspectorField>
                  )}
                </section>
                )}

                <div className="insp-divider" />

                {/* COLLAPSIBLE LAYER DETAILS & GRATING */}
                <section className="insp-section">
                  <button
                    type="button"
                    className="disclosure-btn"
                    onClick={() => setShowLayerDetails((v) => !v)}
                    aria-expanded={showLayerDetails}
                  >
                    {showLayerDetails ? (
                      <IconChevronDown size={12} />
                    ) : (
                      <IconChevronRight size={12} />
                    )}
                    <span>Layer Details & Grating</span>
                  </button>

                  {showLayerDetails && (
                    <div className="disclosure-body">
                      {selectedLayer.kind === "curvedText3D" && selectedLayer.text && (
                        <>
                          <InspectorField
                            label="Tracking"
                            valueLabel={`${selectedLayer.text.trackingEm.toFixed(2)} em`}
                            canReset={selectedLayer.text.trackingEm !== 0.14}
                            onReset={() =>
                              updateSelectedLayer({
                                text: { ...selectedLayer.text!, trackingEm: 0.14 },
                              })
                            }
                          >
                            <input
                              type="range"
                              min={-0.1}
                              max={0.6}
                              step={0.01}
                              value={selectedLayer.text.trackingEm}
                              onChange={(e) =>
                                updateSelectedLayer({
                                  text: {
                                    ...selectedLayer.text!,
                                    trackingEm: Number(e.target.value),
                                  },
                                })
                              }
                            />
                          </InspectorField>
                          <InspectorField
                            label="Curvature"
                            valueLabel={`${Math.round(selectedLayer.curveStrength * 100)}%`}
                            canReset={selectedLayer.curveStrength !== 1}
                            onReset={() => updateSelectedLayer({ curveStrength: 1 })}
                          >
                            <input
                              type="range"
                              min={0}
                              max={1}
                              step={0.05}
                              value={selectedLayer.curveStrength}
                              onChange={(e) =>
                                updateSelectedLayer({ curveStrength: Number(e.target.value) })
                              }
                            />
                          </InspectorField>

                          <InspectorField
                            label="Extrusion Depth"
                            valueLabel={`${(selectedLayer.text.extrusionDepthMm ?? 0.4).toFixed(1)} mm`}
                            canReset={(selectedLayer.text.extrusionDepthMm ?? 0.4) !== 0.4}
                            onReset={() =>
                              updateSelectedLayer({
                                text: { ...selectedLayer.text!, extrusionDepthMm: 0.4 },
                              })
                            }
                          >
                            <input
                              type="range"
                              min={0.2}
                              max={6}
                              step={0.1}
                              value={selectedLayer.text.extrusionDepthMm ?? 0.4}
                              onChange={(e) =>
                                updateSelectedLayer({
                                  text: {
                                    ...selectedLayer.text!,
                                    extrusionDepthMm: Number(e.target.value),
                                  },
                                })
                              }
                            />
                          </InspectorField>

                          {/* Auto / manual arc span (macOS InspectorView fineTune: Auto Arc Span + Arc Span 20–340°) */}
                          <label className="checkbox-row">
                            <input
                              type="checkbox"
                              checked={!selectedTextArcManual}
                              onChange={(e) => {
                                const spec = selectedLayer.text!;
                                updateSelectedLayer({
                                  text: {
                                    ...spec,
                                    arcSpanDeg: e.target.checked
                                      ? undefined
                                      : autoArcSpanDeg(spec, selectedLayer.radiusMm),
                                  },
                                });
                              }}
                            />
                            <span>Auto Arc Span</span>
                          </label>
                          <InspectorField
                            label="Arc Span"
                            valueLabel={`${Math.round(selectedLayer.text.arcSpanDeg ?? selectedTextAutoArcDeg ?? 120)}°`}
                            help="Angular width of the curved text around the disc."
                            canReset={
                              selectedTextArcManual &&
                              selectedTextAutoArcDeg !== null &&
                              Math.abs(selectedLayer.text.arcSpanDeg! - selectedTextAutoArcDeg) > 0.5
                            }
                            onReset={() =>
                              updateSelectedLayer({
                                text: {
                                  ...selectedLayer.text!,
                                  arcSpanDeg: autoArcSpanDeg(selectedLayer.text!, selectedLayer.radiusMm),
                                },
                              })
                            }
                          >
                            <input
                              type="range"
                              min={ARC_SPAN_MIN_DEG}
                              max={ARC_SPAN_MAX_DEG}
                              step={1}
                              value={selectedLayer.text.arcSpanDeg ?? selectedTextAutoArcDeg ?? 120}
                              disabled={!selectedTextArcManual}
                              style={!selectedTextArcManual ? { opacity: 0.45, cursor: "default" } : undefined}
                              aria-label="Arc Span"
                              onChange={(e) =>
                                updateSelectedLayer({
                                  text: { ...selectedLayer.text!, arcSpanDeg: Number(e.target.value) },
                                })
                              }
                            />
                          </InspectorField>
                        </>
                      )}

                      {selectedLayer.kind === "model3D" && selectedLayer.fillMode !== "cover" && (
                        <>
                          <label className="checkbox-row">
                            <input
                              type="checkbox"
                              checked={selectedLayer.curveAroundDisc}
                              onChange={(e) =>
                                updateSelectedLayer({
                                  curveAroundDisc: e.target.checked,
                                  curveStrength: e.target.checked && selectedLayer.curveStrength === 0 ? 1 : selectedLayer.curveStrength,
                                })
                              }
                            />
                            <span>Curve Around Disc</span>
                          </label>
                          {selectedLayer.curveAroundDisc && (
                            <InspectorField
                              label="Arc Bend Strength"
                              valueLabel={`${Math.round(selectedLayer.curveStrength * 100)}%`}
                              canReset={selectedLayer.curveStrength !== 1}
                              onReset={() => updateSelectedLayer({ curveStrength: 1 })}
                            >
                              <input
                                type="range"
                                min={0}
                                max={1}
                                step={0.05}
                                value={selectedLayer.curveStrength}
                                onChange={(e) =>
                                  updateSelectedLayer({ curveStrength: Number(e.target.value) })
                                }
                              />
                            </InspectorField>
                          )}
                        </>
                      )}

                      <InspectorField
                        label="Stereo View Mask"
                        valueLabel={`0x${(selectedLayer.stereoViewMask ?? 0xff).toString(16).toUpperCase().padStart(2, "0")}`}
                        canReset={(selectedLayer.stereoViewMask ?? 0xff) !== 0xff}
                        onReset={() => updateSelectedLayer({ stereoViewMask: 0xff })}
                      >
                        <div style={{ display: "flex", flexDirection: "column", gap: 6 }}>
                          <div className="equal-row" style={{ gap: 4 }}>
                            {[
                              { label: "All", mask: 0xff },
                              { label: "Warm A", mask: 0x03 },
                              { label: "Cool B", mask: 0xc0 },
                            ].map((preset) => (
                              <button
                                key={preset.label}
                                type="button"
                                className={`btn btn-compact ${(selectedLayer.stereoViewMask ?? 0xff) === preset.mask ? "btn-primary" : ""}`}
                                style={{ flex: 1, fontSize: 11 }}
                                onClick={() => updateSelectedLayer({ stereoViewMask: preset.mask })}
                              >
                                {preset.label}
                              </button>
                            ))}
                          </div>
                          <div style={{ display: "grid", gridTemplateColumns: "repeat(8, 1fr)", gap: 3 }}>
                            {Array.from({ length: 8 }, (_, bit) => {
                              const currentMask = selectedLayer.stereoViewMask ?? 0xff;
                              const active = (currentMask & (1 << bit)) !== 0;
                              return (
                                <button
                                  key={bit}
                                  type="button"
                                  className={`btn btn-compact ${active ? "btn-primary" : ""}`}
                                  style={{ padding: "2px 0", fontSize: 10 }}
                                  title={`Stereo View ${bit + 1}`}
                                  onClick={() => {
                                    const nextMask = active
                                      ? currentMask & ~(1 << bit)
                                      : currentMask | (1 << bit);
                                    updateSelectedLayer({ stereoViewMask: nextMask || 0xff });
                                  }}
                                >
                                  {bit + 1}
                                </button>
                              );
                            })}
                          </div>
                        </div>
                      </InspectorField>

                      <InspectorField
                        label="Grating Carrier"
                        valueLabel={`${selectedLayer.carrierPeriodUm.toFixed(2)} µm`}
                        canReset={selectedLayer.carrierPeriodUm !== 1.19}
                        onReset={() => updateSelectedLayer({ carrierPeriodUm: 1.19 })}
                      >
                        <input
                          type="range"
                          min={0.95}
                          max={2.4}
                          step={0.01}
                          value={selectedLayer.carrierPeriodUm}
                          onChange={(e) =>
                            updateSelectedLayer({ carrierPeriodUm: Number(e.target.value) })
                          }
                        />
                      </InspectorField>

                      <div className="equal-row">
                        <button
                          type="button"
                          className="btn btn-compact"
                          style={{ flex: 1 }}
                          disabled={selectedIndex <= 0}
                          onClick={() => moveLayer(selectedIndex, -1)}
                        >
                          Move Up
                        </button>
                        <button
                          type="button"
                          className="btn btn-compact"
                          style={{ flex: 1 }}
                          disabled={selectedIndex < 0 || selectedIndex >= doc.layers.length - 1}
                          onClick={() => moveLayer(selectedIndex, 1)}
                        >
                          Move Down
                        </button>
                      </div>
                    </div>
                  )}
                </section>
              </div>
            ) : (
              /* DISC SETTINGS VIEW (shown when clicking Disc Overview or "< Disc Settings") */
              <div className="inspector-stack">
                <section className="insp-section">
                  <div className="section-title-row hover-tools-container">
                    <h2>Disc Settings</h2>
                    <button
                      type="button"
                      className="icon-ghost hover-only-tool"
                      title="BD-R 25 GB (0.32 µm) gives a jet-black TIR dark field; DVD-R 4.7 GB (0.74 µm) reflects a rainbow shimmer background."
                      aria-label="Help: Disc Settings"
                    >
                      <IconHelp size={12} />
                    </button>
                  </div>

                  <input
                    className="text-input"
                    value={doc.title}
                    onChange={(e) => {
                      setDoc((prev) => ({ ...prev, title: e.target.value }));
                    }}
                    aria-label="Disc title"
                  />

                  <div className="mac-seg-track">
                    <button
                      type="button"
                      className={`mac-seg-btn ${doc.format === "bdr" ? "mac-seg-active" : ""}`}
                      onClick={() =>
                        commitDoc((prev) =>
                          withStockShearTrim(prev, {
                            ...prev,
                            format: "bdr",
                            mediaPreset:
                              prev.mediaPreset === "dvdR47" || prev.mediaPreset === "cdR700"
                                ? "cmcmagBA5"
                                : prev.mediaPreset,
                          }),
                        )
                      }
                    >
                      BD-R 25 GB
                    </button>
                    <button
                      type="button"
                      className={`mac-seg-btn ${doc.format === "dvdr" ? "mac-seg-active" : ""}`}
                      onClick={() =>
                        commitDoc((prev) =>
                          withStockShearTrim(prev, { ...prev, format: "dvdr", mediaPreset: "dvdR47" }),
                        )
                      }
                    >
                      DVD-R 4.7 GB
                    </button>
                    <button
                      type="button"
                      className={`mac-seg-btn ${doc.format === "cdr700" ? "mac-seg-active" : ""}`}
                      onClick={() =>
                        commitDoc((prev) =>
                          withStockShearTrim(prev, { ...prev, format: "cdr700", mediaPreset: "cdR700" }),
                        )
                      }
                    >
                      CD-R / CD-RW
                    </button>
                  </div>
                  {doc.format === "cdr700" && <p>{CD_EFFECT_LABEL}. {CD_EFFECT_DESCRIPTION}</p>}
                </section>

                <div className="insp-divider" />

                {doc.format !== "cdr700" && <section className="insp-section">
                  <h2>Disc Style</h2>
                  <div className="mac-seg-track mac-seg-3">
                    {(
                      [
                        ["stereoParallax3D", "3D Stereo"],
                        ["sculpted3D", "Sculpted Relief"],
                        ["crispHologram", "Crisp 2D"],
                      ] as const
                    ).map(([styleId, label]) => (
                      <button
                        key={styleId}
                        type="button"
                        className={`mac-seg-btn ${doc.renderStyle === styleId ? "mac-seg-active" : ""}`}
                        onClick={() =>
                          commitDoc((prev) => ({ ...prev, renderStyle: styleId as RenderStyle }))
                        }
                      >
                        {label}
                      </button>
                    ))}
                  </div>

                  {doc.renderStyle === "stereoParallax3D" && (
                    <>
                      <div className="inline-control-row">
                        <span className="inline-label">Stereo Preset</span>
                        <select
                          className="inline-select"
                          aria-label="Stereo Carrier Preset"
                          value={doc.stereoViewPreset}
                          onChange={(e) =>
                            commitDoc((prev) => ({
                              ...prev,
                              stereoViewPreset: e.target.value as StereoViewPreset,
                            }))
                          }
                        >
                          <option value="continuousFullBand8">Smooth 8-View (Full Band)</option>
                          <option value="ultraBrightPair">2-View Ultra-Bright</option>
                          <option value="balancedStereo4">4-View Balanced</option>
                          <option value="narrowband532">532 nm Narrowband</option>
                        </select>
                      </div>

                      <div className="inline-control-row">
                        <span className="inline-label">Projection</span>
                        <select
                          className="inline-select"
                          aria-label="Stereo Projection"
                          value={doc.stereoProjection ?? "uprightTopArc"}
                          onChange={(e) =>
                            commitDoc((prev) => ({
                              ...prev,
                              stereoProjection: e.target.value as StereoProjectionMode,
                            }))
                          }
                        >
                          <option value="uprightTopArc">Top Arc (12:00 / 6:00)</option>
                          <option value="sector6">6-Sector 360°</option>
                          <option value="tangential">360° Radial</option>
                        </select>
                      </div>
                    </>
                  )}

                </section>}
                <section className="insp-section">
                  <div className="inline-control-row">
                    <span className="inline-label">Media Stock</span>
                    <select
                      className="inline-select"
                      aria-label="Media Stock Preset"
                      value={doc.format === "dvdr" ? "dvdR47" : doc.mediaPreset}
                      onChange={(e) => {
                        const val = e.target.value as MediaPreset;
                        commitDoc((prev) =>
                          withStockShearTrim(prev, {
                            ...prev,
                            mediaPreset: val,
                            format: val === "cdR700" ? "cdr700" : val === "dvdR47" ? "dvdr" : "bdr",
                          }),
                        );
                      }}
                    >
                      <option value="cmcmagBA5">Standard BD-R (CMCMAG BA5)</option>
                      <option value="verbatimMKM">Verbatim MKM</option>
                      <option value="verbatimHTL">Verbatim HTL</option>
                      <option value="ritekHTL">Ritek BD-R HTL</option>
                      <option value="dvdR47">DVD-R 4.7 GB</option>
                      <option value="cdR700">CD-R / CD-RW</option>
                    </select>
                  </div>

                  <label className="checkbox-row">
                    <input
                      type="checkbox"
                      checked={Boolean(doc.smartTrimOuterBlank)}
                      onChange={(e) =>
                        commitDoc((prev) => ({ ...prev, smartTrimOuterBlank: e.target.checked }))
                      }
                    />
                    <span>Smart Trim Outer Blank Ring</span>
                  </label>
                </section>

                <div className="insp-divider" />

                <section className="insp-section">
                  {/* Heading keeps its natural width; the enable switch sits at the right.
                      (Linux / Windows .checkbox-row is width:100% for full-row switches, so it is
                      sized to its content here instead of crushing the heading.) */}
                  <div className="section-title-row">
                    <h2 style={{ flex: "0 0 auto" }}>Multi-Disc Wall</h2>
                    <label
                      className="checkbox-row"
                      style={{ margin: 0, marginLeft: "auto", width: "auto", flex: "0 0 auto" }}
                    >
                      <input
                        type="checkbox"
                        aria-label="Enable Multi-Disc Wall"
                        checked={Boolean(doc.tileGrid?.enabled)}
                        onChange={(e) => {
                          const on = e.target.checked;
                          updateTileGrid((g) => ({
                            ...g,
                            enabled: on,
                            cols: on && g.cols === 1 && g.rows === 1 ? 3 : g.cols,
                            rows: on && g.cols === 1 && g.rows === 1 ? 3 : g.rows,
                          }));
                          if (on) setWallCanvasMode("wall");
                        }}
                      />
                      <span>{doc.tileGrid?.enabled ? "Enabled" : "Off"}</span>
                    </label>
                  </div>

                  {doc.tileGrid?.enabled && (() => {
                    const tg = normalizeTileGrid(doc.tileGrid);
                    const wm = computeTileWallMetrics(tg);
                    const activeTiles = wallOverviewSurface
                      ? wallOverviewSurface.tiles.filter((t) => t.hasContent).length
                      : wm.totalTiles;
                    const burnedTiles = wallOverviewSurface
                      ? wallOverviewSurface.tiles.filter((t) => t.status === "burned").length
                      : 0;
                    return (
                      <>
                        <div
                          style={{
                            display: "grid",
                            gridTemplateColumns: "repeat(6, minmax(0, 1fr))",
                            gap: 4,
                          }}
                        >
                          {([2, 3, 4, 6, 8, 12] as const).map((n) => (
                            <button
                              key={n}
                              type="button"
                              className={`btn btn-compact ${tg.cols === n && tg.rows === n ? "btn-primary" : ""}`}
                              style={{ padding: "4px 2px", fontSize: 11 }}
                              onClick={() =>
                                updateTileGrid((g) => ({
                                  ...g,
                                  cols: n,
                                  rows: n,
                                  activeCol: Math.min(n - 1, g.activeCol),
                                  activeRow: Math.min(n - 1, g.activeRow),
                                }))
                              }
                            >
                              {n}×{n}
                            </button>
                          ))}
                        </div>

                        <div className="field-row">
                          <div className="field-header">
                            <span>Columns</span>
                            <strong>{tg.cols}</strong>
                          </div>
                          <input
                            type="range"
                            min={1}
                            max={12}
                            step={1}
                            value={tg.cols}
                            onChange={(e) =>
                              updateTileGrid((g) => ({
                                ...g,
                                cols: Number(e.target.value),
                              }))
                            }
                          />
                        </div>

                        <div className="field-row">
                          <div className="field-header">
                            <span>Rows</span>
                            <strong>{tg.rows}</strong>
                          </div>
                          <input
                            type="range"
                            min={1}
                            max={12}
                            step={1}
                            value={tg.rows}
                            onChange={(e) =>
                              updateTileGrid((g) => ({
                                ...g,
                                rows: Number(e.target.value),
                              }))
                            }
                          />
                        </div>

                        <div className="field-row">
                          <div className="field-header">
                            <span>Disc Gap</span>
                            <strong>{tg.gapMm.toFixed(0)} mm</strong>
                          </div>
                          <input
                            type="range"
                            min={0}
                            max={24}
                            step={1}
                            value={tg.gapMm}
                            onChange={(e) =>
                              updateTileGrid((g) => ({
                                ...g,
                                gapMm: Number(e.target.value),
                              }))
                            }
                          />
                        </div>

                        <div className="inline-control-row">
                          <span className="inline-label">Tile Labels</span>
                          <select
                            className="inline-select"
                            aria-label="Tile Registration Marks"
                            value={tg.registrationMarks}
                            onChange={(e) =>
                              updateTileGrid((g) => ({
                                ...g,
                                registrationMarks: e.target.value as TileRegistrationPlacement,
                              }))
                            }
                          >
                            <option value="innerRing">Inner Hub Ring (A1..L12)</option>
                            <option value="outerRim">Outer Rim (A1..L12)</option>
                            <option value="none">Off</option>
                          </select>
                        </div>

                        <label className="checkbox-row">
                          <input
                            type="checkbox"
                            checked={tg.spotlightConvergence}
                            onChange={(e) =>
                              updateTileGrid((g) => ({
                                ...g,
                                spotlightConvergence: e.target.checked,
                              }))
                            }
                          />
                          <span>Spotlight Convergence</span>
                        </label>

                        {tg.spotlightConvergence && (
                          <div className="field-row">
                            <div className="field-header">
                              <span>Spotlight Distance</span>
                              <strong>{(tg.spotlightDistanceMm / 1000).toFixed(1)} m</strong>
                            </div>
                            <input
                              type="range"
                              min={600}
                              max={4000}
                              step={100}
                              value={tg.spotlightDistanceMm}
                              onChange={(e) =>
                                updateTileGrid((g) => ({
                                  ...g,
                                  spotlightDistanceMm: Number(e.target.value),
                                }))
                              }
                            />
                          </div>
                        )}

                        <div
                          style={{
                            padding: "8px 10px",
                            borderRadius: 8,
                            background: "var(--panel-2)",
                            border: "1px solid var(--border)",
                            fontSize: 11.5,
                            color: "var(--muted)",
                            display: "flex",
                            flexDirection: "column",
                            gap: 4,
                          }}
                        >
                          <div>
                            <strong style={{ color: "var(--text)" }}>
                              {(wm.wallWidthMm / 10).toFixed(1)} × {(wm.wallHeightMm / 10).toFixed(1)} cm
                            </strong>{" "}
                            ({(wm.wallWidthMm / 25.4).toFixed(1)} × {(wm.wallHeightMm / 25.4).toFixed(1)} in)
                          </div>
                          <div>
                            {activeTiles} active / {wm.totalTiles} discs ({burnedTiles} burned) · Tile{" "}
                            <strong style={{ color: "var(--accent)" }}>
                              {tileLabel(tg.activeCol, tg.activeRow)}
                            </strong>
                          </div>
                        </div>

                        <div className="equal-row">
                          <button
                            type="button"
                            className="btn btn-compact"
                            style={{ flex: 1 }}
                            onClick={() =>
                              setWallCanvasMode((m) => (m === "wall" ? "tile" : "wall"))
                            }
                          >
                            {wallCanvasMode === "wall"
                              ? `Inspect Tile ${tileLabel(tg.activeCol, tg.activeRow)}`
                              : "Show Full Wall"}
                          </button>
                          <button
                            type="button"
                            className="btn btn-compact"
                            style={{ flex: 1 }}
                            onClick={handleExportAssemblyMap}
                          >
                            Assembly Map
                          </button>
                        </div>
                      </>
                    );
                  })()}
                </section>

                <div className="insp-divider" />

                <section className="insp-section">
                  <h2>Reference Tracing Guide</h2>
                  <div className="equal-row">
                    <button
                      type="button"
                      className="btn btn-compact"
                      style={{ flex: 1 }}
                      onClick={() => refPhotoInputRef.current?.click()}
                    >
                      <IconImage size={12} />
                      <span>{referencePhotoUrl ? "Change Photo…" : "Load Reference…"}</span>
                    </button>
                    {referencePhotoUrl && (
                      <button
                        type="button"
                        className="btn btn-compact"
                        onClick={() => setReferencePhotoUrl(null)}
                      >
                        Clear
                      </button>
                    )}
                  </div>
                  {referencePhotoUrl && (
                    <InspectorField
                      label="Guide Opacity"
                      valueLabel={`${Math.round(referencePhotoOpacity * 100)}%`}
                    >
                      <input
                        type="range"
                        min={0.05}
                        max={0.85}
                        step={0.05}
                        value={referencePhotoOpacity}
                        onChange={(e) => setReferencePhotoOpacity(Number(e.target.value))}
                      />
                    </InspectorField>
                  )}
                </section>

                <div className="insp-divider" />

                <section className="insp-section">
                  <h2>Optical Physics &amp; Calibration</h2>
                  {doc.renderStyle !== "stereoParallax3D" && (
                    <InspectorField
                      label="Parallax Views"
                      valueLabel={`${doc.views}`}
                      canReset={doc.views !== 16}
                      onReset={() => commitDoc((prev) => ({ ...prev, views: 16 }))}
                    >
                      <input
                        type="range"
                        min={4}
                        max={24}
                        step={2}
                        value={doc.views}
                        onChange={(e) =>
                          setDoc((prev) => ({ ...prev, views: Number(e.target.value) }))
                        }
                      />
                    </InspectorField>
                  )}

                  <InspectorField
                    label="Light Elevation"
                    valueLabel={`${Math.round(doc.lightElevationDeg)}°`}
                    help={LIGHT_ELEVATION_HELP}
                    canReset={doc.lightElevationDeg !== 35}
                    onReset={() => commitDoc((prev) => ({ ...prev, lightElevationDeg: 35 }))}
                  >
                    <input
                      type="range"
                      min={5}
                      max={85}
                      step={1}
                      value={doc.lightElevationDeg}
                      onChange={(e) =>
                        setDoc((prev) => ({ ...prev, lightElevationDeg: Number(e.target.value) }))
                      }
                    />
                  </InspectorField>

                  <InspectorField
                    label="Light Azimuth"
                    valueLabel={`${Math.round(doc.lightAzimuthDeg)}°`}
                    help={LIGHT_AZIMUTH_HELP}
                    canReset={doc.lightAzimuthDeg !== 225}
                    onReset={() => commitDoc((prev) => ({ ...prev, lightAzimuthDeg: 225 }))}
                  >
                    <input
                      type="range"
                      min={0}
                      max={359}
                      step={1}
                      value={doc.lightAzimuthDeg}
                      onChange={(e) =>
                        setDoc((prev) => ({ ...prev, lightAzimuthDeg: Number(e.target.value) }))
                      }
                    />
                  </InspectorField>

                  <label
                    className="checkbox-row"
                    title="Simulates both +1 and −1 diffraction reflections seen under a bright lamp."
                  >
                    <input
                      type="checkbox"
                      checked={twinOrders}
                      onChange={(e) => setTwinOrders(e.target.checked)}
                    />
                    <span>Twin ±1 Orders</span>
                  </label>

                  <InspectorField
                    label="Spiral Shear Trim"
                    valueLabel={`${doc.spiralShearTrimDeg >= 0 ? "+" : ""}${doc.spiralShearTrimDeg.toFixed(1)}°`}
                    help="Per-spindle straightness trim compensating radial spiral lean."
                    canReset={doc.spiralShearTrimDeg !== 0}
                    onReset={() => {
                      saveStockShearTrimDeg(trimStockOf(doc), 0);
                      commitDoc((prev) => ({ ...prev, spiralShearTrimDeg: 0 }));
                    }}
                  >
                    <input
                      type="range"
                      min={-45}
                      max={45}
                      step={0.5}
                      value={doc.spiralShearTrimDeg}
                      onChange={(e) => {
                        const deg = Number(e.target.value);
                        saveStockShearTrimDeg(trimStockOf(doc), deg);
                        setDoc((prev) => ({ ...prev, spiralShearTrimDeg: deg }));
                      }}
                    />
                  </InspectorField>

                  <InspectorField
                    label="Burn Span"
                    valueLabel={isoPlan ? formatBytes(isoPlan.totalBytes) : "Overflow"}
                    canReset={doc.span !== "full"}
                    onReset={() => commitDoc((prev) => ({ ...prev, span: "full" }))}
                  >
                    <select
                      value={doc.span}
                      onChange={(e) =>
                        commitDoc((prev) => ({ ...prev, span: e.target.value as SpanOption }))
                      }
                    >
                      <option value="quickRing">Quick 7 mm</option>
                      <option value="halfDisc">Half 20 mm</option>
                      <option value="full">
                        {fullCoverageLabel(doc.format)} {doc.format === "cdr700" ? "CD-R / CD-RW" : doc.format === "dvdr" ? "DVD-R (4.7 GB)" : "BD-R (25 GB)"}
                      </option>
                      <option value="band">Lab test band (64 MB)</option>
                    </select>
                  </InspectorField>
                </section>

                <div className="insp-divider" />

                <section className="insp-section">
                  <h2>Optical Telemetry</h2>
                  <div className="telemetry-grid">
                    <div className="metric-card">
                      <span className="metric-label">Dark Field</span>
                      <span className="metric-value">
                        {(field.darkFieldRatio * 100).toFixed(1)}%
                      </span>
                    </div>
                    <div className="metric-card">
                      <span className="metric-label">+1 Lobe</span>
                      <span className="metric-value">
                        {field.lobes.plusOneDeg === null
                          ? "TIR trapped"
                          : `${field.lobes.plusOneDeg.toFixed(1)}°`}
                      </span>
                    </div>
                    <div className="metric-card">
                      <span className="metric-label">PSN Start</span>
                      <span className="metric-value">
                        {doc.format === "dvdr" ? "0x030000" : "0x00100000"}
                      </span>
                    </div>
                    <div className="metric-card">
                      <span className="metric-label">Burn Image</span>
                      <span className="metric-value">
                        {isoPlan ? formatBytes(isoPlan.totalBytes) : "Overflow"}
                      </span>
                    </div>
                  </div>
                  <div className="notice" style={{ marginTop: 8 }}>
                    {viewingInstructionFor(doc, animationConfig.mode)}
                  </div>
                </section>
              </div>
            )
          )}
        </div>
      </aside>
      )}

      {/* Dedicated Modals & Right-Click Layer Context Menu (full macOS parity) */}
      {layerContextMenu && (() => {
        const ctxLayer = doc.layers.find((l) => l.id === layerContextMenu.layerId);
        if (!ctxLayer) return null;
        const ctxIndex = doc.layers.findIndex((l) => l.id === ctxLayer.id);
        return (
          <div
            className="menu-popover context-menu-floating"
            style={{ left: layerContextMenu.x, top: layerContextMenu.y }}
            onClick={(e) => e.stopPropagation()}
          >
            <button
              type="button"
              className="menu-item"
              onClick={() => {
                setRenamingLayerId(ctxLayer.id);
                setLayerContextMenu(null);
              }}
            >
              <IconPen size={13} />
              <span>Rename</span>
            </button>
            <button
              type="button"
              className="menu-item"
              onClick={() => {
                duplicateLayer(ctxLayer);
                setLayerContextMenu(null);
              }}
            >
              <IconCopy size={13} />
              <span>Duplicate</span>
            </button>
            {ctxLayer.fillMode !== "cover" && (
              <>
                <button
                  type="button"
                  className="menu-item"
                  onClick={() => {
                    commitDoc((prev) => ({
                      ...prev,
                      layers: prev.layers.map((item) =>
                        item.id === ctxLayer.id
                          ? { ...item, angleDeg: (180 - item.angleDeg + 360) % 360 }
                          : item,
                      ),
                    }));
                    setLayerContextMenu(null);
                  }}
                >
                  <IconMirror size={13} />
                  <span>Mirror</span>
                </button>
                <button
                  type="button"
                  className="menu-item"
                  onClick={() => {
                    commitDoc((prev) => ({
                      ...prev,
                      layers: prev.layers.map((item) =>
                        item.id === ctxLayer.id
                          ? {
                              ...item,
                              radiusMm: Math.round(item.radiusMm / 2) * 2,
                              angleDeg: Math.round(item.angleDeg / 15) * 15,
                            }
                          : item,
                      ),
                    }));
                    setLayerContextMenu(null);
                  }}
                >
                  <IconSnap size={13} />
                  <span>Snap to Ring</span>
                </button>
              </>
            )}
            {ctxLayer.kind === "model3D" && ctxLayer.customMesh && (
              <button
                type="button"
                className="menu-item"
                onClick={() => {
                  setSplatPrepTarget({
                    mesh: ctxLayer.customMesh!,
                    name: ctxLayer.name,
                    layerId: ctxLayer.id,
                  });
                  setLayerContextMenu(null);
                }}
              >
                <IconCubeTransparent size={13} />
                <span>Trim &amp; Straighten…</span>
              </button>
            )}
            <div className="menu-sep" />
            <button
              type="button"
              className="menu-item"
              onClick={() => {
                commitDoc((prev) => ({
                  ...prev,
                  layers: prev.layers.map((item) =>
                    item.id === ctxLayer.id ? { ...item, isVisible: !item.isVisible } : item,
                  ),
                }));
                setLayerContextMenu(null);
              }}
            >
              {ctxLayer.isVisible ? <IconEyeOff size={13} /> : <IconEye size={13} />}
              <span>{ctxLayer.isVisible ? "Hide" : "Show"}</span>
            </button>
            <button
              type="button"
              className="menu-item"
              disabled={ctxIndex <= 0}
              onClick={() => {
                if (ctxIndex > 0) {
                  commitDoc((prev) => {
                    const next = [...prev.layers];
                    const [moved] = next.splice(ctxIndex, 1);
                    next.splice(ctxIndex - 1, 0, moved);
                    return { ...prev, layers: next };
                  });
                }
                setLayerContextMenu(null);
              }}
            >
              <IconBringForward size={13} />
              <span>Bring Forward</span>
            </button>
            <button
              type="button"
              className="menu-item"
              disabled={ctxIndex < 0 || ctxIndex >= doc.layers.length - 1}
              onClick={() => {
                if (ctxIndex >= 0 && ctxIndex < doc.layers.length - 1) {
                  commitDoc((prev) => {
                    const next = [...prev.layers];
                    const [moved] = next.splice(ctxIndex, 1);
                    next.splice(ctxIndex + 1, 0, moved);
                    return { ...prev, layers: next };
                  });
                }
                setLayerContextMenu(null);
              }}
            >
              <IconSendBackward size={13} />
              <span>Send Backward</span>
            </button>
            <div className="menu-sep" />
            <button
              type="button"
              className="menu-item"
              style={{ color: "var(--danger)" }}
              onClick={() => {
                removeLayer(ctxLayer.id);
                setLayerContextMenu(null);
              }}
            >
              <IconTrash size={13} />
              <span>Delete</span>
            </button>
          </div>
        );
      })()}

      <BurnSheetModal
        parallax={parallax}
        open={showBurnSheet}
        title={doc.title}
        field={field}
        format={doc.format}
        mediaPreset={doc.mediaPreset}
        spiralShearTrimDeg={doc.spiralShearTrimDeg}
        smartTrimOuterBlank={Boolean(doc.smartTrimOuterBlank)}
        renderStyle={doc.renderStyle}
        has3DModel={doc.layers.some((l) => l.isVisible && l.kind === "model3D")}
        hasRadial3DTopArcMismatch={
          doc.renderStyle === "stereoParallax3D" &&
          (doc.stereoProjection ?? "uprightTopArc") === "uprightTopArc" &&
          doc.layers.some(
            (l) =>
              l.isVisible &&
              l.fillMode !== "cover" &&
              (((l.symmetryMode === "radial" || l.symmetryMode === "kaleidoscope") && l.repeatCount >= 3) ||
                (l.groupRepeatCount ?? 1) >= 3),
          )
        }
        span={doc.span}
        isoPlan={isoPlan}
        mediaBandMm={mediaBandMm}
        mediaBytes={mediaBytes}
        mediaPosition={mediaPosition}
        drives={drives}
        selectedDriveId={selectedDriveId}
        probe={probe}
        speed={speed}
        ejectAfter={ejectAfter}
        busyMessage={busyMessage}
        burnProgress={burnProgress}
        viewingInstruction={viewingInstructionFor(doc, animationConfig.mode)}
        isTauri={isTauriRuntime()}
        hostPlatform={hostPlatform}
        tileGrid={wallActive ? doc.tileGrid : null}
        tileInfos={wallOverviewSurface?.tiles ?? []}
        onSelectTile={(col, row) => {
          updateTileGrid((g) => ({ ...g, activeCol: col, activeRow: row }));
        }}
        onToggleTileStatus={(label, status) => {
          updateTileGrid((g) => {
            const nextStatus = { ...g.tileStatus };
            if (status === "clear") delete nextStatus[label];
            else nextStatus[label] = status;
            return { ...g, tileStatus: nextStatus };
          });
        }}
        onExportAssemblyMap={handleExportAssemblyMap}
        onSpanChange={(s) => commitDoc((prev) => ({ ...prev, span: s }))}
        onMediaPresetChange={(p) =>
          commitDoc((prev) =>
            withStockShearTrim(prev, {
              ...prev,
              mediaPreset: p,
              format: p === "cdR700" ? "cdr700" : p === "dvdR47" ? "dvdr" : "bdr",
            }),
          )
        }
        onSpiralShearChange={(deg) => {
          saveStockShearTrimDeg(trimStockOf(doc), deg);
          commitDoc((prev) => ({ ...prev, spiralShearTrimDeg: deg }));
        }}
        onSmartTrimChange={(enabled) =>
          commitDoc((prev) => ({ ...prev, smartTrimOuterBlank: enabled }))
        }
        onPreviewCalibrationSpokes={() => {
          setShowBurnSheet(false);
          handleSelectMacosTemplate(doc.format === "cdr700"
            ? { ...createCdCalibrationDocument(), spiralShearTrimDeg: doc.spiralShearTrimDeg }
            : createDocumentFromTemplate("calibration"));
        }}
        driveTest={driveTest}
        onDriveTest={handleDriveTest}
        onBurnCalibrationRing={
          doc.format === "cdr700"
            ? undefined
            : (burnSpeed, profile) => {
                void handleStartBurn(burnSpeed, doc.format === "dvdr" ? 6000 : 18000, profile);
              }
        }
        onOpenReview={() => {
          setShowBurnSheet(false);
          setShowReviewModal(true);
        }}
        onUseStereo3D={() => commitDoc((prev) => ({ ...prev, renderStyle: "stereoParallax3D" }))}
        onUseRadial360={() => commitDoc((prev) => ({ ...prev, stereoProjection: "tangential" }))}
        onSelectDrive={handleSelectDrive}
        onRefreshDrives={() => void refreshDrives()}
        onEjectDrive={() => void ejectDrive(selectedDriveId)}
        onSpeedChange={setSpeed}
        onEjectAfterChange={setEjectAfter}
        onExportIso={() => void handleExportIso()}
        onStartBurn={(burnSpeed, profile) => void handleStartBurn(burnSpeed, undefined, profile)}
        onCancelBurn={() => void cancelBurn()}
        onClearBurnSession={() => { setDriveTest(null); setBurnProgress(null); }}
        onClose={() => {
          setShowBurnSheet(false);
          if (burnProgress && ["completed", "cancelled", "failed"].includes(burnProgress.stage)) {
            setDriveTest(null);
            setBurnProgress(null);
          }
        }}
      />

      <SettingsModal
        open={showSettings}
        initialTab={settingsInitialTab}
        defaultFormat={doc.format}
        defaultSpeed={speed}
        ejectAfter={ejectAfter}
        hostPlatform={hostPlatform}
        theme={theme}
        onThemeChange={setTheme}
        onApiKeysChange={(next) => setStoredApiKeys(next)}
        mcpStatus={mcpStatus}
        onInstallMcpClient={async (clientId, readOnly) => {
          try {
            const res = await installMcpClient(clientId, { connect: true, readOnly });
            await refreshMcpStatus();
            setStatusNotice({ kind: "ok", text: `Connected MCP server: ${res.configPath}` });
          } catch (err) {
            setStatusNotice({ kind: "error", text: String(err) });
          }
        }}
        onCopyMcpSnippet={(kind, text) => {
          void navigator.clipboard?.writeText(text);
          setStatusNotice({ kind: "ok", text: `Copied MCP ${kind.toUpperCase()} config.` });
        }}
        onDefaultFormatChange={(fmt: DiscFormat) =>
          commitDoc((prev) =>
            withStockShearTrim(prev, {
              ...prev,
              format: fmt,
              mediaPreset: fmt === "cdr700" ? "cdR700" : fmt === "dvdr" ? "dvdR47" : "cmcmagBA5",
            }),
          )
        }
        onDefaultSpeedChange={setSpeed}
        onEjectAfterChange={setEjectAfter}
        onClose={() => setShowSettings(false)}
      />

      <ZoetropeDecalModal
        open={showZoetropeModal}
        document={doc}
        onClose={() => setShowZoetropeModal(false)}
        onStatusMessage={(text) => setStatusNotice({ kind: "ok", text })}
      />

      <DepthHologramModal
        open={showDepthModal}
        onClose={() => setShowDepthModal(false)}
        onOpenSettings={() => {
          setShowDepthModal(false);
          setSettingsInitialTab("aiApis");
          setShowSettings(true);
        }}
        onEnqueueJob={(job) => enqueueJob(job.kind, job.title, job.detail, job.id)}
        onUpdateJob={updateJob}
        onAddReliefMesh={(name, mesh, _previewUrl, opts) => {
          addLayer(
            createShapeLayer("star", {
              name,
              fillMode: opts?.placement === "fullDisc" ? "cover" : "ring",
              customMesh: mesh,
              objText: opts?.objText,
            }),
          );
          setShowDepthModal(false);
          setStatusNotice({ kind: "ok", text: `Added 3D depth relief "${name}" to disc.` });
        }}
      />

      <MeshyModal
        panel={modelPanel}
        onPanelChange={setModelPanel}
        onImportNew={() => {
          setModelPanel(null);
          meshInputRef.current?.click();
        }}
        savedList={
          <SavedAssetsList
            assets={savedAssets}
            onInsertAsset={(asset) => {
              try {
                const mesh = parseObjMesh(asset.objText, asset.name);
                addLayer(
                  createShapeLayer("star", {
                    name: asset.name,
                    customMesh: mesh,
                    objText: asset.objText,
                  }),
                );
                setModelPanel(null);
                setStatusNotice({ kind: "ok", text: `Added ${asset.name} from Saved 3D Assets.` });
              } catch (err) {
                setStatusNotice({ kind: "error", text: String(err) });
              }
            }}
            onDeleteAsset={(id) => {
              setSavedAssets((prev) => {
                const next = prev.filter((a) => a.id !== id);
                try {
                  localStorage.setItem("holodisc.saved3dAssets.v1", JSON.stringify(next));
                } catch {
                  // ignore
                }
                return next;
              });
            }}
          />
        }
        onClose={() => setModelPanel(null)}
        onOpenSettings={() => {
          setModelPanel(null);
          setSettingsInitialTab("aiApis");
          setShowSettings(true);
        }}
        onEnqueueJob={(job) => enqueueJob(job.kind, job.title, job.detail, job.id)}
        onUpdateJob={updateJob}
        onAddModel={(name, mesh, objText) => {
          saveMeshAsset(name, objText, Math.floor(mesh.indices.length / 3));
          addLayer(
            createShapeLayer("star", {
              name,
              customMesh: mesh,
              objText,
            }),
          );
          setModelPanel(null);
          setStatusNotice({ kind: "ok", text: `Added Meshy 3D model "${name}" to disc.` });
        }}
      />

      <SplatPrepModal
        open={splatPrepTarget !== null}
        mesh={splatPrepTarget?.mesh ?? null}
        meshName={splatPrepTarget?.name}
        isEditingExistingLayer={Boolean(splatPrepTarget?.layerId)}
        onApply={(transformed) => {
          const objText = meshToObjText(transformed);
          if (splatPrepTarget?.layerId) {
            commitDoc((prev) => ({
              ...prev,
              layers: prev.layers.map((item) =>
                item.id === splatPrepTarget.layerId
                  ? { ...item, customMesh: transformed, objText }
                  : item,
              ),
            }));
          } else if (splatPrepTarget) {
            addLayer(
              createShapeLayer("star", {
                name: splatPrepTarget.name,
                customMesh: transformed,
                objText,
              }),
            );
          }
          setSplatPrepTarget(null);
          setStatusNotice({ kind: "ok", text: "Applied 3D trim & straightening." });
        }}
        onClose={() => setSplatPrepTarget(null)}
      />

      <DesignAgentModal
        open={showDesignAgent}
        document={doc}
        initialPrompt={designAgentPrompt}
        onApplyProposal={(patch) => {
          commitDoc((prev) => ({
            ...prev,
            title: patch.title || prev.title,
            renderStyle: patch.renderStyle,
            layers: patch.layers,
          }));
          selectLayer(patch.layers[0]?.id ?? null, false);
          setShowDesignAgent(false);
          setDesignAgentPrompt("");
          setStatusNotice({ kind: "ok", text: `Applied AI design "${patch.title}".` });
        }}
        onOpenSettings={() => {
          setShowDesignAgent(false);
          setSettingsInitialTab("aiApis");
          setShowSettings(true);
        }}
        onClose={() => setShowDesignAgent(false)}
      />

      <MultiAgentReviewModal
        parallax={parallax}
        open={showReviewModal}
        document={doc}
        field={field}
        onOpenSettings={() => {
          // Leaving for Settings ends a pre-burn review without opening the Burn sheet.
          closeReviewModal(false);
          setSettingsInitialTab("aiApis");
          setShowSettings(true);
        }}
        onOpenDesigner={(fixPrompt) => {
          closeReviewModal(false);
          setDesignAgentPrompt(fixPrompt);
          setShowDesignAgent(true);
        }}
        onClose={() => closeReviewModal()}
      />


    </div>
  );
}
