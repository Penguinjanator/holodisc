import { test, expect } from "vitest";
import { analyzeDrivePhoto } from "./photo";
import { bdGeometry } from "./bdStock";

// Reference mask measured in radians. Keep the fixture independent of the
// CLI and its module layout so it also runs in the standalone optical core.
const trims = [-12, -6, -3, 0, 6] as const;
function isSpoke(angle: number, group: number) {
  const relative = angle - (group * 2 * Math.PI) / 5;
  const delta = relative - 2 * Math.PI * Math.round(relative / (2 * Math.PI));
  for (let bar = 0; bar <= group; bar++)
    if (Math.abs(delta - (bar - group / 2) * 0.075) < 0.013875) return true;
  return false;
}

// Render the writer's angular masks through the physical spiral of a
// different drive. Vary contrast, gradients, orientation and camera noise.
function photograph(
  trim: number,
  {
    size = 800,
    phase = 1.174,
    direction = 1,
    signal = 125,
    offset = 0,
    missing = -1,
    straight = false,
    blur = false,
  } = {},
) {
  const pixels = new Uint8Array(size ** 2);
  const physical = bdGeometry("cmcmagBA5", trim);
  const nominal = trims.map((t) => bdGeometry("cmcmagBA5", t));
  let seed = 41;
  const noise = () => {
    seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0;
    return (seed / 2 ** 32 - 0.5) * 14;
  };
  for (let i = 0; i < pixels.length; i++) {
    const x = (((i % size) - (size - 1) / 2 - offset) * 120) / size;
    const y = ((Math.floor(i / size) - (size - 1) / 2 + offset / 2) * 120) / size;
    const r = Math.hypot(x, y);
    let value = (signal < 0 ? 190 : 50) + x * 0.37 + y * 0.25 + noise();
    if (r > 30.4 && r < 39.14) {
      const arc = physical.arcLengthAtRadius(r);
      const angle = direction * (Math.atan2(y, x) - phase);
      const theta = physical.locateArc(arc).thetaRad;
      const lit = nominal.some((g, j) => {
        if (j === missing) return false;
        const drift = straight ? 0 : g.locateArc(arc).thetaRad - theta;
        return isSpoke(angle - drift, j);
      });
      if (lit) value += signal * (1 + x / 180);
    }
    pixels[i] = Math.max(0, Math.min(255, value));
  }
  if (blur) {
    // A mild 3 × 3 lens blur before sampling a compressed camera frame.
    const raw = pixels.slice();
    for (let i = size + 1; i < pixels.length - size - 1; i++) {
      const row = (n: number) => raw[n - 1] + 2 * raw[n] + raw[n + 1];
      pixels[i] = (row(i - size) + 2 * row(i) + row(i + size)) >> 4;
    }
  }
  return Object.assign(() => analyzeDrivePhoto(pixels, size, size), { pixels });
}

test.each([...trims])("identifies %d° from the physical spiral with arbitrary disc rotation", (trim) => {
  const result = photograph(trim, { phase: trim * 0.75 })();
  expect(result.trimDegrees).toBe(trim);
  expect(result.bars).toBe(trims.indexOf(trim) + 1);
  expect(result.confidence).toBeGreaterThan(0.35);
  expect(result.confidence).toBeLessThanOrEqual(1);
  expect(result.contrast).toBeGreaterThan(0.15);
  expect(result.contrast).toBeLessThanOrEqual(1);
});

test("handles a mirrored image, reversed contrast and a small centering error", () => {
  expect(photograph(-3, { size: 640, direction: -1, signal: -110, offset: 1.5 })().bars).toBe(3);
});

test("handles modest lens blur and a dim target", () => {
  expect(photograph(-6, { blur: true, signal: 65, phase: 0.005 })().bars).toBe(2);
});

test("rejects low contrast, missing groups, ambiguous slopes and a non-calibration target", () => {
  expect(photograph(0, { signal: 8 })).toThrow();
  expect(photograph(6, { missing: 3 })).toThrow();
  expect(photograph(-1.5)).toThrow();
  expect(photograph(0, { straight: true })).toThrow();
});

test("rejects missing data and unsuitable crops", () => {
  expect(() => analyzeDrivePhoto(new Uint8Array(640 * 640), 640, 640)).toThrow();
  expect(() => analyzeDrivePhoto(new Uint8Array(600 * 600), 600, 600)).toThrow();
  expect(() => analyzeDrivePhoto(new Uint8Array(640 * 641), 640, 641)).toThrow();
  expect(() => analyzeDrivePhoto(new Uint8Array(5), 640, 640)).toThrow();
});

test("decodes the photographed target after JPEG compression", async () => {
  const { default: sharp } = await import("sharp");
  const { mkdtempSync, rmSync } = await import("node:fs");
  const { tmpdir } = await import("node:os");
  const { join } = await import("node:path");
  const dir = mkdtempSync(join(tmpdir(), "drive-photo-"));
  try {
    const path = join(dir, "test.jpg");
    await sharp(photograph(-6).pixels, { raw: { width: 800, height: 800, channels: 1 } })
      .jpeg({ quality: 85 })
      .toFile(path);
    const { spawnSync } = await import("node:child_process");
    const { existsSync } = await import("node:fs");
    const entry = existsSync("src/cli/holodisc.ts") ? "src/cli/holodisc.ts" : "cli/holodisc.ts";
    const run = spawnSync(process.execPath, ["--import", "tsx", entry, "analyze-photo", "--input", path], {
      encoding: "utf8",
    });
    expect(run.status, run.stderr).toBe(0);
    expect(JSON.parse(run.stdout)).toMatchObject({ bars: 2, trimDegrees: -6 });
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}, 20000);

test.each([-10, -5, 2])("fits %d° between printed spokes without snapping to a test band", (degrees) => {
  const result = photograph(degrees)();
  expect(result.fittedTrimDegrees).toBe(degrees);
});
