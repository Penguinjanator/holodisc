import type { DiscFormat } from "@holodisc/optical/dvd";
import { version } from "../../package.json";
import type { BurnProgress, BurnSpeed, DiscProbe, OpticalDrive } from "../tauriBridge";
import { formatDriveRates } from "./burnRates";

export const compatibilityUrl = "https://www.holodisc.app/drives/";

export const discAdvice = {
  bdr: "For 3D, use a single-layer 25 GB HTL BD-R. Avoid LTH, BD-RE and dual-layer discs.",
  dvdr: "Use a single-layer 4.7 GB DVD-R or DVD+R for softer relief.",
  cdr700: "Use a 700 MB CD-R or blank CD-RW for flat line art.",
};

export function dvdCloseFailed(format: DiscFormat, progress: BurnProgress) {
  return format === "dvdr" && progress.stage === "failed" && !/READ\(10\)|failed verification/i.test(progress.message) &&
    (progress.failedAt === "closingTrack" || progress.failedAt === "finalizing" ||
      /CLOSE (TRACK|SESSION)|FINALIZ|unclosed data track|5\/72\/03/i.test(progress.message));
}

// The native error can include the user's project or temporary file path.
// Copy only known command names, device responses and numeric codes.
export function failureDetails(message: string) {
  const tokens = message.match(/\b(?:CLOSE TRACK|CLOSE SESSION|FINALIZE|SYNCHRONIZE CACHE|WRITE\((?:10|12)\)|READ\(10\)|SCSI status 0x[0-9a-f]{2}|SCSI sense [0-9a-f]{1,2}\/[0-9a-f]{2}\/[0-9a-f]{2}|LBA \d+|sector \d+|OS error \d+|no disc in drive|power calibration area error|invalid address for write|invalid field in CDB|incompatible format|medium changed|unclosed data track|incomplete track|permission denied|timed out|failed verification|disc is still open|disc finalization incomplete|disc_status=\d+|could not confirm the disc was finalized)/gi);
  return tokens?.join(" · ") || "No recognized drive error code";
}

function hardware(value?: string | null) {
  return value && /^[a-z0-9 ._()+#-]{1,48}$/i.test(value) ? value.trim() : "unknown";
}

export function burnReport(format: DiscFormat, os: string | undefined, drive: OpticalDrive | undefined,
  probe: DiscProbe | null, speed: BurnSpeed, progress: BurnProgress) {
  const model = [probe?.vendor || drive?.vendor, probe?.product || drive?.product].map(hardware).join(" ");
  const polarity = format === "bdr" ? " · " + (probe?.bdPolarity?.toUpperCase() ?? "HTL/LTH unknown") : "";
  return [
    `HoloDisc ${version} · ${hardware(os)}`,
    `Drive: ${model} · Firmware: ${hardware(probe?.revision || drive?.revision)}`,
    `Disc: ${hardware(probe?.profileName)} · Media ID: ${hardware(probe?.mediaId)}${polarity}`,
    `Selected speed: ${speed === "max" ? "Max" : speed.slice(1) + "×"}`,
    formatDriveRates(progress),
    probe?.maxWriteSpeedKbs ? `Maximum speed: ${probe.maxWriteSpeedKbs} kB/s` : null,
    probe?.capacityBlocks ? `Disc capacity: ${probe.capacityBlocks} blocks` : null,
    progress.usedWrite10Fallback ? "Write command: WRITE(10)" : null,
    `Stage: ${progress.stage === "failed" ? progress.failedAt ?? "unknown" : progress.stage} · ${progress.bytesWritten} bytes written`,
    progress.stage === "failed" ? "Error: " + failureDetails(progress.message) : null,
  ].filter(Boolean).join("\n");
}
