import { expect, test } from "vitest";
import { mkdtempSync, writeFileSync, rmSync } from "node:fs";
import { join } from "node:path";
import { tmpdir } from "node:os";
import { diagnoseImage } from "./diagnose";

test("offline comparison distinguishes header changes, truncated files and payload differences", () => {
  const dir = mkdtempSync(join(tmpdir(), "holodisc-check-"));
  try {
    const image = join(dir, "export.iso"),
      copy = join(dir, "disc.iso");
    const buf = Buffer.alloc(200 * 65536);
    const pvd = 16 * 2048;
    buf[pvd] = 1;
    buf.write("CD001", pvd + 1);
    buf.writeUInt16LE(2048, pvd + 128);
    buf.writeUInt32LE(buf.length / 2048, pvd + 80);
    writeFileSync(image, buf);
    expect(() => diagnoseImage(image, image)).toThrow(/separate/);
    writeFileSync(copy, buf);
    expect(diagnoseImage(image, copy)).toMatchObject({
      comparedClusters: 160,
      firstClusterDiffers: false,
      mismatchedPayloadLBAs: [],
      opticalContrast: "not measured",
    });
    buf[pvd + 813] = 1;
    buf[buf.length - 1] = 1;
    writeFileSync(copy, buf);
    expect(diagnoseImage(image, copy)).toMatchObject({
      firstClusterDiffers: true,
      mismatchedPayloadLBAs: [199 * 32],
    });
    writeFileSync(copy, buf.subarray(0, 65536));
    expect(() => diagnoseImage(image, copy)).toThrow(/length/);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
