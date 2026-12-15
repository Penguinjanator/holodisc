import type { DiscFormat } from "@holodisc/optical/dvd";
import type { DiscProbe, OpticalDrive } from "../tauriBridge";
import type { StudioImage } from "./studioBurn";

const GiB = 1024 ** 3;
export const blankArtwork = "No visible artwork. Add a visible layer before burning.";
export const storageUnavailable = "Could not check temporary storage. Try again.";

export function stagingBytes(format: DiscFormat, virtual: boolean, packsFiles: boolean, bytes: number) {
  // A hybrid ISO is materialized even for a simulation. The native stream
  // otherwise only stages physical Blu-ray images. Match the native reserve.
  return (packsFiles || (!virtual && format === "bdr")) ? bytes + GiB : 0;
}

export function storageIssue(required: number, free: number | null) {
  if (!required) return null;
  if (free == null || !Number.isSafeInteger(free) || free < 0) return storageUnavailable;
  return free < required
    ? `Free up space. ${Math.ceil(required / GiB * 10) / 10} GiB needed · ${Math.floor(free / GiB * 10) / 10} GiB free.`
    : null;
}

export function imageSpace(image: StudioImage, drive: OpticalDrive) {
  return stagingBytes(image.doc.format, drive.isVirtual, image.mediaFiles.length > 0, image.plan.totalBytes);
}

export function sameDisc(before: DiscProbe, after: DiscProbe) {
  return before.profile === after.profile && before.mediaId === after.mediaId &&
    before.bdPolarity === after.bdPolarity && before.freeBlocks === after.freeBlocks &&
    before.capacityBlocks === after.capacityBlocks;
}
