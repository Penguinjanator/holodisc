import type { BurnProgress } from "../tauriBridge";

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
