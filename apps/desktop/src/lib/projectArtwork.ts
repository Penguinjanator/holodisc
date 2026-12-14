import type { HoloDiscLayerPayload, ProjectAnimation } from "../tauriBridge";
import type { AnimationConfig, ImportedFlipbookFrame } from "./opticalParity";
import { createShapeLayer, rasterizeImageDataUrl } from "./studioEngine";
import type { StudioDocument, StudioLayer } from "./studioTypes";

type Bitmap = Omit<ImportedFlipbookFrame, "name">;
const MAX_PIXELS = 4096 * 4096;
const MAX_SIDE = 16_384;
const invalidImage = (name: string) =>
  new Error(`HoloDisc couldn’t read the image for “${name}”. Restore the original image and try again.`);

function pixelCount(width: number, height: number, name: string) {
  if (!Number.isInteger(width) || !Number.isInteger(height) || width < 1 || height < 1 ||
      width > MAX_SIDE || height > MAX_SIDE || width * height > MAX_PIXELS) throw invalidImage(name);
  return width * height;
}

/** Mac ProjectStore HDB1. The two planes are top-down, unpremultiplied and byte-exact. */
export function encodeBitmap({ width, height, luma, alpha }: Bitmap, name: string): string {
  const count = pixelCount(width, height, name);
  if (luma.length !== count || alpha.length !== count) throw invalidImage(name);
  const bytes = new Uint8Array(12 + 2 * count);
  bytes.set([72, 68, 66, 49]);
  const header = new DataView(bytes.buffer);
  header.setUint32(4, width, true);
  header.setUint32(8, height, true);
  bytes.set(luma, 12);
  bytes.set(alpha, 12 + count);
  let raw = "";
  for (let i = 0; i < bytes.length; i += 8192) {
    raw += String.fromCharCode(...bytes.subarray(i, i + 8192));
  }
  return btoa(raw);
}

export function decodeBitmap(data: string, name: string): Bitmap {
  if (data.length > 4 * Math.ceil((12 + 2 * MAX_PIXELS) / 3)) throw invalidImage(name);
  let raw: string;
  try { raw = atob(data); } catch { throw invalidImage(name); }
  if (raw.length < 12 || !raw.startsWith("HDB1")) throw invalidImage(name);
  const view = new DataView(Uint8Array.from(raw.slice(0, 12), c => c.charCodeAt(0)).buffer);
  const width = view.getUint32(4, true), height = view.getUint32(8, true);
  const count = pixelCount(width, height, name);
  if (raw.length !== 12 + 2 * count) throw invalidImage(name);
  const luma = new Uint8Array(count), alpha = new Uint8Array(count);
  for (let i = 0; i < count; i++) {
    luma[i] = raw.charCodeAt(12 + i);
    alpha[i] = raw.charCodeAt(12 + count + i);
  }
  return { width, height, luma, alpha };
}

// Mac relief is in half-widths. Desktop uses mm, with depthScale applied separately.
// Cover is an estimate based on bitmap bounds. Preserve the file's normalized height on unedited saves.
function reliefUnit(layer: StudioLayer, width: number, height: number) {
  if (layer.fillMode !== "cover") return layer.scale > 0 ? layer.scale : 1;
  const minSide = 2 * Math.min(width, height) / Math.max(width, height);
  return (116 / minSide) * Math.min(1.5, Math.max(0.1, layer.coverZoom)) * 0.2;
}

export async function restoreImage(layer: StudioLayer, payload: HoloDiscLayerPayload) {
  const { bitmap, bitmapData, relief, imageDataUrl } = payload;
  if (bitmap && !bitmapData) throw invalidImage(layer.name);
  let raster: Bitmap;
  if (bitmapData != null) {
    if (!relief) throw invalidImage(layer.name);
    raster = decodeBitmap(bitmapData, layer.name);
  } else {
    if (!imageDataUrl || !/^data:image\//i.test(imageDataUrl)) throw invalidImage(layer.name);
    try { raster = await rasterizeImageDataUrl(imageDataUrl); } catch { throw invalidImage(layer.name); }
  }
  const { width, height, luma, alpha } = raster;
  layer.imageWidth = width;
  layer.imageHeight = height;
  layer.imageLuma = luma;
  layer.imageAlpha = alpha;
  layer.imageThreshold = payload.imageThreshold ?? relief?.threshold ?? 0.08;
  // Mac raises dark ink by default. Desktop raises bright pixels by default.
  layer.imageInvert = payload.imageInvert ?? (relief ? !relief.invert : false);
  layer.imageReliefHeightMm = payload.imageReliefHeightMm ??
    (relief ? relief.reliefHeight * reliefUnit(layer, width, height) : 3);
  if (relief) {
    layer.sourceRelief = relief;
    layer.sourceHeightMm = layer.imageReliefHeightMm;
  }
}

export function serializeImage(layer: StudioLayer) {
  if (layer.kind !== "design2D") return {};
  const { imageWidth: width, imageHeight: height, imageLuma: luma, imageAlpha: alpha } = layer;
  if (!width || !height || !luma || !alpha) throw invalidImage(layer.name);
  const imageThreshold = layer.imageThreshold ?? 0.08;
  const imageInvert = layer.imageInvert ?? false;
  const imageReliefHeightMm = layer.imageReliefHeightMm ?? 3;
  const reliefHeight = layer.sourceRelief && layer.sourceHeightMm === imageReliefHeightMm
    ? layer.sourceRelief.reliefHeight
    : imageReliefHeightMm / reliefUnit(layer, width, height);
  return {
    bitmapData: encodeBitmap({ width, height, luma, alpha }, layer.name),
    imageThreshold, imageInvert, imageReliefHeightMm,
    relief: {
      baseThickness: 0.03, resolution: 96, softness: 0.06,
      ...layer.sourceRelief, threshold: imageThreshold, invert: !imageInvert, reliefHeight,
    },
  };
}

export const defaultMotion: AnimationConfig = {
  mode: "static3D", preset: "spin", frameCount: 4, illuminant: "phoneLED",
};

/** Give each imported sequence one explicit target. New frames never replace all images. */
export function attachFrames(doc: StudioDocument, frames: ImportedFlipbookFrame[], selectedId: string | null): StudioDocument {
  const first = frames[0];
  if (!first) return doc;
  const animation = doc.animation ?? defaultMotion;
  const target = doc.layers.find(l => l.kind === "design2D" && l.id === selectedId) ??
    doc.layers.find(l => l.kind === "design2D" && l.id === animation.flipbookLayerId) ??
    doc.layers.find(l => l.kind === "design2D");
  const layer = target ?? createShapeLayer("star", {
    name: first.name, kind: "design2D", modelId: undefined, yaw3DDeg: 0, pitch3DDeg: 0,
    imageWidth: first.width, imageHeight: first.height, imageLuma: first.luma, imageAlpha: first.alpha,
  });
  return {
    ...doc,
    layers: target ? doc.layers : [...doc.layers, layer],
    animation: {
      ...animation,
      mode: animation.mode === "static3D" ? "tiltFlipbook" : animation.mode,
      frameCount: Math.max(2, Math.min(16, frames.length)),
      importedFrames: frames, flipbookLayerId: layer.id, flipbookName: first.name,
    },
  };
}

export function restoreAnimation(payload: ProjectAnimation | undefined, layers: StudioLayer[]): AnimationConfig | undefined {
  if (!payload) return undefined;
  const { preset, frameCount, illuminant, flipbook } = payload;
  const mode = String(payload.mode) === "spinFlipbook" ? "turntable" : payload.mode;
  if (!["static3D", "tiltFlipbook", "turntable"].includes(mode) ||
      !Number.isInteger(frameCount) || frameCount < 1 || frameCount > 16 ||
      (preset != null && !["spin", "pulse", "orbit", "wave", "flip", "turn3D"].includes(preset)) ||
      (illuminant != null && !["phoneLED", "whiteFlashlight", "narrowband532"].includes(illuminant))) {
    throw new Error("Open this animation in the app that created it.");
  }
  const animation: AnimationConfig = {
    mode, preset: preset === undefined ? "spin" : preset, frameCount, illuminant: illuminant ?? "phoneLED",
  };
  if (flipbook) {
    const { frameData, layerID, name } = flipbook;
    if (!frameData?.length || frameData.length > 16 || !layers.some(l => l.id === layerID && l.kind === "design2D")) {
      throw invalidImage(name);
    }
    animation.flipbookLayerId = layerID;
    animation.flipbookName = name;
    animation.importedFrames = frameData.map((data, i) => ({
      name: `${name} ${i + 1}`, ...decodeBitmap(data, name),
    }));
  }
  return animation;
}

export function serializeAnimation(animation: AnimationConfig | undefined, layers: StudioLayer[]): ProjectAnimation | undefined {
  if (!animation) return undefined;
  const { mode, preset, frameCount, illuminant, importedFrames, flipbookLayerId } = animation;
  const payload: ProjectAnimation = { mode, preset, frameCount, illuminant };
  if (importedFrames?.length) {
    const target = layers.find(layer => layer.kind === "design2D" && (!flipbookLayerId || layer.id === flipbookLayerId));
    const name = animation.flipbookName || importedFrames[0].name;
    if (!target || importedFrames.length > 16) throw invalidImage(name);
    payload.flipbook = {
      name, layerID: target.id, frameData: importedFrames.map(frame => encodeBitmap(frame, name)),
    };
  }
  return payload;
}
