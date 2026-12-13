import { CD_CALIBRATION_SPOKE, CD_CLUSTERS, cdClustersToRadius } from "@holodisc/optical/cd";
import {
  FULL_DISC_CLUSTERS,
  FULL_DVD_CLUSTERS,
  generateIsoClustersAsync,
  type IsoBuildOptions,
} from "@holodisc/optical/isoWriter";
import type { StudioDocument } from "./studioTypes";

function hasVisibleCdCalibrationSpoke(doc: StudioDocument): boolean {
  return doc.format === "cdr700" && doc.layers.some(
    (layer) => layer.isVisible && layer.name === CD_CALIBRATION_SPOKE,
  );
}

export function usesDirectCdRadius(doc: StudioDocument): boolean {
  return doc.format === "cdr700" && (
    (doc.span === "full" && Boolean(doc.smartTrimOuterBlank)) || hasVisibleCdCalibrationSpoke(doc)
  );
}

export function studioTargetClusters({ span, format }: Pick<StudioDocument, "span" | "format">): number {
  if (span === "lab") return 64;
  if (span === "band") return 1024;
  if (span === "track") return 2048;
  if (format === "cdr700") {
    if (span === "quickRing") return cdClustersToRadius(32);
    if (span === "halfDisc") return cdClustersToRadius(45);
    return CD_CLUSTERS;
  }
  if (span === "quickRing") return format === "dvdr" ? 9_000 : 48_000;
  if (span === "halfDisc") return format === "dvdr" ? 34_000 : 182_000;
  return format === "dvdr" ? FULL_DVD_CLUSTERS : FULL_DISC_CLUSTERS;
}

export function studioStock(doc: Pick<StudioDocument, "format" | "mediaPreset" | "spiralShearTrimDeg">) {
  const stock = doc.mediaPreset;
  return {
    bdStock: doc.format === "bdr" && (stock === "cmcmagBA5" || stock === "verbatimHTL" ||
      stock === "verbatimMKM" || stock === "ritekHTL") ? stock : "standard" as const,
    spiralShearTrimDeg: doc.spiralShearTrimDeg,
  };
}

export function generateBrowserIsoClusters(
  doc: StudioDocument,
  plannedClusters: number,
  options: Pick<IsoBuildOptions, "field" | "media" | "mediaPosition" | "createdAt">,
) {
  return generateIsoClustersAsync({
    ...options,
    mode: "hologram",
    format: doc.format,
    clusters: hasVisibleCdCalibrationSpoke(doc) ? plannedClusters : Math.min(plannedClusters, 256),
    volumeId: doc.title,
    ...studioStock(doc),
    radialMapping: usesDirectCdRadius(doc) ? "physical" : "compressed",
  });
}
