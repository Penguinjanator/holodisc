import { matchMediaId } from "@holodisc/optical/bdStock";
/**
 * Typed bridge to Tauri v2 Rust native SCSI (Win32 SPTI / Linux SG_IO) & project commands,
 * with a clean Virtual Dry-Run fallback when previewed in a regular browser.
 */

import { expectedDrive, isBdPreset } from "./lib/driveProfiles";
import type { CurvedTextSpecPayload, MediaPreset, ProjectRelief } from "./lib/studioTypes";
import type { AnimationMode, IlluminantKind, MotionPreset } from "./lib/opticalParity";

export interface HostPlatformInfo {
  os: string;
  arch: string;
  transportName: string;
  deviceExample: string;
  desktopEnv: string | null;
  designLanguage: string;
}

export type DesktopPlatform = "linux" | "windows" | "macos" | "default";

/** Synchronously determines the target platform attribute (`?platform=` overrides UA). */
export function detectInitialPlatform(): DesktopPlatform {
  if (typeof window !== "undefined") {
    const override = new URLSearchParams(window.location.search).get("platform");
    if (override === "linux" || override === "windows" || override === "macos") {
      return override;
    }
  }
  if (typeof navigator !== "undefined") {
    const ua = `${navigator.userAgent ?? ""} ${navigator.platform ?? ""}`;
    if (/Linux|X11/i.test(ua)) return "linux";
    if (/Windows|Win32/i.test(ua)) return "windows";
    if (/Mac/i.test(ua)) return "macos";
  }
  return "default";
}

export interface OpticalDrive {
  id: string;
  displayName: string;
  vendor: string;
  product: string;
  revision: string;
  isVirtual: boolean;
  virtualProfile: number | null;
}

export interface DiscProbe {
  ready: boolean;
  profile: number;
  profileName: string;
  bdPolarity?: "lth" | "htl" | null;
  detectedFormat: "bdr" | "dvdr" | "cdr700" | null;
  discStatus: number;
  isBlank: boolean;
  zeroSpareAreas: boolean;
  supportsStreamingWrite12: boolean;
  maxWriteSpeedKbs: number | null;
  maxWriteSpeedX: number | null;
  advertisedBdSpeeds?: BurnSpeed[];
  capacityBlocks: number | null;
  mediaId?: string | null;
  trackStartLba?: number | null;
  nwaValid?: boolean | null;
  nextWritableAddress?: number | null;
  freeBlocks?: number | null;
  vendor: string;
  product: string;
  revision?: string;
  warning: string | null;
}

export type BurnSpeed = "x2" | "x4" | "x6" | "x8" | "max";

export interface BurnProgress {
  historyId?: string | null;
  /** In-memory receipt if local storage was full when the drive finished. */
  unsavedReport?: string;
  /** Last native phase before the command rejected. */
  failedAt?: BurnProgress["stage"];
  /** The drive acknowledged ejection. A successful write alone is insufficient. */
  ejected?: boolean;
  /** Captured at submission, before the user can change the selected drive. */
  isVirtual?: boolean;
  preparationPercent?: number;
  stage:
    | "probing"
    | "settingSpeed"
    | "calibrating"
    | "writing"
    | "synchronizing"
    | "closingTrack"
    | "finalizing"
    | "ejecting"
    | "completed"
    | "cancelled"
    | "failed";
  clustersWritten: number;
  totalClusters: number;
  bytesWritten: number;
  totalBytes: number;
  radiusMm: number;
  speedMbS: number;
  requestedKbs?: number | null;
  driveStartKbs?: number | null;
  driveEndKbs?: number | null;
  elapsedSecs: number;
  usedWrite10Fallback: boolean;
  message: string;
}

export interface HoloDiscLayerPayload {
  id: string;
  name: string;
  kind: "model3D" | "curvedText3D" | "design2D" | string;
  isVisible: boolean;
  fillMode?: "ring" | "cover";
  radiusMm?: number;
  angleDeg?: number;
  scale?: number;
  rotationDeg?: number;
  yaw3DDeg?: number;
  pitch3DDeg?: number;
  roll3DDeg?: number;
  depthScale?: number;
  zOffsetMm?: number;
  curveAroundDisc?: boolean;
  curveStrength?: number;
  carrierPeriodUm?: number;
  spectralTint?: string;
  stereoViewMask?: number;
  groupId?: string;
  groupRepeatCount?: number;
  groupSpacing?: number;
  symmetryMode?: string;
  repeatCount?: number;
  symmetrySpacing?: number;
  coverZoom?: number;
  coverOffsetXMm?: number;
  coverOffsetYMm?: number;
  modelId?: string;
  objText?: string;
  mesh?: string;
  meshSpace?: "project" | "source";
  image3DMode?: "extrude3D" | "photoDepth";
  extrudeThickness?: number;
  extrudeBevel?: number;
  cutoutDataUrl?: string;
  cutoutBackend?: "nativeAlpha" | "solidBackdrop" | "biRefNetLite";
  text?: CurvedTextSpecPayload;
  imageDataUrl?: string;
  bitmap?: string;
  bitmapData?: string;
  relief?: ProjectRelief;
  imageThreshold?: number;
  imageReliefHeightMm?: number;
  imageInvert?: boolean;
}

export interface ProjectAnimation {
  mode: AnimationMode;
  preset?: MotionPreset | null;
  frameCount: number;
  illuminant?: IlluminantKind;
  flipbook?: { name: string; layerID: string; frames?: string[]; frameData?: string[] };
}

export interface HoloDiscProjectPayload {
  schemaVersion?: number;
  title: string;
  discFormat: "bdr25" | "dvdr47" | "cdr700";
  mediaPreset: MediaPreset | "standard";
  renderStyle: "stereoParallax3D" | "sculpted3D" | "crispHologram" | "flat2D";
  discSpan: "lab" | "band" | "track" | "ring" | "quickRing" | "halfDisc" | "full";
  lightElevationDeg: number;
  lightAzimuthDeg?: number;
  spiralShearTrimDeg?: number;
  stereoViewPreset?: string | null;
  stereoProjectionMode?: string | Record<string, unknown> | null;
  trimUnusedOuterMargin?: boolean;
  tileGrid?: Record<string, unknown> | null;
  animation?: ProjectAnimation;
  media?: unknown[];
  views: number;
  layers: HoloDiscLayerPayload[];
}

export function isTauriRuntime(): boolean {
  return typeof window !== "undefined" && "__TAURI_INTERNALS__" in window;
}

async function tauriInvoke<T>(
  cmd: string,
  args?: Record<string, unknown> | Uint8Array | ArrayBuffer,
  headers?: Record<string, string>,
): Promise<T> {
  const { invoke } = await import("@tauri-apps/api/core");
  return headers
    ? invoke<T>(cmd, args as Record<string, unknown> | undefined, { headers })
    : invoke<T>(cmd, args as Record<string, unknown> | undefined);
}

export type PackageFormat = "msi" | "exe" | "deb" | "rpm" | "appimage";
export type UpdateInstallation = { version: string; package: PackageFormat | null };
export type AvailableUpdate = { version: string; package: PackageFormat; fileName: string; size: number };
export type SavedUpdate = { fileName: string; path: string };

// Only the native process can select a release, its download URL or its destination.
export const updateBridge = {
  installation: () => tauriInvoke<UpdateInstallation>("update_installation"),
  check: () => tauriInvoke<AvailableUpdate | null>("check_for_update"),
  async download(version: string, progress: (percent: number) => void) {
    const { listen } = await import("@tauri-apps/api/event");
    const off = await listen<number>("update-progress", ({ payload }) => progress(payload));
    try {
      return await tauriInvoke<SavedUpdate>("download_update", { version });
    } finally {
      off();
    }
  },
  async open(stillAllowed: () => boolean, revealOnly: boolean) {
    // Signature verification can take several seconds. Authorize the handoff
    // against current Studio state, not the state at the initial click.
    const { Channel } = await import("@tauri-apps/api/core");
    const approval = new Channel<string>(token => {
      void tauriInvoke<void>("resolve_update_open", { token, allowed: stillAllowed() })
        .catch(() => { /* The native request times out closed. */ });
    });
    await tauriInvoke<void>("open_downloaded_update", { approval, revealOnly });
  },
};

export async function getHostPlatform(): Promise<HostPlatformInfo> {
  if (!isTauriRuntime()) {
    const detected = detectInitialPlatform();
    const isLinux = detected === "linux";
    const isWin = detected === "windows";
    const isMac = detected === "macos";
    return {
      os: isLinux ? "linux" : isWin ? "windows" : isMac ? "macos" : "browser",
      arch: isMac ? "arm64" : "x86_64",
      transportName: isLinux
        ? "Linux SCSI SG_IO"
        : isWin
          ? "Win32 SCSI SPTI"
          : isMac
            ? "IOKit SCSI"
            : "Virtual SCSI MMC-5",
      deviceExample: isLinux ? "/dev/sr0" : isWin ? "\\\\.\\E:" : isMac ? "IOKit BD-R" : "virtual://bdr",
      desktopEnv: isLinux ? "GNOME" : null,
      designLanguage: isLinux ? "adwaita" : isWin ? "fluent" : isMac ? "macos" : "studio",
    };
  }
  return tauriInvoke<HostPlatformInfo>("get_host_platform");
}

// A sheet refresh can arrive while Auto is reading a slow disc. Serialize
// read-only commands without delaying cancellation or retrying any write.
let pendingDriveRead = Promise.resolve();
function driveRead<T>(cmd: string, args?: Record<string, unknown>): Promise<T> {
  const next = pendingDriveRead.then(() => tauriInvoke<T>(cmd, args));
  pendingDriveRead = next.then(() => {}, () => {});
  return next;
}

export async function listDrives(): Promise<OpticalDrive[]> {
  if (!isTauriRuntime()) {
    return [
      {
        id: "virtual://bdr",
        displayName: "Virtual Dry-Run Burner (BD-R 25 GB)",
        vendor: "HOLODISC",
        product: "VIRTUAL BD-R",
        revision: "2.1",
        isVirtual: true,
        virtualProfile: 0x0041,
      },
      {
        id: "virtual://dvdr",
        displayName: "Virtual Dry-Run Burner (DVD-R 4.7 GB)",
        vendor: "HOLODISC",
        product: "VIRTUAL DVD-R",
        revision: "2.1",
        isVirtual: true,
        virtualProfile: 0x0011,
      },
      {
        id: "virtual://cdr700",
        displayName: "Virtual Dry-Run Burner (CD-RW)",
        vendor: "HOLODISC",
        product: "VIRTUAL CD-RW",
        revision: "2.1",
        isVirtual: true,
        virtualProfile: 0x000A,
      },
    ];
  }
  return driveRead<OpticalDrive[]>("list_drives");
}

export async function probeDrive(driveId: string): Promise<DiscProbe> {
  if (!isTauriRuntime()) {
    const isDvd = driveId.includes("dvdr");
    const isCd = driveId.includes("cdr700");
    return {
      ready: true,
      profile: isCd ? 0x000A : isDvd ? 0x0011 : 0x0041,
      profileName: isCd ? "CD-RW" : isDvd ? "DVD-R Sequential" : "BD-R SRM",
      detectedFormat: isCd ? "cdr700" : isDvd ? "dvdr" : "bdr",
      discStatus: 0,
      isBlank: true,
      zeroSpareAreas: true,
      supportsStreamingWrite12: !isDvd && !isCd,
      maxWriteSpeedKbs: isCd ? 4234 : isDvd ? 11080 : 26970,
      maxWriteSpeedX: isCd ? 24 : isDvd ? 8 : 6,
      capacityBlocks: isCd ? 359840 : isDvd ? 2295104 : 12219392,
      mediaId: isDvd || isCd ? null : "CMCMAG BA5",
      trackStartLba: 0,
      nwaValid: true,
      nextWritableAddress: 0,
      freeBlocks: isCd ? 359840 : isDvd ? 2295104 : 12219392,
      vendor: "HOLODISC",
      product: isCd ? "VIRTUAL CD-RW" : isDvd ? "VIRTUAL DVD-R" : "VIRTUAL BD-R",
      warning: null,
    };
  }
  return driveRead<DiscProbe>("probe_drive", { driveId });
}

export async function ejectDrive(driveId: string): Promise<void> {
  if (!isTauriRuntime()) return;
  await tauriInvoke<void>("eject_drive", { driveId });
}

export async function cancelBurn(): Promise<void> {
  if (!isTauriRuntime()) return;
  await tauriInvoke<void>("cancel_burn");
}

export async function stagingFreeBytes(): Promise<number> {
  return tauriInvoke<number>("staging_free_bytes");
}

export async function createIsoStream(path = "", sizeBytes?: number): Promise<string> {
  return tauriInvoke<string>("create_iso_stream", { path, sizeBytes });
}

export async function writeIsoChunk(path: string, chunk: Uint8Array): Promise<void> {
  try {
    await tauriInvoke<void>("write_iso_chunk_raw", chunk, {
      "x-iso-path": encodeURIComponent(path),
    });
  } catch {
    await tauriInvoke<void>("write_iso_chunk", { path, bytes: Array.from(chunk) });
  }
}

export async function closeIsoStream(path: string): Promise<void> {
  await tauriInvoke<void>("close_iso_stream", { path });
}

// The simulator exercises the same command sequence as a physical drive.
// Describe the job the user submitted in both live events and the final result.
function progressForDrive(driveId: string, progress: BurnProgress): BurnProgress {
  if (!driveId.startsWith("virtual://")) return { ...progress, isVirtual: false };
  let message: string;
  switch (progress.stage) {
    case "completed": message = "Dry run complete. No disc was written."; break;
    case "cancelled": message = "Dry run cancelled. No disc was written."; break;
    case "failed": message = progress.message; break;
    case "writing": message = "Simulating the disc write…"; break;
    case "probing":
    case "settingSpeed":
    case "calibrating": message = "Preparing the dry run…"; break;
    default: message = "Finishing the dry run…";
  }
  return { ...progress, isVirtual: true, message };
}

// Cancellation while preparing the image or attaching the progress listener
// must stop the handoff itself. There is no native job to cancel at that point.
async function submitBurn(
  command: "burn_iso_file" | "burn_hologram_stream",
  args: Record<string, unknown> & { driveId: string },
  onProgress: (progress: BurnProgress) => void,
  signal?: AbortSignal,
): Promise<BurnProgress> {
  signal?.throwIfAborted();
  const [{ listen }, { invoke }] = await Promise.all([import("@tauri-apps/api/event"), import("@tauri-apps/api/core")]);
  let started = false;
  const unlisten = await listen<BurnProgress>("burn-progress", (event) => {
    // Cover a cancellation that crossed the native reservation in flight.
    if (!started && signal?.aborted) void cancelBurn();
    started = true;
    onProgress(progressForDrive(args.driveId, event.payload));
  });
  try {
    signal?.throwIfAborted();
    return progressForDrive(args.driveId, await invoke<BurnProgress>(command, args));
  } finally {
    unlisten();
  }
}

export async function burnIsoFile(
  driveId: string,
  isoPath: string,
  speed: BurnSpeed,
  ejectAfter: boolean,
  onProgress: (p: BurnProgress) => void,
  deleteIsoAfter = false,
  expectedFormat?: HologramStreamSpec["format"],
  driveTestStock?: string,
  profileKey?: string | null,
  signal?: AbortSignal,
  selectedDisc?: DiscProbe | null,
): Promise<BurnProgress> {
  return submitBurn("burn_iso_file", {
    driveId, isoPath, speed, ejectAfter, deleteIsoAfter, expectedFormat, driveTestStock, selectedDisc,
    expectedDrive: expectedDrive(profileKey),
  }, onProgress, signal);
}

type ParallaxTag = "HD_FP_EXPERIMENT" | "HD_FP_CAL" | "HD_FP_RADIAL";
export type OpticalImageTag = "HD_REF_LINES" | MediaPreset | ParallaxTag | `${MediaPreset}#${number}`;

function isParallaxTag(tag: OpticalImageTag): tag is ParallaxTag {
  return tag.startsWith("HD_FP_");
}

export function opticalImageInfo(tag: OpticalImageTag): {
  parallax: boolean;
  reference?: boolean;
  mediaPreset: MediaPreset;
  verificationTrim?: number;
  label: string;
  clusters: number;
  viewing?: string;
} {
  if (import.meta.env.MODE === "nightly" && tag === "HD_REF_LINES") {
    return { parallax: false, reference: true, mediaPreset: "cmcmagBA5", clusters: 381856,
      label: "Reference lines · 23.31 GiB",
      viewing: "Open Reference Lines.html in the Nightly tools. Import a straight-on photo cropped to the outer rim." };
  }
  if (isParallaxTag(tag)) {
    const base = { parallax: true, mediaPreset: "cmcmagBA5" as const };
    if (tag === "HD_FP_CAL")
      return { ...base, label: "Full parallax registration · 512 MiB", clusters: 8192 };
    if (import.meta.env.MODE === "nightly" && tag === "HD_FP_RADIAL")
      return { ...base, label: "Full parallax · Radial · 23.31 GiB", clusters: 381856,
        viewing: "Center a 532 nm point light 530 mm above the disc." };
    if (tag !== "HD_FP_EXPERIMENT") throw new Error("Unsupported full parallax image.");
    return { ...base, label: "Full parallax · 23.31 GiB", clusters: 381856,
      viewing: import.meta.env.MODE === "nightly"
        ? "Place a 532 nm point light 530 mm above the disc, 60 mm to the right of center." : undefined };
  }
  // Native code retains the complete tag for a second check on the open ISO.
  const [stock, check, extra] = tag.split("#");
  if (extra !== undefined || !isBdPreset(stock))
    throw new Error("Unsupported drive test.");
  const base = { parallax: false, mediaPreset: stock as MediaPreset, label: "HD_DRIVE_TEST · 8 GiB", clusters: 131072 };
  if (check === undefined) return base;
  const verificationTrim = Number(check);
  if (!Number.isInteger(verificationTrim) || Math.abs(verificationTrim) > 60 || String(verificationTrim) !== check)
    throw new Error("Invalid six-bar trim.");
  return { ...base, verificationTrim, label: `${base.label} · Six check bars at ${verificationTrim}°` };
}

export async function chooseDriveTest(drive: string, speed: BurnSpeed, key: string | null, preparedPath?: string, confirmPrepared?: () => Promise<boolean>) {
  if (!isTauriRuntime()) return null;
  const { open, confirm } = await import("@tauri-apps/plugin-dialog");
  const path = preparedPath ?? await open({ multiple: false, directory: false, filters: [{ name: "HoloDisc", extensions: ["iso"] }] });
  if (typeof path !== "string") return null;
  const tag = await tauriInvoke<OpticalImageTag>("inspect_drive_test", { path });
  const image = opticalImageInfo(tag);
  if (image.parallax && expectedDrive(key)?.[3] !== "CMCMAG BA5") {
    throw new Error("This image needs CMCMAG BA5 media.");
  }
  if (preparedPath && (image.parallax || image.mediaPreset !== matchMediaId(expectedDrive(key)?.[3] ?? "")))
    throw new Error("The test does not match the detected disc.");
  if (preparedPath) {
    if (!confirmPrepared || !await confirmPrepared()) return null;
    return { path, tag, ...image };
  }
  const approved = await confirm(
    `This permanently uses one blank BD-R.

${image.label + (image.viewing ? "\n" + image.viewing : "") + "\n" + path}
${drive} · ${speed} · ${image.mediaPreset === "sonyBD" ? "Standard" : image.mediaPreset}`,
    { title: "Burn ISO", kind: "warning", okLabel: "Burn disc", cancelLabel: "Cancel" },
  );
  return approved ? { path, tag, ...image } : null;
}

export async function pickSaveIsoPath(defaultName: string): Promise<string | null> {
  if (!isTauriRuntime()) return null;
  const { save } = await import("@tauri-apps/plugin-dialog");
  return save({
    defaultPath: defaultName,
    filters: [{ name: "ISO Disc Image", extensions: ["iso"] }],
  });
}

export async function confirmDiscardProject(title: string): Promise<boolean> {
  const message = 'Discard unsaved changes to “' + (title.trim() || "Untitled Disc") + '”?';
  if (!isTauriRuntime()) return window.confirm(message);
  const { confirm } = await import("@tauri-apps/plugin-dialog");
  return confirm(message, { title: "HoloDisc", kind: "warning", okLabel: "Discard", cancelLabel: "Cancel" });
}

export async function pickOpenProjectPath(pickFolder = false): Promise<string | null> {
  if (!isTauriRuntime()) return null;
  const { open } = await import("@tauri-apps/plugin-dialog");
  const result = await open({
    directory: pickFolder,
    multiple: false,
    filters: pickFolder ? undefined : [{ name: "HoloDisc Project (project.json)", extensions: ["json", "holodisc"] }],
  });
  return typeof result === "string" ? result : null;
}

export async function pickSaveProjectPath(defaultName: string): Promise<string | null> {
  if (!isTauriRuntime()) return null;
  const { save } = await import("@tauri-apps/plugin-dialog");
  return save({
    defaultPath: `${defaultName}.holodisc`,
    filters: [{ name: "HoloDisc Project", extensions: ["holodisc"] }],
  });
}

export async function loadProject(path: string): Promise<HoloDiscProjectPayload> {
  return tauriInvoke<HoloDiscProjectPayload>("load_holodisc_project", { path });
}

export async function saveProject(path: string, project: HoloDiscProjectPayload): Promise<string> {
  return tauriInvoke<string>("save_holodisc_project", { path, project });
}

export interface MixtapeDiskFile {
  path: string;
  isoName: string;
  sizeBytes: number;
}

export async function snapshotQueueFiles(files: MixtapeDiskFile[]): Promise<{
  token: string;
  files: MixtapeDiskFile[];
}> {
  return tauriInvoke("snapshot_queue_files", { files });
}

export async function releaseQueueFiles(token: string): Promise<void> {
  await tauriInvoke<void>("release_queue_files", { token });
}

export interface HologramStreamSpec {
  format: "bdr" | "dvdr" | "cdr700";
  totalClusters: number;
  radialBins: number;
  angularBins: number;
  rMinMm: number;
  rMaxMm: number;
  rCov0Mm: number;
  rCov1Mm: number;
  usesDirectPhysicalRadius?: boolean;
  cdCalibration?: import("@holodisc/optical/cd").CdCalibration;
  carrierBytes: number[];
  fillerBytes: number[];
  fieldU8: number[];
  metadataCluster0: number[];

  // Optional macOS-parity multi-carrier / stereoParallax3D / sculpted3D / tiltAnimation LUTs
  cellKind?: number[];
  cellByte?: number[];
  cellStep?: number[];
  cellCarrierOffset?: number[];
  cellCarrierLen?: number[];
  carrierPool?: number[];

  animCarrierCount?: number;
  animPatternCount?: number;
  animPatternIndex?: number[];
  animPatternWeights?: number[];
  animCarrierOffsets?: number[];
  animCarrierLens?: number[];
  animCarrierPool?: number[];
  animCarrierPeriodsUm?: number[];

  useViterbiTrellis?: boolean;
  stereoCosineWarp?: boolean;
  stereoSectorCount?: number;
  stereoSectorCenterRad?: number;
  trellisDarkPeriodUm?: number;
  trellisBlockGroup?: number;
  stereoMaxBasePeriodUm?: number;

  mediaPreset?: string;
  spiralShearTrimDeg?: number;
  volumeId?: string;

  // Disk-streaming Hybrid Mixtape support
  mixtapeFiles?: MixtapeDiskFile[];
  mediaPosition?: "inner" | "outer";
}

export interface SavedProjectSummary {
  id: string;
  path: string;
  title: string;
  fileName: string;
  renderStyle: string;
  discFormat: string;
  layerCount: number;
  savedAtMs: number;
  savedAtIso: string;
  isAutosave: boolean;
  thumbnailDataUrl: string | null;
}

export interface SavedAssetItem {
  id: string;
  name: string;
  kind: "mesh" | "image" | "depth" | "other" | string;
  extension: string;
  path: string;
  sizeBytes: number;
  modifiedAtMs: number;
  thumbnailDataUrl: string | null;
}

export type McpClientTargetId =
  | "claudeCode"
  | "claudeDesktop"
  | "cursor"
  | "codex"
  | "antigravity";

export interface McpClientStatus {
  target: McpClientTargetId | string;
  displayName: string;
  configFormat: "JSON" | "TOML" | string;
  isDetected: boolean;
  isConnected: boolean;
  configPath: string;
}

export interface McpStatusReport {
  binaryPath: string;
  binaryAvailable: boolean;
  setupError?: string;
  clients: McpClientStatus[];
}

export interface McpConfigSnippet {
  binaryPath: string;
  jsonSnippet: string;
  claudeCodeCommand: string;
  cursorDeepLink: string;
}

export async function listSavedProjects(): Promise<SavedProjectSummary[]> {
  if (!isTauriRuntime()) return [];
  return tauriInvoke<SavedProjectSummary[]>("list_saved_projects");
}

export async function saveProjectToLibrary(
  project: HoloDiscProjectPayload,
  options?: { fileName?: string; thumbnailDataUrl?: string | null },
): Promise<SavedProjectSummary> {
  if (!isTauriRuntime()) {
    const now = Date.now();
    return {
      id: `browser://${project.title}`,
      path: `${project.title}.holodisc`,
      title: project.title,
      fileName: options?.fileName ?? project.title,
      renderStyle: project.renderStyle,
      discFormat: project.discFormat,
      layerCount: project.layers.length,
      savedAtMs: now,
      savedAtIso: new Date(now).toISOString(),
      isAutosave: false,
      thumbnailDataUrl: options?.thumbnailDataUrl ?? null,
    };
  }
  return tauriInvoke<SavedProjectSummary>("save_project_to_library", {
    project,
    fileName: options?.fileName ?? null,
    thumbnailDataUrl: options?.thumbnailDataUrl ?? null,
  });
}

export async function deleteSavedProject(path: string): Promise<void> {
  if (!isTauriRuntime()) return;
  await tauriInvoke<void>("delete_saved_project", { path });
}

export async function renameSavedProject(
  path: string,
  newTitle: string,
): Promise<SavedProjectSummary> {
  return tauriInvoke<SavedProjectSummary>("rename_saved_project", { path, newTitle });
}

export async function duplicateSavedProject(
  path: string,
  newTitle?: string,
): Promise<SavedProjectSummary> {
  return tauriInvoke<SavedProjectSummary>("duplicate_saved_project", {
    path,
    newTitle: newTitle ?? null,
  });
}

export async function revealInFileManager(path: string): Promise<void> {
  if (!isTauriRuntime()) return;
  await tauriInvoke<void>("reveal_in_file_manager", { path });
}

export async function listSavedAssets(): Promise<SavedAssetItem[]> {
  if (!isTauriRuntime()) return [];
  return tauriInvoke<SavedAssetItem[]>("list_saved_assets");
}

export async function saveSavedAsset(input: {
  name: string;
  extension: string;
  dataBase64?: string;
  textContent?: string;
  thumbnailDataUrl?: string | null;
}): Promise<SavedAssetItem> {
  return tauriInvoke<SavedAssetItem>("save_saved_asset", {
    name: input.name,
    extension: input.extension,
    dataBase64: input.dataBase64 ?? null,
    textContent: input.textContent ?? null,
    thumbnailDataUrl: input.thumbnailDataUrl ?? null,
  });
}

export async function deleteSavedAsset(path: string): Promise<void> {
  if (!isTauriRuntime()) return;
  await tauriInvoke<void>("delete_saved_asset", { path });
}

export async function pickMixtapePaths(): Promise<MixtapeDiskFile[]> {
  if (!isTauriRuntime()) return [];
  return tauriInvoke<MixtapeDiskFile[]>("pick_mixtape_paths");
}

export async function getMcpStatus(): Promise<McpStatusReport> {
  if (!isTauriRuntime()) {
    return {
      binaryPath: "holodisc-mcp",
      binaryAvailable: false,
      clients: [
        {
          target: "claudeCode",
          displayName: "Claude Code",
          configFormat: "JSON",
          isDetected: false,
          isConnected: false,
          configPath: "~/.claude.json",
        },
        {
          target: "claudeDesktop",
          displayName: "Claude Desktop",
          configFormat: "JSON",
          isDetected: false,
          isConnected: false,
          configPath: "claude_desktop_config.json",
        },
        {
          target: "cursor",
          displayName: "Cursor",
          configFormat: "JSON",
          isDetected: false,
          isConnected: false,
          configPath: "~/.cursor/mcp.json",
        },
        {
          target: "codex",
          displayName: "Codex CLI",
          configFormat: "TOML",
          isDetected: false,
          isConnected: false,
          configPath: "~/.codex/config.toml",
        },
        {
          target: "antigravity",
          displayName: "Antigravity",
          configFormat: "JSON",
          isDetected: false,
          isConnected: false,
          configPath: "~/.gemini/antigravity/mcp_config.json",
        },
      ],
    };
  }
  return tauriInvoke<McpStatusReport>("get_mcp_status");
}

export async function installMcpClient(
  target: McpClientTargetId | string,
  options?: { connect?: boolean; readOnly?: boolean },
): Promise<McpClientStatus> {
  return tauriInvoke<McpClientStatus>("install_mcp_client", {
    target,
    connect: options?.connect ?? true,
    readOnly: options?.readOnly ?? false,
  });
}

export async function getMcpConfigSnippet(readOnly = false): Promise<McpConfigSnippet> {
  if (!isTauriRuntime()) {
    const args = readOnly ? ["--read-only"] : [];
    return {
      binaryPath: "holodisc-mcp",
      jsonSnippet: JSON.stringify(
        { mcpServers: { holodisc: { command: "holodisc-mcp", args } } },
        null,
        2,
      ),
      claudeCodeCommand: `claude mcp add --transport stdio --scope user holodisc -- holodisc-mcp${readOnly ? " --read-only" : ""}`,
      cursorDeepLink: "cursor://anysphere.cursor-deeplink/mcp/install?name=holodisc",
    };
  }
  return tauriInvoke<McpConfigSnippet>("get_mcp_config_snippet", { readOnly });
}

export async function burnHologramStream(
  driveId: string,
  spec: HologramStreamSpec,
  speed: BurnSpeed,
  ejectAfter: boolean,
  onProgress: (progress: BurnProgress) => void,
  profileKey?: string,
  signal?: AbortSignal,
  selectedDisc?: DiscProbe | null,
): Promise<BurnProgress> {
  if (!isTauriRuntime()) {
    throw new Error("Direct optical burning requires the HoloDisc Desktop app (Windows or Linux).");
  }
  return submitBurn("burn_hologram_stream", {
    driveId, spec, speed, ejectAfter, selectedDisc, expectedDrive: expectedDrive(profileKey),
  }, onProgress, signal);
}

export async function exportHologramIso(
  path: string,
  spec: HologramStreamSpec,
): Promise<string> {
  return tauriInvoke<string>("export_hologram_iso", { path, spec });
}

export async function openExternalUrl(url: string): Promise<void> {
  if (isTauriRuntime()) {
    await tauriInvoke<void>("open_external_url", { url });
    return;
  }
  window.open(url, "_blank", "noopener,noreferrer");
}

/**
 * Match the native window chrome (title bar, GTK header bar, WebView2 color scheme) to the
 * studio theme. `null` follows the OS theme. Needs the `core:window:allow-set-theme` capability.
 * Resolves with the native theme now in effect (the OS theme for `null`), or `null` outside Tauri
 * or on error. Never throws (older runtimes keep the web theme only).
 */
export async function setNativeWindowTheme(
  theme: "light" | "dark" | null,
): Promise<"light" | "dark" | null> {
  if (!isTauriRuntime()) return null;
  try {
    const { getCurrentWindow } = await import("@tauri-apps/api/window");
    const win = getCurrentWindow();
    await win.setTheme(theme);
    // `null` follows the OS: report the theme the window now uses (core:window:allow-theme is in core:default).
    return theme ?? (await win.theme());
  } catch {
    // Missing capability or unsupported platform: the web theme still applies.
    return null;
  }
}

/**
 * Download a Meshy 3D asset (.obj or .glb) via the native Tauri HTTP client so WebView2 /
 * WebKitGTK CORS policies do not block `https://assets.meshy.ai`.
 */
export async function downloadMeshyAsset(
  url: string,
  signal?: AbortSignal,
): Promise<ArrayBuffer> {
  if (isTauriRuntime()) {
    const raw = await tauriInvoke<ArrayBuffer | Uint8Array | number[]>(
      "download_meshy_asset",
      { url },
    );
    if (raw instanceof ArrayBuffer) return raw;
    if (raw instanceof Uint8Array) {
      return raw.buffer.slice(raw.byteOffset, raw.byteOffset + raw.byteLength) as ArrayBuffer;
    }
    if (Array.isArray(raw)) {
      return new Uint8Array(raw).buffer;
    }
    throw new Error("Unexpected Meshy asset response payload.");
  }
  const res = await fetch(url, { signal });
  if (!res.ok) {
    throw new Error(`Could not download generated mesh (${res.status}).`);
  }
  return res.arrayBuffer();
}
