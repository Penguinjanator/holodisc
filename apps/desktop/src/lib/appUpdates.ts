import type { AvailableUpdate, SavedUpdate, UpdateInstallation, updateBridge } from "../tauriBridge";

export const dailyUpdatePreference = "holodisc.updates.daily";
const day = 86_400_000;
const failures: Record<string, string> = {
  busy: "Updates are paused while HoloDisc is busy.",
  check_failed: "Couldn’t check for updates. Try again later.",
  update_changed: "The latest release changed. Check again.",
  download_failed: "The download failed. Try again.",
  verification_failed: "The download did not match the release. Try again.",
  save_failed: "Couldn’t save the file to Downloads.",
};

export type UpdateAction = "daily" | "check" | "sidebar" | "download" | "reveal";
export type UpdateNotice = { kind: "ok" | "info" | "error"; text: string };
export type UpdateIO = {
  native: typeof updateBridge;
  read: (key: string) => string | null;
  write: (key: string, value: string) => void;
  now: () => number;
  paused: () => boolean;
  openBlocker: () => string | null;
  dirty: () => boolean;
  saveCopy: () => Promise<void>;
  changed: () => void;
  notify: (notice: UpdateNotice) => void;
};

export class AppUpdates {
  installation: UpdateInstallation | null = null;
  available: Pick<AvailableUpdate, "version" | "package"> | null = null;
  saved: SavedUpdate | null = null;
  phase: "idle" | "checking" | "downloading" | "preparing" | "restarting" | "revealing" = "idle";
  percent = 0;
  notice: UpdateNotice | null = null;
  daily: boolean;
  private preferenceRevision = 0;
  private lastCheck = 0;

  constructor(private readonly io: UpdateIO) {
    this.daily = io.read(dailyUpdatePreference) !== "false";
  }

  get enabled() { return !!this.installation?.package; }
  get busy() { return this.phase !== "idle"; }
  get restarting() { return this.phase === "restarting"; }
  private get handingOff() { return this.phase === "preparing" || this.restarting || this.phase === "revealing"; }
  get paused() { return this.io.paused(); }
  get installBlocker() {
    return this.io.openBlocker() ?? (this.io.dirty() ? "Your project changed. Try the update again." : null);
  }
  get revealLabel() {
    const pkg = this.installation?.package;
    return pkg === "msi" || pkg === "exe" ? "Show in File Explorer" : "Show in Folder";
  }
  get showButton() { return this.enabled && !!this.available; }
  get label() {
    if (this.phase === "checking") return "Checking…";
    if (this.phase === "downloading") return this.percent ? "Downloading " + this.percent + "%" : "Downloading…";
    if (this.phase === "preparing") return "Preparing update…";
    if (this.phase === "restarting") return "Installing and restarting…";
    if (this.phase === "revealing") return this.revealLabel;
    return this.available ? "Update to " + this.available.version + " and restart" : "Check for Updates";
  }

  async detect() {
    // This local read never initiates a network request. A reminder can
    // restore the pill, but only the native backend can select a download.
    const installation = await this.io.native.installation().catch(() => null);
    if (!installation?.package || this.installation) return;
    this.installation = installation;
    const pending = this.io.read(this.reminderKey);
    if (pending && /^(?:0|[1-9]\d{0,8})(?:\.(?:0|[1-9]\d{0,8})){2}$/.test(pending)) {
      const current = installation.version.split(".").map(Number);
      const candidate = pending.split(".").map(Number);
      const index = candidate.findIndex((part, i) => part !== current[i]);
      if (index >= 0 && candidate[index] > current[index]) {
        this.available = { version: pending, package: installation.package };
      }
    }
    this.io.changed();
  }

  private get reminderKey() {
    return "holodisc.updates.pending." + this.installation?.version + "." + this.installation?.package;
  }

  setDaily(value: boolean) {
    this.daily = value;
    this.preferenceRevision++;
    this.io.write(dailyUpdatePreference, String(value));
    this.io.changed();
  }

  private async install(show: (kind: UpdateNotice["kind"], text: string) => void) {
    if (this.paused) return;
    const reason = this.io.openBlocker();
    if (reason) return show("info", reason);
    this.phase = "preparing";
    this.io.changed();
    if (this.io.dirty()) {
      try {
        await this.io.saveCopy();
      } catch {
        return show("error", "Couldn’t save your project. Save it before updating.");
      }
    }
    if (this.paused) return;
    const blocker = this.installBlocker;
    if (blocker) return show("info", blocker);
    let pending = true;
    try {
      await this.io.native.open(() => {
        // A delayed IPC response from a failed attempt must not lock the editor.
        if (!pending || this.paused || this.installBlocker) return false;
        this.phase = "restarting";
        this.io.changed();
        return true;
      }, false);
    } finally {
      pending = false;
    }
  }

  async run(action: UpdateAction) {
    const installed = this.installation;
    if (!installed?.package || this.busy || this.paused) return;
    const automatic = action === "daily";
    const revision = this.preferenceRevision;
    const now = this.io.now();
    const key = "holodisc.updates.last." + installed.version;
    if (automatic) {
      const last = this.lastCheck || Number(this.io.read(key));
      if (!this.daily || this.saved || (last > 0 && last <= now && now - last < day)) return;
    }
    const show = (kind: UpdateNotice["kind"], text: string) => {
      if (automatic || this.paused) return;
      this.notice = { kind, text };
      if (action === "sidebar") this.io.notify(this.notice);
    };
    if (!automatic) this.notice = null;
    try {
      if (action === "reveal") {
        if (!this.saved) return;
        this.phase = "revealing";
        this.io.changed();
        await this.io.native.open(() => !this.paused, true);
        return;
      }
      if (!automatic && action !== "check") {
        const reason = this.io.openBlocker();
        if (reason) return show("info", reason);
        if (this.saved) return await this.install(show);
      }
      let next = this.available;
      if (!next || automatic || action === "check") {
        this.phase = "checking";
        this.io.changed();
        this.lastCheck = now;
        this.io.write(key, String(now));
        next = await this.io.native.check();
        if (this.paused || (automatic && revision !== this.preferenceRevision)) return;
        if (next && next.package !== installed.package) throw "check_failed";
        if (next?.version !== this.available?.version) this.saved = null;
        this.available = next;
        this.io.write(this.reminderKey, next?.version ?? "");
        if (!next) return show("ok", "HoloDisc is up to date.");
        if (this.saved) return show("ok", "Saved HoloDisc " + next.version + " to Downloads.");
        if (automatic || action === "check") return show("info", "HoloDisc " + next.version + " is available.");
      }
      // Never pass a renderer-chosen URL or file name. The backend rechecks the
      // newest release, the installed package, and drive state before saving.
      if (this.paused) return;
      this.phase = "downloading";
      this.percent = 0;
      this.io.changed();
      this.saved = await this.io.native.download(next.version, value => {
        if (this.phase !== "downloading" || !Number.isInteger(value) || value <= this.percent || value > 100) return;
        this.percent = value;
        this.io.changed();
      });
      await this.install(show);
    } catch (error) {
      if (this.handingOff) {
        const reveal = this.phase === "revealing";
        this.phase = "idle";
        if (error === "verification_failed") {
          this.saved = null;
          show("error", "The download changed or is missing. Download it again.");
        } else {
          show("error", error === "busy" ? this.installBlocker ?? failures.busy
            : reveal ? "Couldn’t open the folder. Check Downloads."
            : "Couldn’t start the update. Check your Downloads folder.");
        }
      } else {
        const code = String(error);
        if (code === "unsupported") this.installation = null;
        if (code === "update_changed") {
          this.available = null;
          this.io.write(this.reminderKey, "");
          this.lastCheck = 0;
          this.io.write(key, "");
        }
        show("error", Object.hasOwn(failures, code) ? failures[code]
          : this.phase === "checking" ? failures.check_failed : failures.download_failed);
      }
    } finally {
      if (!this.restarting) this.phase = "idle";
      this.io.changed();
    }
  }
}
