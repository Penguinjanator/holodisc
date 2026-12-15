import { isBdPreset } from "./driveProfiles";
import { parseObjMesh } from "@holodisc/optical/multiview";
import type { HoloDiscLayerPayload, HoloDiscProjectPayload } from "../tauriBridge";
import { groupFields, normalizeGroups } from "./layerGroups";
import { buildCalibrationArcSegmentMesh } from "./opticalParity";
import { restoreAnimation, restoreImage, serializeAnimation, serializeImage } from "./projectArtwork";
import { getBuiltInShapeMesh, meshToObjText } from "./studioEngine";
import {
  parseStereoViewPreset, serializeStereoViewPreset, SHAPE_LABELS,
  type ShapeId, type SpectralTint, type StereoProjectionMode,
  type StudioDocument, type StudioLayer, type SymmetryMode, type TileGridConfig,
} from "./studioTypes";
import { normalizeTileGrid } from "./tileWall";

function layerKind(l: HoloDiscLayerPayload): StudioLayer["kind"] {
  switch (l.kind) {
    case "model3D": case "shape": return "model3D";
    case "design2D": case "reliefImage": return "design2D";
    case "curvedText3D": case "curvedText": return "curvedText3D";
    default:
      throw new Error(`This version of HoloDisc can’t open the layer “${l.name}”. Open the project in the app that created it.`);
  }
}

function restoreModel(layer: StudioLayer, source: HoloDiscLayerPayload) {
  if (source.objText != null) {
    try {
      const space = source.meshSpace ?? (source.mesh ? "project" : "source");
      if (space !== "source" && space !== "project") throw new Error();
      const mesh = parseObjMesh(source.objText, layer.name, space);
      if (space === "source") layer.objText = meshToObjText(mesh);
      if (!mesh.positions.every(Number.isFinite) || (mesh.normals && !mesh.normals.every(Number.isFinite))) {
        throw new Error();
      }
      layer.customMesh = mesh;
      return;
    } catch {
      throw new Error(`The model for “${layer.name}” has invalid geometry. Check the original file and try again.`);
    }
  }
  // An explicit mesh reference must have been expanded by the native package reader.
  if (!source.mesh && source.modelId && Object.hasOwn(SHAPE_LABELS, source.modelId)) {
    layer.modelId = source.modelId as ShapeId;
    return;
  }
  if (!source.mesh && source.modelId === "spokes") {
    // Older MCP calibration projects used this ID without an embedded mesh.
    layer.customMesh = buildCalibrationArcSegmentMesh(0.06, 1, 0.04);
    layer.symmetryMode = "radial";
    return;
  }
  throw new Error(`The model file for “${layer.name}” is missing. Open the complete .holodisc folder with its assets.`);
}

function photoSettings(layer: HoloDiscLayerPayload | StudioLayer) {
  const { image3DMode, extrudeThickness, extrudeBevel, cutoutDataUrl, cutoutBackend } = layer;
  if ((image3DMode != null && !["extrude3D", "photoDepth"].includes(image3DMode)) ||
      (extrudeThickness != null && !(Number.isFinite(extrudeThickness) && extrudeThickness >= 0.08 && extrudeThickness <= 0.65)) ||
      (extrudeBevel != null && !(Number.isFinite(extrudeBevel) && extrudeBevel >= 0 && extrudeBevel <= 0.14)) ||
      (cutoutBackend != null && !["nativeAlpha", "solidBackdrop", "biRefNetLite"].includes(cutoutBackend)) ||
      [layer.imageDataUrl, cutoutDataUrl].some(url => url != null && !/^data:image\//i.test(url))) {
    throw new Error(`HoloDisc could not load the 3D settings for “${layer.name}”. Restore the original project and try again.`);
  }
  return { image3DMode, extrudeThickness, extrudeBevel, cutoutDataUrl, cutoutBackend };
}

function encodeModel(layer: StudioLayer): string | undefined {
  if (layer.kind !== "model3D") return undefined;
  // The mesh used in Studio is authoritative. Some importers also retain the original OBJ.
  if (layer.customMesh) return meshToObjText(layer.customMesh);
  if (layer.modelId && Object.hasOwn(SHAPE_LABELS, layer.modelId)) {
    return meshToObjText(getBuiltInShapeMesh(layer.modelId));
  }
  throw new Error(`HoloDisc could not save the model file for “${layer.name}”. The original project is unchanged.`);
}

function parseStereoProjectionMode(
  raw: string | Record<string, unknown> | null | undefined,
): StereoProjectionMode {
  if (!raw) return "uprightTopArc";
  if (typeof raw === "string") {
    if (raw === "tangential") return "tangential";
    if (raw === "sector6" || raw === "sectorUpright") return "sector6";
    return "uprightTopArc";
  }
  if ("tangential" in raw) return "tangential";
  if ("sectorUpright" in raw || "sector6" in raw) return "sector6";
  return "uprightTopArc";
}

function serializeStereoProjectionMode(
  mode: StereoProjectionMode | undefined,
): Record<string, unknown> {
  if (mode === "tangential") return { tangential: {} };
  if (mode === "sector6") return { sectorUpright: { sectorCount: 6 } };
  return { uprightTopArc: {} };
}

export function serializeDocument(doc: StudioDocument): HoloDiscProjectPayload {
  return {
    schemaVersion: 1,
    animation: serializeAnimation(doc.animation, doc.layers),
    title: doc.title,
    discFormat: doc.format === "cdr700" ? "cdr700" : doc.format === "dvdr" ? "dvdr47" : "bdr25",
    mediaPreset: doc.format === "dvdr" ? "dvdR47" : doc.mediaPreset === "sonyBD" ? "standard" : doc.mediaPreset,
    renderStyle: doc.renderStyle,
    discSpan: doc.span,
    lightElevationDeg: doc.lightElevationDeg,
    lightAzimuthDeg: doc.lightAzimuthDeg,
    spiralShearTrimDeg: doc.spiralShearTrimDeg,
    stereoViewPreset: serializeStereoViewPreset(doc.stereoViewPreset),
    stereoProjectionMode: serializeStereoProjectionMode(doc.stereoProjection),
    trimUnusedOuterMargin: Boolean(doc.smartTrimOuterBlank),
    tileGrid: doc.tileGrid?.enabled ? (doc.tileGrid as unknown as Record<string, unknown>) : null,
    views: doc.views,
    layers: doc.layers.map((l) => ({
      id: l.id,
      name: l.name,
      kind: l.kind,
      isVisible: l.isVisible,
      fillMode: l.fillMode,
      radiusMm: l.radiusMm,
      angleDeg: l.angleDeg,
      scale: l.scale,
      rotationDeg: l.rotationDeg,
      yaw3DDeg: l.yaw3DDeg,
      pitch3DDeg: l.pitch3DDeg,
      roll3DDeg: l.roll3DDeg,
      depthScale: l.depthScale,
      zOffsetMm: l.zOffsetMm,
      curveAroundDisc: l.curveAroundDisc,
      curveStrength: l.curveStrength,
      carrierPeriodUm: l.carrierPeriodUm,
      spectralTint: l.spectralTint,
      stereoViewMask: l.stereoViewMask ?? 0xff,
      ...groupFields(l),
      symmetryMode: l.symmetryMode,
      repeatCount: l.repeatCount,
      symmetrySpacing: l.symmetrySpacing,
      coverZoom: l.coverZoom,
      coverOffsetXMm: l.coverOffsetXMm,
      coverOffsetYMm: l.coverOffsetYMm,
      modelId: l.customMesh ? undefined : l.modelId,
      meshSpace: l.kind === "model3D" ? "project" : undefined,
      objText: encodeModel(l),
      ...photoSettings(l),
      text: l.text,
      imageDataUrl: l.imageDataUrl,
      ...serializeImage(l),
    })),
  };
}

/** Build every layer before the caller changes any open document, selection or history. */
export async function restoreDocument(loaded: HoloDiscProjectPayload, smartTrimDefault: boolean): Promise<StudioDocument> {
  if (loaded.schemaVersion !== undefined && loaded.schemaVersion !== 1) {
    throw new Error("This version of HoloDisc can’t read the project format. Open it in the app that created it.");
  }
  if (!Array.isArray(loaded.layers)) {
    throw new Error("HoloDisc can’t read the layers in this project. Restore the original project and try again.");
  }
  if (loaded.media?.length) {
    throw new Error("This project links to files on another computer. Open it in the app that created it.");
  }
  // The Mac and CLI use "standard" for the desktop's historical sonyBD.
  const stock = loaded.mediaPreset === "standard" ? "sonyBD" : (loaded.mediaPreset ?? "cmcmagBA5");
  if (stock !== "dvdR47" && stock !== "cdR700" && !isBdPreset(stock)) {
    throw new Error("Unknown disc preset. Select a supported disc or enter both radii in millimeters.");
  }
  const ids = new Set<string>();
  const restoredLayers: StudioLayer[] = [];
  for (const l of loaded.layers) {
    const kind = layerKind(l);
    if (!l.id?.trim() || ids.has(l.id)) {
      throw new Error("The project contains an invalid layer ID. Restore the original project and try again.");
    }
    ids.add(l.id);
    const baseLayer: StudioLayer = {
      id: l.id,
      name: l.name || "Layer",
      kind,
      isVisible: l.isVisible ?? true,
      fillMode: l.fillMode === "cover" ? "cover" : "ring",
      radiusMm: l.radiusMm ?? 41,
      angleDeg: l.angleDeg ?? 90,
      scale: l.scale ?? 10,
      rotationDeg: l.rotationDeg ?? 0,
      yaw3DDeg: l.yaw3DDeg ?? 0,
      pitch3DDeg: l.pitch3DDeg ?? 0,
      roll3DDeg: l.roll3DDeg ?? 0,
      depthScale: l.depthScale ?? 1,
      zOffsetMm: l.zOffsetMm ?? 0,
      curveAroundDisc: l.curveAroundDisc ?? kind === "curvedText3D",
      curveStrength: l.curveStrength ?? 1,
      carrierPeriodUm: l.carrierPeriodUm ?? 1.19,
      spectralTint: (l.spectralTint as SpectralTint) || "neutral",
      stereoViewMask: l.stereoViewMask ?? 0xff,
      ...groupFields(l),
      symmetryMode: (l.symmetryMode as SymmetryMode) || "none",
      repeatCount: l.repeatCount ?? 1,
      symmetrySpacing: l.symmetrySpacing ?? 1,
      coverZoom: l.coverZoom ?? 1,
      coverOffsetXMm: l.coverOffsetXMm ?? 0,
      coverOffsetYMm: l.coverOffsetYMm ?? 0,
      objText: l.objText ?? undefined,
      text: l.text ? { ...l.text, arcSpanDeg: l.text.arcSpanDeg ?? undefined } : undefined,
      imageDataUrl: l.imageDataUrl ?? undefined,
      ...photoSettings(l),
    };
    if (kind === "model3D") {
      restoreModel(baseLayer, l);
    } else if (kind === "design2D") {
      await restoreImage(baseLayer, l);
    } else if (!l.text || typeof l.text.text !== "string") {
      throw new Error(`“${baseLayer.name}” is missing its text. Restore the original project and try again.`);
    }
    restoredLayers.push(baseLayer);
  }

  return {
    animation: restoreAnimation(loaded.animation, restoredLayers),
    title: loaded.title || "Untitled HoloDisc",
    format:
      loaded.discFormat === "cdr700" || loaded.mediaPreset === "cdR700"
        ? "cdr700"
        : loaded.discFormat === "dvdr47" || loaded.mediaPreset === "dvdR47" ? "dvdr" : "bdr",
    mediaPreset: stock,
    renderStyle:
      loaded.renderStyle === "sculpted3D" || loaded.renderStyle === "crispHologram"
        ? loaded.renderStyle
        : "stereoParallax3D",
    stereoViewPreset: parseStereoViewPreset(loaded.stereoViewPreset) ?? "continuousFullBand8",
    stereoProjection: parseStereoProjectionMode(loaded.stereoProjectionMode),
    // A project without the field takes the Settings → Optical Drive Smart Trim default.
    smartTrimOuterBlank:
      typeof loaded.trimUnusedOuterMargin === "boolean"
        ? loaded.trimUnusedOuterMargin
        : smartTrimDefault,
    tileGrid: loaded.tileGrid
      ? normalizeTileGrid(loaded.tileGrid as Partial<TileGridConfig>)
      : undefined,
    views: Math.max(1, Math.min(24, loaded.views || 16)),
    lightElevationDeg: Math.max(5, Math.min(85, loaded.lightElevationDeg ?? 35)),
    lightAzimuthDeg: loaded.lightAzimuthDeg ?? 225,
    spiralShearTrimDeg: loaded.spiralShearTrimDeg ?? 0,
    span:
      loaded.discSpan === "lab" ||
      loaded.discSpan === "band" ||
      loaded.discSpan === "track" ||
      loaded.discSpan === "quickRing" ||
      loaded.discSpan === "halfDisc" ||
      loaded.discSpan === "full"
        ? loaded.discSpan
        : "full",
    layers: normalizeGroups(restoredLayers),
  };
}
