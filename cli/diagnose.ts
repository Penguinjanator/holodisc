import { closeSync, fstatSync, openSync, readSync, statSync } from "node:fs";

// Inspect regular image files only. Do not mount, parse user filenames, or access a drive.
export function diagnoseImage(input: string, readback?: string) {
  const block = 2048,
    cluster = block * 32;
  const handles: number[] = [];
  function open(path: string) {
    if (!statSync(path).isFile()) throw new Error("Provide a saved image file, not a device");
    const fd = openSync(path, "r");
    handles.push(fd);
    const stat = fstatSync(fd);
    if (!stat.isFile()) throw new Error("Provide a saved image file, not a device");
    return { fd, stat };
  }
  function read(fd: number, buf: Buffer, offset: number) {
    for (let done = 0; done < buf.length; ) {
      const n = readSync(fd, buf, done, buf.length - done, offset + done);
      if (!n) throw new Error("Unexpected end of image");
      done += n;
    }
  }
  try {
    const source = open(input);
    const bytes = source.stat.size;
    if (bytes < 2 * cluster || bytes % cluster !== 0)
      throw new Error("Expected a complete cluster-aligned HoloDisc ISO");
    const header = Buffer.alloc(block);
    read(source.fd, header, 16 * block);
    if (
      header[0] !== 1 ||
      header.toString("ascii", 1, 6) !== "CD001" ||
      header.readUInt16LE(128) !== block ||
      header.readUInt32LE(80) !== bytes / block
    )
      throw new Error("ISO descriptor does not match image length or sector size");
    const report = {
      bytes,
      sectors: bytes / block,
      fullSizeBD25: bytes === 12219392 * block,
      opticalContrast: "not measured",
      comparedClusters: 0,
      firstClusterDiffers: false,
      mismatchedPayloadLBAs: [] as number[],
    };
    if (!readback) return report;
    const disc = open(readback);
    if (source.stat.dev === disc.stat.dev && source.stat.ino === disc.stat.ino)
      throw new Error("Use a separate readback image");
    if (disc.stat.size !== bytes) throw new Error("Readback length differs from the ISO");
    const expected = Buffer.alloc(cluster),
      actual = Buffer.alloc(cluster);
    const count = bytes / cluster,
      samples = Math.min(160, count);
    for (let i = 0; i < samples; i++) {
      const index = Math.floor((i * (count - 1)) / (samples - 1));
      read(source.fd, expected, index * cluster);
      read(disc.fd, actual, index * cluster);
      report.comparedClusters++;
      if (expected.equals(actual)) continue;
      if (index === 0)
        report.firstClusterDiffers = true; // Includes ISO timestamps.
      else report.mismatchedPayloadLBAs.push(index * 32);
    }
    return report;
  } finally {
    for (const fd of handles) closeSync(fd);
  }
}
