import { createHash } from "node:crypto";
import {
  closeSync,
  existsSync,
  fsyncSync,
  linkSync,
  openSync,
  readSync,
  statfsSync,
  unlinkSync,
  writeSync,
} from "node:fs";
import { dirname } from "node:path";

export function stageExperimentalImage(
  output: string,
  clusters: number,
  generate: (cluster: number) => Uint8Array,
) {
  if (!output.endsWith(".iso") || existsSync(output)) throw new Error("Specify a new .iso file");
  const block = 65536,
    bytes = clusters * block;
  const disk = statfsSync(dirname(output));
  if (disk.bavail * disk.bsize < bytes + 256 * 1024 * 1024)
    throw new Error("Not enough free space to stage this image");
  const tmp = output + ".partial";
  const fd = openSync(tmp, "wx+", 0o600);
  try {
    // Check publication support before generating a multi-gigabyte image.
    const probe = tmp + ".link";
    try {
      linkSync(tmp, probe);
    } catch (cause) {
      throw new Error("Cannot create a test link. Use a writable folder with hard-link support.", { cause });
    }
    unlinkSync(probe);
    const hash = createHash("sha256");
    for (let i = 0; i < clusters; i++) {
      const buf = generate(i);
      if (buf.length !== block) throw new Error("Invalid cluster size");
      let pos = 0;
      while (pos < block) {
        const n = writeSync(fd, buf, pos, block - pos);
        if (n === 0) throw new Error("Short image write");
        pos += n;
      }
      hash.update(buf);
      if ((i + 1) % 4096 === 0) console.error(`${i + 1}/${clusters} clusters`);
    }
    fsyncSync(fd);
    const sha256 = hash.digest("hex");
    const verify = createHash("sha256"),
      buffer = Buffer.alloc(1024 * 1024);
    let offset = 0;
    while (offset < bytes) {
      const n = readSync(fd, buffer, 0, Math.min(buffer.length, bytes - offset), offset);
      if (!n) throw new Error("Truncated staged image");
      verify.update(buffer.subarray(0, n));
      offset += n;
    }
    if (sha256 !== verify.digest("hex")) throw new Error("Image readback failed");
    // Never rename over a user's existing image, even if it appeared mid-export.
    linkSync(tmp, output);
    return { output, clusters, bytes, sha256 };
  } finally {
    try {
      closeSync(fd);
    } finally {
      unlinkSync(tmp);
    }
  }
}
