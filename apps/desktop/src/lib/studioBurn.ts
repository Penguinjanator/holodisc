import {
  generateIsoClustersAsync, planIso, type MediaFileInput, type MediaPosition,
} from "@holodisc/optical/isoWriter";
import { quantizeDvdBrightness } from "@holodisc/optical/dvd";
import type { HologramStreamSpec, MixtapeDiskFile } from "../tauriBridge";
import { buildOpticalLutPayload, createCalibrationDocument } from "./opticalParity";
import { defaultMotion } from "./projectArtwork";
import { composeStudioField, composeStudioFramePreviewField, type ComposedStudioField } from "./studioEngine";
import { burnPreviewLayout, studioStock, studioTargetClusters, usesDirectCdRadius } from "./studioIso";
import type { StudioDocument } from "./studioTypes";

interface ImageSource {
  doc: StudioDocument;
  field: ComposedStudioField;
  clusters: number;
  mediaFiles: MediaFileInput[];
  diskMixtapeFiles: MixtapeDiskFile[];
  mediaPosition: MediaPosition;
  dvdFrame?: number;
}

/** DVD writes one brightness field, without Blu-ray's per-eye or motion lookup tables. */
export function composeBurnField(doc: StudioDocument, dvdFrame?: number) {
  const bins = { radialBins: 240, angularBins: 960 };
  if (doc.format === "dvdr" && doc.animation && doc.animation.mode !== "static3D") {
    return composeStudioFramePreviewField(doc, doc.animation, dvdFrame ?? 0, bins);
  }
  const staticStereo = doc.format === "bdr" && doc.renderStyle === "stereoParallax3D" &&
    (doc.animation ?? defaultMotion).mode === "static3D";
  return composeStudioField(doc, { ...bins, staticStereo });
}

/** One source for the stream and the burn window, even while Studio edits a different project. */
export function planStudioImage(input: ImageSource) {
  const { doc, field, clusters, mediaFiles, diskMixtapeFiles, mediaPosition } = input;
  const options = {
    ...studioStock(doc), mode: "hologram" as const, format: doc.format, clusters,
    volumeId: doc.title, mediaPosition,
  };
  const plan = planIso({ ...options, media: mediaFiles });
  // Disk files are streamed by Rust. Use their sizes only to locate the file band.
  let mediaPlan = plan;
  if (!mediaFiles.length && diskMixtapeFiles.length) {
    const usedPaths = new Set<string>();
    const sizes = diskMixtapeFiles.map((file, i) => {
      const base = file.isoName || `FILE${i}.BIN`;
      let path = base;
      for (let suffix = i; usedPaths.has(path); suffix++) path = `${suffix}_${base}`;
      usedPaths.add(path);
      return { path, sizeBytes: file.sizeBytes, readSlice: () => new Uint8Array(0) };
    });
    mediaPlan = planIso({ ...options, media: sizes });
  }
  const preview = burnPreviewLayout(doc, field, plan, mediaPlan);
  // An animated Blu-ray can begin on a dark frame. Do not mistake its
  // static preview for the entire multiview image.
  const motion = doc.format === "bdr" && (doc.animation?.mode ?? "static3D") !== "static3D";
  const hasArtwork = doc.layers.some(layer => layer.isVisible) &&
    (motion || field.field.some(value => value >= (doc.format === "dvdr" ? 0.05 : 0.5 / 255)));
  const emptyArtwork = !hasArtwork && !mediaPlan.mediaRegion;
  const emptyDvd = doc.format === "dvdr" && emptyArtwork;
  return { ...input, plan, mediaPlan, preview, emptyDvd, emptyArtwork, hasArtwork };
}

export type StudioImage = ReturnType<typeof planStudioImage>;

/** A file overflow in the open project blocks its own burn, never an independent test pattern. */
export function imageForSubmission(
  doc: StudioDocument,
  current: StudioImage | null,
  spokes: boolean,
  profile?: Pick<StudioDocument, "mediaPreset" | "spiralShearTrimDeg">,
): StudioImage | null {
  const settings = profile
    ? { ...doc, mediaPreset: profile.mediaPreset, spiralShearTrimDeg: profile.spiralShearTrimDeg }
    : doc;
  if (spokes) return planSpokesImage(settings);
  if (!current || current.emptyDvd) return null;
  return profile ? planStudioImage({ ...current, doc: settings }) : current;
}

/** Separate project and file lists. A calibration job cannot write the active project's artwork or files. */
export function planSpokesImage(settings: Parameters<typeof createCalibrationDocument>[0]): StudioImage {
  const doc = createCalibrationDocument(settings);
  const field = composeStudioField(doc, { radialBins: 240, angularBins: 960 });
  return planStudioImage({
    doc, field, clusters: studioTargetClusters(doc),
    mediaFiles: [], diskMixtapeFiles: [], mediaPosition: "inner",
  });
}

export async function buildNativeStreamSpec(image: StudioImage): Promise<HologramStreamSpec> {
  const { doc, field, plan, diskMixtapeFiles, mediaPosition } = image;
  const directPhysicalTrim = doc.smartTrimOuterBlank && doc.span === "full";
  const directRadius = usesDirectCdRadius(doc) || (doc.format === "dvdr" && !!directPhysicalTrim);
  const coverage = plan.coveredRadiusMm;
  // Only the metadata cluster is materialized here. Rust streams the remaining clusters.
  let cluster0: Uint8Array | null = null;
  for await (const chunk of generateIsoClustersAsync({
    ...studioStock(doc),
    mode: "hologram",
    format: doc.format,
    clusters: plan.clusters,
    field,
    radialMapping: directRadius ? "physical" : "compressed",
    volumeId: doc.title,
    media: [],
    mediaPosition,
  })) {
    cluster0 = chunk.bytes;
    break;
  }
  if (!cluster0) throw new Error("Failed to build ISO-9660 cluster 0 metadata.");

  const lut = doc.format === "bdr"
    ? buildOpticalLutPayload(doc, field, doc.animation ?? defaultMotion, { burnMaster: true })
    : undefined;
  const fieldGeometry = lut ?? field;
  const fieldSource = lut?.centerBrightness ?? field.field;
  const fieldU8 = new Array<number>(fieldSource.length);
  for (let i = 0; i < fieldSource.length; i++) {
    fieldU8[i] = doc.format === "dvdr" ? quantizeDvdBrightness(fieldSource[i])
      : Math.max(0, Math.min(255, Math.round(fieldSource[i] * 255)));
  }

  return {
    format: doc.format,
    totalClusters: plan.clusters,
    radialBins: fieldGeometry.radialBins,
    angularBins: fieldGeometry.angularBins,
    rMinMm: fieldGeometry.rMinMm,
    rMaxMm: fieldGeometry.rMaxMm,
    // Direct physical radius mapping when Smart Trim truncates trailing blank rings so artwork stays true-to-scale.
    rCov0Mm: directPhysicalTrim ? fieldGeometry.rMinMm : coverage[0],
    rCov1Mm: directPhysicalTrim ? fieldGeometry.rMaxMm : coverage[1],
    usesDirectPhysicalRadius: directRadius,
    carrierBytes: doc.format !== "dvdr" && field.cell ? [...field.cell.carrier.bytes] : [0xaa],
    fillerBytes: doc.format !== "dvdr" && field.cell ? [...field.cell.filler.bytes] : [0x00],
    fieldU8,
    metadataCluster0: Array.from(cluster0),
    ...(lut ? {
      cellKind: Array.from(lut.cellKind),
      cellByte: Array.from(lut.cellByte),
      cellStep: Array.from(lut.cellStep),
      cellCarrierOffset: lut.cellCarrierOffset ? Array.from(lut.cellCarrierOffset) : undefined,
      cellCarrierLen: lut.cellCarrierLen ? Array.from(lut.cellCarrierLen) : undefined,
      carrierPool: lut.carrierPool ? Array.from(lut.carrierPool) : undefined,
      animCarrierCount: lut.hasAnimation ? lut.animCarrierCount : undefined,
      animPatternCount: lut.hasAnimation ? lut.animPatternCount : undefined,
      animPatternIndex: lut.hasAnimation ? Array.from(lut.animPatternIndex) : undefined,
      animPatternWeights: lut.hasAnimation ? Array.from(lut.animPatternWeights) : undefined,
      animCarrierOffsets: lut.hasAnimation ? Array.from(lut.animCarrierOffsets) : undefined,
      animCarrierLens: lut.hasAnimation ? Array.from(lut.animCarrierLens) : undefined,
      animCarrierPool: lut.hasAnimation ? Array.from(lut.animCarrierPool) : undefined,
      animCarrierPeriodsUm: lut.hasAnimation ? Array.from(lut.animCarrierPeriodsUm) : undefined,
      useViterbiTrellis: lut.useViterbiTrellis,
      stereoCosineWarp: lut.stereoCosineWarp,
      stereoSectorCount: lut.stereoSectorCount,
      stereoSectorCenterRad: lut.stereoSectorCenterRad,
      trellisDarkPeriodUm: lut.trellisDarkPeriodUm,
      trellisBlockGroup: lut.trellisBlockGroup,
      stereoMaxBasePeriodUm: lut.stereoMaxBasePeriodUm,
    } : {}),
    mediaPreset: doc.mediaPreset,
    spiralShearTrimDeg: doc.spiralShearTrimDeg,
    volumeId: doc.title || "HOLODISC",
    mixtapeFiles: diskMixtapeFiles.length > 0 ? diskMixtapeFiles : undefined,
    mediaPosition,
  };
}
