import { describe, expect, it, vi } from "vitest";
import { AppUpdates, dailyUpdatePreference, type UpdateIO } from "./appUpdates";
import type { AvailableUpdate, UpdateInstallation } from "../tauriBridge";

const day = 86_400_000;
function setup(pkg: UpdateInstallation["package"] = "msi", daily = true) {
  const values = new Map<string, string>(daily ? [] : [[dailyUpdatePreference, "false"]]);
  const release: AvailableUpdate = { version: "2.2.3", package: pkg ?? "msi", fileName: "installer", size: 10 };
  const saved = { fileName: "installer", path: "/Downloads/installer" };
  const native = {
    installation: vi.fn(async () => ({ version: "2.2.2", package: pkg })),
    check: vi.fn(async (): Promise<AvailableUpdate | null> => release),
    download: vi.fn(async (_: string, progress: (value: number) => void) => {
      progress(42);
      return saved;
    }),
    open: vi.fn(async (allowed: () => boolean, _revealOnly: boolean) => {
      if (!allowed()) throw "busy";
    }),
  };
  const state = { now: day * 90, paused: false, dirty: false, blocker: null as string | null };
  const notify = vi.fn();
  const io: UpdateIO = {
    native, changed: vi.fn(), notify, now: () => state.now, paused: () => state.paused,
    dirty: () => state.dirty, saveCopy: vi.fn(async () => { state.dirty = false; }),
    openBlocker: () => state.blocker, read: key => values.get(key) ?? null,
    write: (key, value) => { values.set(key, value); },
  };
  return { updates: new AppUpdates(io), io, native, state, release, saved, notify, values };
}

describe("Stable release updates", () => {
  it("only checks supported desktop installs and keeps current builds quiet", async () => {
    const { updates, native, notify } = setup();
    native.check.mockResolvedValue(null);
    await updates.detect();
    expect(updates.showButton).toBe(false);
    expect(native.check).not.toHaveBeenCalled();
    await updates.run("daily");
    expect(notify).not.toHaveBeenCalled();
    expect(updates.showButton).toBe(false);
    await updates.run("check");
    expect(updates.notice?.text).toBe("HoloDisc is up to date.");
    expect(native.download).not.toHaveBeenCalled();
    const unknown = setup(null);
    await unknown.updates.detect();
    await unknown.updates.run("check");
    expect(unknown.native.check).not.toHaveBeenCalled();
  });

  it("respects the daily preference, local clock, restarts and pending opt-outs", async () => {
    const { updates, native, state, io } = setup("exe", false);
    await updates.detect();
    await updates.run("daily");
    expect(native.check).not.toHaveBeenCalled();
    updates.setDaily(true);
    const started = updates.run("daily");
    updates.setDaily(false);
    await started;
    expect(updates.showButton).toBe(false);
    const next = new AppUpdates(io);
    expect(next.daily).toBe(false);
    await next.detect();
    next.setDaily(true);
    await next.run("daily");
    expect(native.check).toHaveBeenCalledOnce();
    state.now += day;
    await next.run("daily");
    expect(native.check).toHaveBeenCalledTimes(2);
    expect(next.showButton).toBe(true);
    expect(next.label).toBe("Update to 2.2.3 and restart");
    expect(native.download).not.toHaveBeenCalled();
  });

  it.each(["msi", "exe", "deb", "rpm", "appimage"] as const)("downloads and hands off %s once from a single click", async pkg => {
    const { updates, native, release, saved, io } = setup(pkg);
    await updates.detect();
    await updates.run("daily");
    const states: string[] = [];
    vi.mocked(io.changed).mockImplementation(() => { states.push(updates.label); });
    await Promise.all([updates.run("sidebar"), updates.run("sidebar")]);
    expect(native.download).toHaveBeenCalledExactlyOnceWith(release.version, expect.any(Function));
    expect(states).toContain("Downloading 42%");
    expect(updates.saved).toEqual(saved);
    expect(updates.restarting).toBe(true);
    await updates.run("sidebar");
    expect(native.open).toHaveBeenCalledExactlyOnceWith(expect.any(Function), false);
  });

  it("defers while Auto is on and rechecks after an asynchronous response", async () => {
    const { updates, state, native } = setup();
    await updates.detect();
    state.paused = true;
    await updates.run("daily");
    expect(native.check).not.toHaveBeenCalled();
    state.paused = false;
    const pending = updates.run("sidebar");
    state.paused = true;
    await pending;
    expect(native.download).not.toHaveBeenCalled();
    state.paused = false;
    await updates.run("check");
    expect(native.download).not.toHaveBeenCalled();
    native.download.mockImplementationOnce(async () => {
      state.blocker = "Finish the print queue.";
      return { fileName: "installer", path: "/Downloads/installer" };
    });
    await updates.run("download");
    await updates.run("sidebar");
    expect(native.open).not.toHaveBeenCalled();
    expect(updates.notice?.text).toBe(state.blocker);
    await updates.run("reveal");
    expect(native.open).toHaveBeenCalledExactlyOnceWith(expect.any(Function), true);
  });

  it("never exposes a transport error or offers a mismatched or stale installer", async () => {
    const { updates, native, release, notify } = setup("deb");
    await updates.detect();
    native.check.mockRejectedValueOnce(new Error("/Users/private"));
    await updates.run("daily");
    expect(notify).not.toHaveBeenCalled();
    expect(updates.notice).toBeNull();
    native.check.mockResolvedValueOnce({ ...release, package: "rpm" });
    await updates.run("check");
    expect(updates.notice?.kind).toBe("error");
    expect(updates.showButton).toBe(false);
    await updates.run("check");
    native.download.mockRejectedValueOnce("update_changed");
    await updates.run("sidebar");
    expect(updates.showButton).toBe(false);
    expect(updates.notice?.text).toBe("The latest release changed. Check again.");
    expect(updates.saved).toBeNull();
  });

  it("recovers safely from corrupt downloads, replacements and unavailable file managers", async () => {
    const { updates, native } = setup();
    await updates.detect();
    native.download.mockRejectedValueOnce("verification_failed");
    await updates.run("sidebar");
    expect(updates.saved).toBeNull();
    expect(updates.notice?.kind).toBe("error");
    native.open.mockRejectedValueOnce("verification_failed");
    await updates.run("sidebar");
    expect(updates.saved).toBeNull();
    expect(updates.showButton).toBe(true);
    native.open.mockRejectedValueOnce("unsupported");
    await updates.run("sidebar");
    expect(updates.enabled).toBe(true);
    expect(updates.saved).not.toBeNull();
    native.open.mockRejectedValueOnce("missing");
    await updates.run("reveal");
    expect(updates.notice?.kind).toBe("error");
    expect(updates.busy).toBe(false);
  });

  it("restores a pending release across restarts without making a second daily request", async () => {
    const { updates, native, io, values } = setup();
    await updates.detect();
    await updates.run("daily");
    const reopened = new AppUpdates(io);
    await reopened.detect();
    await reopened.run("daily");
    expect(reopened.showButton).toBe(true);
    expect(native.check).toHaveBeenCalledOnce();
    await reopened.run("sidebar");
    expect(native.download).toHaveBeenCalledWith("2.2.3", expect.any(Function));
    expect(reopened.restarting).toBe(true);
    for (const bad of ["2.2.1", "2.2.2", "2.2.4-beta", "https://example.org"]) {
      values.set("holodisc.updates.pending.2.2.2.msi", bad);
      const fresh = new AppUpdates(io);
      await fresh.detect();
      expect(fresh.showButton).toBe(false);
    }
  });

  it("declines the final handoff when a print or edit started during verification", async () => {
    const { updates, native, state } = setup();
    await updates.detect();
    native.open.mockImplementationOnce(async allowed => {
      state.blocker = "Finish the print queue.";
      expect(allowed()).toBe(false);
      throw "busy";
    });
    await updates.run("sidebar");
    expect(updates.notice?.text).toBe(state.blocker);
  });

  it("saves edits before installation and leaves the project open if saving fails", async () => {
    const { updates, native, state, io } = setup("appimage");
    state.dirty = true;
    await updates.detect();
    await updates.run("check");
    expect(io.saveCopy).not.toHaveBeenCalled();
    vi.mocked(io.saveCopy).mockRejectedValueOnce(new Error("/private/project"));
    await updates.run("download");
    expect(native.open).not.toHaveBeenCalled();
    expect(updates.notice?.text).toBe("Couldn’t save your project. Save it before updating.");
    expect(updates.busy).toBe(false);
    await updates.run("sidebar");
    expect(io.saveCopy).toHaveBeenCalledTimes(2);
    expect(native.download).toHaveBeenCalledOnce();
    expect(native.open).toHaveBeenCalledExactlyOnceWith(expect.any(Function), false);
    expect(updates.restarting).toBe(true);
  });

  it("does not discard a newer edit while saving or verifying the update", async () => {
    const { updates, native, state, io } = setup("appimage");
    await updates.detect();
    state.dirty = true;
    vi.mocked(io.saveCopy).mockImplementationOnce(async () => { /* New edit remains dirty. */ });
    await updates.run("sidebar");
    expect(native.open).not.toHaveBeenCalled();
    native.open.mockImplementationOnce(async approve => {
      state.dirty = true;
      expect(approve()).toBe(false);
      throw "busy";
    });
    await updates.run("sidebar");
    expect(updates.busy).toBe(false);
    expect(updates.notice?.text).toBe("Your project changed. Try the update again.");
  });

  it("unlocks the editor when launching the helper fails after approval", async () => {
    const { updates, native } = setup("rpm");
    await updates.detect();
    native.open.mockImplementationOnce(async approve => {
      expect(approve()).toBe(true);
      expect(updates.restarting).toBe(true);
      throw "unsupported";
    });
    await updates.run("sidebar");
    expect(updates.busy).toBe(false);
    expect(updates.notice?.kind).toBe("error");
    expect(native.open.mock.calls[0][0]()).toBe(false);
    expect(updates.restarting).toBe(false);
    await updates.run("reveal");
    expect(native.open).toHaveBeenLastCalledWith(expect.any(Function), true);
  });
});
