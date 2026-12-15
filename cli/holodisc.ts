#!/usr/bin/env node
/**
 * HoloDisc CLI — `npx tsx src/cli/holodisc.ts <spectrum|calibrate|encode>`.
 */
import {
  CD_CALIBRATION_SPOKE,
  CD_CLUSTERS,
  CD_EFFECT_DESCRIPTION,
  CD_EFFECT_LABEL,
  cdClustersToRadius,
} from "../core/optical/cd";
import { closeSync, openSync, readdirSync, readFileSync, readSync, statSync, writeSync } from "node:fs";
import { writeSolid } from "./solid";
import { diagnoseImage } from "./diagnose";
import { matchMediaId, parseStock } from "../core/optical/bdStock";
import { basename, join, resolve } from "node:path";
import { analyzeBytePattern, parseHexBytes } from "../core/optical/channel";
import { compareBdVsDvdTir, spectrumToCieXyzSrgb, transitionsToUm } from "../core/optical/optics";
import { modelMesh, parseObjMesh, projectMultiviewField, type ModelId } from "../core/optical/multiview";
import {
  autoFitClusters,
  buildBurnCommands,
  FULL_DISC_CLUSTERS,
  FULL_DVD_CLUSTERS,
  generateIsoClustersAsync,
  parseIso,
  planIso,
  type DiscFormat,
  type IsoBuildOptions,
  type IsoPlan,
  type MediaFileInput,
  type MediaPosition,
} from "../core/optical/isoWriter";
import { CHANNEL_BIT_LENGTH_NM, PAYLOAD_BYTES_PER_CLUSTER } from "../core/optical/params";

import { parseArgs, str, type Flags } from "./args";

function int(flags: Flags, key: string, fallback: number): number {
  const v = flags[key];
  if (typeof v !== "string") return fallback;
  const n = Number(v);
  if (!Number.isInteger(n) || n <= 0) throw new Error(`--${key} must be a positive integer`);
  return n;
}

const pct = (v: number) => `${(v * 100).toFixed(2)}%`;
const hex = (n: number, w = 2) => `0x${n.toString(16).toUpperCase().padStart(w, "0")}`;

function bar(value: number, max: number, width = 32): string {
  const n = max > 0 ? Math.round((value / max) * width) : 0;
  return "█".repeat(n) + "·".repeat(width - n);
}

function spectrum(flags: Flags): void {
  const bytes = typeof flags.hex === "string" ? parseHexBytes(flags.hex) : parseHexBytes(str(flags, "byte", "0xAA"));
  const { waveform, dcBits, rmtrSubstitutions } = analyzeBytePattern(bytes, { frames: 2 });
  const label = bytes.map((b) => hex(b)).join(" ");
  console.log(`HoloDisc 1-7PP spectrum — Q carrier ${label}`);
  console.log(`  ${waveform.channelBits.length} channel bits · 2 recording frames · ${dcBits.length} DC-control bits · ${rmtrSubstitutions} RMTR substitutions`);
  console.log("  Run-length histogram:");
  const max = Math.max(...waveform.histogram.counts.slice(2, 9));
  for (let t = 2; t <= 8; t++) {
    const c = waveform.histogram.counts[t];
    console.log(`    ${t}T  ${bar(c, max)} ${String(c).padStart(5)}  ${pct(waveform.histogram.total ? c / waveform.histogram.total : 0)}`);
  }
  console.log(`  RLL(1,7): ${waveform.rllOk ? "OK" : "VIOLATION"} (runs ${waveform.minRun}T–${waveform.maxRun}T)`);
  console.log(`  Transition density: ${pct(waveform.transitionDensity)}  ·  dominant ${waveform.dominantRun}T  ·  period ${waveform.dominantPeriodUm.toFixed(3)} µm`);
  const lenUm = (waveform.channelBits.length * CHANNEL_BIT_LENGTH_NM) / 1000;
  const color = spectrumToCieXyzSrgb(transitionsToUm(waveform.transitions), lenUm);
  const cmp = compareBdVsDvdTir(waveform.transitions, waveform.channelBits.length);
  console.log(`  First-order colour @Δu=0.6: ${color.hex} (linear RGB ${color.linearRgb.map((c) => c.toFixed(3)).join(", ")})  peak ${color.peakWavelengthNm.toFixed(0)} nm`);
  console.log(`  Pattern energy: escaping ${pct(color.escapingFraction)} · TIR waveguide ${pct(color.tirFraction)} · evanescent ${pct(color.evanescentFraction)}`);
  console.log(`  Track glare: BD-R escaping ${pct(cmp.bd.escapingFraction)} vs DVD ${pct(cmp.dvd.escapingFraction)}  (×${cmp.glareRatio.toFixed(1)})`);
  console.log(`  BD TIR fraction ${pct(cmp.bd.tirFraction)} vs DVD ${pct(cmp.dvd.tirFraction)}; BD escapes only beyond ${cmp.bd.firstEscapeIncidenceDeg}° incidence`);
  if (cmp.pattern) console.log(`  Same carrier on DVD: escaping ${pct(cmp.pattern.dvd.escapingFraction)} (${cmp.pattern.dvd.hex})`);
}

async function writeIso(options: IsoBuildOptions, out: string): Promise<{ bytes: number; ms: number }> {
  const t0 = performance.now();
  const fd = openSync(out, options.contrastRings ? "wx" : "w");
  let bytes = 0;
  try {
    for await (const chunk of generateIsoClustersAsync(options, new Uint8Array(PAYLOAD_BYTES_PER_CLUSTER))) {
      for (let pos = 0; pos < chunk.bytes.length;) {
        const n = writeSync(fd, chunk.bytes, pos, chunk.bytes.length - pos);
        if (!n) throw new Error("Incomplete ISO write");
        pos += n;
      }
      bytes += chunk.bytes.length;
    }
  } finally {
    closeSync(fd);
  }
  return { bytes, ms: performance.now() - t0 };
}

/** Re-read only the metadata clusters (PVD/SVD, path tables, directories). */
function verifyIso(out: string, metadataClusters = 1): void {
  const head = new Uint8Array(metadataClusters * PAYLOAD_BYTES_PER_CLUSTER);
  const fd = openSync(out, "r");
  try {
    readSync(fd, head, 0, head.length, 0);
  } finally {
    closeSync(fd);
  }
  const iso = parseIso(head);
  const list = iso.jolietFiles
    ? `${iso.jolietFiles.length} Joliet file(s): ${iso.jolietFiles.slice(0, 8).map((f) => `${f.path}@LBA${f.lba}`).join(", ")}${iso.jolietFiles.length > 8 ? ", …" : ""}`
    : `${iso.files.length} file(s): ${iso.files.map((f) => `${f.name}@LBA${f.lba}`).join(", ")}`;
  console.log(`  ISO-9660${iso.jolietFiles ? " + Joliet" : ""} verified: volume "${iso.jolietVolumeId ?? iso.volumeId}", ${iso.volumeSpaceSize} sectors × ${iso.logicalBlockSize} B, ${list}`);
}

/* ------------------------------------------------------------- media --- */

const SLICE_BYTES = 64 * 1024;

/** Expand `--media` paths: files mount at the root, folders keep their name. */
function collectMedia(paths: string[]): MediaFileInput[] {
  const found: { disc: string; abs: string; size: number; mtime: Date }[] = [];
  const walk = (abs: string, disc: string) => {
    const st = statSync(abs);
    if (st.isDirectory()) {
      for (const name of readdirSync(abs).sort()) {
        if (name === ".DS_Store") continue;
        walk(join(abs, name), `${disc}/${name}`);
      }
    } else if (st.isFile()) {
      found.push({ disc, abs, size: st.size, mtime: st.mtime });
    }
  };
  for (const p of paths) {
    const abs = resolve(p);
    walk(abs, basename(abs));
  }
  // One cached descriptor: reads arrive sequentially, file by file.
  let open: { abs: string; fd: number } | null = null;
  const fdFor = (abs: string) => {
    if (open?.abs === abs) return open.fd;
    if (open) closeSync(open.fd);
    open = { abs, fd: openSync(abs, "r") };
    return open.fd;
  };
  process.once("exit", () => open && closeSync(open.fd));
  return found.map((f) => ({
    path: f.disc,
    sizeBytes: f.size,
    mtime: f.mtime,
    readSlice(offset: number, length: number) {
      const buf = new Uint8Array(length);
      const fd = fdFor(f.abs);
      for (let done = 0; done < length; ) {
        const n = readSync(fd, buf, done, Math.min(SLICE_BYTES, length - done), offset + done);
        if (n <= 0) throw new Error(`${f.abs} shrank while reading (offset ${offset + done})`);
        done += n;
      }
      return buf;
    },
  }));
}

const mib = (n: number) => `${(n / 1048576).toFixed(2)} MiB`;

function printBands(plan: IsoPlan): void {
  const m = plan.mediaRegion;
  const h = plan.hologramRegion;
  if (m) {
    console.log(
      `  Media band (${plan.mediaPosition}): r ${m.rStartMm.toFixed(4)}–${m.rEndMm.toFixed(4)} mm · ${plan.mediaFiles.length} file(s) · ${plan.mediaBytes.toLocaleString()} B (${mib(plan.mediaBytes)}) · clusters ${m.firstCluster}–${m.firstCluster + m.clusterCount - 1} · PSN ${hex(m.psnStart, 8)}–${hex(m.psnEnd, 8)}`,
    );
  }
  console.log(`  Metadata: ${plan.metadataClusters} cluster(s) · PVD 16${m ? " · Joliet SVD 17 · terminator 18" : " · terminator 17"}`);
  console.log(
    `  Hologram band: r ${h.rStartMm.toFixed(4)}–${h.rEndMm.toFixed(4)} mm · clusters ${h.firstCluster}–${h.firstCluster + h.clusterCount - 1} · PSN ${hex(h.psnStart, 8)}–${hex(h.psnEnd, 8)}`,
  );
}

function printBurn(out: string, drive: string, format: DiscFormat): void {
  const burn = buildBurnCommands(out, drive, format);
  console.log("  Burn (HoloDisc for macOS via native IOKit SCSI, or Linux xorriso / cdrskin):");
  console.log(`    ${burn.findDrive}`);
  console.log(`    ${burn.xorriso}`);
  console.log(`    ${burn.cdrskin}`);
  for (const w of burn.warnings) console.log(`    ! ${w}`);
}

function parseFormat(flags: Flags): DiscFormat {
  const raw = str(flags, "format", "bdr").toLowerCase();
  if (raw === "bdr" || raw === "bd-r" || raw === "bluray") return "bdr";
  if (raw === "dvdr" || raw === "dvd-r" || raw === "dvd+r" || raw === "dvd") return "dvdr";
  if (["cdr700", "cdr", "cd-r", "cd-rw"].includes(raw)) return "cdr700";
  throw new Error("--format must be bdr|dvdr|cdr700");
}

function stockOptions(flags: Flags, format: DiscFormat) {
  if (flags.stock !== undefined && format !== "bdr") throw new Error("--stock requires BD-R");
  if (flags.shear === true || flags.stock === true) throw new Error("Missing shear or stock value");
  const spiralShearTrimDeg = Number(str(flags, "shear", "0"));
  if (!Number.isFinite(spiralShearTrimDeg)) throw new Error("Invalid shear");
  return { bdStock: parseStock(str(flags, "stock", "standard")), spiralShearTrimDeg };
}

async function calibrate(flags: Flags): Promise<void> {
  const format = parseFormat(flags);
  if (flags.rings !== undefined && (format !== "bdr" || flags.rings !== true || flags.clusters || flags["full-disc"]))
    throw new Error("Use --rings alone for a 2 GiB BD-R contrast test");
  if (flags["full-disc"] && (flags.clusters || flags["full-disc"] !== true)) throw new Error("Use --full-disc alone or specify --clusters");
  const clusters = flags.rings ? 32768 : flags["full-disc"]
    ? (format === "cdr700" ? CD_CLUSTERS : format === "dvdr" ? FULL_DVD_CLUSTERS : FULL_DISC_CLUSTERS)
    : int(flags, "clusters", format === "cdr700" ? cdClustersToRadius(45) : 64);
  const out = resolve(str(flags, "out", format === "dvdr" ? "holodisc-dvdr-calibration.iso" : "holodisc-calibration.iso"));
  const options: IsoBuildOptions = { mode: "calibration", format, clusters, contrastRings: flags.rings === true, ...stockOptions(flags, format) };
  const plan = planIso(options);
  const { bytes, ms } = await writeIso(options, out);
  if (format === "bdr" && plan.coveredRadiusMm[1] - plan.coveredRadiusMm[0] < 1)
    console.warn("This band is under 1 mm wide. Use calibrate --rings for a visible-width contrast test.");
  if (format === "cdr700") {
    console.log(`${CD_CALIBRATION_SPOKE} · ${CD_EFFECT_LABEL} → ${out}`);
    console.log(`  ${CD_EFFECT_DESCRIPTION}`);
  } else {
    console.log(`HoloDisc calibration disc (${format === "dvdr" ? "DVD-R 4.7 GB" : "BD-R 25 GB"}) → ${out}`);
  }
  console.log(`  ${clusters} clusters · ${plan.totalSectors} sectors · ${(bytes / 1048576).toFixed(2)} MiB in ${ms.toFixed(0)} ms`);
  console.log(`  PSN ${hex(plan.psnStart, 8)}–${hex(plan.psnEnd, 8)} · r ${plan.coveredRadiusMm[0].toFixed(4)}–${plan.coveredRadiusMm[1].toFixed(4)} mm`);
  if (plan.bands.length) console.log("  Ring   Pattern          Clusters   PSN start    PSN end      r start    r end");
  for (const b of plan.bands) {
    console.log(
      `  ${String(plan.bands.indexOf(b) + 1).padEnd(6)} ${b.pattern.label.padEnd(16)} ${String(b.clusterCount).padStart(8)}   ${hex(b.psnStart, 8)}   ${hex(b.psnEnd, 8)}   ${b.rStartMm.toFixed(4)}    ${b.rEndMm.toFixed(4)}`,
    );
  }
  verifyIso(out);
  printBurn(out, str(flags, "drive", "/dev/sr0"), format);
}

async function encode(flags: Flags): Promise<void> {
  const format = parseFormat(flags);
  const views = format === "cdr700" ? 1 : int(flags, "views", 16);
  const media = collectMedia(Array.isArray(flags.media) ? flags.media : []);
  const mediaPosition = str(flags, "media-position", "inner") as MediaPosition;
  if (mediaPosition !== "inner" && mediaPosition !== "outer") throw new Error("--media-position must be inner|outer");
  if (flags["full-disc"] && typeof flags.clusters === "string") throw new Error("use either --clusters or --full-disc");
  const fullClusters = format === "cdr700" ? CD_CLUSTERS : format === "dvdr" ? FULL_DVD_CLUSTERS : FULL_DISC_CLUSTERS;
  const clusters = flags["full-disc"] ? fullClusters : typeof flags.clusters === "string" ? int(flags, "clusters", 64) : media.length ? autoFitClusters(media, format) : 64;
  const volumeId = typeof flags.volume === "string" ? flags.volume : undefined;
  const createdAt = new Date();
  const out = resolve(str(flags, "out", format === "dvdr" ? "holodisc-dvdr.iso" : "holodisc.iso"));
  const mesh = typeof flags.obj === "string" ? parseObjMesh(readFileSync(flags.obj, "utf8"), basename(flags.obj)) : modelMesh(str(flags, "model", "star") as ModelId);
  if (!["star", "crystal", "torus"].includes(str(flags, "model", "star")) && typeof flags.obj !== "string") throw new Error("--model must be star|crystal|torus");
  const field = projectMultiviewField(mesh, {
    views,
    rMinMm: Number(str(flags, "rmin", "24")),
    rMaxMm: Number(str(flags, "rmax", "58")),
    lightElevationDeg: Number(str(flags, "elevation", "35")),
  });
  const iso: IsoBuildOptions = { mode: "hologram", format, clusters, field, media, mediaPosition, volumeId, createdAt, ...stockOptions(flags, format) };
  const plan = planIso(iso);
  const { bytes, ms } = await writeIso(iso, out);
  const deg = (v: number | null) => (v === null ? "trapped (TIR)" : `${v.toFixed(2)}°`);
  if (format === "cdr700") {
    console.log(`CD-R / CD-RW · ${CD_EFFECT_LABEL} → ${out}`);
    console.log(`  ${CD_EFFECT_DESCRIPTION}`);
  } else {
    console.log(`HoloDisc hologram (${format === "dvdr" ? "DVD-R 4.7 GB · ECMA-267" : "BD-R 25 GB · ISO/IEC 30190"}) → ${out}`);
    console.log(`  Model "${mesh.name}" · ${mesh.indices.length / 3} triangles · ${views} views · field ${field.radialBins}×${field.angularBins} (r×θ) over ${field.rMinMm}–${field.rMaxMm} mm`);
    console.log(`  Carrier ${field.cell.carrier.label} (Λt ${field.cell.carrier.periodUm.toFixed(3)} µm) · dark field ${field.cell.filler.label}`);
    console.log(`  +1 lobe ${deg(field.lobes.plusOneDeg)} · −1 lobe ${deg(field.lobes.minusOneDeg)} · twin separation ${field.lobes.twinSeparationDeg === null ? "n/a" : field.lobes.twinSeparationDeg.toFixed(2) + "°"} · conjugate across hub (+180°)`);
    console.log(`  Optical angular spread (400–700 nm, +1): ${field.lobes.plusOneDispersionDeg.toFixed(2)}° · glint wedge ${field.glintWedgeDeg.toFixed(2)}° vs view slot ${field.viewSlotDeg.toFixed(2)}° (crosstalk ×${field.crosstalk.toFixed(2)})${field.blurWarning ? " ⚠ angular blur" : ""}`);
    console.log(`  TIR black dark-field ratio ${pct(field.darkFieldRatio)} · carrier escaping ${pct(field.cell.carrier.escapingFraction)} vs dark ${pct(field.cell.filler.escapingFraction)}`);
  }
  console.log(`  ${clusters} clusters · ${(bytes / 1048576).toFixed(2)} MiB in ${ms.toFixed(0)} ms · PSN ${hex(plan.psnStart, 8)}–${hex(plan.psnEnd, 8)} · r ${plan.coveredRadiusMm[0].toFixed(4)}–${plan.coveredRadiusMm[1].toFixed(4)} mm`);
  console.log(`  Cluster = ${PAYLOAD_BYTES_PER_CLUSTER} B payload; design radius compressed onto the ${media.length ? "hologram" : "covered"} band`);
  printBands(plan);
  verifyIso(out, plan.metadataClusters);
  printBurn(out, str(flags, "drive", "/dev/sr0"), format);
}

const HELP = `HoloDisc — BD-R and DVD-R holograms, CD-R and CD-RW 2D Reflective Etching

Usage:
  holodisc drive-test --stock cmcmagBA5 [--verify-shear DEG] (--plan | --out test.iso)
  holodisc analyze-photo --input disc.jpg
  holodisc full-parallax --calibration --out controls.iso
  holodisc full-parallax --input recipe.json --slip-um-per-turn N [--shear DEG] --out full.iso
  holodisc create    --input recipe.json --out New.holodisc
  holodisc diagnose --input image.iso [--readback saved-disc.iso] [--media-id "CMCMAG BA5"]
  holodisc spectrum  [--byte 0xAA | --hex 0B72]
  holodisc calibrate [--format bdr|dvdr|cdr700] [--clusters N | --rings | --full-disc] [--stock NAME] [--shear DEGREES] [--out path.iso] [--drive /dev/sr0]
  holodisc encode    [--format bdr|dvdr|cdr700] [--model star|crystal|torus | --obj file.obj] [--views N]
                     [--clusters N | --full-disc] [--stock NAME] [--shear DEGREES] [--rmin 24] [--rmax 58] [--elevation 35]
                     [--media <file|folder>]… [--media-position inner|outer] [--volume NAME]
                     [--out path.iso] [--drive /dev/sr0]

  BD-R stock: standard (default), cmcmagBA5, verbatimHTL, verbatimMKM, ritekHTL,
    verbatIMeBX6A031 (MK-BX6A031 S-0824 only) or measured inner_mm,outer_mm.
  calibrate --rings writes a 2 GiB test ISO. It does not write a disc.
  --media is repeatable: a file mounts at the disc root, a folder keeps its name
  (--media ./BDMV --media ./CERTIFICATE → /BDMV/…, /CERTIFICATE/…). Without
  --clusters / --full-disc the image auto-fits metadata + media + a ≥128 MiB
  hologram band. --full-disc writes 381 856 clusters (25 GB BD-R) or 71 722
  paired clusters (4.7 GB DVD-R with --format dvdr). CD-R uses 11 245 clusters.
  With --format cdr700, calibrate writes the CD-RW Calibration Spoke.
`;

async function main(): Promise<void> {
  const { command, flags } = parseArgs(process.argv.slice(2));
  if (command === "drive-test" || command === "full-parallax") {
    const { driveTestImage, experimentalBA5 } = await import("./opticalImages");
    if (command === "drive-test") driveTestImage(flags);
    else experimentalBA5(flags);
  } else if (command === "analyze-photo") {
    if (typeof flags.input !== "string" || Object.keys(flags).length !== 1)
      throw new Error("Use analyze-photo --input disc.jpg");
    const { readDrivePhoto } = await import("./readDrivePhoto");
    const report = await readDrivePhoto(flags.input);
    console.log(JSON.stringify(report));
    if ("status" in report) process.exitCode = 1; // No usable calibration to pipe to an encoder.
  } else if (command === "create") {
    if (Object.keys(flags).some(key => key !== "input" && key !== "out")) throw new Error("Unexpected create flag");
    writeSolid(str(flags, "input", ""), str(flags, "out", ""), modelMesh);
  } else if (command === "diagnose") {
    if (typeof flags.input !== "string" || flags.readback === true || flags["media-id"] === true ||
        Object.keys(flags).some(k => !["input", "readback", "media-id"].includes(k)))
      throw new Error("Use diagnose --input image.iso [--readback saved-disc.iso] [--media-id MID]");
    const report = diagnoseImage(flags.input, str(flags, "readback", ""));
    console.log(JSON.stringify({ ...report, suggestedStock: matchMediaId(str(flags, "media-id", "")) }, null, 2));
    if (report.firstClusterDiffers || report.mismatchedPayloadLBAs.length) process.exitCode = 1;
  } else if (command === "spectrum") spectrum(flags);
  else if (command === "calibrate") await calibrate(flags);
  else if (command === "encode") await encode(flags);
  else {
    console.log(HELP);
    if (command !== "help" && command !== "--help") process.exitCode = 1;
  }
}

main().catch((error: unknown) => {
  console.error(`holodisc: ${(error as Error).message}`);
  process.exitCode = 1;
});
