import { afterEach, beforeEach, expect, test, vi } from "vitest";
import type { BurnProgress, DiscProbe, OpticalDrive } from "../tauriBridge";
import { createDocumentFromTemplate } from "./studioEngine";
import { composeBurnField, planStudioImage } from "./studioBurn";
import { guidedTestPlan } from "./guidedTest";
import { profileKey } from "./driveProfiles";
import { blankForJob, printJob, PrintQueue, queueLimit, queuedImage, type PrintJob } from "./printQueue";

const drive: OpticalDrive = {
  id: "/dev/sr0", displayName: "Writer", vendor: "HL-DT-ST", product: "BP71N", revision: "1.03",
  isVirtual: false, virtualProfile: null,
};
const blank: DiscProbe = {
  ...drive, bdPolarity: "htl", ready: true, profile: 0x41, profileName: "BD-R SRM", detectedFormat: "bdr", discStatus: 0,
  isBlank: true, zeroSpareAreas: true, supportsStreamingWrite12: true, maxWriteSpeedKbs: null, maxWriteSpeedX: 6,
  advertisedBdSpeeds: ["x2", "x6"], capacityBlocks: 12219392, mediaId: "CMCMAG BA5", trackStartLba: 0,
  nwaValid: true, nextWritableAddress: 0, freeBlocks: 12219392, warning: null,
};
const doc = createDocumentFromTemplate("starter");
const image = planStudioImage({ doc, field: composeBurnField(doc), clusters: 56000, mediaFiles: [],
  diskMixtapeFiles: [], mediaPosition: "outer" });
const makeJob = (id: string) => printJob(id, image, drive, blank, "x4", true);
const completed = { stage: "completed", isVirtual: false } as BurnProgress;
beforeEach(() => { vi.useFakeTimers(); vi.stubGlobal("localStorage", { getItem: () => null }); });
afterEach(() => { vi.useRealTimers(); vi.unstubAllGlobals(); });

function fixture() {
  const io = {
    selected: vi.fn(() => drive),
    freeBytes: vi.fn(async () => 50 * 1024 ** 3),
    available: vi.fn(() => true),
    inspect: vi.fn(async () => ({ drive, probe: blank })),
    submit: vi.fn(async (_job: PrintJob, _probe: DiscProbe | null) => completed),
    release: vi.fn(), changed: vi.fn(),
  };
  const queue = new PrintQueue(io);
  queue.add(makeJob("first"));
  async function ticks(count: number) {
    for (let i = 0; i < count; i++) {
      vi.advanceTimersByTime(1000);
      await queue.check();
    }
  }
  return { io, queue, ticks };
}

test("jobs keep the editor's immutable checkpoint, effective speed, print settings and file metadata without fields", () => {
  const file = { path: "one", isoName: "ONE.BIN", sizeBytes: 123 };
  const job = printJob("a", { ...image, diskMixtapeFiles: [file], dvdFrame: 3 }, drive, blank, "x4", true);
  file.path = "two";
  expect(job).toMatchObject({ speed: "x2", ejectAfter: true, dvdFrame: 3, mediaPosition: "outer",
    diskMixtapeFiles: [{ path: "one" }], copying: true });
  expect(job.doc).toBe(doc);
  expect(job).not.toHaveProperty("field");
  expect(job).not.toHaveProperty("preview");
  const profile = { key: profileKey(drive, blank, "x2")!, mediaPreset: "cmcmagBA5" as const, spiralShearTrimDeg: -9 };
  const calibrated = printJob("b", image, drive, blank, "x4", false, "x2", profile);
  profile.spiralShearTrimDeg = 4;
  expect(queuedImage(calibrated)?.doc.spiralShearTrimDeg).toBe(-9);
  expect(blankForJob(calibrated, { ...blank, mediaId: "OTHER" })).toBe(false);
});

test("copies are bounded, FIFO, manual by default, and released only on removal or success", async () => {
  const { queue, io, ticks } = fixture();
  for (let i = 1; i < queueLimit; i++) expect(queue.add(makeJob(String(i)))).toBe(true);
  expect(queue.add(makeJob("overflow"))).toBe(false);
  await ticks(12);
  expect(io.inspect).not.toHaveBeenCalled();
  queue.jobs[0].token = "one";
  queue.jobs[1].token = "two";
  queue.remove("1");
  await queue.check(true);
  expect(io.submit).toHaveBeenCalledWith(expect.objectContaining({ id: "first" }), blank);
  expect(io.release.mock.calls).toEqual([["two"], ["one"]]);
  expect(queue.jobs[0].id).toBe("2");
});

test("Auto waits for a verified blank and gives every copy a full 10 seconds, then turns off", async () => {
  const { queue, io, ticks } = fixture();
  queue.add(makeJob("second"));
  queue.arm(true);
  io.inspect.mockResolvedValueOnce({ drive, probe: { ...blank, ready: false } });
  await ticks(1);
  expect(queue.countdown).toBeNull();
  await ticks(1);
  expect(queue.countdown).toBe(10);
  await ticks(9);
  expect(io.submit).not.toHaveBeenCalled();
  await ticks(1);
  expect(io.submit).toHaveBeenCalledTimes(1);
  expect(queue.jobs[0].id).toBe("second");
  await ticks(12);
  expect(queue.countdown).toBeNull();
  io.inspect.mockResolvedValueOnce({ drive, probe: { ...blank, ready: false, isBlank: false, discStatus: 2 } });
  await ticks(11);
  expect(queue.countdown).toBe(1);
  await ticks(1);
  expect(io.submit).toHaveBeenCalledTimes(2);
  expect(queue.jobs).toEqual([]);
  expect(queue.auto).toBe(false);
});

test("acknowledged ejection permits a new identical blank, with another full countdown", async () => {
  const { queue, io, ticks } = fixture();
  queue.add(makeJob("second"));
  io.submit.mockResolvedValueOnce({ ...completed, ejected: true } as BurnProgress);
  queue.arm(true);
  await ticks(12);
  expect(queue.countdown).toBe(10);
  expect(io.submit).toHaveBeenCalledOnce();
});

test.each(["cancel", "remove", "writer", "hidden"] as const)("a late final probe cannot submit after %s", async kind => {
  const { queue, io, ticks } = fixture();
  queue.arm(true);
  await ticks(10);
  vi.advanceTimersByTime(1000);
  const pending = queue.check();
  if (kind === "cancel") queue.arm(false);
  if (kind === "remove") queue.remove("first");
  if (kind === "writer") io.selected.mockReturnValue({ ...drive, id: "other" });
  if (kind === "hidden") io.available.mockReturnValue(false);
  await pending;
  expect(io.submit).not.toHaveBeenCalled();
  expect(queue.auto).toBe(false);
  expect(queue.jobs.length).toBe(kind === "remove" ? 0 : 1);
});

test("sleep, visibility loss and changed media cannot consume the grace period", async () => {
  const { queue, io, ticks } = fixture();
  queue.arm(true);
  await ticks(10);
  vi.advanceTimersByTime(60_000);
  await ticks(1);
  expect(queue.countdown).toBe(10);
  await ticks(9);
  queue.reset();
  await ticks(10);
  io.inspect.mockResolvedValueOnce({ drive, probe: { ...blank, mediaId: "Changed" } });
  await ticks(1);
  expect(queue.auto).toBe(false);
  expect(io.submit).not.toHaveBeenCalled();
});

test.each(["failed", "cancelled"] as const)("no re-entry, removal or automatic retry when %s", async stage => {
  const { queue, io, ticks } = fixture();
  io.submit.mockImplementationOnce(async () => {
    queue.add(makeJob("copy"));
    queue.remove("first");
    await queue.check(true);
    await queue.check();
    return { ...completed, stage };
  });
  queue.arm(true);
  await ticks(25);
  expect(queue.auto).toBe(false);
  expect(io.submit).toHaveBeenCalledOnce();
  expect(queue.jobs.map(job => job.id)).toEqual(["first", "copy"]);
});

test("manual virtual jobs never arm Auto or follow another drive", async () => {
  const { queue, io } = fixture();
  const virtual = { ...drive, id: "virtual://bdr", isVirtual: true };
  queue.remove("first");
  queue.add({ ...makeJob("dry"), drive: virtual });
  io.selected.mockReturnValue(virtual);
  queue.arm(true);
  expect(queue.auto).toBe(false);
  await queue.check(true);
  expect(io.submit).not.toHaveBeenCalled();
  io.inspect.mockResolvedValue({ drive: virtual, probe: blank });
  io.submit.mockResolvedValue({ ...completed, isVirtual: true });
  await queue.check(true);
  expect(queue.jobs).toHaveLength(0);
});

test("freshness and capacity fail closed for inconsistent or unverified physical media", () => {
  const job = makeJob("first");
  expect(blankForJob(job, blank)).toBe(true);
  const errors: Partial<DiscProbe>[] = [
    { bdPolarity: "lth" }, { ready: false }, { isBlank: false }, { discStatus: 1 }, { profile: 0x43 }, { revision: "1.04" },
    { detectedFormat: "dvdr" }, { zeroSpareAreas: false }, { trackStartLba: 1 }, { nwaValid: false },
    { nextWritableAddress: null }, { nextWritableAddress: 1 }, { freeBlocks: null }, { freeBlocks: job.blocks - 1 },
    { capacityBlocks: 0 }, { freeBlocks: 13000001 }, { advertisedBdSpeeds: ["x6"] },
  ];
  for (const bad of errors) expect(blankForJob(job, { ...blank, ...bad }), JSON.stringify(bad)).toBe(false);
  expect(blankForJob({ ...job, drive: { ...drive, id: "virtual://bdr" } }, blank)).toBe(false);
});

test("Add without a disc captures only this writer's calibration, then resolves the inserted medium", async () => {
  const key = profileKey(drive, blank, "x2")!;
  const other = profileKey(drive, blank, "x4")!;
  const keys = [key, other];
  const storage = {
    length: 2, key: (i: number) => keys[i],
    getItem: (key: string) => JSON.stringify({ key, visible: true, mediaPreset: "cmcmagBA5", spiralShearTrimDeg: -7 }),
  };
  vi.stubGlobal("localStorage", storage);
  try {
    const { queue, io } = fixture();
    queue.remove("first");
    const job = printJob("a", image, drive, null, "x2", true);
    expect(job.profiles?.size).toBe(1);
    queue.add(job);
    storage.getItem = () => "null";
    await queue.check(true);
    expect(io.submit.mock.calls[0][0].profile).toMatchObject({ key, spiralShearTrimDeg: -7 });
  } finally { vi.unstubAllGlobals(); }
});

test("a manual eject or a different blank releases the consumed disc, but probe failure never does", async () => {
  const { queue, io, ticks } = fixture();
  await queue.check(true);
  queue.add(makeJob("second"));
  io.inspect.mockRejectedValueOnce(new Error("Drive is busy"));
  await queue.check(true);
  queue.arm(true);
  await ticks(12);
  expect(io.submit).toHaveBeenCalledOnce();
  queue.ejected(drive.id);
  await ticks(11);
  expect(io.submit).toHaveBeenCalledTimes(2);
  queue.add({ ...makeJob("third"), profile: undefined });
  io.inspect.mockResolvedValue({ drive, probe: { ...blank, mediaId: "CMCMAG/BA5/0" } });
  queue.arm(true);
  await ticks(11);
  expect(io.submit).toHaveBeenCalledTimes(3);
});


test("wall clock corrections never shorten the countdown", async () => {
  const { queue, io, ticks } = fixture();
  queue.arm(true);
  await ticks(10);
  vi.setSystemTime(Date.now() + 900);
  vi.advanceTimersByTime(100);
  await queue.check();
  expect(queue.countdown).toBe(1);
  expect(io.submit).not.toHaveBeenCalled();
  vi.advanceTimersByTime(900);
  await queue.check();
  expect(io.submit).toHaveBeenCalledOnce();
});

test("cancel while the final probe is blocked prevents submission", async () => {
  const { queue, io, ticks } = fixture();
  queue.arm(true);
  await ticks(10);
  vi.advanceTimersByTime(1000);
  let resolve!: (value: { drive: OpticalDrive; probe: DiscProbe }) => void;
  io.inspect.mockImplementationOnce(() => new Promise(done => { resolve = done; }));
  const pending = queue.check();
  vi.advanceTimersByTime(3500);
  queue.arm(false);
  resolve({ drive, probe: blank });
  await pending;
  expect(io.submit).not.toHaveBeenCalled();
  expect(queue.auto).toBe(false);
  expect(queue.jobs[0].id).toBe("first");
});

test("losing optional metadata cannot turn a used disc into a new blank", async () => {
  const { queue, io, ticks } = fixture();
  // No calibration profile here, so only the consumed-disc guard can block a repeat.
  const second = printJob("second", image, drive, blank, "x2", true, "x2");
  queue.add(second);
  queue.arm(true);
  await ticks(11);
  const partial = { ...blank, capacityBlocks: null, mediaId: null };
  expect(blankForJob(second, partial)).toBe(true);
  io.inspect.mockResolvedValue({ drive, probe: partial });
  await ticks(12);
  expect(queue.countdown).toBeNull();
  expect(io.submit).toHaveBeenCalledOnce();
  queue.ejected(drive.id);
  await ticks(11);
  expect(io.submit).toHaveBeenCalledOnce();
  expect(queue.auto).toBe(false);
  await queue.check(true);
  expect(io.submit).toHaveBeenCalledTimes(2);
});

test("Max stays valid if the picker later merges Max and its fastest speed", () => {
  const job = printJob("a", image, drive, null, "max", false, "max");
  expect(blankForJob(job, { ...blank, advertisedBdSpeeds: ["x2", "x4", "x6"] })).toBe(true);
});

test("changing the editor format never changes a queued virtual writer", async () => {
  const { queue, io } = fixture();
  const bd = { ...drive, id: "virtual://bdr", isVirtual: true };
  const dvd = { ...drive, id: "virtual://dvdr", isVirtual: true };
  queue.remove("first");
  queue.add(printJob("dry", image, bd, null, "x2", false));
  io.selected.mockReturnValue(dvd);
  io.inspect.mockResolvedValue({ drive: bd, probe: blank });
  io.submit.mockResolvedValue({ ...completed, isVirtual: true });
  await queue.check(true);
  expect(io.inspect).toHaveBeenCalledWith(bd.id);
  expect(io.submit).toHaveBeenCalledWith(expect.objectContaining({ drive: bd }), blank);
  expect(queue.jobs).toEqual([]);
});

test.each([false, true])("1.2 second probes keep counting and require a fresh final probe (cancel=%s)", async cancel => {
  const { queue, io } = fixture();
  const starts: number[] = [];
  io.inspect.mockImplementation(async () => {
    starts.push(performance.now());
    await new Promise(resolve => setTimeout(resolve, 1200));
    return { drive, probe: blank };
  });
  queue.arm(true);
  const timer = setInterval(() => void queue.check(), 1000);
  try {
    await vi.advanceTimersByTimeAsync(2200);
    expect(queue.countdown).toBe(10);
    await vi.advanceTimersByTimeAsync(5000);
    expect(queue.countdown).toBe(6);
    await vi.advanceTimersByTimeAsync(5800);
    // The probe begun at 11s completed exactly at the deadline, too early to authorize.
    expect(starts.at(-1)).toBe(13000);
    expect(queue.countdown).toBe(1);
    expect(io.submit).not.toHaveBeenCalled();
    if (cancel) queue.arm(false);
    await vi.advanceTimersByTimeAsync(1200);
    expect(io.submit).toHaveBeenCalledTimes(cancel ? 0 : 1);
  } finally { clearInterval(timer); }
});

test("manual Print Next recovers a missed tray swap only after a fresh valid probe, even if slow", async () => {
  const { queue, io, ticks } = fixture();
  queue.jobs[0].ejectAfter = false;
  await queue.check(true);
  queue.add(makeJob("second"));
  queue.arm(true);
  await ticks(12);
  expect(queue.countdown).toBeNull();
  queue.arm(false);
  io.inspect.mockResolvedValueOnce({ drive, probe: { ...blank, nwaValid: false } });
  await queue.check(true);
  expect(io.submit).toHaveBeenCalledOnce();
  io.inspect.mockImplementationOnce(async () => {
    await new Promise(resolve => setTimeout(resolve, 3100));
    return { drive, probe: blank };
  });
  const pending = queue.check(true);
  await vi.advanceTimersByTimeAsync(3100);
  await pending;
  expect(io.submit).toHaveBeenCalledTimes(2);
});

test("Auto permits multi-second probes while the visible timer keeps ticking", async () => {
  const { queue, io } = fixture();
  io.inspect.mockImplementation(async () => {
    await new Promise(resolve => setTimeout(resolve, 2500));
    return { drive, probe: blank };
  });
  queue.arm(true);
  const timer = setInterval(() => void queue.check(), 1000);
  try {
    await vi.advanceTimersByTimeAsync(15500);
    expect(io.submit).not.toHaveBeenCalled();
    await vi.advanceTimersByTimeAsync(3000);
    expect(io.submit).toHaveBeenCalledOnce();
  } finally { clearInterval(timer); }
});

test("a system sleep during the final probe invalidates Auto before the next timer tick", async () => {
  const { queue, io, ticks } = fixture();
  queue.arm(true);
  await ticks(10);
  vi.advanceTimersByTime(1000);
  const pending = queue.check();
  vi.setSystemTime(Date.now() + 60_000);
  await pending;
  expect(io.submit).not.toHaveBeenCalled();
  expect(queue.countdown).toBeNull();
  await ticks(1);
  expect(queue.countdown).toBe(10);
});

test.each([
  { bdPolarity: null }, { bdPolarity: undefined }, { mediaId: null }, { mediaId: "VERBAT IMe" },
  { mediaId: "VERBAT IMf" }, { mediaId: "CMCMAG/BA5/unrecognized" },
] as const)("Auto pauses for uncertain BD-R media %o but supports deliberate manual printing", async patch => {
  const { queue, io, ticks } = fixture();
  queue.jobs[0] = printJob("a", image, drive, blank, "x2", true, "x2");
  io.inspect.mockResolvedValue({ drive, probe: { ...blank, ...patch } });
  queue.arm(true);
  await ticks(12);
  expect(queue.auto).toBe(false);
  expect(queue.countdown).toBeNull();
  expect(queue.status).toContain("Print Next");
  expect(io.submit).not.toHaveBeenCalled();
  await queue.check(true);
  expect(io.submit).toHaveBeenCalledOnce();
});

test("Auto pauses if calibration changes on the final probe", async () => {
  const key = profileKey(drive, blank, "x2")!;
  let trim = -5;
  vi.stubGlobal("localStorage", { getItem: () =>
    JSON.stringify({ key, visible: true, mediaPreset: "cmcmagBA5", spiralShearTrimDeg: trim }) });
  const { queue, io, ticks } = fixture();
  queue.arm(true);
  await ticks(10);
  expect(queue.countdown).toBe(1);
  trim = -9;
  await ticks(1);
  expect(queue.auto).toBe(false);
  expect(queue.status).toContain("calibration");
  expect(io.submit).not.toHaveBeenCalled();
});

test("a stale profile, empty design, or LTH disc stops Auto before the countdown", async () => {
  for (const reason of ["profile", "art", "lth"]) {
    const { queue, io, ticks } = fixture();
    if (reason === "profile") queue.jobs[0].profile = { key: "stale", mediaPreset: "cmcmagBA5", spiralShearTrimDeg: 8 };
    if (reason === "art") queue.jobs[0].hasArtwork = false;
    if (reason === "lth") io.inspect.mockResolvedValue({ drive, probe: { ...blank, ready: false, bdPolarity: "lth" } });
    queue.arm(true);
    await ticks(1);
    expect(queue.auto).toBe(false);
    expect(queue.countdown).toBeNull();
    expect(io.submit).not.toHaveBeenCalled();
  }
});

test("manual and Auto queue submissions recheck free space and keep the job on failure", async () => {
  const { queue, io, ticks } = fixture();
  queue.arm(true);
  await ticks(10);
  expect(queue.countdown).toBe(1);
  io.freeBytes.mockResolvedValueOnce(image.plan.totalBytes);
  await ticks(1);
  expect(queue.status).toContain("GiB");
  expect(queue.auto).toBe(false);
  io.freeBytes.mockRejectedValueOnce(new Error("/home/username"));
  await queue.check(true);
  expect(io.submit).not.toHaveBeenCalled();
  expect(queue.status).toContain("Could not check");
  expect(queue.status).not.toContain("username");
  expect(queue.jobs).toHaveLength(1);
});

test.each([["dvdr", 0x11], ["cdr700", 0x09]] as const)("matching %s does not require BD-R metadata", async (format, profile) => {
  const { queue, io, ticks } = fixture();
  queue.jobs[0] = { ...queue.jobs[0], format, blocks: 65536, profile: undefined };
  io.inspect.mockResolvedValue({ drive, probe: { ...blank, detectedFormat: format, profile, mediaId: null,
    bdPolarity: null, freeBlocks: 300000 } });
  queue.arm(true);
  await ticks(11);
  expect(io.submit).toHaveBeenCalledOnce();
  expect(io.freeBytes).not.toHaveBeenCalled();
});

test("guided tests require a matched blank and a supported fixed speed before preparing any image", () => {
  expect(guidedTestPlan(drive, blank, "x2")).toEqual({
    key: profileKey(drive, blank, "x2"), stock: "cmcmagBA5", clusters: 131072,
  });
  expect(guidedTestPlan(drive, { ...blank, mediaId: "VERBAT IMf" }, "x6")?.stock).toBe("verbatimHTL");
  for (const change of [
    { mediaId: "VERBAT IMe" }, { mediaId: "" }, { revision: "unexpected" }, { isBlank: false },
    { freeBlocks: 131072 * 32 - 1 }, { bdPolarity: "lth" as const }, { warning: "Drive busy" },
  ]) expect(guidedTestPlan(drive, { ...blank, ...change }, "x2")).toBeNull();
  expect(guidedTestPlan(drive, blank, "max")).toBeNull();
  expect(guidedTestPlan(drive, blank, "x4")).toBeNull();
});
