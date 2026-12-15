import { afterEach, expect, test, vi } from "vitest";
import { driveTest, driveTestClusters, makeDriveTest } from "@holodisc/optical/driveTest";
import { invoke } from "@tauri-apps/api/core";
import { prepareTestImage } from "./testImage";

vi.mock("@tauri-apps/api/core", () => ({ invoke: vi.fn() }));
afterEach(() => { vi.resetAllMocks(); });

test("guided batches preserve the volume descriptor, spoke boundaries and last sector", () => {
  const { generate } = driveTest("cmcmagBA5");
  const batch = makeDriveTest("cmcmagBA5");
  const header = Buffer.from(batch(0));
  expect(header.toString("ascii", 32808, 32840).trim()).toBe("HD_DRIVE_TEST");
  for (const start of [0, 49152, 65536, driveTestClusters - 16]) {
    const data = Buffer.from(batch(start));
    for (let i = 0; i < 16; i++)
      expect(data.subarray(i * 65536, (i + 1) * 65536).equals(generate(start + i))).toBe(true);
  }
  expect(() => batch(1)).toThrow();
  expect(() => batch(driveTestClusters)).toThrow();
});

test.each(["abort", "disk full"])("temporary image is released after %s without retrying a write", async reason => {
  const controller = new AbortController();
  vi.mocked(invoke).mockImplementation(async (command) => {
    if (command === "begin_calibration_image") return "/cache/test.iso";
    if (command === "write_iso_chunk_raw") {
      if (reason === "abort") controller.abort();
      else throw new Error(reason);
    }
  });
  await expect(prepareTestImage("cmcmagBA5", controller.signal, () => {})).rejects.toThrow();
  expect(vi.mocked(invoke).mock.calls.map(([cmd]) => cmd)).toEqual([
    "begin_calibration_image", "write_iso_chunk_raw", "discard_calibration_image",
  ]);
  expect(invoke).toHaveBeenLastCalledWith("discard_calibration_image", {path: "/cache/test.iso"});
});
