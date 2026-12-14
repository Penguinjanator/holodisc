import type { DiscFormat } from "@holodisc/optical/dvd";
import type { BurnProgress, BurnSpeed, DiscProbe } from "../tauriBridge";

// Match the disc capacities on the box and macOS ByteCountFormatter (.file).
// Throughput measured during a write is reported separately in MiB/s.
export function formatBytes(bytes: number): string {
  if (bytes >= 1_000_000_000) return `${(bytes / 1_000_000_000).toFixed(2)} GB`;
  if (bytes >= 1_000_000) return `${(bytes / 1_000_000).toFixed(1)} MB`;
  if (bytes >= 1_000) return `${(bytes / 1_000).toFixed(1)} kB`;
  return `${bytes} B`;
}

// MMC communicates decimal kB/s. CD speed includes the entire raw sector,
// while the ISO contains only its 2,048 data bytes (75 sectors/s at 1×).
export function estimateBurnSeconds(
  totalBytes: number,
  format: DiscFormat,
  speed: BurnSpeed,
  probe: Pick<DiscProbe, "detectedFormat" | "maxWriteSpeedKbs"> | null,
): number {
  const oneX = format === "cdr700" ? 176.4 : format === "dvdr" ? 1_385 : 4_495;
  const maxKbs = probe?.detectedFormat === format ? probe.maxWriteSpeedKbs : null;
  const multiplier = speed !== "max" ? Number(speed.slice(1))
    : maxKbs && maxKbs > 0 ? maxKbs / oneX
    : format === "dvdr" ? 8 : 12; // Match BurnSession's fallback, including CD.
  const payloadPerSecond = format === "cdr700" ? 75 * 2048 : oneX * 1000;
  return Math.max(1, totalBytes / (payloadPerSecond * multiplier));
}

// Show preparation and recording as separate operations. In particular,
// finishing the temporary image is never a successful burn.
export function burnPhase(progress: BurnProgress | null) {
  if (progress?.stage === "probing" && progress.preparationPercent != null) {
    return { preparing: true, percent: Math.min(100, Math.max(0, progress.preparationPercent)) };
  }
  const percent = progress?.stage === "completed" ? 100
    : progress && progress.totalClusters > 0
      ? Math.min(100, Math.floor(progress.clustersWritten * 100 / progress.totalClusters))
      : 0;
  return { preparing: false, percent };
}

export function formatDriveRates(progress: BurnProgress | null): string | null {
  if (!progress?.requestedKbs) return null;
  const rate = (n: number) => n.toLocaleString("en-US") + " kB/s";
  const request = "Requested " + rate(progress.requestedKbs);
  if (!progress.driveStartKbs || !progress.driveEndKbs) {
    return request + " · Drive rates unavailable";
  }
  return request + " · Drive start " + rate(progress.driveStartKbs) + " · End " + rate(progress.driveEndKbs);
}

export function formatBurnEta(progress: BurnProgress | null): string | null {
  if (!progress || progress.stage !== "writing") return null;
  if (progress.clustersWritten < 64 || progress.totalClusters <= progress.clustersWritten) return null;
  if (progress.speedMbS <= 0.1) return null;
  const remainingBytes = Math.max(0, progress.totalBytes - progress.bytesWritten);
  const secs = remainingBytes / (progress.speedMbS * 1_048_576);
  if (!Number.isFinite(secs) || secs <= 0 || secs > 86400) return null;
  if (Math.round(secs) < 60) return `~${Math.max(1, Math.round(secs))}s left`;
  const mins = Math.floor(Math.round(secs) / 60);
  const remSecs = Math.round(secs) % 60;
  if (mins >= 10) return `~${Math.round(secs / 60)}m left`;
  return `~${mins}m ${remSecs}s left`;
}
