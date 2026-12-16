import { BurnDetails } from "./BurnHistory";
import { blankArtwork, stagingBytes, storageIssue } from "../lib/burnPreflight";
import { MediaStock } from "./MediaStock";
import { burnReport, compatibilityUrl, discAdvice, dvdCloseFailed } from "../lib/burnReport";
import { blankForJob, effectiveWriteSpeed, writeSpeedOptions, type PrintQueueControls } from "../lib/printQueue";
import { guidedTestPlan } from "../lib/guidedTest";
import { profileKey, type DriveProfile } from "../lib/driveProfiles";
import { driveReadiness } from "../lib/driveReadiness";
import { CalibrationSteps, FiveRingDiagram, ConfirmPhotoTrial, useDriveCalibration, RecordDriveTest, type DriveTestResult } from "./DriveCalibration";
import { parallaxSummary, type ParallaxReport } from "../lib/parallax";
import { batchHint, bdGeometry, matchMediaId } from "@holodisc/optical/bdStock";
import { CD_CALIBRATION_SPOKE } from "@holodisc/optical/cd";
import { useEffect, useRef, useState } from "react";
import { BurnChamberWebGL } from "./BurnChamberWebGL";
import type { DiscFormat } from "@holodisc/optical/dvd";
import type { IsoPlan, MediaPosition } from "@holodisc/optical/isoWriter";
import { tintWaveShiftNm, wavelengthToRgb } from "../lib/spectralTint";
import type { ComposedStudioField } from "../lib/studioEngine";
import type { MediaPreset, RenderStyle, SpanOption, TileGridConfig } from "../lib/studioTypes";
import {
  computeTileWallMetrics,
  findNextPendingTile,
  isTileWallActive,
  tileLabel,
  type TileInfo,
} from "../lib/tileWall";
import {
  openExternalUrl,
  stagingFreeBytes,
  isTauriRuntime,
  opticalImageInfo,
  type BurnProgress,
  type BurnSpeed,
  type DiscProbe,
  type HostPlatformInfo,
  type OpticalDrive,
} from "../tauriBridge";
import { fullCoverageLabel, fullCoverageMm } from "../lib/burnCoverage";
import { studioTargetClusters } from "../lib/studioIso";
import { PAYLOAD_BYTES_PER_CLUSTER } from "@holodisc/optical/params";
import { burnPhase, estimateBurnSeconds, formatBurnEta, formatBytes, formatDriveRates } from "../lib/burnRates";
import { formatElapsedClock } from "./ActivityQueueDrawer";
import {
  IconArrowUpRight,
  IconCheckCircle,
  IconChevronDown,
  IconChevronRight,
  IconCopy,
  IconDisc,
  IconEject,
  IconHelp,
  IconImport,
  IconListChecks,
  IconPlayCircle,
  IconRefresh,
  IconWarning,
} from "./Icons";

export { writeSpeedOptions };

interface BurnSheetModalProps {
  printQueue: Pick<PrintQueueControls, "canAdd" | "addHint" | "add">;
  parallax?: ParallaxReport;
  open: boolean;
  calibrationOrigin?: "setup" | "drive" | "fromBurn";
  reviewing?: boolean;
  onCalibrate: () => void;
  onReturnToBurn: () => void;
  title: string;
  field: ComposedStudioField;
  format: DiscFormat;
  dvdFrame?: number;
  emptyDvd?: boolean;
  emptyArtwork?: boolean;
  filesOnly?: boolean;
  packsFiles?: boolean;
  mediaPreset?: MediaPreset;
  spiralShearTrimDeg?: number;
  smartTrimOuterBlank?: boolean;
  renderStyle: RenderStyle;
  has3DModel: boolean;
  hasRadial3DTopArcMismatch?: boolean;
  span: SpanOption;
  isoPlan: IsoPlan | null;
  mediaBytes: number;
  mediaPosition: MediaPosition;
  drives: OpticalDrive[];
  selectedDriveId: string;
  probe: DiscProbe | null;
  probeError?: string | null;
  speed: BurnSpeed;
  ejectAfter: boolean;
  busyMessage: string | null;
  testPreparation?: number | null;
  testReview?: { details: string; approve: () => void } | null;
  burnProgress: BurnProgress | null;
  viewingInstruction: string;
  isTauri: boolean;
  hostPlatform: HostPlatformInfo | null;
  /** Physical radii of the Mixtape data band, in millimetres. */
  mediaBandMm?: [number, number] | null;
  tileGrid?: TileGridConfig | null;
  tileInfos?: TileInfo[];
  onSelectTile?: (col: number, row: number) => void;
  onToggleTileStatus?: (label: string, status: "burned" | "skipped" | "clear") => void;
  onExportAssemblyMap?: () => void;
  onSpanChange: (span: SpanOption) => void;
  onMediaPresetChange?: (preset: MediaPreset) => void;
  onSpiralShearChange?: (deg: number) => void;
  onSmartTrimChange?: (enabled: boolean) => void;
  onPreviewCalibrationSpokes?: () => void;
  completedPhotoTrial?: DriveProfile | null;
  driveTest?: DriveTestResult | null;
  onDriveTest?: (speed: BurnSpeed, key: string | null, guided: boolean) => void;
  onBurnCalibrationRing?: (speed: BurnSpeed, profile?: DriveProfile) => void;
  onOpenReview?: () => void;
  onUseStereo3D: () => void;
  onUseRadial360?: () => void;
  onSelectDrive: (id: string) => void;
  onRefreshDrives: () => void;
  onEjectDrive: () => void;
  onSpeedChange: (speed: BurnSpeed) => void;
  onEjectAfterChange: (v: boolean) => void;
  onExportIso: () => void;
  onStartBurn: (speed: BurnSpeed, profile?: DriveProfile) => void;
  onCancelBurn: () => void;
  onClearBurnSession: () => void;
  onClose: () => void;
}

const RENDER_STYLE_LABELS: Record<RenderStyle, string> = {
  stereoParallax3D: "3D Stereo",
  sculpted3D: "3D Sculpted",
  crispHologram: "2D Crisp",
};

function formatDuration(secs: number): string {
  if (secs < 90) return `~${Math.max(1, Math.round(secs))} sec`;
  if (secs >= 600) return `~${Math.round(secs / 60)} min`;
  const halves = Math.round(secs / 30) / 2;
  return halves === Math.floor(halves) ? `~${halves} min` : `~${halves.toFixed(1)} min`;
}

function speedLabel(speed: BurnSpeed, maxX?: number | null): string {
  if (speed === "x2") return "2×";
  if (speed === "x4") return "4×";
  if (speed === "x6") return "6×";
  if (speed === "x8") return "8×";
  return maxX ? `Max (${maxX}×)` : "Max";
}

// Wheel / trackpad orbit scales from macOS LaserOrbitMTKView.scrollWheel, converted to degrees.
const WHEEL_ORBIT_DEG_PER_PX = (0.0055 * 180) / Math.PI; // precise (trackpad) scroll, ~0.32° per px
const WHEEL_ORBIT_DEG_PER_LINE = (0.03 * 180) / Math.PI; // line-based mouse wheel, ~1.7° per line
const WHEEL_ORBIT_MAX_STEP_DEG = 6; // one ~100 px mouse-wheel notch stays a gentle orbit step

function wheelOrbitStepDeg(delta: number, deltaMode: number, pageSizePx: number): number {
  if (!Number.isFinite(delta) || Math.abs(delta) < 0.01) return 0;
  const deg =
    deltaMode === 1 // DOM_DELTA_LINE
      ? delta * WHEEL_ORBIT_DEG_PER_LINE
      : deltaMode === 2 // DOM_DELTA_PAGE
        ? delta * pageSizePx * WHEEL_ORBIT_DEG_PER_PX
        : delta * WHEEL_ORBIT_DEG_PER_PX;
  return Math.max(-WHEEL_ORBIT_MAX_STEP_DEG, Math.min(WHEEL_ORBIT_MAX_STEP_DEG, deg));
}

type CliHostPlatform = "linux" | "windows" | "macos";

/** Host OS for CLI hints: `<html data-platform>` (App sets it from getHostPlatform), else the probed host OS. */
function cliHostPlatform(hostOs?: string | null): CliHostPlatform {
  const attr = typeof document !== "undefined" ? document.documentElement.dataset.platform : undefined;
  for (const candidate of [attr, hostOs]) {
    if (candidate === "linux" || candidate === "windows" || candidate === "macos") return candidate;
  }
  return "linux";
}

/**
 * `dev=` argument for the CLI fallback: the selected real drive's device path in the host's naming
 * (Linux /dev/srN, Windows \\.\E:, macOS /dev/diskN BSD name), else that platform's placeholder.
 */
function cliFallbackDevice(platform: CliHostPlatform, drive: OpticalDrive | undefined): string {
  const id = drive && !drive.isVirtual ? drive.id.trim() : "";
  if (platform === "windows") {
    const letter = /^(?:\\\\[.?]\\)?([A-Za-z]):\\?$/.exec(id)?.[1];
    return `\\\\.\\${(letter ?? "D").toUpperCase()}:`;
  }
  if (platform === "macos") {
    const bsdName = /^(?:\/dev\/)?r?(disk\d+)$/.exec(id)?.[1];
    return bsdName ? `/dev/${bsdName}` : "/dev/diskN";
  }
  return id.startsWith("/dev/") ? id : "/dev/sr0";
}

function BurnDiscVisualizer({
  field,
  format,
  writtenRadiusMm,
  coveredStartMm,
  coveredEndMm,
  isCompleted,
  isActive,
  mediaBandMm,
}: {
  field: ComposedStudioField;
  format: DiscFormat;
  writtenRadiusMm: number;
  coveredStartMm: number;
  coveredEndMm: number;
  isCompleted: boolean;
  isActive: boolean;
  mediaBandMm?: [number, number] | null;
}) {
  const canvasRef = useRef<HTMLCanvasElement | null>(null);
  // Primitive band bounds keep the per-pixel redraw keyed on values, not array identity.
  const mediaLoMm = mediaBandMm ? Math.min(mediaBandMm[0], mediaBandMm[1]) : Number.NaN;
  const mediaHiMm = mediaBandMm ? Math.max(mediaBandMm[0], mediaBandMm[1]) : Number.NaN;
  // A 0.1 mm step is less than a third of a pixel on this 320 px canvas.
  // Only quantize the fallback artwork. Counters and the final radius stay exact.
  const revealRadius = isCompleted ? coveredEndMm : Math.max(coveredStartMm, Math.floor(writtenRadiusMm * 10) / 10);

  useEffect(() => {
    const canvas = canvasRef.current;
    if (!canvas) return;
    const size = 320;
    if (canvas.width !== size || canvas.height !== size) {
      canvas.width = size;
      canvas.height = size;
    }
    const ctx = canvas.getContext("2d");
    if (!ctx) return;

    const img = ctx.createImageData(size, size);
    const data = img.data;
    const cx = size / 2;
    const cy = size / 2;
    const outerPx = size * 0.485;
    const mmPerPx = 60.0 / outerPx;
    const R = field.radialBins;
    const A = field.angularBins;
    const rMin = field.rMinMm;
    const rSpan = Math.max(1e-6, field.rMaxMm - rMin);
    const twoPi = Math.PI * 2;
    const hasMediaBand = Number.isFinite(mediaLoMm) && Number.isFinite(mediaHiMm) && mediaHiMm > mediaLoMm;

    for (let y = 0; y < size; y++) {
      const dy = cy - y;
      for (let x = 0; x < size; x++) {
        const dx = x - cx;
        const rPx = Math.hypot(dx, dy);
        const rMm = rPx * mmPerPx;
        const off = (y * size + x) * 4;

        if (rMm > 60.0 || rMm < 7.5) {
          data[off + 3] = 0;
          continue;
        }

        // Clamping hub & inner clear polycarbonate zone
        if (rMm < 24.0) {
          const isClamp = rMm >= 16.5 && rMm <= 22.8;
          const base = isClamp ? 36 : 22;
          const rim = Math.abs(rMm - 23.6) < 0.35 || Math.abs(rMm - 16.5) < 0.35 ? 24 : 0;
          data[off] = base + rim;
          data[off + 1] = base + rim;
          data[off + 2] = base + rim + 4;
          data[off + 3] = rMm < 15.0 ? 150 : 235;
          continue;
        }

        // Base blank dye color
        const isRedLaser = format !== "bdr";
        let rr = isRedLaser ? 26 : 16;
        let gg = isRedLaser ? 16 : 18;
        let bb = isRedLaser ? 38 : 28;

        // Subtle polycarbonate radial specular sheen
        const theta = Math.atan2(dy, dx);
        const sheen = 0.5 + 0.5 * Math.cos(theta * 2 - 0.8);
        rr += sheen * 10;
        gg += sheen * 11;
        bb += sheen * 15;

        const isWritten = rMm >= coveredStartMm && rMm <= revealRadius && rMm <= coveredEndMm;
        if (isWritten && hasMediaBand && rMm >= mediaLoMm && rMm <= mediaHiMm) {
          // Written Mixtape data band: deep blue satin (macOS LaserBurnMetalView mediaBandCol)
          rr = 22 + sheen * 22;
          gg = 44 + sheen * 40;
          bb = 96 + sheen * 70;
        } else if (isWritten && rMm >= rMin && rMm <= field.rMaxMm) {
          const rf = Math.min(R - 1, Math.max(0, ((rMm - rMin) / rSpan) * R - 0.5));
          const r0 = Math.floor(rf);
          const r1 = Math.min(R - 1, r0 + 1);
          const ft = rf - r0;

          const normAngle = (((theta % twoPi) + twoPi) % twoPi) / twoPi;
          const af = normAngle * A;
          const a0 = Math.floor(af) % A;
          const a1 = (a0 + 1) % A;
          const fa = af - Math.floor(af);

          const i00 = r0 * A + a0;
          const i01 = r0 * A + a1;
          const i10 = r1 * A + a0;
          const i11 = r1 * A + a1;
          const bTop = field.field[i00] * (1 - fa) + field.field[i01] * fa;
          const bBot = field.field[i10] * (1 - fa) + field.field[i11] * fa;
          const bright = bTop * (1 - ft) + bBot * ft;

          const dTop = field.depthMap[i00] * (1 - fa) + field.depthMap[i01] * fa;
          const dBot = field.depthMap[i10] * (1 - fa) + field.depthMap[i11] * fa;
          const depth = dTop * (1 - ft) + dBot * ft;

          const tintIdx = field.tintMap[i00] ?? 0;
          const waveShift = tintWaveShiftNm(tintIdx);

          if (format === "cdr700") {
            const reflectance = bright * 190;
            rr += reflectance;
            gg += reflectance;
            bb += reflectance;
          } else if (bright > 0.015) {
            const nm = Math.min(
              690,
              Math.max(405, 515 + Math.sin(theta + (rMm - 24) * 0.045) * 95 + depth * 12 + waveShift),
            );
            const [cr, cg, cb] = wavelengthToRgb(nm);
            const glow = Math.min(1, bright * (isCompleted ? 1.18 : 1.05));
            const spec = 0.25 + 0.75 * Math.pow(0.5 + 0.5 * Math.cos(theta - 0.6), 0.7);
            rr += cr * glow * (175 + 75 * spec);
            gg += cg * glow * (175 + 75 * spec);
            bb += cb * glow * (175 + 75 * spec);
          } else {
            // Subtle written dark-field sheen differentiating etched track area from unwritten dye
            rr += 5;
            gg += 7;
            bb += 13;
          }
        }

        // Active laser frontier glow ring while burning
        if (isActive && !isCompleted) {
          const dist = Math.abs(rMm - revealRadius);
          if (dist < 1.1) {
            const k = 1 - dist / 1.1;
            if (isRedLaser) {
              rr += k * 190;
              gg += k * 45;
              bb += k * 65;
            } else {
              rr += k * 110;
              gg += k * 130;
              bb += k * 255;
            }
          }
        }

        // Crisp polycarbonate outer bevel
        if (rMm > 58.6) {
          const bevel = (rMm - 58.6) / 1.4;
          rr += bevel * 52;
          gg += bevel * 56;
          bb += bevel * 68;
        }

        data[off] = Math.min(255, Math.max(0, Math.round(rr)));
        data[off + 1] = Math.min(255, Math.max(0, Math.round(gg)));
        data[off + 2] = Math.min(255, Math.max(0, Math.round(bb)));
        data[off + 3] = 255;
      }
    }

    ctx.putImageData(img, 0, 0);
  }, [field, format, revealRadius, coveredStartMm, coveredEndMm, isCompleted, isActive, mediaLoMm, mediaHiMm]);

  return <canvas ref={canvasRef} className="laser-disc-canvas" aria-label="Burned hologram disc preview" />;
}

export function BurnSheetModal({
  printQueue,
  parallax,
  open,
  calibrationOrigin,
  reviewing,
  onCalibrate,
  onReturnToBurn,
  title,
  field,
  format,
  dvdFrame,
  emptyDvd = false,
  emptyArtwork = false,
  filesOnly = false,
  packsFiles = false,
  mediaPreset: projectPreset = "cmcmagBA5",
  spiralShearTrimDeg: projectTrim = 0,
  smartTrimOuterBlank = false,
  renderStyle,
  has3DModel,
  hasRadial3DTopArcMismatch = false,
  span,
  isoPlan,
  mediaBytes,
  mediaPosition,
  drives,
  selectedDriveId,
  probe,
  probeError,
  speed,
  ejectAfter,
  busyMessage,
  testPreparation,
  testReview,
  burnProgress,
  viewingInstruction,
  isTauri,
  hostPlatform,
  mediaBandMm = null,
  tileGrid,
  tileInfos = [],
  onSelectTile,
  onToggleTileStatus,
  onExportAssemblyMap,
  onSpanChange,
  onMediaPresetChange,
  onSpiralShearChange,
  onSmartTrimChange,
  onPreviewCalibrationSpokes,
  onBurnCalibrationRing,
  onDriveTest,
  completedPhotoTrial,
  driveTest: pendingTest,
  onOpenReview,
  onUseStereo3D,
  onUseRadial360,
  onSelectDrive,
  onRefreshDrives,
  onEjectDrive,
  onSpeedChange,
  onEjectAfterChange,
  onExportIso,
  onStartBurn,
  onCancelBurn,
  onClearBurnSession,
  onClose,
}: BurnSheetModalProps) {
  // Interactive 3D laser stage camera strictly clamped to top hemisphere (0..68 deg, default 26 deg oblique)
  const [camRotX, setCamRotX] = useState(26);
  const [camRotZ, setCamRotZ] = useState(0);
  const [webglFallback, setWebglFallback] = useState(false);
  const [tool, setTool] = useState<"advanced" | "spokes" | null>(null);
  const toolPanel = useRef<HTMLDivElement>(null);
  useEffect(() => {
    if (!open) setTool(null);
    else if (tool) toolPanel.current?.scrollIntoView({ block: "nearest" });
  }, [open, tool]);
  const [localElapsedSecs, setLocalElapsedSecs] = useState(0);
  const dragRef = useRef<{
    x: number;
    y: number;
    rx: number;
    rz: number;
    pendingRx?: number;
    pendingRz?: number;
  } | null>(null);
  const dragRafRef = useRef<number>(0);

  useEffect(() => {
    return () => {
      if (dragRafRef.current) {
        cancelAnimationFrame(dragRafRef.current);
        dragRafRef.current = 0;
      }
    };
  }, []);

  const isCompleted = burnProgress?.stage === "completed";
  const isFailed = burnProgress?.stage === "failed";
  const isCancelled = burnProgress?.stage === "cancelled";
  const isBurning =
    burnProgress !== null && !["completed", "cancelled", "failed"].includes(burnProgress.stage);
  const preparingTest = testPreparation != null;
  const review = preparingTest ? testReview : null;
  const isActive = isBurning || busyMessage !== null || preparingTest;
  const sessionActive = isActive || burnProgress !== null;

  useEffect(() => {
    if (!open || !isActive) {
      if (!sessionActive) setLocalElapsedSecs(0);
      return;
    }
    const id = window.setInterval(() => {
      setLocalElapsedSecs((s) => s + 1);
    }, 1000);
    return () => window.clearInterval(id);
  }, [open, isActive, sessionActive]);

  // Wheel / trackpad scroll over the burn stage orbits the chamber camera (macOS
  // LaserOrbitMTKView.scrollWheel parity). React's onWheel is passive, so a native
  // non-passive listener is required to stop the modal from scrolling underneath.
  const stageRef = useRef<HTMLDivElement | null>(null);
  useEffect(() => {
    const el = stageRef.current;
    if (!open || !sessionActive || !el) return;
    const onWheel = (e: WheelEvent) => {
      if (e.ctrlKey) return; // pinch-zoom gestures stay with the webview
      e.preventDefault();
      const pageSizePx = el.clientHeight || 270;
      let yawStep = wheelOrbitStepDeg(e.deltaX, e.deltaMode, pageSizePx);
      let pitchStep = wheelOrbitStepDeg(e.deltaY, e.deltaMode, pageSizePx);
      // Shift+wheel on a mouse orbits yaw (some webviews already remap it to deltaX).
      if (e.shiftKey && yawStep === 0) {
        yawStep = pitchStep;
        pitchStep = 0;
      }
      // DOM wheel deltas have the opposite sign of AppKit scrollingDelta, hence the subtraction.
      if (yawStep !== 0) setCamRotZ((z) => z - yawStep);
      if (pitchStep !== 0) setCamRotX((x) => Math.max(0, Math.min(68, x - pitchStep)));
    };
    el.addEventListener("wheel", onWheel, { passive: false });
    return () => el.removeEventListener("wheel", onWheel);
  }, [open, sessionActive]);

  const selectedDrive = drives.find((d) => d.id === selectedDriveId);
  const isVirtual = burnProgress?.isVirtual ?? selectedDrive?.isVirtual ?? selectedDriveId.startsWith("virtual://");
  const readiness = driveReadiness(selectedDrive, probe, format, probeError);
  const fullCoverage = fullCoverageLabel(format);
  const speedProbe = probe?.detectedFormat === format ? probe : null;
  const advertised = format === "bdr" && !selectedDrive?.isVirtual ? speedProbe?.advertisedBdSpeeds ?? [] : undefined;
  const speedOpts = writeSpeedOptions(speedProbe?.maxWriteSpeedX, speed, advertised);

  // A review can temporarily replace the sheet before a one-time trial.
  const allowCalibration = (open || reviewing) && !sessionActive && isTauri && format === "bdr";
  const calibrating = allowCalibration && !!calibrationOrigin;
  // Test speed is local. Opening the guide must not overwrite the project’s burn settings.
  const [testSpeed, setTestSpeed] = useState<BurnSpeed | null>(null);
  useEffect(() => {
    if (!open || !calibrationOrigin) setTestSpeed(null);
  }, [open, calibrationOrigin]);
  const testing = !!calibrating && testSpeed !== null;
  const effectiveSpeed = effectiveWriteSpeed(testing ? testSpeed : speed, speedOpts);
  const changeSpeed = testing ? setTestSpeed : onSpeedChange;
  const backToBurn = calibrating && calibrationOrigin === "fromBurn";
  const dismiss = backToBurn ? onReturnToBurn : onClose;
  const driveTest = pendingTest;
  const image = driveTest ? opticalImageInfo(driveTest.tag ?? driveTest.mediaPreset) : null;
  const viewingTip = image?.viewing ?? viewingInstruction;
  const required = isoPlan ? stagingBytes(format, isVirtual, packsFiles, isoPlan.totalBytes) : 0;
  const [free, setFree] = useState<number | null | undefined>();
  const [refresh, setRefresh] = useState(0);
  const checkSpace = open && !sessionActive && isTauriRuntime() && (required > 0 || (!isVirtual && format === "bdr"));
  useEffect(() => {
    if (!checkSpace) return;
    let cancelled = false;
    setFree(undefined);
    void stagingFreeBytes().catch(() => null).then(value => { if (!cancelled) setFree(value); });
    return () => { cancelled = true; };
  }, [checkSpace, refresh, required]);
  const issue = (bytes: number) => !bytes || !checkSpace ? null : free === undefined
    ? "Checking temporary space…" : storageIssue(bytes, free);
  const manualTest = allowCalibration && readiness.canStart && !isVirtual && onDriveTest &&
    probe?.profile === 0x41 && effectiveSpeed !== "max"
    ? () => onDriveTest(effectiveSpeed, profileKey(selectedDrive, probe, effectiveSpeed), false) : undefined;
  const plan = testing && manualTest ? guidedTestPlan(selectedDrive, probe, effectiveSpeed) : null;
  const testIssue = plan ? issue(stagingBytes("bdr", false, false, plan.clusters * 65536)) : null;
  const calibration = useDriveCalibration(
    allowCalibration && readiness.canStart ? profileKey(selectedDrive, probe, effectiveSpeed) : null,
    projectPreset, projectTrim, span === "full" && renderStyle === "stereoParallax3D",
    {
      testing, setTesting: openTest => setTestSpeed(openTest ? "x2" : null),
      chooseTest: manualTest,
      prepare: plan && !testIssue && onDriveTest ? () => onDriveTest(effectiveSpeed, plan.key, true) : undefined,
      hint: testIssue ?? (plan ? `${probe?.mediaId} · ${speedLabel(effectiveSpeed)} · Uses one blank BD-R.`
        : manualTest ? batchHint(probe?.mediaId ?? "") ?? "This drive or disc could not be matched to a test preset. Check the media ID before continuing."
        : effectiveSpeed === "max" ? "Choose a fixed write speed." : "Select your burner and insert a blank HTL BD-R."),
    },
    effectiveSpeed === "max" ? "Choose a fixed write speed." : "Select your burner and load a matching blank BD-R.",
  );
  const profile = calibration.active ?? undefined;
  const mediaPreset = profile?.mediaPreset ?? projectPreset;
  const spiralShearTrimDeg = profile?.spiralShearTrimDeg ?? projectTrim;
  if (!open) return null;
  const storageProblem = issue(required);
  const invalidWriter = !calibrating && isTauriRuntime() && !isVirtual && readiness.canStart && isoPlan &&
    (!probe || !selectedDrive || !blankForJob({ drive: selectedDrive, format, blocks: Math.ceil(isoPlan.totalBytes / 2048),
      speed: effectiveSpeed, profile }, probe));

  const { preparing, percent: progressPct } = burnPhase(burnProgress);

  const stock = driveTest?.mediaPreset;
  const geometry = driveTest ? bdGeometry(stock === "sonyBD" || stock === "dvdR47" || stock === "cdR700" ? "standard" : stock) : null;
  const coveredStartMm = geometry?.r0 ?? isoPlan?.coveredRadiusMm[0] ?? 24.0;
  const coveredEndMm = geometry?.radiusAfterClusters(image?.clusters ?? 131072) ?? isoPlan?.coveredRadiusMm[1] ?? 58.0;
  const coveredWidthMm = Math.max(0, coveredEndMm - coveredStartMm);
  const currentRadius = Math.min(coveredEndMm, burnProgress?.radiusMm ?? coveredStartMm);
  const laserPct = Math.max(0, Math.min(100, ((currentRadius - 24) / 34) * 100));
  const etaText = formatBurnEta(burnProgress);
  const rates = !isVirtual && formatDriveRates(burnProgress);
  const holoWidthPct = Math.max(10, Math.min(76, (coveredWidthMm / fullCoverageMm[format]) * 76));

  const spokeBytes = studioTargetClusters({ format, span: format === "cdr700" ? "halfDisc" : "quickRing" }) *
    PAYLOAD_BYTES_PER_CLUSTER;
  const spokeProblem = issue(stagingBytes(format, isVirtual, false, spokeBytes));
  const spokeTime = formatDuration(estimateBurnSeconds(spokeBytes, format, effectiveSpeed, probe));
  const estSeconds = isoPlan ? estimateBurnSeconds(isoPlan.totalBytes, format, effectiveSpeed, probe) : 0;
  const estDuration = isoPlan ? formatDuration(estSeconds) : "—";
  const estSize = isoPlan ? formatBytes(isoPlan.totalBytes) : "Overflow";
  const effectiveSpeedLabel = speedLabel(effectiveSpeed, speedProbe?.maxWriteSpeedX);
  // Segmented Write Speed track: one column per remaining option (classes from styles C8).
  const speedSegClass =
    speedOpts.length <= 4 ? `mac-seg-track mac-seg-${speedOpts.length}` : "mac-seg-track";
  const speedSegStyle =
    speedOpts.length > 4 ? { gridTemplateColumns: `repeat(${speedOpts.length}, minmax(0, 1fr))` } : undefined;
  // Sharpest speed the drive still offers for the Max bloom banner shortcut (4×, else 2×).
  const sharpSpeed: BurnSpeed | null = speedOpts.includes("x4")
    ? "x4"
    : speedOpts.includes("x2")
      ? "x2"
      : null;
  const cliCommand = `cdrskin -v dev=${cliFallbackDevice(
    cliHostPlatform(hostPlatform?.os),
    selectedDrive,
  )} stream_recording=on -dao holodisc.iso`;

  const calibrationFlow = calibrating || preparingTest ||
    (sessionActive && !!driveTest && !image?.parallax && !image?.reference);
  const headerTitle = preparing ? "Preparing disc image" : sessionActive
    ? isCompleted
      ? isVirtual
        ? "Virtual Dry-Run Complete"
        : "Burn Complete"
      : isFailed
        ? (isVirtual ? "Dry Run Failed" : "Burn Failed")
        : isCancelled
          ? (isVirtual ? "Dry Run Cancelled" : "Burn Cancelled")
          : isVirtual
            ? "Virtual Laser Dry-Run"
            : "Burning Hologram Disc"
    : "Burn Disc";
  const displayElapsedSecs = Math.max(
    Math.round(burnProgress?.elapsedSecs ?? 0),
    isActive ? localElapsedSecs : 0,
  );

  const chamberStageCode = (() => {
    if (preparing) return 5;
    if (busyMessage && !burnProgress) return 0;
    const st = burnProgress?.stage;
    if (!st || st === "probing" || st === "settingSpeed" || st === "calibrating") return 0;
    if (st === "writing") return 1;
    if (st === "synchronizing" || st === "closingTrack" || st === "finalizing") return 2;
    if (st === "completed") return 3;
    return 4;
  })();

  const wallActive = isTileWallActive(tileGrid);
  const wallMetrics = wallActive ? computeTileWallMetrics(tileGrid) : null;
  const activeTileLabel = wallActive ? tileLabel(tileGrid.activeCol, tileGrid.activeRow) : null;
  const activeTileInfo = wallActive
    ? tileInfos.find((t) => t.col === tileGrid.activeCol && t.row === tileGrid.activeRow) ?? null
    : null;
  const wallActiveCount = tileInfos.filter((t) => t.hasContent).length;
  const wallBurnedCount = tileInfos.filter((t) => t.status === "burned").length;
  const nextPendingTile = wallActive
    ? findNextPendingTile(tileInfos, tileGrid.activeCol, tileGrid.activeRow, tileGrid.cols)
    : null;

  return (
    <div
      className={sessionActive && webglFallback ? "modal-backdrop burn-software" : "modal-backdrop"}
      role="dialog"
      aria-modal="true"
      aria-label={calibrationFlow ? "Drive Calibration" : "Burn Disc"}
      onMouseDown={(e) => {
        if (!isActive && e.target === e.currentTarget) dismiss();
      }}
    >
      <div className="modal-card modal-burn-mac" data-calibration={calibrationFlow || undefined}
        data-preflight={(!sessionActive && !calibrationFlow) || undefined}>
        {/* Header — clean left-aligned typography without redundant disc icon */}
        <div className="burn-mac-header hover-tools-container">
          <div className="burn-mac-header-text">
            <h2>{calibrationFlow ? "Drive Calibration" : headerTitle}</h2>
            {calibrationFlow && sessionActive && !preparingTest && (
              <div className="burn-mac-subtitle" role="status">{headerTitle}</div>
            )}
            {!calibrationFlow && <div className="burn-mac-subtitle">
              <span>
                {image ? image.label : <>{title || "HOLODISC"} · {format === "dvdr" ? "DVD still" : format === "cdr700" ? "CD reflective etching" : `Blu-ray · ${RENDER_STYLE_LABELS[renderStyle]}`} · {estSize}</>}
              </span>
              {sessionActive && !isVirtual && <button
                type="button"
                className="icon-ghost hover-only-tool"
                title={viewingTip}
                aria-label="Viewing tip"
              >
                <IconHelp size={12} />
              </button>}
            </div>}
          </div>
          {!sessionActive && !calibrating && onOpenReview && (
            <button type="button" className="btn" onClick={onOpenReview}
              title="Multi-angle preview, anaglyph &amp; optical checks">
              <IconListChecks size={14} /> Run Review…
            </button>
          )}
        </div>

        <div className="insp-divider" />

        {/* Body swaps cleanly between Pre-Burn Setup and Full-Width Immersive Laser Chamber */}
        {preparingTest ? (
          <div className="burn-mac-setup-body">
            <CalibrationSteps current={review ? 1 : 0} />
            <strong>{review ? "Burn test disc?" : "Preparing five-ring test"}</strong>
            <FiveRingDiagram />
            {review ? <>
              <strong>Five-ring test · 8 GiB</strong>
              <span>{review.details}</span>
              <span>This permanently uses one blank BD-R. Your project will not be burned.</span>
            </> : <>
            <progress aria-label="Preparing five-ring test" value={testPreparation} max={1} style={{width: "100%"}} />
            <span>{Math.floor(testPreparation * 100)}% · Nothing has been written. You’ll confirm before burning.</span>
            </>}
          </div>
        ) : sessionActive ? (
          isCompleted && !isVirtual && driveTest && !image?.parallax && !image?.reference ?
          <div className="burn-mac-active-body">
            <RecordDriveTest key={JSON.stringify([driveTest.key, driveTest.tag])}
              result={driveTest} verificationTrim={image?.verificationTrim}
              reportActions={<BurnDetails fixedResult="rings" historyId={burnProgress.historyId} report={burnProgress.unsavedReport ?? burnReport(format, hostPlatform?.os, selectedDrive, probe, speed, burnProgress)} />} />
          </div> :
          <div className="burn-mac-active-body">
            {driveTest && !image?.parallax && !image?.reference && <CalibrationSteps current={1} />}
            <div
              ref={stageRef}
              className="laser-chamber"
              onPointerDown={(e) => {
                e.currentTarget.setPointerCapture(e.pointerId);
                dragRef.current = { x: e.clientX, y: e.clientY, rx: camRotX, rz: camRotZ };
              }}
              onPointerMove={(e) => {
                const drag = dragRef.current;
                if (!drag) return;
                const dx = e.clientX - drag.x;
                const dy = e.clientY - drag.y;
                // Continuous yaw (no % 360 wrap, like macOS targetYaw) so the chamber's smoothed
                // camera never spins a full turn when drag and wheel orbit cross ±360°.
                drag.pendingRz = drag.rz - dx * 0.0085 * 180 / Math.PI;
                drag.pendingRx = Math.max(0, Math.min(68, drag.rx + dy * 0.0075 * 180 / Math.PI));
                if (!dragRafRef.current) {
                  dragRafRef.current = requestAnimationFrame(() => {
                    dragRafRef.current = 0;
                    const d = dragRef.current;
                    if (!d || d.pendingRx === undefined || d.pendingRz === undefined) return;
                    setCamRotZ(d.pendingRz);
                    setCamRotX(d.pendingRx);
                  });
                }
              }}
              onPointerUp={(e) => {
                const drag = dragRef.current;
                if (dragRafRef.current) {
                  cancelAnimationFrame(dragRafRef.current);
                  dragRafRef.current = 0;
                }
                if (drag && drag.pendingRx !== undefined && drag.pendingRz !== undefined) {
                  setCamRotZ(drag.pendingRz);
                  setCamRotX(drag.pendingRx);
                }
                if (e.currentTarget.hasPointerCapture(e.pointerId)) {
                  e.currentTarget.releasePointerCapture(e.pointerId);
                }
                dragRef.current = null;
              }}
              onPointerCancel={(e) => {
                if (dragRafRef.current) {
                  cancelAnimationFrame(dragRafRef.current);
                  dragRafRef.current = 0;
                }
                if (e.currentTarget.hasPointerCapture(e.pointerId)) {
                  e.currentTarget.releasePointerCapture(e.pointerId);
                }
                dragRef.current = null;
              }}
              onDoubleClick={() => {
                setCamRotX(26);
                setCamRotZ(0);
              }}
            >
              {image && !image.parallax && !image.reference ? (
                <FiveRingDiagram extraBars={image.verificationTrim != null} />
              ) : image ? <strong>{image.label} · {progressPct}%</strong> : !webglFallback ? (
                <BurnChamberWebGL
                  field={field}
                  format={format}
                  writtenRadiusMm={isCompleted ? coveredEndMm : currentRadius}
                  innerRadiusMm={coveredStartMm}
                  outerRadiusMm={coveredEndMm}
                  stageCode={chamberStageCode}
                  cameraPitchDeg={camRotX}
                  cameraYawDeg={camRotZ}
                  mediaBandMm={mediaBandMm}
                  onFallback={() => setWebglFallback(true)}
                />
              ) : (
                <div
                  className={`laser-disc ${isActive && !preparing ? "laser-disc-spinning" : isCompleted ? "laser-disc-complete" : ""}`}
                  style={{
                    transform: `rotateX(${camRotX.toFixed(1)}deg) rotateZ(${camRotZ.toFixed(1)}deg)`,
                  }}
                >
                  <BurnDiscVisualizer
                    field={field}
                    format={format}
                    writtenRadiusMm={currentRadius}
                    coveredStartMm={coveredStartMm}
                    coveredEndMm={coveredEndMm}
                    isCompleted={isCompleted}
                    isActive={isActive && !preparing}
                    mediaBandMm={mediaBandMm}
                  />
                  {isActive && !preparing && (
                    <div
                      className={`laser-beam-spot ${format !== "bdr" ? "laser-beam-red" : ""}`}
                      style={{ left: `${50 + (20 + laserPct * 0.27)}%` }}
                    />
                  )}
                </div>
              )}

              {/* Minimal corner optical readouts matching macOS BurnSheetView */}
              {!preparing && <div className="chamber-pill chamber-tl">
                <span
                  className={`drive-dot ${isCompleted ? "drive-dot-ready" : isActive ? "drive-dot-active" : ""}`}
                />
                <span>
                  {format === "cdr700" ? "780 nm" : format === "dvdr" ? "650 nm" : "405 nm"}{" "}
                  {isVirtual ? "Dry-Run" : "Laser"}{!rates && ` · Requested ${effectiveSpeedLabel}`}
                </span>
              </div>}

              {!preparing && <div className="chamber-pill chamber-tr">
                r {currentRadius.toFixed(1)} / {coveredEndMm.toFixed(1)} mm
              </div>}

              {isCompleted && (
                <div className="burn-confetti" aria-hidden="true">
                  {Array.from({ length: 14 }).map((_, idx) => (
                    <span
                      key={idx}
                      className="confetti-piece"
                      style={{
                        left: `${8 + ((idx * 7.1) % 84)}%`,
                        animationDelay: `${(idx % 5) * 0.08}s`,
                      }}
                    />
                  ))}
                </div>
              )}

              {!preparing && <div className="chamber-pill chamber-bl">
                {busyMessage ? "Preparing stream…" : `${progressPct}%`}
              </div>}
            </div>

            {/* Progress / Completion / Error Card */}
            {isCompleted && burnProgress ? (
              <div style={{ display: "flex", flexDirection: "column", gap: 8 }}>
                <div className="notice notice-ok">
                  <div className="banner-row-lead">
                    <IconCheckCircle size={15} />
                    <strong>{burnProgress.message}</strong>
                  </div>
                  {!isVirtual && (
                    <div style={{ marginTop: 4 }}>
                      {viewingTip}
                      {completedPhotoTrial && <ConfirmPhotoTrial profile={completedPhotoTrial} />}
                    </div>
                  )}
                </div>
                <div className="burn-complete-telemetry">
                  <div className="burn-complete-cell">
                    <span className="burn-complete-label">Drive</span>
                    <span className="burn-complete-val" title={selectedDrive?.displayName}>
                      {selectedDrive?.displayName ?? "Optical Drive"}
                    </span>
                  </div>
                  <div className="burn-complete-cell">
                    <span className="burn-complete-label">{isVirtual ? "Simulated band" : "Physical Band"}</span>
                    <span className="burn-complete-val">
                      {coveredStartMm.toFixed(1)}–{coveredEndMm.toFixed(1)} mm
                    </span>
                  </div>
                  <div className="burn-complete-cell">
                    <span className="burn-complete-label">{isVirtual ? "Dry run time · Avg" : "Burn Time · Avg"}</span>
                    <span className="burn-complete-val">
                      {formatElapsedClock(displayElapsedSecs)} · {burnProgress.speedMbS.toFixed(1)} MiB/s
                    </span>
                  </div>
                </div>
              </div>
            ) : isFailed && burnProgress ? (
              <div className="notice notice-error">
                <strong>{isVirtual ? "Dry run failed" : "Burn failed"}</strong>
                <div style={{ marginTop: 4 }}>{burnProgress.message}</div>
                {!isVirtual && dvdCloseFailed(format, burnProgress) &&
                  <div>The drive couldn’t finish the DVD. Share the burn details before trying another disc.</div>}
              </div>
            ) : isCancelled && burnProgress ? (
              <div className="notice">
                <strong>{burnProgress.message}</strong>
              </div>
            ) : (
              <div className="burn-progress-card">
                <div className="burn-progress-top">
                  <span className="burn-progress-stage">
                    {preparing ? "No data written yet." : busyMessage ?? burnProgress?.message ?? "Initializing burner…"}
                  </span>
                  <span className="burn-progress-eta">{etaText ?? `${progressPct}%`}</span>
                </div>
                <div className="progress-track">
                  <div className="progress-fill" style={{ width: `${progressPct}%` }} />
                </div>
                {rates && <div className="burn-telemetry-inline">{rates}</div>}
                {burnProgress && (
                  <div className="burn-telemetry-inline">
                    <span>{burnProgress.speedMbS > 0 && `Measured ${burnProgress.speedMbS.toFixed(1)} MiB/s`}</span>
                    <span>{formatElapsedClock(displayElapsedSecs)} elapsed</span>
                  </div>
                )}
              </div>
            )}
            {!isVirtual && burnProgress && (isCompleted || isFailed) &&
              <>
                {isCompleted && <div className="burn-caption">Tilt under one white LED to view.</div>}
                <BurnDetails format={format} fixedResult={isFailed ? "failed" : undefined} historyId={burnProgress.historyId} report={burnProgress.unsavedReport ?? burnReport(format, hostPlatform?.os, selectedDrive, probe, speed, burnProgress)} />
              </>}
          </div>
        ) : (
          <div className="burn-mac-setup-body" key={calibrating ? "calibration" : "burn"}>
            <div className="burn-writer">
              <div className="burn-drive-row">
                <span className="inline-label">Optical Drive</span>
                <select
                  aria-label="Optical Drive"
                  value={selectedDriveId}
                  onChange={(e) => onSelectDrive(e.target.value)}
                  style={{ flex: 1 }}
                >
                  {drives.filter((d) => !d.isVirtual || d.id === `virtual://${format}`).map((d) => (
                    <option key={d.id} value={d.id}>
                      {d.displayName}
                    </option>
                  ))}
                </select>
                <button
                  type="button"
                  className="icon-btn"
                  onClick={() => { setRefresh(n => n + 1); onRefreshDrives(); }}
                  title="Refresh optical drives"
                  aria-label="Refresh drives"
                >
                  <IconRefresh size={18} />
                </button>
                {selectedDrive && !isVirtual && (
                  <button type="button" className="icon-btn" onClick={onEjectDrive}
                    title="Eject disc tray" aria-label="Eject disc">
                    <IconEject size={18} />
                  </button>
                )}
              </div>
              <div className="burn-drive-meta burn-caption">
                {isTauri && readiness.canStart && !invalidWriter && !isVirtual && (
                  <span className="burn-ready" role="status">
                    <IconCheckCircle size={14} />Ready · Blank {probe?.profileName}
                  </span>
                )}
                {allowCalibration && !calibrating && (
                  <button type="button" className="disclosure-btn" aria-label="Drive calibration" onClick={onCalibrate}>
                    Calibrate…{profile && ` · ${profile.spiralShearTrimDeg}°`}
                  </button>
                )}
                <button type="button" className="disclosure-btn" aria-label="Drive compatibility" title={discAdvice[format]}
                  onClick={() => void openExternalUrl(compatibilityUrl)}>
                  {calibrating ? <IconHelp size={18} /> : <>Drive compatibility <IconArrowUpRight size={14} /></>}
                </button>
              </div>
            </div>

            <div className="burn-checks">
            {!isTauri ? (
              <div className="notice">
                Browser preview mode — run HoloDisc Desktop (Windows or Linux) for direct SCSI optical burning.
              </div>
            ) : !readiness.canStart || invalidWriter ? (
              <div className="banner-row banner-warn" role="status">
                <span className="banner-row-lead">
                  <IconWarning size={14} style={{ flexShrink: 0 }} />
                  <span>{readiness.message || "Check the selected drive, speed and disc capacity, then refresh drives."}</span>
                </span>
              </div>
            ) : isVirtual ? (
              !calibrating && <span className="burn-caption" role="status">Dry run only. No disc will be written.</span>
            ) : format === "bdr" && !probe?.bdPolarity && (
              <div className="banner-row banner-warn" role="status">
                <span className="banner-row-lead">
                  <IconWarning size={14} />
                  <span>Check the label for HTL. This drive could not confirm the disc type.</span>
                </span>
              </div>
            )}

            {!calibrating && parallax?.warning && <div className="banner-row banner-warn" role="status">
              {parallaxSummary(parallax)}
            </div>}
            {!calibrating && !emptyDvd && (emptyArtwork || filesOnly) &&
              <div className="notice" role="status">{filesOnly ? "This disc contains files only. No image will appear." : blankArtwork}</div>}
            {storageProblem && !calibrating && <div className="banner-row banner-warn" role="status">
              {storageProblem}
              {free !== undefined && <button className="btn btn-compact" type="button" onClick={() => setRefresh(n => n + 1)}>Check again</button>}
            </div>}
            {format === "dvdr" && (emptyDvd || dvdFrame !== undefined || renderStyle === "stereoParallax3D") && (
              <div className={emptyDvd ? "banner-row banner-warn" : "notice"} role="status">
                {emptyDvd
                  ? "This DVD has no visible artwork. Add a visible layer or choose another frame."
                  : dvdFrame !== undefined
                    ? `DVD writes frame ${dvdFrame + 1} as a still. Use BD-R for motion.`
                    : "DVD writes a still image. Use BD-R for stereo depth."}
              </div>
            )}

            {!calibrating && format === "bdr" && hasRadial3DTopArcMismatch && onUseRadial360 && (
              <div className="banner-row banner-warn">
                <span className="banner-row-lead">
                  <IconWarning size={14} style={{ flexShrink: 0 }} />
                  <span>
                    Radial 3D array uses Top-Arc projection — side copies will nod up–down instead of
                    tilting left–right.
                  </span>
                </span>
                <button type="button" className="btn btn-compact" onClick={onUseRadial360}>
                  Use 360° Radial
                </button>
              </div>
            )}

            {!calibrating && title !== "HOLODISC_CAL_V1" && format === "bdr" && renderStyle !== "stereoParallax3D" && has3DModel && (
              <div className="banner-row banner-warn">
                <span className="banner-row-lead">
                  <IconWarning size={14} style={{ flexShrink: 0 }} />
                  <span>
                    Disc style is {RENDER_STYLE_LABELS[renderStyle]} — switch to 3D Stereo for
                    binocular depth parallax.
                  </span>
                </span>
                <button type="button" className="btn btn-compact" onClick={onUseStereo3D}>
                  Use 3D Stereo
                </button>
              </div>
            )}

            {/* Only while 4× is offered: on media rated 4× or less, Max is itself the sharp speed (macOS parity). */}
            {!isVirtual && effectiveSpeed === "max" && speedOpts.includes("x4") && (
              <div className="banner-row banner-warn">
                <span className="banner-row-lead">
                  <IconWarning size={14} style={{ flexShrink: 0 }} />
                  <span>
                    Max write speed can soften fine 3D diffraction gratings.
                  </span>
                </span>
                {sharpSpeed && (
                  <button
                    type="button"
                    className="btn btn-compact"
                    onClick={() => changeSpeed(sharpSpeed)}
                  >
                    Use {speedLabel(sharpSpeed)}
                  </button>
                )}
              </div>
            )}

            {/* BD-R Media ID Stock Mismatch Banner (matches macOS BurnSheetView) */}
            {!isVirtual && !profile &&
              format === "bdr" &&
              probe?.ready && probe.bdPolarity !== "lth" &&
              (() => {
                const recommended = matchMediaId(probe.mediaId ?? "");
                const caution = !recommended
                  ? batchHint(probe.mediaId ?? "") ?? "No verified preset for this media ID. Check contrast with calibration rings before a full burn."
                  : recommended === "cmcmagBA5" && probe.product.toUpperCase().includes("BDR-UD03")
                    ? "A BDR-UD03 with CMC BA5 produced no visible image in a reported burn. Check contrast with calibration rings first."
                    : null;
                const change = !testing && recommended && recommended !== mediaPreset && onMediaPresetChange;
                if (!change && !caution) return null;
                const label = recommended && {
                  verbatimMKM: "Verbatim MKM", verbatimHTL: "Verbatim HTL",
                  ritekHTL: "Ritek HTL", cmcmagBA5: "CMC Mag BA5",
                }[recommended];
                return (
                  <div className="banner-row banner-warn">
                    <span className="banner-row-lead">
                      <IconWarning size={14} style={{ flexShrink: 0 }} />
                      <span>
                        <strong>{probe.mediaId}</strong> {caution}
                        {change && ` Match spiral calibration to ${label}.`}
                      </span>
                    </span>
                    {change && recommended && (
                      <button type="button" className="btn btn-compact" onClick={() => change(recommended)}>
                        Auto-Match
                      </button>
                    )}
                  </div>
                );
              })()}

            </div>
            {hostPlatform?.os === "linux" && isTauri && (isVirtual || !selectedDrive || probeError) && (
              <details className="burn-caption linux-drive-help">
                <summary>Can’t see your burner?</summary>
                <p>Connect your drive, then select Refresh drives. If you just installed the DEB or RPM, reconnect your USB drive to apply the included access rules.</p>
                <p>The AppImage doesn’t install drive rules. If Linux denies access, check your drive permissions.</p>
                <button type="button" className="btn btn-compact"
                  onClick={() => void openExternalUrl("https://github.com/blosmo/holodisc/blob/main/docs/LINUX.md#optical-drive-permissions-udev")}>
                  Linux drive setup <IconArrowUpRight size={11} />
                </button>
              </details>
            )}

            {!calibrating && <>
            {calibration.temporary && <span className="burn-caption" role="status">This burn only · {spiralShearTrimDeg}°</span>}
            {wallActive && wallMetrics && activeTileLabel && (
              <div
                style={{
                  padding: "10px 12px",
                  borderRadius: "var(--radius-card)",
                  background: "var(--panel-2)",
                  border: "1px solid var(--border)",
                  display: "flex",
                  flexDirection: "column",
                  gap: 8,
                }}
              >
                <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between", gap: 8 }}>
                  <div style={{ display: "flex", alignItems: "center", gap: 8 }}>
                    <strong style={{ fontSize: 13 }}>
                      Tile {activeTileLabel} · {wallMetrics.cols}×{wallMetrics.rows} Wall
                    </strong>
                    <span style={{ fontSize: 11.5, color: "var(--muted)" }}>
                      {wallBurnedCount}/{wallActiveCount} active burned
                    </span>
                  </div>
                  <div style={{ display: "flex", alignItems: "center", gap: 6 }}>
                    {onToggleTileStatus && (
                      <button
                        type="button"
                        className="btn btn-compact"
                        onClick={() =>
                          onToggleTileStatus(
                            activeTileLabel,
                            activeTileInfo?.status === "burned" ? "clear" : "burned",
                          )
                        }
                      >
                        {activeTileInfo?.status === "burned" ? "Unmark" : "Mark Burned"}
                      </button>
                    )}
                    {onExportAssemblyMap && (
                      <button type="button" className="btn btn-compact" onClick={onExportAssemblyMap}>
                        Assembly Map
                      </button>
                    )}
                  </div>
                </div>

                {tileInfos.length > 0 && (
                  <div
                    style={{
                      display: "grid",
                      gridTemplateColumns: `repeat(${wallMetrics.cols}, minmax(0, 1fr))`,
                      gap: wallMetrics.cols > 8 ? 2 : 4,
                      maxHeight: 168,
                      overflowY: "auto",
                    }}
                  >
                    {tileInfos.map((t) => {
                      const isSel = t.col === tileGrid.activeCol && t.row === tileGrid.activeRow;
                      const bg =
                        t.status === "burned"
                          ? "rgba(34, 197, 94, 0.25)"
                          : t.status === "empty" || t.status === "skipped"
                            ? "rgba(100, 116, 139, 0.12)"
                            : "var(--accent-soft)";
                      const border = isSel
                        ? "1.5px solid var(--accent)"
                        : t.status === "burned"
                          ? "1px solid rgba(74, 222, 128, 0.55)"
                          : "1px solid var(--border)";
                      return (
                        <button
                          key={t.label}
                          type="button"
                          title={`Tile ${t.label} (${t.status})`}
                          onClick={() => onSelectTile?.(t.col, t.row)}
                          style={{
                            padding: wallMetrics.cols > 8 ? "2px 0" : "4px 2px",
                            borderRadius: 4,
                            background: bg,
                            border,
                            color: isSel
                              ? "var(--text)"
                              : t.status === "empty"
                                ? "var(--muted)"
                                : "var(--text)",
                            fontSize: wallMetrics.cols > 8 ? 9 : 10.5,
                            fontWeight: isSel ? 700 : 500,
                            cursor: "pointer",
                            lineHeight: 1.15,
                          }}
                        >
                          {t.label}
                        </button>
                      );
                    })}
                  </div>
                )}

                {activeTileInfo?.status === "empty" && (
                  <div style={{ fontSize: 11.5, color: "var(--warn)" }}>
                    Tile {activeTileLabel} has no artwork in its active ring — you can skip burning it.
                  </div>
                )}
              </div>
            )}

            <div className="burn-coverage" role="group" aria-label="Coverage">
              <span>Coverage</span>
              <div className="burn-rings">
                {(
                  [
                    ["quickRing", "Quick 7 mm"],
                    ["halfDisc", "Half 20 mm"],
                    ["full", fullCoverage],
                  ] as const
                ).map(([opt, label]) => (
                  <button
                    key={opt}
                    type="button"
                    aria-pressed={span === opt}
                    onClick={() => onSpanChange(opt)}
                  >
                    <svg aria-hidden="true" viewBox="0 0 40 40" width="36" height="36">
                      <circle cx="20" cy="20" r="18" fill="none" stroke="currentColor" opacity=".45" />
                      <circle cx="20" cy="20" r="3" fill="none" stroke="currentColor" opacity=".65" />
                      <circle cx="20" cy="20" r={opt === "quickRing" ? 9 : opt === "halfDisc" ? 11 : 13}
                        strokeWidth={opt === "quickRing" ? 2 : opt === "halfDisc" ? 6 : 10}
                        fill="none" stroke="currentColor" />
                    </svg>
                    {label}
                  </button>
                ))}
              </div>
              {span === "quickRing" && (
                <div className="burn-caption">
                  The design fits inside the test ring. Choose Full for true proportions.
                </div>
              )}
            </div>

            </>}
            {/* 4. Write Speed Segmented Row (dedupes fixed speeds >= drive max) */}
            <div className="burn-choice hover-tools-container">
              <div className="field-header">
                <span className="field-label-group">
                  <span>Write Speed</span>
                </span>
              </div>
              <div className={speedSegClass} style={speedSegStyle} role="group" aria-label="Write Speed">
                {speedOpts.map((sp) => (
                  <button
                    key={sp}
                    type="button"
                    className={`mac-seg-btn ${effectiveSpeed === sp ? "mac-seg-active" : ""}`}
                    aria-pressed={effectiveSpeed === sp}
                    onClick={() => changeSpeed(sp)}
                  >
                    {speedLabel(sp, speedProbe?.maxWriteSpeedX)}
                  </button>
                ))}
              </div>
            </div>

            {calibrating && calibration.panel}
            {!calibrating && <>
            {coveredWidthMm < 3.0 && !isVirtual && (
              <div className="banner-row banner-warn">
                <span>
                  Written band is only {coveredWidthMm.toFixed(2)} mm wide — choose Quick 7 mm, Half
                  20 mm, or {fullCoverage} for a wider band.
                </span>
              </div>
            )}

            <div className="burn-tools" ref={toolPanel}>
              <div className="burn-tools-row">
                {onSpiralShearChange && (
                  <button type="button" className="disclosure-btn" aria-expanded={tool === "spokes"}
                    onClick={() => setTool(tool === "spokes" ? null : "spokes")}>
                    {tool === "spokes" ? <IconChevronDown size={16} /> : <IconChevronRight size={16} />}
                    Test spokes
                  </button>
                )}
                <button type="button" className="disclosure-btn" aria-expanded={tool === "advanced"}
                  onClick={() => setTool(tool === "advanced" ? null : "advanced")}>
                  {tool === "advanced" ? <IconChevronDown size={16} /> : <IconChevronRight size={16} />}
                  Advanced
                </button>
              </div>
              {tool === "spokes" && onSpiralShearChange && (
                <div className="burn-advanced-box">
                  <div className="burn-cal-block">
                    <div className="field-header">
                      <span>Spiral Straightness Trim</span>
                      <strong style={{ fontVariantNumeric: "tabular-nums" }}>
                        {spiralShearTrimDeg >= 0 ? `+${spiralShearTrimDeg}°` : `${spiralShearTrimDeg}°`}
                      </strong>
                    </div>
                    <input
                      type="range"
                      min={Math.min(-45, profile?.spiralShearTrimDeg ?? 0)}
                      max={Math.max(45, profile?.spiralShearTrimDeg ?? 0)}
                      step={1}
                      value={spiralShearTrimDeg}
                      aria-label="Spiral Straightness Trim"
                      disabled={!!profile}
                      onChange={(e) => onSpiralShearChange(Number(e.target.value))}
                    />
                  </div>
                  {onBurnCalibrationRing && spokeProblem && <span className="burn-caption">{spokeProblem}</span>}
                  {onBurnCalibrationRing && (
                    <div className="burn-caption">
                      {isVirtual ? "Simulate the calibration spokes without writing a disc."
                        : `Burn calibration spokes only. This uses a blank disc. Your project and files are excluded. ${formatBytes(spokeBytes)} (${spokeTime} to write at ${effectiveSpeedLabel}).`}
                    </div>
                  )}
                  <div className="burn-cal-btns">
                    {!profile && spiralShearTrimDeg !== 0 && (
                      <button
                        type="button"
                        className="btn btn-compact"
                        onClick={() => onSpiralShearChange(0)}
                      >
                        Reset 0°
                      </button>
                    )}
                    {onPreviewCalibrationSpokes && (
                      <button
                        type="button"
                        className="btn btn-compact"
                        onClick={onPreviewCalibrationSpokes}
                      >
                        {format === "cdr700" ? CD_CALIBRATION_SPOKE : "Preview Spokes"}
                      </button>
                    )}
                    {onBurnCalibrationRing && (
                      <button
                        type="button"
                        className="btn btn-compact"
                        onClick={() => onBurnCalibrationRing(effectiveSpeed, profile)}
                        disabled={!isTauri || !readiness.canStart || !!spokeProblem}
                      >
                        {isVirtual ? "Simulate Spokes" : "Burn Spokes"}
                      </button>
                    )}
                  </div>
                </div>
              )}
              {tool === "advanced" && (
                <div className="burn-advanced-box">
                  <div className="burn-drive-row">
                    <span className="burn-caption" style={{ flex: 1 }}>{discAdvice[format]}</span>
                    <button type="button" className="btn btn-compact" onClick={onExportIso} disabled={!isoPlan || emptyDvd}>
                      <IconImport size={13} /> Export .iso…
                    </button>
                  </div>
                  <div className="burn-caption">{viewingTip}</div>
                  {parallax && !parallax.warning && <div className="burn-caption">{parallaxSummary(parallax)}</div>}
                  <div className="burn-map-card">
                    <div className="field-header" style={{ marginBottom: 6 }}>
                      <span>Radial Disc Map</span>
                      <strong>
                        {coveredStartMm.toFixed(1)}–{coveredEndMm.toFixed(1)} mm
                      </strong>
                    </div>
                    <div className="radial-bar" aria-label="Radial disc map">
                      <div className="radial-seg radial-hub" style={{ width: "22%" }}>
                        Hub
                      </div>
                      {mediaBytes > 0 && mediaPosition === "inner" && (
                        <div className="radial-seg radial-media" style={{ width: "14%" }}>
                          Media
                        </div>
                      )}
                      <div
                        className="radial-seg radial-holo"
                        style={{ width: `${holoWidthPct}%`, padding: "0 4px", overflow: "hidden", textOverflow: "ellipsis", whiteSpace: "nowrap" }}
                        title={`Hologram (${coveredWidthMm.toFixed(1)} mm)`}
                      >
                        {coveredWidthMm < 12 ? `${coveredWidthMm.toFixed(1)} mm` : `Hologram (${coveredWidthMm.toFixed(1)} mm)`}
                      </div>
                      {mediaBytes > 0 && mediaPosition === "outer" && (
                        <div className="radial-seg radial-media" style={{ width: "14%" }}>
                          Media
                        </div>
                      )}
                    </div>
                  </div>

                  <label className="checkbox-row">
                    <input
                      type="checkbox"
                      checked={ejectAfter}
                      onChange={(e) => onEjectAfterChange(e.target.checked)}
                    />
                    <span>Eject disc when burn completes</span>
                  </label>

                  {onSmartTrimChange && span === "full" && (
                    <label className="checkbox-row">
                      <input
                        type="checkbox"
                        checked={smartTrimOuterBlank}
                        onChange={(e) => onSmartTrimChange(e.target.checked)}
                      />
                      <span>Smart Trim Outer Blank Ring (stops laser past outermost artwork)</span>
                    </label>
                  )}

                  {onMediaPresetChange && <MediaStock key={mediaPreset} value={mediaPreset}
                    disabled={!!profile} onChange={onMediaPresetChange} />}

                  {(probe || hostPlatform) && (
                    <div className="scsi-chip-row">
                      {hostPlatform && <span className="scsi-chip">{hostPlatform.transportName}</span>}
                      {probe && <span className="scsi-chip">{probe.profileName}</span>}
                      {probe?.mediaId && <span className="scsi-chip">MID: {probe.mediaId}</span>}
                      {probe && (
                        <span className={`scsi-chip ${probe.zeroSpareAreas ? "scsi-chip-ok" : "scsi-chip-warn"}`}>
                          Spare Areas:{" "}
                          {probe.zeroSpareAreas
                            ? "0 (Valid)"
                            : probe.capacityBlocks == null
                              ? "Unknown"
                              : "Formatted"}
                        </span>
                      )}
                      {probe?.trackStartLba !== undefined && probe.trackStartLba !== null && (
                        <span className={`scsi-chip ${probe.trackStartLba === 0 ? "scsi-chip-ok" : "scsi-chip-warn"}`}>
                          LBA {probe.trackStartLba}
                        </span>
                      )}
                      {probe?.nextWritableAddress !== undefined && probe.nextWritableAddress !== null && (
                        <span
                          className={`scsi-chip ${probe.nwaValid && probe.nextWritableAddress === 0 ? "scsi-chip-ok" : "scsi-chip-warn"}`}
                        >
                          NWA {probe.nextWritableAddress}
                        </span>
                      )}
                      {probe && (
                        <span className="scsi-chip">
                          {probe.supportsStreamingWrite12 ? "WRITE(12)" : "WRITE(10)"}
                        </span>
                      )}
                    </div>
                  )}

                  <div className="burn-cli-box">
                    <div className="field-header">
                      <span className="inline-label">CLI Fallback</span>
                      <button
                        type="button"
                        className="btn btn-compact"
                        onClick={() => {
                          void navigator.clipboard?.writeText(cliCommand);
                        }}
                      >
                        <IconCopy size={15} />
                        <span>Copy</span>
                      </button>
                    </div>
                    <code>{cliCommand}</code>
                  </div>
                </div>
              )}
            </div>
            </>}
          </div>
        )}

        <div className="insp-divider" />

        {/* Footer Bar — exact macOS BurnSheetView.swift alignment (Export .iso left; Cancel + Primary CTA right) */}
        <div className="modal-footer burn-mac-footer">
          {preparingTest ? (
            <div className="burn-mac-footer-right" style={{marginLeft: "auto"}}>
              <button type="button" className="btn" onClick={onCancelBurn}>Cancel</button>
              {review && <button type="button" className="btn btn-primary" onClick={review.approve}>Burn test disc</button>}
            </div>
          ) : calibrating ? (
            <div className="burn-mac-footer-right" style={{ marginLeft: "auto" }}>
              <button type="button" className={calibration.temporary ? "btn btn-primary" : "btn"}
                onClick={backToBurn || calibration.temporary ? onReturnToBurn : onClose}>
                {backToBurn ? "Back to Burn Disc" : calibration.temporary ? "Continue to Burn Disc" : "Done"}
              </button>
            </div>
          ) : isActive ? (
            <>
              <button type="button" className="btn btn-danger" onClick={onCancelBurn}>
                {isVirtual ? "Cancel Dry Run" : "Cancel Burn"}
              </button>
              <div style={{ flex: 1 }} />
              <button type="button" className="btn btn-primary" onClick={onClose}>
                Show Queue
              </button>
            </>
          ) : isCompleted ? (
            <>
              <div style={{ flex: 1 }} />
              <div className="burn-mac-footer-right">
                {!isVirtual && (
                  <button type="button" className="btn" onClick={onEjectDrive}>
                    <IconEject size={13} />
                    <span>Eject Disc</span>
                  </button>
                )}
                {wallActive && nextPendingTile && onSelectTile && (
                  <button
                    type="button"
                    className="btn btn-primary"
                    onClick={() => {
                      onSelectTile(nextPendingTile.col, nextPendingTile.row);
                      onClearBurnSession();
                    }}
                  >
                    Next Tile ({nextPendingTile.label})
                  </button>
                )}
                <button
                  type="button"
                  className={wallActive && nextPendingTile ? "btn" : "btn btn-primary"}
                  onClick={() => {
                    onClearBurnSession();
                    onClose();
                  }}
                >
                  Done
                </button>
              </div>
            </>
          ) : sessionActive ? (
            <>
              <div style={{ flex: 1 }} />
              <div className="burn-mac-footer-right">
                <button type="button" className="btn" onClick={onClearBurnSession}>
                  Back to Setup
                </button>
                <button
                  type="button"
                  className="btn btn-primary"
                  onClick={() => {
                    onClearBurnSession();
                    onClose();
                  }}
                >
                  Close
                </button>
              </div>
            </>
          ) : (
            <>
              <button type="button" className="btn" onClick={onClose}>
                Cancel
              </button>
              {isoPlan && <span className="burn-estimate" role="status">{estDuration} · {effectiveSpeedLabel}</span>}
              <div className="burn-mac-footer-right">
                <button
                  type="button"
                  className="btn"
                  disabled={calibration.temporary || !printQueue.canAdd || !isoPlan || emptyDvd}
                  title={printQueue.addHint}
                  onClick={() => {
                    if (printQueue.add(effectiveSpeed, profile)) onClose();
                  }}
                >
                  Add to Queue
                </button>
                <button
                  type="button"
                  className="btn btn-primary btn-pill-cta"
                  onClick={() => onStartBurn(effectiveSpeed, profile)}
                  disabled={!isTauri || !isoPlan || !readiness.canStart || !!invalidWriter || !!storageProblem || emptyDvd || (emptyArtwork && !isVirtual)}
                >
                  {isVirtual ? <IconPlayCircle size={14} /> : <IconDisc size={14} />}
                  <span>
                    {wallActive && activeTileLabel
                      ? isVirtual
                        ? `Simulate tile ${activeTileLabel}`
                        : `Burn Tile ${activeTileLabel}`
                      : isVirtual
                        ? "Simulate"
                        : "Burn Disc"}
                  </span>
                </button>
              </div>
            </>
          )}
        </div>
      </div>
    </div>
  );
}

// Schematic of the generated test, independent of the project's artwork.
