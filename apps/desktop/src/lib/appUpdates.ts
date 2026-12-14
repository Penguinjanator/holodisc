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
  changed: () => void;
  notify: (notice: UpdateNotice) => void;
};

export class AppUpdates {
  installation: UpdateInstallation | null = null;
  available: Pick<AvailableUpdate, "version" | "package"> | null = null;
  saved: SavedUpdate | null = null;
  phase: "idle" | "checking" | "downloading" | "opening" | "revealing" = "idle";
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
  get paused() { return this.io.paused(); }
  get openBlocker() { return this.saved && !this.appImage ? this.io.openBlocker() : null; }
  get appImage() { return this.installation?.package === "appimage"; }
  get revealLabel() {
    const pkg = this.installation?.package;
    return pkg === "msi" || pkg === "exe" ? "Show in File Explorer" : "Show in Folder";
  }
  get showButton() { return this.enabled && !!this.available; }
  get label() {
    if (this.phase === "checking") return "Checking…";
    if (this.phase === "downloading") return this.percent ? "Downloading " + this.percent + "%" : "Downloading…";
    if (this.phase === "opening") return "Verifying…";
    if (this.saved) return this.appImage ? this.revealLabel : "Open update";
    return this.available ? "Update available" : "Check for Updates";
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
    const saved = action !== "check" && this.saved;
    try {
      if (saved) {
        const reveal = action === "reveal";
        const reason = this.openBlocker;
        if (!reveal && reason) return show("info", reason);
        this.phase = reveal ? "revealing" : "opening";
        this.io.changed();
        await this.io.native.open(() => !this.paused && (reveal || !this.openBlocker), reveal);
        return;
      }
      if (action === "reveal") return;
      if (!automatic) this.notice = null;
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
      show("ok", installed.package === "appimage"
        ? "The AppImage is in Downloads. Make it executable before opening it."
        : "Saved HoloDisc " + next.version + " to Downloads.");
    } catch (error) {
      if (saved) {
        if (error === "verification_failed") {
          this.saved = null;
          show("error", "The download changed or is missing. Download it again.");
        } else {
          show("error", error === "busy" ? this.openBlocker ?? failures.busy : "Couldn’t open the update. Check your Downloads folder.");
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
      this.phase = "idle";
      this.io.changed();
    }
  }
}
