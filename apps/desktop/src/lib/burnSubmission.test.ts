import { afterEach, expect, test, vi } from "vitest";
import { burnHologramStream, burnIsoFile, listDrives, probeDrive, cancelBurn, type HologramStreamSpec } from "../tauriBridge";
import type { BurnProgress, DiscProbe } from "../tauriBridge";

const { invoke, listen, unlisten } = vi.hoisted(() => ({ invoke: vi.fn(), listen: vi.fn(), unlisten: vi.fn() }));
vi.mock("@tauri-apps/api/event", () => ({ listen }));
vi.mock("@tauri-apps/api/core", () => ({ invoke }));

afterEach(() => {
  vi.resetAllMocks();
  vi.unstubAllGlobals();
});

test.each(["iso", "stream"])("a cancel during %s listener setup never submits a burn", async (kind) => {
  vi.stubGlobal("window", { __TAURI_INTERNALS__: {} });
  const controller = new AbortController();
  listen.mockImplementation(async () => { controller.abort(); return unlisten; });
  const submission = kind === "iso"
    ? burnIsoFile("E:", "test.iso", "x2", true, vi.fn(), false, "bdr", "cmcmagBA5", null, controller.signal)
    : burnHologramStream("E:", {} as HologramStreamSpec, "x2", true, vi.fn(), undefined, controller.signal);
  await expect(submission).rejects.toMatchObject({ name: "AbortError" });
  expect(invoke).not.toHaveBeenCalled();
  expect(unlisten).toHaveBeenCalledTimes(1);
});

test("a native refusal releases the listener and never replays the write", async () => {
  listen.mockResolvedValue(unlisten);
  invoke.mockRejectedValue(new Error("Drive is busy"));
  await expect(burnIsoFile("E:", "test.iso", "x2", true, vi.fn())).rejects.toThrow("Drive is busy");
  expect(invoke).toHaveBeenCalledTimes(1);
  expect(unlisten).toHaveBeenCalledTimes(1);
});

test.each(["iso", "stream"])("%s shows what the virtual job tested in the live sheet and in the final toast", async (kind) => {
  vi.stubGlobal("window", { __TAURI_INTERNALS__: {} });
  let send!: (event: { payload: BurnProgress }) => void;
  listen.mockImplementation(async (_, callback) => { send = callback; return unlisten; });
  const progress = vi.fn();
  const completed = { stage: "completed", message: "Burn completed successfully.", bytesWritten: 65536 } as BurnProgress;
  invoke.mockImplementation(async () => {
    send({ payload: { ...completed, stage: "writing", message: "Writing optical hologram spiral..." } });
    send({ payload: { ...completed, stage: "ejecting", message: "Ejecting finished disc..." } });
    send({ payload: completed });
    return completed;
  });
  const result = kind === "iso"
    ? await burnIsoFile("virtual://dvdr", "test.iso", "x2", true, progress)
    : await burnHologramStream("virtual://bdr", {} as HologramStreamSpec, "x2", true, progress);
  expect(progress.mock.calls.map(([p]) => p.message)).toEqual([
    "Simulating the disc write…", "Finishing the dry run…", "Dry run complete. No disc was written.",
  ]);
  expect(result).toEqual({ ...completed, isVirtual: true, message: "Dry run complete. No disc was written." });
  expect(progress).toHaveBeenLastCalledWith(result);
  expect(unlisten).toHaveBeenCalledOnce();
});

test("dry runs retain failure details and distinguish cancellation from completion", async () => {
  listen.mockResolvedValue(unlisten);
  invoke.mockResolvedValueOnce({ stage: "failed", message: "Fixture failed" })
    .mockResolvedValueOnce({ stage: "cancelled", message: "Burn cancelled; drive cache flushed." });
  const run = () => burnIsoFile("virtual://cdr700", "test.iso", "x2", false, vi.fn());
  expect(await run()).toMatchObject({ isVirtual: true, stage: "failed", message: "Fixture failed" });
  expect(await run()).toMatchObject({ isVirtual: true, stage: "cancelled", message: "Dry run cancelled. No disc was written." });
});

test("a real drive keeps the ejection warning and speed even when the selected drive changes", async () => {
  const result = { stage: "completed", message: "Burn completed successfully, but the disc did not eject: busy", speedMbS: 8.4 };
  listen.mockImplementation(async (_, callback) => { callback({ payload: result }); return unlisten; });
  invoke.mockResolvedValue(result);
  const progress = vi.fn();
  const received = await burnIsoFile("/dev/sr0", "test.iso", "x2", true, progress);
  expect(received).toEqual({ ...result, isVirtual: false });
  expect(progress).toHaveBeenCalledWith(received);
});

test.each(["iso", "stream"])("%s passes the selected disc even without a calibration", async (kind) => {
  vi.stubGlobal("window", { __TAURI_INTERNALS__: {} });
  listen.mockResolvedValue(unlisten);
  invoke.mockResolvedValue({ stage: "completed" });
  const selectedDisc = { product: "Writer", revision: "1.03", profile: 0x41, freeBlocks: 12219392 } as DiscProbe;
  if (kind === "iso") {
    await burnIsoFile("E:", "test.iso", "x2", true, vi.fn(), false, "bdr", "cmcmagBA5", null, undefined, selectedDisc);
  } else {
    await burnHologramStream("E:", {} as HologramStreamSpec, "x2", true, vi.fn(), undefined, undefined, selectedDisc);
  }
  expect(invoke).toHaveBeenCalledWith(kind === "iso" ? "burn_iso_file" : "burn_hologram_stream",
    expect.objectContaining({ driveId: "E:", expectedDrive: undefined, selectedDisc }));
  expect(unlisten).toHaveBeenCalledTimes(1);
});

test("sheet refresh waits for a pending queue probe and cancellation does not", async () => {
  vi.stubGlobal("window", { __TAURI_INTERNALS__: {} });
  let finish!: () => void;
  const blocked = new Promise<void>(resolve => { finish = resolve; });
  invoke.mockImplementation(async (cmd: string) => {
    if (cmd === "probe_drive") return blocked;
    if (cmd === "list_drives") return [{ id: "E:" }];
  });
  const pending = probeDrive("E:");
  const refresh = listDrives();
  await vi.waitFor(() => expect(invoke).toHaveBeenCalledOnce());
  await cancelBurn();
  expect(invoke.mock.calls.map(([cmd]) => cmd)).toEqual(["probe_drive", "cancel_burn"]);
  finish();
  await pending;
  expect(await refresh).toEqual([{ id: "E:" }]);
});
