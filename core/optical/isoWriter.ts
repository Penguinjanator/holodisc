import { FrameWriter } from "./frameWriter";
/**
 * ISO-9660 writer for scrambler-inverted BD-R hologram and calibration images,
 * optionally hybridised with real media files (ISO-9660 + Joliet).
 *
 * Hologram-only layout (2048-byte logical sectors, LBA n → PSN 0x00100000 + n
 * on an unformatted single-layer BD-R written without defect management):
 *   LBA 0–15   system area      → pattern sectors (free for content)
 *   LBA 16     primary volume descriptor
 *   LBA 17     volume descriptor set terminator
 *   LBA 18/19  L/M path tables
 *   LBA 20     root directory
 *   LBA 21–31  pattern sectors (rest of cluster 0)
 *   LBA 32…    HOLO0000.BIN… pattern files, 64 KiB-cluster aligned
 *
 * Hybrid media layout (`media` non-empty), all bands 64 KiB-cluster aligned:
 *   LBA 16 PVD · 17 Joliet SVD (escape %/E) · 18 terminator · 19… path
 *   tables + directories → `metadataClusters`; then (inner) real media and the
 *   hologram band, or (outer) the hologram band and real media at the rim.
 *   Only the user's files are listed; hologram sectors stay unreferenced but
 *   inside `volumeSpaceSize`, so the whole disc image is one sequential burn.
 */
import {
  CD_CLUSTERS,
  CD_INNER_RADIUS_MM,
  createCdGeometry,
  type CdCalibration,
  cdClusterTargets,
  sampleCdCalibrationSpoke,
  writeCdPayload,
} from "./cd";
import { invertSectorScramblerInto, PRESET_BYTE_PATTERNS, type BytePattern } from "./channel";
import {
  DVD_CLUSTERS_PER_LAYER,
  DVD_FIRST_LAYER0_PSN,
  DVD_GEOMETRY,
  DVD_INNER_RADIUS_MM,
  invertDvdSectorScramblerInto,
  type DiscFormat,
} from "./dvd";
import type { GratingCell } from "./gratingSolver";
import {
  assignFileLbas,
  both16,
  both32,
  decDate,
  dirRecord,
  JOLIET_ESCAPE,
  layoutFilesystem,
  readDirectoryTree,
  serializeFilesystem,
  writeText,
  type IsoFilesystem,
} from "./isoFs";
import { bdGeometry, type BdStock } from "./bdStock";
import { placeBdCluster } from "./bdPlacement";
import { sampleField, type MultiviewField } from "./multiview";
import {
  BYTES_PER_SECTOR,
  CLUSTERS_PER_LAYER,
  FIRST_LAYER0_PSN,
  PAYLOAD_BYTES_PER_CLUSTER,
  SECTORS_PER_CLUSTER,
} from "./params";

export { MAX_EXTENT_BYTES, normalizeMediaPath } from "./isoFs";

export const PVD_LBA = 16;
export const TERMINATOR_LBA = 17;
export const L_PATH_LBA = 18;
export const M_PATH_LBA = 19;
export const ROOT_DIR_LBA = 20;
export const DATA_START_LBA = 32;
/** 65 535 clusters keeps each file below the 32-bit ISO-9660 size field. */
export const MAX_FILE_SECTORS = 65_535 * SECTORS_PER_CLUSTER;
const METADATA_LBAS = new Set([PVD_LBA, TERMINATOR_LBA, L_PATH_LBA, M_PATH_LBA, ROOT_DIR_LBA]);
/** A full 25 GB single-layer BD-R. */
export const FULL_DISC_CLUSTERS = CLUSTERS_PER_LAYER;
/** A full 4.7 GB single-layer DVD-R / DVD+R (paired 64 KiB ECC clusters). */
export const FULL_DVD_CLUSTERS = DVD_CLUSTERS_PER_LAYER;
export type { DiscFormat } from "./dvd";

function formatParams(format: DiscFormat = "bdr", cdCalibration?: CdCalibration, options?: IsoPlanOptions) {
  if (format === "cdr700") {
    return {
      format,
      maxClusters: CD_CLUSTERS,
      firstPsn: 0,
      innerRadiusMm: CD_INNER_RADIUS_MM,
      geometry: createCdGeometry(cdCalibration),
      label: "CD-R / CD-RW",
    };
  }
  if (format === "dvdr") {
    return {
      format: "dvdr" as const,
      maxClusters: DVD_CLUSTERS_PER_LAYER,
      firstPsn: DVD_FIRST_LAYER0_PSN,
      innerRadiusMm: DVD_INNER_RADIUS_MM,
      geometry: DVD_GEOMETRY,
      label: "single-layer DVD-R",
    };
  }
  const geometry = bdGeometry(options?.bdStock, options?.spiralShearTrimDeg);
  return {
    format: "bdr" as const,
    maxClusters: CLUSTERS_PER_LAYER,
    firstPsn: FIRST_LAYER0_PSN,
    innerRadiusMm: geometry.r0,
    geometry,
    label: "single-layer BD-R",
  };
}
/** Auto-fit keeps at least this many hologram clusters (128 MiB). */
export const AUTO_FIT_MIN_HOLOGRAM_CLUSTERS = 2048;
/** Browser Blob downloads are capped; larger images stream or use the CLI. */
export const BLOB_DOWNLOAD_LIMIT_BYTES = 256 * 1024 * 1024;

export type IsoMode = "calibration" | "hologram";
export type MediaPosition = "inner" | "outer";

export interface MediaFileInput {
  /** POSIX path on the disc, e.g. `BDMV/STREAM/00000.m2ts`. */
  path: string;
  sizeBytes: number;
  mtime?: Date;
  readSlice(offset: number, length: number): Uint8Array | Promise<Uint8Array>;
}

export function mediaFromBytes(path: string, bytes: Uint8Array, mtime?: Date): MediaFileInput {
  return { path, sizeBytes: bytes.length, mtime, readSlice: (offset, length) => bytes.subarray(offset, offset + length) };
}

export interface IsoSizePreset {
  id: string;
  label: string;
  clusters: number;
}

export const ISO_SIZE_PRESETS: readonly IsoSizePreset[] = [
  { id: "lab", label: "64 Clusters (4 MB Lab Sample)", clusters: 64 },
  { id: "band", label: "1024 Clusters (64 MB Band)", clusters: 1024 },
  { id: "track", label: "2048 Clusters (128 MB Track)", clusters: 2048 },
];

export interface CalibrationBand {
  pattern: BytePattern;
  firstCluster: number;
  clusterCount: number;
  firstLba: number;
  psnStart: number;
  psnEnd: number;
  rStartMm: number;
  rEndMm: number;
}

export interface IsoFileEntry {
  name: string;
  lba: number;
  sectors: number;
  sizeBytes: number;
}

export interface DiscRegion {
  kind: "metadata" | "media" | "hologram";
  firstCluster: number;
  clusterCount: number;
  firstLba: number;
  psnStart: number;
  psnEnd: number;
  rStartMm: number;
  rEndMm: number;
}

export interface PlannedMediaFile {
  path: string;
  isoName: string;
  lba: number;
  sizeBytes: number;
  sectors: number;
  mtime: Date;
}

export interface IsoPlan {
  mode: IsoMode;
  format: DiscFormat;
  clusters: number;
  totalSectors: number;
  totalBytes: number;
  psnStart: number;
  psnEnd: number;
  coveredRadiusMm: [number, number];
  /** Synthetic `HOLO*.BIN` pattern files (hologram-only images). */
  files: IsoFileEntry[];
  bands: CalibrationBand[];
  volumeId: string;
  jolietVolumeId: string;
  mediaPosition: MediaPosition;
  metadataClusters: number;
  metadataRegion: DiscRegion;
  mediaRegion?: DiscRegion;
  hologramRegion: DiscRegion;
  mediaFiles: PlannedMediaFile[];
  mediaBytes: number;
}

export interface IsoBuildOptions {
  mode: IsoMode;
  /** Target optical format: `"bdr"` (25 GB, ISO/IEC 30190) or `"dvdr"` (4.7 GB, ECMA-267). */
  format?: DiscFormat;
  clusters: number;
  /** Required for hologram mode. */
  field?: MultiviewField;
  /**
   * `compressed` squeezes the field's rMin–rMax design onto the band this
   * image actually covers (the hologram region when media is present);
   * `physical` uses true radii.
   */
  radialMapping?: "compressed" | "physical";
  /** Broad single-byte reference bands, independent of angular placement. */
  contrastRings?: boolean;
  bdStock?: BdStock;
  spiralShearTrimDeg?: number;
  cdCalibration?: CdCalibration;
  volumeId?: string;
  createdAt?: Date;
  media?: readonly MediaFileInput[];
  mediaPosition?: MediaPosition;
}

export type IsoPlanOptions = Pick<IsoBuildOptions, "mode" | "format" | "clusters" | "volumeId" | "media" | "mediaPosition" | "createdAt" | "cdCalibration" | "bdStock" | "spiralShearTrimDeg" | "contrastRings">;

export function calibrationBands(clusters: number, firstCluster = 0, format: DiscFormat = "bdr", fp = formatParams(format), contrastRings = false): CalibrationBand[] {
  if (format === "cdr700") return [];
  const patterns = contrastRings ? PRESET_BYTE_PATTERNS.filter(p => p.bytes.length === 1) : PRESET_BYTE_PATTERNS;
  const n = patterns.length;
  return patterns.map((pattern, b) => {
    const start = firstCluster + Math.floor((b * clusters) / n);
    const end = firstCluster + Math.floor(((b + 1) * clusters) / n);
    const firstLba = start * SECTORS_PER_CLUSTER;
    return {
      pattern,
      firstCluster: start,
      clusterCount: end - start,
      firstLba,
      psnStart: fp.firstPsn + firstLba,
      psnEnd: fp.firstPsn + end * SECTORS_PER_CLUSTER - 1,
      rStartMm: fp.geometry.radiusAfterClusters(start),
      rEndMm: fp.geometry.radiusAfterClusters(end),
    };
  });
}

export function discRegion(kind: DiscRegion["kind"], firstCluster: number, clusterCount: number,
                           format: DiscFormat = "bdr", cdCalibration?: CdCalibration, fp = formatParams(format, cdCalibration)): DiscRegion {
  const firstLba = firstCluster * SECTORS_PER_CLUSTER;
  return {
    kind,
    firstCluster,
    clusterCount,
    firstLba,
    psnStart: fp.firstPsn + firstLba,
    psnEnd: fp.firstPsn + (firstCluster + clusterCount) * SECTORS_PER_CLUSTER - 1,
    rStartMm: fp.geometry.radiusAfterClusters(firstCluster),
    rEndMm: fp.geometry.radiusAfterClusters(firstCluster + clusterCount),
  };
}

function sanitizeVolumeId(id: string): string {
  return id.toUpperCase().replace(/[^A-Z0-9_]/g, "_").slice(0, 32);
}

function jolietVolumeName(id: string): string {
  // eslint-disable-next-line no-control-regex
  return id.normalize("NFC").replace(/[*/:;?\\\u0000-\u001f]/g, "_").slice(0, 16);
}

interface MediaLayout {
  fs: IsoFilesystem;
  metadataClusters: number;
  mediaClusters: number;
}

function layoutMedia(media: readonly MediaFileInput[], createdAt: Date): MediaLayout {
  const fs = layoutFilesystem(
    media.map((m, sourceIndex) => ({ path: m.path, sizeBytes: m.sizeBytes, mtime: m.mtime ?? createdAt, sourceIndex })),
  );
  return {
    fs,
    metadataClusters: Math.ceil(fs.metadataEndLba / SECTORS_PER_CLUSTER),
    mediaClusters: Math.ceil(fs.mediaSectors / SECTORS_PER_CLUSTER),
  };
}

/** Planned image plus the private filesystem layout the generator needs. */
interface FullPlan {
  plan: IsoPlan;
  layout: MediaLayout | null;
}

function planFull(options: IsoPlanOptions): FullPlan {
  const fp = formatParams(options.format ?? "bdr", options.cdCalibration, options);
  if (options.contrastRings && (fp.format !== "bdr" || options.mode !== "calibration" || options.clusters < 5))
    throw new Error("Contrast rings require BD-R calibration with at least five clusters");
  const clusters = Math.floor(options.clusters);
  if (!(clusters >= 2) || clusters > fp.maxClusters) {
    throw new RangeError(`clusters must be within 2..${fp.maxClusters}`);
  }
  const mediaPosition = options.mediaPosition ?? "inner";
  if (mediaPosition !== "inner" && mediaPosition !== "outer") throw new Error(`mediaPosition must be "inner" or "outer"`);
  const totalSectors = clusters * SECTORS_PER_CLUSTER;
  const rawId = options.volumeId ?? (options.mode === "calibration" ? "HOLODISC_CAL" : "HOLODISC");
  const base = {
    mode: options.mode,
    format: fp.format,
    clusters,
    totalSectors,
    totalBytes: totalSectors * BYTES_PER_SECTOR,
    psnStart: fp.firstPsn,
    psnEnd: fp.firstPsn + totalSectors - 1,
    coveredRadiusMm: [fp.innerRadiusMm, fp.geometry.radiusAfterClusters(clusters)] as [number, number],
    volumeId: sanitizeVolumeId(rawId),
    jolietVolumeId: jolietVolumeName(rawId),
    mediaPosition,
  };
  const media = options.media ?? [];

  if (media.length === 0) {
    const files: IsoFileEntry[] = [];
    for (let lba = DATA_START_LBA, i = 0; lba < totalSectors; i++) {
      const sectors = Math.min(MAX_FILE_SECTORS, totalSectors - lba);
      files.push({ name: `HOLO${String(i).padStart(4, "0")}.BIN;1`, lba, sectors, sizeBytes: sectors * BYTES_PER_SECTOR });
      lba += sectors;
    }
    return {
      plan: {
        ...base,
        files,
        bands: options.mode === "calibration" ? calibrationBands(clusters, 0, fp.format, fp, options.contrastRings) : [],
        metadataClusters: 1,
        metadataRegion: discRegion("metadata", 0, 1, fp.format, options.cdCalibration, fp),
        hologramRegion: discRegion("hologram", 1, clusters - 1, fp.format, options.cdCalibration, fp),
        mediaFiles: [],
        mediaBytes: 0,
      },
      layout: null,
    };
  }

  const layout = layoutMedia(media, options.createdAt ?? new Date(0));
  const { metadataClusters, mediaClusters } = layout;
  const hologramClusters = clusters - metadataClusters - mediaClusters;
  if (metadataClusters + mediaClusters + 1 > fp.maxClusters) {
    throw new RangeError(
      `media does not fit on a ${fp.label}: ${metadataClusters} metadata + ${mediaClusters} media clusters leave no room for a hologram band (max ${fp.maxClusters} clusters)`,
    );
  }
  if (hologramClusters < 1) {
    throw new RangeError(
      `${clusters} clusters cannot hold ${metadataClusters} metadata + ${mediaClusters} media clusters plus a hologram band — use at least ${metadataClusters + mediaClusters + 1} clusters`,
    );
  }
  const mediaFirst = mediaPosition === "inner" ? metadataClusters : clusters - mediaClusters;
  const hologramFirst = mediaPosition === "inner" ? metadataClusters + mediaClusters : metadataClusters;
  assignFileLbas(layout.fs, mediaFirst * SECTORS_PER_CLUSTER);
  const primaryNames = new Map<string, string>();
  for (const d of layout.fs.primary.dirs) {
    for (const e of d.entries) if (e.node.kind === "file") primaryNames.set(e.node.path, e.idText);
  }
  const mediaFiles = layout.fs.files.map((f) => ({
    path: f.path,
    isoName: primaryNames.get(f.path) ?? f.name,
    lba: f.lba,
    sizeBytes: f.spec.sizeBytes,
    sectors: f.sectors,
    mtime: f.spec.mtime,
  }));
  return {
    plan: {
      ...base,
      files: [],
      bands: options.mode === "calibration" ? calibrationBands(hologramClusters, hologramFirst, fp.format, fp, options.contrastRings) : [],
      metadataClusters,
      metadataRegion: discRegion("metadata", 0, metadataClusters, fp.format, options.cdCalibration, fp),
      mediaRegion: discRegion("media", mediaFirst, mediaClusters, fp.format, options.cdCalibration, fp),
      hologramRegion: discRegion("hologram", hologramFirst, hologramClusters, fp.format, options.cdCalibration, fp),
      mediaFiles,
      mediaBytes: mediaFiles.reduce((s, f) => s + f.sizeBytes, 0),
    },
    layout,
  };
}

export function planIso(options: IsoPlanOptions): IsoPlan {
  return planFull(options).plan;
}

/**
 * Smallest image that holds the metadata, every media file and a generous
 * hologram band (≥ 2048 clusters and at least as large as the data bands),
 * capped at a full single-layer disc.
 */
export function autoFitClusters(media: readonly MediaFileInput[] = [], format: DiscFormat = "bdr"): number {
  const fp = formatParams(format);
  if (media.length === 0) return ISO_SIZE_PRESETS[0].clusters;
  const { metadataClusters, mediaClusters } = layoutMedia(media, new Date(0));
  const data = metadataClusters + mediaClusters;
  if (data + 1 > fp.maxClusters) {
    throw new RangeError(`media needs ${data} clusters — more than a ${fp.label} (${fp.maxClusters}) can hold with a hologram band`);
  }
  return Math.min(fp.maxClusters, data + Math.max(AUTO_FIT_MIN_HOLOGRAM_CLUSTERS, data));
}

/* ------------------------------------------------- ISO-9660 records ---- */

const ascii = (s: string) => Uint8Array.from(s, (c) => c.charCodeAt(0));

export function buildPrimaryVolumeDescriptor(plan: IsoPlan, date: Date): Uint8Array {
  const s = new Uint8Array(BYTES_PER_SECTOR);
  s[0] = 1;
  writeText(s, 1, 5, "CD001");
  s[6] = 1;
  writeText(s, 8, 32, "MACOS");
  writeText(s, 40, 32, plan.volumeId);
  both32(s, 80, plan.totalSectors);
  both16(s, 120, 1);
  both16(s, 124, 1);
  both16(s, 128, BYTES_PER_SECTOR);
  both32(s, 132, 10);
  new DataView(s.buffer).setUint32(140, L_PATH_LBA, true);
  new DataView(s.buffer).setUint32(148, M_PATH_LBA, false);
  s.set(dirRecord(Uint8Array.of(0), ROOT_DIR_LBA, BYTES_PER_SECTOR, 2, date), 156);
  writeText(s, 190, 128, "HOLODISC");
  writeText(s, 318, 128, "HOLODISC");
  writeText(s, 446, 128, plan.format === "cdr700" ? "HOLODISC CD 2D REFLECTIVE ETCHING" : plan.format === "dvdr" ? "HOLODISC DVD-R HOLOGRAM FORGE" : "HOLODISC BD-R HOLOGRAM FORGE");
  writeText(
    s,
    574,
    128,
    plan.format === "dvdr"
      ? "HOLODISC 2.1 ECMA-267 SCRAMBLER-INVERTED"
      : "HOLODISC 0.1 ISO/IEC 30190 SCRAMBLER-INVERTED",
  );
  writeText(s, 702, 37, "");
  writeText(s, 739, 37, "");
  writeText(s, 776, 37, "");
  decDate(s, 813, date);
  decDate(s, 830, date);
  decDate(s, 847, null);
  decDate(s, 864, null);
  s[881] = 1;
  return s;
}

export function buildTerminator(): Uint8Array {
  const s = new Uint8Array(BYTES_PER_SECTOR);
  s[0] = 255;
  writeText(s, 1, 5, "CD001");
  s[6] = 1;
  return s;
}

export function buildPathTable(littleEndian: boolean): Uint8Array {
  const s = new Uint8Array(BYTES_PER_SECTOR);
  s[0] = 1;
  const dv = new DataView(s.buffer);
  dv.setUint32(2, ROOT_DIR_LBA, littleEndian);
  dv.setUint16(6, 1, littleEndian);
  return s;
}

export function buildRootDirectory(plan: IsoPlan, date: Date): Uint8Array {
  const s = new Uint8Array(BYTES_PER_SECTOR);
  let o = 0;
  for (const rec of [
    dirRecord(Uint8Array.of(0), ROOT_DIR_LBA, BYTES_PER_SECTOR, 2, date),
    dirRecord(Uint8Array.of(1), ROOT_DIR_LBA, BYTES_PER_SECTOR, 2, date),
    ...plan.files.map((f) => dirRecord(ascii(f.name), f.lba, f.sizeBytes, 0, date)),
  ]) {
    if (o + rec.length > BYTES_PER_SECTOR) throw new RangeError("root directory overflow");
    s.set(rec, o);
    o += rec.length;
  }
  return s;
}

/* --------------------------------------------------- Pattern streams -- */

interface PatternCursor {
  bytes: number[];
  phase: number;
}

function fillPattern(target: Uint8Array, start: number, count: number, cursor: PatternCursor): void {
  const { bytes } = cursor;
  for (let i = 0; i < count; i++) {
    target[start + i] = bytes[cursor.phase];
    cursor.phase = (cursor.phase + 1) % bytes.length;
  }
}

export type ClusterKind = DiscRegion["kind"];

export interface ClusterChunk {
  clusterIndex: number;
  /** First LBA of the cluster. */
  lba: number;
  /** First PSN of the cluster. */
  psn: number;
  kind: ClusterKind;
  /** 65 536 bytes: 32 logical sectors ready for the image. */
  bytes: Uint8Array;
}

interface MediaRead {
  source: MediaFileInput;
  fileOffset: number;
  length: number;
  outOffset: number;
}

interface ClusterJob {
  chunk: ClusterChunk;
  reads: MediaRead[];
}

const CHUNK_BYTES = 64;

/**
 * Core cluster producer: metadata and pattern sectors are filled in place;
 * media sectors are returned as read requests so the sync and async
 * front-ends can satisfy them their own way.
 */
function* clusterJobs(options: IsoBuildOptions, scratch?: Uint8Array): Generator<ClusterJob, void, unknown> {
  const date = options.createdAt ?? new Date();
  const { plan, layout } = planFull({ ...options, createdAt: date });
  if (options.mode === "hologram" && !options.field) throw new Error("hologram mode requires a multi-view field");
  const media = options.media ?? [];
  const metadata: Map<number, Uint8Array> = layout
    ? serializeFilesystem(layout.fs, { totalSectors: plan.totalSectors, volumeId: plan.volumeId, jolietVolumeId: plan.jolietVolumeId, date })
    : new Map<number, Uint8Array>([
        [PVD_LBA, buildPrimaryVolumeDescriptor(plan, date)],
        [TERMINATOR_LBA, buildTerminator()],
        [L_PATH_LBA, buildPathTable(true)],
        [M_PATH_LBA, buildPathTable(false)],
        [ROOT_DIR_LBA, buildRootDirectory(plan, date)],
      ]);
  const target = new Uint8Array(BYTES_PER_SECTOR);
  const bandOf = (cluster: number) => {
    const bands = plan.bands;
    for (let b = bands.length - 1; b >= 0; b--) if (cluster >= bands[b].firstCluster) return bands[b];
    return bands[0];
  };
  const field = options.field;
  const cell: GratingCell | undefined = field?.cell;
  const carrier: PatternCursor = { bytes: cell ? cell.carrier.bytes : [0xaa], phase: 0 };
  const filler: PatternCursor = { bytes: cell ? cell.filler.bytes : [0xaa], phase: 0 };
  const calCursor: PatternCursor = { bytes: [0xaa], phase: 0 };
  const holo = plan.hologramRegion;
  const [rCov0, rCov1] = layout ? [holo.rStartMm, holo.rEndMm] : plan.coveredRadiusMm;
  const compressed = (options.radialMapping ?? "compressed") === "compressed";
  const mediaRegion = plan.mediaRegion;
  const files = layout?.fs.files ?? [];
  let fileCursor = 0;
  let error = 0;

  const fp = formatParams(plan.format, options.cdCalibration, options);
  const bdTarget = fp.format === "bdr" && options.mode === "hologram" && field ? new FrameWriter({ bright: field.cell.carrier.bytes, dark: field.cell.filler.bytes }) : undefined;
  const controls = options.contrastRings ? new FrameWriter() : undefined;
  const cdGeometry = fp.format === "cdr700" ? fp.geometry : undefined;
  for (let c = 0; c < plan.clusters; c++) {
    // A caller-owned buffer is safe only when a whole artwork cluster is overwritten.
    const reuse = scratch && (bdTarget || controls) && c >= holo.firstCluster && c < holo.firstCluster + holo.clusterCount;
    const out = reuse ? scratch : new Uint8Array(PAYLOAD_BYTES_PER_CLUSTER);
    const clusterLba = c * SECTORS_PER_CLUSTER;
    const inMedia = !!mediaRegion && c >= mediaRegion.firstCluster && c < mediaRegion.firstCluster + mediaRegion.clusterCount;
    const chunk: ClusterChunk = {
      clusterIndex: c,
      lba: clusterLba,
      psn: fp.firstPsn + clusterLba,
      kind: c < plan.metadataClusters ? "metadata" : inMedia ? "media" : "hologram",
      bytes: out,
    };

    if (inMedia) {
      // Real user data: raw bytes, zero-padded; the burner scrambles it and
      // every drive descrambles it on read, so no inversion here.
      const reads: MediaRead[] = [];
      const endLba = clusterLba + SECTORS_PER_CLUSTER;
      while (fileCursor < files.length && files[fileCursor].lba + files[fileCursor].sectors <= clusterLba) fileCursor++;
      for (let i = fileCursor; i < files.length && files[i].lba < endLba; i++) {
        const f = files[i];
        if (f.sectors === 0) continue;
        const startByte = Math.max(clusterLba - f.lba, 0) * BYTES_PER_SECTOR;
        const stopByte = Math.min(f.spec.sizeBytes, (endLba - f.lba) * BYTES_PER_SECTOR);
        if (stopByte <= startByte) continue;
        reads.push({
          source: media[f.spec.sourceIndex],
          fileOffset: startByte,
          length: stopByte - startByte,
          outOffset: (f.lba - clusterLba) * BYTES_PER_SECTOR + startByte,
        });
      }
      yield { chunk, reads };
      continue;
    }

    if (options.mode === "calibration" && fp.format !== "cdr700") {
      const band = bandOf(c);
      if (controls && c >= plan.metadataClusters) {
        controls.frames.fill(band.pattern.bytes[0]);
        controls.write(out, chunk.psn);
        yield { chunk, reads: [] };
        continue;
      }
      if (calCursor.bytes !== band.pattern.bytes) {
        calCursor.bytes = [...band.pattern.bytes];
        calCursor.phase = 0;
      }
    }
    const inHologram = !layout || (c >= holo.firstCluster && c < holo.firstCluster + holo.clusterCount);
    const placed = inHologram ? bdTarget : undefined;
    if (placed && field && fp.format === "bdr") {
      error = placeBdCluster(out, c, fp.geometry, field, compressed, rCov0, rCov1, error, placed, chunk.psn);
      if (c >= plan.metadataClusters) {
        yield { chunk, reads: [] };
        continue;
      }
    }
    const cdTarget = cdGeometry
      ? cdClusterTargets(clusterLba, options.spiralShearTrimDeg ?? 0, (radius, theta) => {
          if (options.mode === "calibration") return sampleCdCalibrationSpoke(radius, theta);
          if (!field || !inHologram) return 0;
          const design = compressed
            ? field.rMinMm + ((radius - rCov0) / Math.max(rCov1 - rCov0, 1e-9)) * (field.rMaxMm - field.rMinMm)
            : radius;
          return sampleField(field, design, theta);
        }, cdGeometry)
      : undefined;
    for (let s = 0; s < SECTORS_PER_CLUSTER; s++) {
      const lba = clusterLba + s;
      const off = s * BYTES_PER_SECTOR;
      const meta = metadata.get(lba);
      if (meta) {
        out.set(meta, off);
        continue;
      }
      if (placed) continue;
      if (cdTarget && cdGeometry) {
        writeCdPayload(cdTarget, s, out, cdGeometry.recorderPhase);
        continue;
      }
      if (options.mode === "calibration") {
        fillPattern(target, 0, BYTES_PER_SECTOR, calCursor);
      } else if (field && !inHologram) {
        // Metadata-cluster tail around the filesystem: TIR dark field.
        fillPattern(target, 0, BYTES_PER_SECTOR, filler);
      } else if (field) {
        const loc = fp.geometry.locateSector(lba);
        const rDesign = compressed
          ? field.rMinMm + ((loc.radiusMm - rCov0) / Math.max(rCov1 - rCov0, 1e-9)) * (field.rMaxMm - field.rMinMm)
          : loc.radiusMm;
        const rSample = layout ? Math.max(field.rMinMm, Math.min(rDesign, field.rMaxMm - 1e-9)) : Math.min(rDesign, field.rMaxMm - 1e-9);
        for (let k = 0; k < BYTES_PER_SECTOR; k += CHUNK_BYTES) {
          const arcMm = (k / BYTES_PER_SECTOR) * fp.geometry.sectorLengthMm;
          const theta = loc.thetaRad + arcMm / loc.radiusMm;
          const brightness = sampleField(field, rSample, theta);
          error += brightness;
          if (error >= 0.5) {
            error -= 1;
            fillPattern(target, k, CHUNK_BYTES, carrier);
          } else {
            fillPattern(target, k, CHUNK_BYTES, filler);
          }
        }
      }
      if (fp.format === "dvdr") {
        invertDvdSectorScramblerInto(target, fp.firstPsn + lba, out, off);
      } else {
        invertSectorScramblerInto(target, fp.firstPsn + lba, out, off);
      }
    }
    yield { chunk, reads: [] };
  }
}

function applyRead(read: MediaRead, data: Uint8Array, out: Uint8Array): void {
  if (!(data instanceof Uint8Array) || data.length !== read.length) {
    throw new Error(`media file "${read.source.path}" returned ${data?.length ?? 0} bytes at offset ${read.fileOffset}; expected ${read.length}`);
  }
  out.set(data, read.outOffset);
}

const isThenable = (v: unknown): v is PromiseLike<unknown> => typeof (v as PromiseLike<unknown> | null)?.then === "function";

/**
 * Stream the image one 64 KiB cluster at a time so full-layer images never
 * need to be resident in memory. Media sources must read synchronously here;
 * use `generateIsoClustersAsync` for Promise-based sources (browser `File`).
 */
export function* generateIsoClusters(options: IsoBuildOptions): Generator<ClusterChunk, void, unknown> {
  for (const job of clusterJobs(options)) {
    for (const read of job.reads) {
      const data = read.source.readSlice(read.fileOffset, read.length);
      if (isThenable(data)) {
        throw new Error(`media file "${read.source.path}" reads asynchronously — use generateIsoClustersAsync for Promise-based readSlice`);
      }
      applyRead(read, data, job.chunk.bytes);
    }
    yield job.chunk;
  }
}

/** Async twin of `generateIsoClusters`: awaits each media slice (≤ 64 KiB). */
export async function* generateIsoClustersAsync(options: IsoBuildOptions, borrowedBuffer?: Uint8Array): AsyncGenerator<ClusterChunk, void, unknown> {
  // Opt in only for immediate sinks. With no buffer, all emitted chunks retain ownership.
  for (const job of clusterJobs(options, borrowedBuffer)) {
    for (const read of job.reads) applyRead(read, await read.source.readSlice(read.fileOffset, read.length), job.chunk.bytes);
    yield job.chunk;
  }
}

/** Assemble a complete in-memory image (use the generator for large sizes). */
export function buildIsoImage(options: IsoBuildOptions): Uint8Array {
  const plan = planIso(options);
  const image = new Uint8Array(plan.totalBytes);
  for (const chunk of generateIsoClusters(options)) image.set(chunk.bytes, chunk.clusterIndex * PAYLOAD_BYTES_PER_CLUSTER);
  return image;
}

export interface ParsedIsoFile {
  name: string;
  lba: number;
  size: number;
}

export interface ParsedIso {
  volumeId: string;
  volumeSpaceSize: number;
  logicalBlockSize: number;
  rootLba: number;
  /** Primary-tree files; nested entries use `DIR/SUB/NAME.EXT;1` paths. */
  files: ParsedIsoFile[];
  /** Joliet SVD (exact names, `;1` stripped) when present. */
  jolietVolumeId?: string;
  jolietRootLba?: number;
  jolietFiles?: { path: string; lba: number; size: number }[];
}

/** Minimal ISO-9660 + Joliet reader used by tests and the CLI to verify output. */
export function parseIso(image: Uint8Array): ParsedIso {
  const pvd = image.subarray(PVD_LBA * BYTES_PER_SECTOR, (PVD_LBA + 1) * BYTES_PER_SECTOR);
  const text = (a: Uint8Array) => String.fromCharCode(...a).trimEnd();
  if (pvd[0] !== 1 || text(pvd.subarray(1, 6)) !== "CD001") throw new Error("missing primary volume descriptor");
  const dv = new DataView(pvd.buffer, pvd.byteOffset, pvd.byteLength);
  const rootLba = dv.getUint32(156 + 2, true);
  const rootSize = dv.getUint32(156 + 10, true);
  const result: ParsedIso = {
    volumeId: text(pvd.subarray(40, 72)),
    volumeSpaceSize: dv.getUint32(80, true),
    logicalBlockSize: dv.getUint16(128, true),
    rootLba,
    files: readDirectoryTree(image, rootLba, rootSize, false).map((f) => ({ name: `${f.path};1`, lba: f.lba, size: f.size })),
  };
  for (let lba = PVD_LBA + 1; (lba + 1) * BYTES_PER_SECTOR <= image.length; lba++) {
    const vd = image.subarray(lba * BYTES_PER_SECTOR, (lba + 1) * BYTES_PER_SECTOR);
    if (text(vd.subarray(1, 6)) !== "CD001" || vd[0] === 255) break;
    if (vd[0] !== 2 || vd[88] !== JOLIET_ESCAPE[0] || vd[89] !== JOLIET_ESCAPE[1] || vd[90] !== JOLIET_ESCAPE[2]) continue;
    const jdv = new DataView(vd.buffer, vd.byteOffset, vd.byteLength);
    const jRoot = jdv.getUint32(156 + 2, true);
    let name = "";
    for (let i = 40; i < 72; i += 2) name += String.fromCharCode((vd[i] << 8) | vd[i + 1]);
    result.jolietVolumeId = name.trimEnd();
    result.jolietRootLba = jRoot;
    result.jolietFiles = readDirectoryTree(image, jRoot, jdv.getUint32(156 + 10, true), true).map(({ path, lba: l, size }) => ({ path, lba: l, size }));
    break;
  }
  return result;
}

export function isMetadataLba(lba: number): boolean {
  return METADATA_LBAS.has(lba);
}

/* --------------------------------------------------- Burn commands ---- */

export interface BurnCommands {
  xorriso: string;
  cdrskin: string;
  findDrive: string;
  checklist: string[];
  warnings: string[];
}

export function shellQuote(value: string): string {
  return /^[A-Za-z0-9_./:=@-]+$/.test(value) ? value : `'${value.replace(/'/g, `'\\''`)}'`;
}

export function buildBurnCommands(isoFilename: string, drivePath: string, format: DiscFormat = "bdr"): BurnCommands {
  const iso = shellQuote(isoFilename);
  const dev = shellQuote(drivePath);
  if (format === "cdr700") {
    return {
      xorriso: `xorriso -as cdrecord -v dev=${dev} -tao -data -nopad ${iso}`,
      cdrskin: `cdrskin -v dev=${dev} -tao -data -nopad ${iso}`,
      findDrive: "xorriso -devices",
      checklist: ["Use a blank CD-R or CD-RW and a single Mode 1 data track."],
      warnings: [],
    };
  }
  return {
    xorriso: `xorriso -as cdrecord -v dev=${dev} -dao ${iso}`,
    cdrskin: `cdrskin -v dev=${dev} stream_recording=on -dao ${iso}`,
    findDrive: "xorriso -devices",
    checklist: [
      "Check the drive and media together. A BU40N enclosure or Pioneer model name alone does not establish optical compatibility.",
      "25 GB single-layer BD-R HTL media (Verbatim MKM or Maxell BR25PPLWPB.10S RITEK HTL), unformatted",
      "Single-session DAO write with no spare areas (LBA 0 → PSN 0x00100000) at 2×–4×",
      "On macOS: burn directly in HoloDisc (IOKit SCSI); on Windows: HoloDisc Desktop (Win32 SPTI); on Linux: HoloDisc Desktop (SG_IO on /dev/sr0) or xorriso / cdrskin",
      "Quit Finder burn prompts and eject other optical media before burning",
    ],
    warnings: [
      "Do not use Finder burn (it wraps the .iso inside a filesystem instead of writing raw sequential sectors), hdiutil burn or drutil: they cannot keep BD-R defect management off",
      "Do not use LTH (low-to-high organic dye) media: the inverted mark polarity breaks the grating model",
      "Do not use BD-RE or any formatted spare-area media: cluster remapping tears the hologram",
      "A drive can ignore stream_recording=on. Confirm the disc is unformatted with no spare areas before writing. A separate data readback cannot measure optical contrast.",
    ],
  };
}

/** CLI equivalent of a browser export (for images above the Blob limit). */
export function buildCliCommand(opts: { mediaPaths: string[]; mediaPosition: MediaPosition; clusters: number; out?: string; model?: string }): string {
  const parts = ["holodisc encode"];
  if (opts.model) parts.push(`--model ${shellQuote(opts.model)}`);
  for (const p of opts.mediaPaths) parts.push(`--media ${shellQuote(p)}`);
  if (opts.mediaPaths.length) parts.push(`--media-position ${opts.mediaPosition}`);
  parts.push(opts.clusters === FULL_DISC_CLUSTERS ? "--full-disc" : `--clusters ${opts.clusters}`);
  parts.push(`--out ${shellQuote(opts.out ?? "holodisc.iso")}`);
  return parts.join(" ");
}
