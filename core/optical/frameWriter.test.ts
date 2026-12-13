import { test, expect } from "vitest";
import { FrameWriter } from "./frameWriter";
import { scramblerKeystreamBitwise, sectorKeystream } from "./channel";
import { generateIsoClustersAsync } from "./isoWriter";
import { FIRST_LAYER0_PSN } from "./params";

test("word writer equals the scalar interleave for every payload byte, including EDC gaps", () => {
  const palette = { bright: [17, 7, 147], dark: [119, 157, 231, 121, 222] };
  const writer = new FrameWriter(palette);
  const control = new FrameWriter();
  for (let frame = 0; frame < 432; frame++) {
    writer.frames[frame] = frame % 11 < 3 ? 255 : 0;
    control.frames[frame] = frame * 31;
  }
  const out = new Uint8Array(65536);
  const expected = new Uint8Array(out.length);
  for (const psn of [FIRST_LAYER0_PSN, FIRST_LAYER0_PSN + 32767 * 32, FIRST_LAYER0_PSN + 32768 * 32]) {
    const key = scramblerKeystreamBitwise(psn, 2048);
    for (const mode of [writer, control]) {
      mode.write(out, psn);
      for (let i = 0; i < expected.length; i++) {
        const serial = Math.floor(i / 2048) * 2052 + (i % 2048);
        const row = serial % 216;
        const col = Math.floor(serial / 216);
        const frame = row * 2 + (col & 1);
        const x = ((col >> 1) + 152 - ((3 * row) % 152)) % 152;
        const bytes = writer.frames[frame] ? palette.bright : palette.dark;
        expected[i] = key[i % 2048] ^ (mode === writer ? bytes[x % bytes.length] : control.frames[frame]);
      }
      expect(Buffer.from(out).equals(expected)).toBe(true);
    }
  }
});

test("rotating the one-key cache cannot change earlier masks or retained output", async () => {
  const psn = FIRST_LAYER0_PSN;
  const first = sectorKeystream(psn);
  for (let i = 1; i < 128; i++) sectorKeystream(psn + i * 32);
  expect(first).toEqual(scramblerKeystreamBitwise(psn, 2052));
  first.fill(0);
  expect(sectorKeystream(psn)).toEqual(scramblerKeystreamBitwise(psn, 2052));
  const options = { mode: "calibration", contrastRings: true, clusters: 10, createdAt: new Date(0) } as const;
  const owned = [];
  for await (const chunk of generateIsoClustersAsync(options)) owned.push(chunk.bytes);
  expect(new Set(owned).size).toBe(options.clusters);
  const scratch = new Uint8Array(65536);
  for await (const chunk of generateIsoClustersAsync(options, scratch)) {
    if (chunk.clusterIndex > 0) expect(chunk.bytes).toBe(scratch);
    expect(Buffer.from(chunk.bytes).equals(owned[chunk.clusterIndex])).toBe(true);
  }
});
