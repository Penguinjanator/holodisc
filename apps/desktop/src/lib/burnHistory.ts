import { burnReport } from "./burnReport";
import type { StudioDocument } from "./studioTypes";
import type { BurnProgress, BurnSpeed, DiscProbe, OpticalDrive } from "../tauriBridge";

const storageKey = import.meta.env.MODE === "nightly" ? "holodisc.nightly.burns.v1" : "holodisc.burns.v1";
export const outcomes = ["Clear image", "Only rings", "No image", "Curved lines", "Ghosting"] as const;
export type Outcome = typeof outcomes[number];
export type Receipt = {
  id: string;
  when: number;
  format: StudioDocument["format"];
  completed: boolean;
  report: string;
  outcome?: Outcome;
};

export function guidance(format: Receipt["format"], outcome?: Outcome) {
  switch (outcome) {
    case "Only rings": return "Tilt the shiny side under one small white LED. If you still see rings, keep the disc and attach a short video as you tilt it.";
    case "No image": return "Tilt under one white LED. Check compatibility before retrying.";
    case "Curved lines": return format === "bdr"
      ? "Calibrate with a five-ring photo. Verify before saving."
      : "Five-ring test: BD-R only. Share details and a straight-on photo.";
    case "Ghosting": return format === "bdr"
      ? "Center your view under one small light. Still doubled? Reduce depth."
      : "Use a single point light. Only BD-R supports stereo depth.";
    default: return "";
  }
}

export function readHistory(): Receipt[] {
  try {
    const raw: unknown = JSON.parse(localStorage.getItem(storageKey) ?? "[]");
    if (!Array.isArray(raw)) return [];
    return raw.filter(item => item && typeof item.id === "string" && Number.isFinite(item.when) &&
      typeof item.completed === "boolean" && typeof item.report === "string" &&
      ["bdr", "dvdr", "cdr700"].includes(item.format) && (!item.outcome || outcomes.includes(item.outcome))).slice(0, 50);
  } catch { return []; }
}

export function saveHistory(records: Receipt[]) {
  try {
    if (records.length) localStorage.setItem(storageKey, JSON.stringify(records.slice(0, 50)));
    else localStorage.removeItem(storageKey);
    window.dispatchEvent(new Event("holodisc-history"));
    return true;
  } catch { return false; }
}

export function recordBurn(progress: BurnProgress, drive: OpticalDrive | undefined, probe: DiscProbe | null,
  os: string | undefined, speed: BurnSpeed, settings: Pick<StudioDocument, "format" | "mediaPreset"> & Partial<StudioDocument>,
  test = false): BurnProgress {
  if (!drive || drive.isVirtual || progress.isVirtual || !["completed", "failed", "cancelled"].includes(progress.stage))
    return progress;
  // Never retain project titles, paths, files, raw errors or artwork. A
  // completed write says nothing about whether the image was visible.
  try {
    const { format, mediaPreset, renderStyle, span, spiralShearTrimDeg, lightElevationDeg, lightAzimuthDeg, views } = settings;
    // Enum-like fields can originate in imported documents, not only Studio.
    const token = (value?: string) => value && /^[a-zA-Z0-9,._-]{1,48}$/.test(value) ? value : undefined;
    const report = [
      burnReport(format, os, drive, probe, speed, progress),
      [test ? "Drive test" : token(renderStyle), token(span), token(mediaPreset),
        Number.isFinite(spiralShearTrimDeg) && `Trim ${spiralShearTrimDeg}°`].filter(Boolean).join(" · "),
      Number.isFinite(lightElevationDeg) && Number.isFinite(lightAzimuthDeg) && `Light: ${lightAzimuthDeg}° / ${lightElevationDeg}°`,
      format === "bdr" && renderStyle === "stereoParallax3D" && Number.isInteger(views) &&
        `${views} views · ${token(settings.stereoProjection) ?? "uprightTopArc"}`,
      `${Math.round(progress.elapsedSecs)} s · ${progress.speedMbS.toFixed(1)} MiB/s · ${progress.bytesWritten} / ${progress.totalBytes} bytes`,
      `Result: ${progress.stage} · ${progress.ejected ? "ejected" : "ejection unconfirmed"}`,
    ].filter(Boolean).join("\n");
    const id = crypto.randomUUID();
    const receipt = { id, when: Date.now(), format, completed: progress.stage === "completed", report };
    return saveHistory([receipt, ...readHistory()])
      ? { ...progress, historyId: id }
      : { ...progress, historyId: null, unsavedReport: report };
  } catch {
    // A local history failure must never mark a completed burn as failed or cause a retry.
    return { ...progress, historyId: null };
  }
}
