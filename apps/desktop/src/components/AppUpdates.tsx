import { useEffect, useLayoutEffect, useReducer, useRef, useState } from "react";
import { AppUpdates, type UpdateNotice } from "../lib/appUpdates";
import { isTauriRuntime, updateBridge } from "../tauriBridge";
import { IconDownload, IconArrowUpRight, IconFolderOpen } from "./Icons";

type Options = {
  paused: () => boolean;
  openBlocker: () => string | null;
  notify: (notice: UpdateNotice) => void;
};

export function useAppUpdates(options: Options) {
  const [, refresh] = useReducer(value => value + 1, 0);
  const current = useRef(options);
  const mounted = useRef(false);
  const [updates] = useState(() => new AppUpdates({
    native: updateBridge,
    read(key) { try { return localStorage.getItem(key); } catch { return null; } },
    write(key, value) { try { localStorage.setItem(key, value); } catch { /* Session preferences only. */ } },
    now: Date.now,
    paused: () => !mounted.current || current.current.paused(),
    openBlocker: () => current.current.openBlocker(),
    changed: () => { if (mounted.current) refresh(); },
    notify: notice => current.current.notify(notice),
  }));
  useLayoutEffect(() => { current.current = options; });
  useLayoutEffect(() => {
    mounted.current = true;
    if (isTauriRuntime() && import.meta.env.MODE !== "nightly") void updates.detect();
    return () => { mounted.current = false; };
  }, [updates]);

  const blocked = options.paused();
  const checkDaily = updates.enabled && updates.daily && !blocked;
  useEffect(() => {
    if (!checkDaily) return;
    const run = () => { if (!document.hidden) void updates.run("daily"); };
    run();
    const timer = window.setInterval(run, 60 * 60 * 1000);
    window.addEventListener("focus", run);
    return () => {
      window.clearInterval(timer);
      window.removeEventListener("focus", run);
    };
  }, [updates, checkDaily]);
  return { controller: updates, blocked, advice: updates.saved && !updates.appImage ? options.openBlocker() : null };
}

export type UpdateState = ReturnType<typeof useAppUpdates>;

const paused = "Updates are paused while HoloDisc is busy.";

export function UpdateButton({ updates: { controller: updates, blocked, advice }, onActivate }: {
  updates: UpdateState;
  onActivate: () => void;
}) {
  if (!updates.showButton) return null;
  const Icon = updates.saved ? updates.appImage ? IconFolderOpen : IconArrowUpRight : IconDownload;
  const help = blocked ? paused : advice ??
    (updates.busy || updates.saved ? updates.label : "Download HoloDisc " + updates.available!.version);
  return (
    <button
      type="button" className="sidebar-footer-btn update-button"
      title={help} aria-label={updates.label} aria-description={help === updates.label ? undefined : help}
      disabled={blocked || updates.busy || !!advice}
      onClick={() => { onActivate(); void updates.run("sidebar"); }}
    >
      {updates.phase === "downloading" ? (
        <svg width="20" height="20" viewBox="0 0 16 16" aria-hidden="true">
          <circle cx="8" cy="8" r="6" fill="none" stroke="currentColor" opacity=".22" strokeWidth="2" />
          <circle cx="8" cy="8" r="6" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round"
            transform="rotate(-90 8 8)" pathLength="100" strokeDasharray={updates.percent + " 100"} />
        </svg>
      ) : <Icon size={20} aria-hidden="true" />}
    </button>
  );
}

export function UpdateSettings({ updates: { controller: updates, blocked, advice } }: { updates: UpdateState }) {
  if (!updates.enabled) return null;
  const busy = updates.busy || blocked;
  const message = blocked ? paused : updates.busy ? updates.label : advice ?? updates.notice?.text;
  return (
    <div className="update-settings">
      <div className="update-actions">
        <button type="button" className="btn btn-compact" disabled={busy}
          title="Check GitHub for a newer release without downloading it."
          onClick={() => void updates.run("check")}>Check for Updates</button>
        {updates.available && !updates.busy && (
          <button type="button" className="btn btn-primary btn-compact"
            disabled={busy || !!advice}
            onClick={() => void updates.run("download")}>
            {updates.saved ? updates.label : "Download " + updates.available.version}
          </button>
        )}
        {updates.saved && !updates.appImage && (
          <button type="button" className="btn btn-compact" disabled={busy}
            onClick={() => void updates.run("reveal")}>{updates.revealLabel}</button>
        )}
      </div>
      {message && <div role="status" className="update-message">{message}</div>}
      <label className="checkbox-row">
        <input type="checkbox" checked={updates.daily}
          onChange={event => updates.setDaily(event.target.checked)} />
        Check for updates daily
      </label>
    </div>
  );
}
