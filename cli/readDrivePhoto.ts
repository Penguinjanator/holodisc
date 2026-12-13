import { statSync } from "node:fs";
import sharp from "sharp";
import { analyzeDrivePhoto } from "../core/optical/photo";

export async function readDrivePhoto(path: string) {
  const file = statSync(path);
  if (!file.isFile() || file.size > 64 * 1024 ** 2) throw new Error("Expected a photo up to 64 MiB");
  const decoder = sharp(path, { limitInputPixels: 64_000_000, failOn: "warning" });
  const { format, width, height, pages } = await decoder.metadata();
  if (!["jpeg", "png", "webp"].includes(format) || (pages ?? 1) !== 1 || width !== height || width < 640)
    throw new Error("Use one square JPEG, PNG or WebP photo at least 640 pixels wide.");
  const { data, info } = await decoder
    .autoOrient()
    .resize({ width: 1600, withoutEnlargement: true })
    .flatten({ background: "#000" })
    .greyscale()
    .raw({ depth: "uchar" })
    .toBuffer({ resolveWithObject: true });
  return analyzeDrivePhoto(data, info.width, info.height);
}
