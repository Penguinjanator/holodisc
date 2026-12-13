import { copySectorMask } from "./channel";
import {
  BYTES_PER_SECTOR,
  DATA_FRAME_BYTES,
  LDC_BYTES_PER_FRAME,
  PAYLOAD_BYTES_PER_CLUSTER,
  SECTORS_PER_CLUSTER,
} from "./params";

const rows = 216;
const period = rows * 2;
const sectorWords = BYTES_PER_SECTOR / 4;

// In serial LDC order, even frames precede odd frames every 432 bytes.
// Skip the four EDC bytes between sectors. Both offsets are word aligned.
// All operands use native byte order, so the bitwise blend is endian independent.
export class FrameWriter {
  readonly frames = new Uint8Array(period);
  private readonly serial = new Uint8Array(BYTES_PER_SECTOR + period);
  private readonly words = new Uint32Array(this.serial.buffer);
  private readonly mask = new Uint8Array(DATA_FRAME_BYTES);
  private readonly key = new Uint32Array(this.mask.buffer);
  private readonly dark?: Uint32Array;
  private readonly delta?: Uint32Array;

  // Without a palette, each frame directly specifies a byte. Otherwise each
  // frame is a 0/255 mask selecting a column of the precomputed palette.
  constructor(palette?: { bright: readonly number[]; dark: readonly number[] }) {
    if (!palette) return;
    const dark = new Uint8Array(PAYLOAD_BYTES_PER_CLUSTER);
    const delta = new Uint8Array(PAYLOAD_BYTES_PER_CLUSTER);
    for (let i = 0; i < dark.length; i++) {
      const serial = i + Math.floor(i / BYTES_PER_SECTOR) * (DATA_FRAME_BYTES - BYTES_PER_SECTOR);
      const column =
        (Math.floor(serial / period) + LDC_BYTES_PER_FRAME - (((serial % rows) * 3) % LDC_BYTES_PER_FRAME)) %
        LDC_BYTES_PER_FRAME;
      dark[i] = palette.dark[column % palette.dark.length];
      delta[i] = dark[i] ^ palette.bright[column % palette.bright.length];
    }
    this.dark = new Uint32Array(dark.buffer);
    this.delta = new Uint32Array(delta.buffer);
  }

  write(out: Uint8Array, psn?: number) {
    if (out.length !== PAYLOAD_BYTES_PER_CLUSTER || (psn !== undefined && psn % SECTORS_PER_CLUSTER))
      throw new RangeError("Expected one aligned BD-R cluster");
    const { serial, frames, words, dark, delta } = this;
    for (let i = 0; i < rows; i++) {
      serial[i] = frames[2 * i];
      serial[rows + i] = frames[2 * i + 1];
    }
    for (let n = period; n < serial.length; n *= 2) serial.copyWithin(n, 0, n);
    if (psn === undefined) this.mask.fill(0);
    else copySectorMask(psn, this.mask);
    const key = this.key;
    const dest = new Uint32Array(out.buffer, out.byteOffset, PAYLOAD_BYTES_PER_CLUSTER / 4);
    // 4 * 2052 is exactly 19 * 432. With single-byte controls the
    // scrambler and the frame sequence both repeat after four sectors.
    const distinct = dark ? SECTORS_PER_CLUSTER : 4;
    for (let s = 0; s < distinct; s++) {
      const start = s * sectorWords;
      const offset = ((s * DATA_FRAME_BYTES) % period) / 4;
      if (dark && delta) {
        for (let j = 0; j < sectorWords; j++) {
          const i = start + j;
          dest[i] = dark[i] ^ (words[offset + j] & delta[i]) ^ key[j];
        }
      } else {
        for (let j = 0; j < sectorWords; j++) dest[start + j] = words[offset + j] ^ key[j];
      }
    }
    for (let n = distinct * sectorWords; n < dest.length; n *= 2) dest.copyWithin(n, 0, n);
  }
}
