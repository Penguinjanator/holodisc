import { afterEach, expect, test, vi } from "vitest";
import type { BurnProgress, DiscProbe, OpticalDrive } from "../tauriBridge";
import { readHistory, saveHistory, guidance, recordBurn } from "./burnHistory";
import { sameDisc, stagingBytes, storageIssue } from "./burnPreflight";

const drive: OpticalDrive = { id: "/dev/sr0", displayName: "secret", vendor: "LG", revision: "1.03",
  product: "BP71N", isVirtual: false, virtualProfile: null };
const probe = { mediaId: "CMCMAG BA5", profile: 0x41, profileName: "BD-R SRM", bdPolarity: "htl" } as DiscProbe;
const progress: BurnProgress = { stage: "completed", isVirtual: false, bytesWritten: 1000, totalBytes: 1000,
  elapsedSecs: 5, speedMbS: 8.5, message: "/home/secret/project", clustersWritten: 1, totalClusters: 1,
  usedWrite10Fallback: false, radiusMm: 58 };
const settings = { format: "bdr", mediaPreset: "cmcmagBA5", spiralShearTrimDeg: -10, title: "secret" } as const;

afterEach(() => vi.unstubAllGlobals());

test("only temporary image paths require storage with a 1 GiB reserve", () => {
  const required = 5 * 1024 ** 3;
  expect(stagingBytes("bdr", false, false, 4 * 1024 ** 3)).toBe(required);
  expect(stagingBytes("bdr", true, false, 123)).toBe(0);
  expect(stagingBytes("dvdr", false, false, 123)).toBe(0);
  expect(stagingBytes("cdr700", true, true, 123)).toBe(123 + 1024 ** 3);
  expect(storageIssue(required, required)).toBeNull();
  expect(storageIssue(required, required - 1)).toContain("Free up");
  expect(storageIssue(required, null)).toContain("Could not check");
  expect(storageIssue(0, null)).toBeNull();
  for (const changed of [{ mediaId: null }, { bdPolarity: null }, { profile: 0x40 }, { freeBlocks: 123 }])
    expect(sameDisc(probe, { ...probe, ...changed })).toBe(false);
});

test("persistent history retains 50 independent physical results without storing names or paths", () => {
  let value: string | null = null;
  vi.stubGlobal("localStorage", { getItem: () => value, setItem: (_: string, v: string) => value = v,
    removeItem: () => value = null });
  vi.stubGlobal("window", new EventTarget());
  recordBurn(progress, { ...drive, isVirtual: true }, null, "linux", "x2", settings);
  recordBurn({ ...progress, isVirtual: true }, drive, null, "linux", "x2", settings);
  expect(readHistory()).toHaveLength(0);
  for (let n = 0; n < 51; n++) recordBurn(progress, drive, probe, "linux", "x2", settings);
  const failed = recordBurn({ ...progress, stage: "failed", failedAt: "finalizing", message: "SCSI sense 5/72/03 /home/secret" },
    drive, probe, "windows", "x2", settings);
  const saved = readHistory();
  expect(saved).toHaveLength(50);
  expect(saved[0].id).toBe(failed.historyId);
  expect(saved[0].completed).toBe(false);
  expect(saved[0].report).toContain("5/72/03");
  expect(saved[1].report).toContain("Trim -10°");
  expect(value).not.toContain("secret");
  expect(value).not.toContain("/dev/");
  saved[1].outcome = "Curved lines";
  expect(saveHistory(saved)).toBe(true);
  expect(readHistory()[1].outcome).toBe("Curved lines");
  expect(readHistory()[0].outcome).toBeUndefined();
  expect(guidance("dvdr", "Curved lines")).toContain("BD-R only");
  expect(guidance("bdr", "Ghosting")).toContain("depth");
  expect(guidance("bdr", "No image")).toContain("LED");
  expect(saveHistory([])).toBe(true);
  expect(readHistory()).toHaveLength(0);
});

test("storage errors never turn a completed write into a failed burn", () => {
  vi.stubGlobal("localStorage", { setItem: () => { throw new Error("Quota exceeded"); } });
  const result = recordBurn(progress, drive, probe, "linux", "x2", settings);
  expect(result).toMatchObject({ stage: "completed", historyId: null });
  expect(result.unsavedReport).toContain("CMCMAG BA5");
  expect(result.unsavedReport).toContain("Trim -10°");
  expect(result.unsavedReport).not.toContain("secret");
});
