import { burnPhase, formatBurnEta, formatDriveRates } from "../lib/burnRates";
import { useEffect, useState } from "react";
import type { BurnProgress, OpticalDrive } from "../tauriBridge";
import {
  IconCheck,
  IconChevronDown,
  IconChevronUp,
  IconClose,
  IconDisc,
  IconEject,
  IconSparkles,
  IconWarning,
} from "./Icons";

export type QueueJobKind = "burn" | "isoExport" | "meshImport" | "photo3D" | "ai3D";
export type QueueJobStatus = "queued" | "running" | "done" | "failed" | "cancelled";

export interface StudioQueueJob {
  id: string;
  kind: QueueJobKind;
  title: string;
  detail: string;
  status: QueueJobStatus;
  progress: number; // 0..100
  createdAt: number;
  error?: string;
}

interface ActivityQueueDrawerProps {
  burnVisible: boolean;
  burnProjectTitle: string;
  burnProgress: BurnProgress | null;
  burnBusyMessage: string | null;
  burnDrive: OpticalDrive | null;
  coveredEndMm: number;
  jobs: StudioQueueJob[];
  onOpenBurnVisualizer: () => void;
  onCancelBurn: () => void;
  onEjectDrive: () => void;
  onDismissBurn: () => void;
  onCancelJob: (id: string) => void;
  onDismissJob: (id: string) => void;
  onClearFinishedJobs: () => void;
}

export function formatElapsedClock(secs: number): string {
  const whole = Math.max(0, Math.floor(secs));
  const m = Math.floor(whole / 60);
  const s = whole % 60;
  return m > 0 ? `${m}m ${s.toString().padStart(2, "0")}s` : `${s}s`;
}

export function ActivityQueueDrawer({
  burnVisible,
  burnProjectTitle,
  burnProgress,
  burnBusyMessage,
  burnDrive,
  coveredEndMm,
  jobs,
  onOpenBurnVisualizer,
  onCancelBurn,
  onEjectDrive,
  onDismissBurn,
  onCancelJob,
  onDismissJob,
  onClearFinishedJobs,
}: ActivityQueueDrawerProps) {
  const [expanded, setExpanded] = useState(false);
  const [tick, setTick] = useState(0);

  const hasBurnSession = burnVisible && (burnProgress !== null || burnBusyMessage !== null);
  const burnCompleted = burnProgress?.stage === "completed";
  const burnFailed = burnProgress?.stage === "failed";
  const burnCancelled = burnProgress?.stage === "cancelled";
  const burnActive =
    hasBurnSession &&
    (burnBusyMessage !== null ||
      (burnProgress !== null && !["completed", "cancelled", "failed"].includes(burnProgress.stage)));

  const activeJobsCount = jobs.filter((j) => j.status === "queued" || j.status === "running").length;
  const finishedJobsCount = jobs.filter(
    (j) => j.status === "done" || j.status === "failed" || j.status === "cancelled",
  ).length;

  useEffect(() => {
    if (!burnActive && activeJobsCount === 0) return;
    const id = window.setInterval(() => setTick((t) => t + 1), 1000);
    return () => window.clearInterval(id);
  }, [burnActive, activeJobsCount]);

  if (!hasBurnSession && jobs.length === 0) return null;

  const isVirtual = burnProgress?.isVirtual ?? burnDrive?.isVirtual ?? false;
  const { preparing, percent: burnPct } = burnPhase(burnProgress);
  const primaryJob = jobs.find((j) => j.status === "running") ?? jobs.find((j) => j.status === "queued") ?? jobs[0];

  const headerPct = hasBurnSession ? burnPct : (primaryJob?.progress ?? 0);
  const headerIsActive = burnActive || activeJobsCount > 0;
  const headerCompleted =
    !headerIsActive &&
    ((hasBurnSession && burnCompleted) || (!hasBurnSession && primaryJob?.status === "done"));
  const headerFailed =
    !headerIsActive &&
    ((hasBurnSession && burnFailed) || (!hasBurnSession && primaryJob?.status === "failed"));

  const burnTitle = (() => {
    const t = burnProjectTitle || "HOLODISC";
    if (burnCompleted) return isVirtual ? `Dry-Run Done · ${t}` : `Burn Done · ${t}`;
    if (burnFailed) return `${isVirtual ? "Dry Run" : "Burn"} Failed · ${t}`;
    if (burnCancelled) return `${isVirtual ? "Dry Run" : "Burn"} Cancelled · ${t}`;
    if (burnBusyMessage || preparing) return `Preparing · ${t}`;
    return isVirtual ? `Dry-Run · ${t}` : `Burning · ${t}`;
  })();

  const eta = formatBurnEta(burnProgress);
  const rates = !isVirtual && formatDriveRates(burnProgress);
  const totalQueuedOther = (hasBurnSession ? jobs.length : Math.max(0, jobs.length - 1));
  const headerTitle = hasBurnSession ? burnTitle : (primaryJob?.title ?? "Activity Queue");
  const headerSubtitle = (() => {
    void tick;
    if (hasBurnSession) {
      if (burnCompleted && burnProgress) return formatElapsedClock(burnProgress.elapsedSecs);
      if (burnBusyMessage) return burnBusyMessage;
      if (preparing) return burnProgress?.message;
      if (burnFailed || burnCancelled) return burnProgress?.message ?? "Stopped";
      const parts = [`${burnPct}%`];
      if (eta) parts.push(eta);
      else if (burnProgress?.message) parts.push(burnProgress.message);
      if (totalQueuedOther > 0) parts.push(`+${totalQueuedOther} in queue`);
      return parts.join(" · ");
    }
    if (!primaryJob) return "";
    const parts = [primaryJob.detail];
    if (primaryJob.status === "running" && primaryJob.progress > 0) {
      parts.unshift(`${Math.round(primaryJob.progress)}%`);
    }
    if (totalQueuedOther > 0) parts.push(`+${totalQueuedOther} more`);
    return parts.join(" · ");
  })();

  const radiusMm = Math.min(coveredEndMm, burnProgress?.radiusMm ?? 24.0);
  const dashArray = 62.83; // 2 * PI * 10
  const dashOffset = dashArray * (1 - Math.max(headerIsActive ? 0.06 : 0, headerPct / 100));

  return (
    <aside
      className={`queue-drawer ${expanded ? "queue-drawer-expanded" : ""} ${headerCompleted ? "queue-drawer-ok" : ""} ${headerFailed ? "queue-drawer-err" : ""}`}
      aria-label="Activity and Burn Queue"
    >
      {/* Collapsed Header Capsule */}
      <div className="queue-drawer-header">
        <button
          type="button"
          className="queue-header-main"
          onClick={() => {
            if (hasBurnSession) onOpenBurnVisualizer();
            else setExpanded((v) => !v);
          }}
          title={hasBurnSession ? "Open Burn Visualizer" : "Toggle Activity Queue"}
        >
          <span className="queue-ring-gauge" aria-hidden="true">
            <svg width="26" height="26" viewBox="0 0 26 26">
              <circle
                cx="13"
                cy="13"
                r="10"
                fill="none"
                stroke="var(--border-strong)"
                strokeWidth="2.4"
              />
              <circle
                cx="13"
                cy="13"
                r="10"
                fill="none"
                stroke={headerCompleted ? "var(--success)" : headerFailed ? "var(--danger)" : "var(--accent)"}
                strokeWidth="2.4"
                strokeLinecap="round"
                strokeDasharray={dashArray}
                strokeDashoffset={dashOffset}
                transform="rotate(-90 13 13)"
              />
            </svg>
            <span
              className="queue-ring-icon"
              style={{
                color: headerCompleted ? "var(--success)" : headerFailed ? "var(--danger)" : "var(--accent)",
              }}
            >
              {headerCompleted ? (
                <IconCheck size={11} />
              ) : headerFailed ? (
                <IconWarning size={11} />
              ) : (
                <IconDisc size={11} />
              )}
            </span>
          </span>

          <span className="queue-header-copy">
            <span className="queue-header-title">{headerTitle}</span>
            <span className="queue-header-sub">{headerSubtitle}</span>
          </span>
        </button>

        <button
          type="button"
          className="queue-icon-btn"
          onClick={() => setExpanded((v) => !v)}
          aria-label={expanded ? "Collapse queue" : "Expand queue"}
          title={expanded ? "Collapse queue" : "Expand queue"}
        >
          {expanded ? <IconChevronUp size={11} /> : <IconChevronDown size={11} />}
        </button>

        {!headerIsActive && (
          <button
            type="button"
            className="queue-icon-btn"
            onClick={() => {
              if (hasBurnSession) onDismissBurn();
              if (finishedJobsCount > 0) onClearFinishedJobs();
            }}
            aria-label="Dismiss completed queue items"
            title="Dismiss"
          >
            <IconClose size={10} />
          </button>
        )}
      </div>

      {/* Expanded Queue Drawer Body */}
      {expanded && (
        <div className="queue-drawer-body">
          {hasBurnSession && (
            <div className="queue-burn-card">
              <div className="queue-row-top">
                <span className="queue-stage-label">
                  {burnBusyMessage ?? burnProgress?.message ?? "Preparing burn…"}
                </span>
                {eta && <span className="queue-eta">{eta}</span>}
              </div>

              <div className="progress-track">
                <div
                  className={`progress-fill ${burnCompleted ? "progress-fill-ok" : burnFailed ? "progress-fill-err" : ""}`}
                  style={{ width: `${burnPct}%` }}
                />
              </div>

              <div className="queue-meta-row">
                {!preparing && <span>
                  r {radiusMm.toFixed(1)} / {coveredEndMm.toFixed(1)} mm
                </span>}
                <span>
                  {preparing && burnProgress ? formatElapsedClock(burnProgress.elapsedSecs) : burnProgress
                    ? `${burnProgress.speedMbS.toFixed(1)} MiB/s · ${formatElapsedClock(burnProgress.elapsedSecs)}`
                    : "Starting…"}
                </span>
              </div>

              {rates && <div className="queue-meta-row">{rates}</div>}
              <div className="queue-actions-row">
                <button
                  type="button"
                  className="btn btn-primary btn-compact"
                  style={{ flex: 1 }}
                  onClick={onOpenBurnVisualizer}
                >
                  <IconSparkles size={12} />
                  <span>Open Visualizer</span>
                </button>
                {burnActive ? (
                  <button
                    type="button"
                    className="btn btn-danger btn-compact"
                    onClick={onCancelBurn}
                  >
                    Stop
                  </button>
                ) : burnCompleted && !isVirtual ? (
                  <button type="button" className="btn btn-compact" onClick={onEjectDrive}>
                    <IconEject size={12} />
                    <span>Eject</span>
                  </button>
                ) : (
                  <button type="button" className="btn btn-compact" onClick={onDismissBurn}>
                    Clear
                  </button>
                )}
              </div>
            </div>
          )}

          {jobs.length > 0 && (
            <div className="queue-jobs-section">
              <div className="queue-section-bar">
                <span>Generations &amp; Tasks ({jobs.length})</span>
                {finishedJobsCount > 0 && (
                  <button
                    type="button"
                    className="queue-clear-link"
                    onClick={onClearFinishedJobs}
                  >
                    Clear done
                  </button>
                )}
              </div>

              <div className="queue-jobs-list">
                {jobs.map((job) => (
                  <div key={job.id} className="queue-job-item">
                    <div className="queue-job-top">
                      <span className={`queue-job-dot queue-job-dot-${job.status}`} />
                      <span className="queue-job-title">{job.title}</span>
                      {job.status === "running" || job.status === "queued" ? (
                        <button
                          type="button"
                          className="queue-job-x"
                          onClick={() => onCancelJob(job.id)}
                          title="Cancel task"
                          aria-label={`Cancel ${job.title}`}
                        >
                          <IconClose size={10} />
                        </button>
                      ) : (
                        <button
                          type="button"
                          className="queue-job-x"
                          onClick={() => onDismissJob(job.id)}
                          title="Dismiss"
                          aria-label={`Dismiss ${job.title}`}
                        >
                          <IconClose size={10} />
                        </button>
                      )}
                    </div>
                    <div className="queue-job-detail">
                      <span>{job.error ? job.error : job.detail}</span>
                      {job.status === "running" && <span>{Math.round(job.progress)}%</span>}
                    </div>
                    {(job.status === "running" || job.status === "queued") && (
                      <div className="progress-track queue-job-bar">
                        <div
                          className="progress-fill"
                          style={{
                            width: `${job.status === "queued" ? 12 : Math.max(8, job.progress)}%`,
                          }}
                        />
                      </div>
                    )}
                  </div>
                ))}
              </div>
            </div>
          )}
        </div>
      )}
    </aside>
  );
}
