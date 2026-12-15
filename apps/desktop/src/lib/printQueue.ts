import { matchMediaId } from "@holodisc/optical/bdStock";
import { stagingBytes, storageIssue } from "./burnPreflight";
import type { DiscFormat } from "@holodisc/optical/dvd";
import type { BurnProgress, BurnSpeed, DiscProbe, OpticalDrive } from "../tauriBridge";
import { edgeCorrection, profileKey, readProfile, snapshotDriveProfiles, type DriveProfile } from "./driveProfiles";
import { composeBurnField, imageForSubmission, planStudioImage, type StudioImage } from "./studioBurn";

export interface PrintQueueControls {
  jobs: readonly { id: string; title: string; format: DiscFormat; driveName: string; isVirtual: boolean; speed: BurnSpeed }[];
  activeId: string | null;
  auto: boolean;
  countdown: number | null;
  status: string;
  canAdd: boolean;
  addHint?: string;
  canPrint: boolean;
  canAuto: boolean;
  autoHint?: string;
  add: (speed?: BurnSpeed, profile?: DriveProfile) => boolean;
  remove: (id: string) => void;
  printNext: () => void;
  setAuto: (enabled: boolean) => void;
  cancelCountdown: () => void;
}

export function writeSpeedOptions(maxX?: number | null, current?: BurnSpeed, advertised?: readonly BurnSpeed[]): BurnSpeed[] {
  const fixed: Array<[BurnSpeed, number]> = [
    ["x2", 2],
    ["x4", 4],
    ["x6", 6],
  ];
  // 8× is a Settings-only DVD-R default: list it while it is the chosen speed so the
  // highlighted segment always matches the speed the burn really uses.
  if (current === "x8") fixed.push(["x8", 8]);
  const filtered = fixed.filter(([sp, mult]) =>
    (!maxX || mult <= maxX) && (advertised === undefined || (advertised.length === 0 ? sp === "x2" : advertised.includes(sp)))
  ).map(([sp]) => sp);
  if (advertised && filtered.some(speed => Number(speed.slice(1)) === maxX)) return filtered;
  return [...filtered, "max"];
}

export function effectiveWriteSpeed(speed: BurnSpeed, options: BurnSpeed[]): BurnSpeed {
  return options.includes(speed) ? speed : options[0] ?? "x2";
}

export const queueLimit = 20;
const fuseMs = 10_000;
const profiles = { bdr: [0x41], dvdr: [0x11, 0x1b], cdr700: [0x09, 0x0a] };
const capacity = { bdr: 13_000_000, dvdr: 2_400_000, cdr700: 360_000 };
const medium = { bdr: "BD-R", dvdr: "DVD-R or DVD+R", cdr700: "CD-R or CD-RW" };

export type PrintJob = Pick<StudioImage, "doc" | "clusters" | "dvdFrame" | "mediaFiles" | "diskMixtapeFiles" | "mediaPosition"> & {
  id: string;
  title: string;
  format: DiscFormat;
  drive: OpticalDrive;
  driveName: string;
  isVirtual: boolean;
  speed: BurnSpeed;
  ejectAfter: boolean;
  profile?: DriveProfile;
  profiles?: ReadonlyMap<string, DriveProfile>;
  blocks: number;
  hasArtwork: boolean;
  savedAtQueue?: boolean;
  copying: boolean;
  token?: string;
};

function speeds(format: DiscFormat, speed: BurnSpeed, drive: OpticalDrive, probe: DiscProbe | null) {
  const match = probe?.detectedFormat === format ? probe : null;
  return writeSpeedOptions(match?.maxWriteSpeedX, speed,
    format === "bdr" && !drive.isVirtual ? match?.advertisedBdSpeeds ?? [] : undefined);
}

export function printJob(id: string, image: StudioImage, drive: OpticalDrive, probe: DiscProbe | null,
  defaultSpeed: BurnSpeed, ejectAfter: boolean, sheetSpeed?: BurnSpeed, sheetProfile?: DriveProfile): PrintJob {
  // Document history is immutable, including artwork buffers. Keep that identity for tile completion.
  // Never retain an image, composed field or native stream in the queue.
  const { doc, clusters, dvdFrame, mediaFiles, diskMixtapeFiles, mediaPosition } = image;
  const speed = sheetSpeed ?? effectiveWriteSpeed(defaultSpeed, speeds(doc.format, defaultSpeed, drive, probe));
  const key = doc.format === "bdr" ? profileKey(drive, probe, speed) : null;
  let profile = sheetProfile;
  let saved = null;
  if (key) {
    try { saved = readProfile(localStorage, key, doc.mediaPreset); } catch { /* Auto rechecks storage. */ }
  }
  // The sheet can explicitly opt out of a saved calibration.
  if (!sheetSpeed && key) {
    profile = saved ?? edgeCorrection(key, doc, doc.span === "full" && doc.renderStyle === "stereoParallax3D") ?? undefined;
  }
  return {
    id, doc, title: doc.title || "HOLODISC", format: doc.format, clusters, dvdFrame, mediaPosition,
    mediaFiles: mediaFiles.map(file => ({ ...file })), diskMixtapeFiles: diskMixtapeFiles.map(file => ({ ...file })),
    speed, ejectAfter, profile: profile && { ...profile },
    profiles: !key && !drive.isVirtual && speed !== "max" && doc.format === "bdr"
      ? snapshotDriveProfiles(drive, speed, doc.mediaPreset) : undefined,
    drive: { ...drive }, driveName: drive.displayName, isVirtual: drive.isVirtual,
    hasArtwork: image.hasArtwork, savedAtQueue: !!saved,
    blocks: Math.ceil(image.plan.totalBytes / 2048), copying: diskMixtapeFiles.length > 0,
  };
}

function applyQueuedProfile(job: PrintJob, probe: DiscProbe | null) {
  if (job.profile || !job.profiles) return job;
  const key = profileKey(job.drive, probe, job.speed);
  if (!key) return job;
  const profile = job.profiles.get(key) ?? edgeCorrection(key, job.doc,
    job.doc.span === "full" && job.doc.renderStyle === "stereoParallax3D");
  return profile ? { ...job, profile } : job;
}

export function queuedImage(job: PrintJob) {
  const { doc, dvdFrame, clusters, mediaFiles, diskMixtapeFiles, mediaPosition } = job;
  const image = planStudioImage({ doc, dvdFrame, clusters, mediaFiles, diskMixtapeFiles, mediaPosition,
    field: composeBurnField(doc, dvdFrame) });
  return imageForSubmission(doc, image, false, job.profile);
}

export function identifiedDrive(drive: OpticalDrive, format: DiscFormat) {
  if (drive.isVirtual) return drive.id === `virtual://${format}`;
  return !!drive.id && !drive.id.startsWith("virtual://") &&
    !/virtual/i.test([drive.vendor, drive.product, drive.displayName].join(" ")) &&
    [drive.vendor, drive.product, drive.revision].every(s => !!s?.trim() && !/^(unknown|n\/a|-|none)$/i.test(s.trim()));
}

export function matchesWriter(job: PrintJob, drive?: OpticalDrive) {
  return !!drive && identifiedDrive(drive, job.format) && drive.id === job.drive.id &&
    drive.isVirtual === job.drive.isVirtual && drive.vendor === job.drive.vendor &&
    drive.product === job.drive.product && drive.revision === job.drive.revision;
}

// Changing the editor format also changes its virtual drive. A pending
// simulation keeps its original format. Physical drives always match exactly.
export function selectedForJob(job: PrintJob, drive?: OpticalDrive) {
  return matchesWriter(job, drive) || (job.drive.isVirtual && !!drive?.isVirtual
    && drive.id.startsWith("virtual://") && identifiedDrive(job.drive, job.format));
}

export function blankForJob(job: Pick<PrintJob, "drive" | "format" | "blocks" | "speed" | "profile">, probe: DiscProbe) {
  const { drive, format, blocks, speed, profile } = job;
  return !drive.isVirtual && identifiedDrive(drive, format) && probe.ready && !probe.warning && probe.bdPolarity !== "lth" &&
    probe.vendor === drive.vendor && probe.product === drive.product && probe.revision === drive.revision &&
    probe.isBlank && probe.discStatus === 0 && probe.detectedFormat === format && profiles[format].includes(probe.profile) &&
    probe.zeroSpareAreas && probe.trackStartLba === 0 && probe.nwaValid === true && probe.nextWritableAddress === 0 &&
    Number.isSafeInteger(blocks) && blocks > 0 && Number.isSafeInteger(probe.freeBlocks) &&
    probe.freeBlocks! >= blocks && probe.freeBlocks! <= capacity[format] &&
    (probe.capacityBlocks == null || probe.capacityBlocks >= blocks) &&
    (speed === "max" || speeds(format, speed, drive, probe).includes(speed)) &&
    (!profile || profileKey(drive, probe, speed) === profile.key);
}

const calibrationPause = "Auto paused. Saved calibration changed. Review and requeue.";

export function autoPause(job: PrintJob, probe: DiscProbe): string | null {
  if (!job.hasArtwork) return "Auto paused. Files only. Use Print Next to confirm.";
  if (job.format !== "bdr") return null;
  const matched = matchMediaId(probe.mediaId ?? "");
  if (probe.bdPolarity !== "htl" || !matched || matched !== job.doc.mediaPreset) {
    return "Auto paused. Check disc and preset, then choose Print Next.";
  }
  const key = profileKey(job.drive, probe, job.speed);
  if (!key) return "Auto paused. Choose a fixed write speed or use Print Next.";
  if (job.profile && (job.profile.key !== key || job.profile.mediaPreset !== matched || job.profile.photoTrial))
    return calibrationPause;
  // A profile may have been removed or replaced while a different window
  // had the queue open. Recheck at every poll, including the final probe.
  try {
    const raw = localStorage.getItem(key);
    const saved = readProfile({ getItem: () => raw }, key, job.doc.mediaPreset);
    if ((raw !== null && !saved) || !!saved !== !!(job.savedAtQueue || job.profiles?.has(key)) ||
        (saved && (saved.mediaPreset !== matched || saved.spiralShearTrimDeg !== job.profile?.spiralShearTrimDeg)))
      return calibrationPause;
  } catch { return calibrationPause; }
  return null;
}

type QueueIO = {
  freeBytes: () => Promise<number>;
  selected: () => OpticalDrive | undefined;
  available: () => boolean;
  inspect: (id: string) => Promise<{ drive?: OpticalDrive; probe: DiscProbe | null }>;
  submit: (job: PrintJob, probe: DiscProbe | null) => Promise<BurnProgress | undefined>;
  release: (token: string) => void;
  changed: () => void;
};

// All queue mutations, including invalidation of pending reads, are synchronous.
// React re-renders never own a timer deadline or a permission to write.
export class PrintQueue {
  jobs: PrintJob[] = [];
  auto = false;
  activeId: string | null = null;
  countdown: number | null = null;
  status = "";
  checking = false;
  private generation = 0;
  private fuse?: { started: number; last: number; wall: number; signature: string };
  private used = new Map<string, Pick<DiscProbe, "profile" | "mediaId">>();
  private readonly io: QueueIO;

  constructor(io: QueueIO) { this.io = io; }

  add(job: PrintJob) {
    if (this.jobs.length >= queueLimit) return false;
    this.jobs = [...this.jobs, job];
    if (this.jobs.length === 1) this.status = "";
    this.io.changed();
    return true;
  }

  remove(id: string) {
    const job = this.jobs.find(item => item.id === id);
    if (!job || this.activeId === id) return;
    if (this.jobs[0] === job) this.arm(false);
    this.jobs = this.jobs.filter(item => item !== job);
    if (job.token) this.io.release(job.token);
    this.io.changed();
  }

  arm(enabled: boolean, status = "") {
    const head = this.jobs[0];
    this.auto = enabled && !!head && !head.drive.isVirtual && matchesWriter(head, this.io.selected());
    this.reset(status);
  }

  reset(status = "") {
    this.generation++;
    this.fuse = undefined;
    this.countdown = null;
    this.status = status;
    this.io.changed();
  }

  ejected = (id: string) => {
    this.used.delete(id);
    this.reset();
  };

  private interrupted(now: number) {
    // performance.now() can pause during system sleep on some platforms.
    return this.fuse && (now < this.fuse.last || now - this.fuse.last >= 2000 ||
      Date.now() - this.fuse.wall >= 2000);
  }

  async check(manual = false) {
    // The timer keeps ticking even when the previous drive read is pending.
    // Only a probe started after the full grace period can authorize a write.
    const began = performance.now();
    if (!manual && this.fuse) {
      if (!this.io.available() || this.interrupted(began)) this.reset();
      if (this.fuse) {
        this.fuse.last = began;
        this.fuse.wall = Date.now();
        const seconds = Math.max(1, Math.ceil((this.fuse.started + fuseMs - began) / 1000));
        if (seconds !== this.countdown) {
          this.countdown = seconds;
          this.io.changed();
        }
      }
    }
    const job = this.jobs[0];
    if (!job || job.copying || this.activeId || this.checking || (manual ? this.auto : !this.auto) || !this.io.available()) return;
    if (!selectedForJob(job, this.io.selected()) || (!manual && job.drive.isVirtual)) {
      this.arm(false, "Select the queued drive.");
      return;
    }
    const generation = this.generation;
    this.checking = true;
    if (manual) {
      this.status = "Checking the drive and disc…";
      this.io.changed();
    }
    try {
      const required = stagingBytes(job.format, job.isVirtual, !!job.mediaFiles.length, job.blocks * 2048);
      const [{ drive, probe }, free] = await Promise.all([
        this.io.inspect(job.drive.id), required ? this.io.freeBytes().catch(() => null) : null,
      ]);
      if (this.generation !== generation) return;
      if (!this.io.available() || !selectedForJob(job, this.io.selected()) || !matchesWriter(job, drive)) {
        this.arm(false, "Check the selected drive.");
        return;
      }
      const now = performance.now();
      if (now < began || this.interrupted(now)) {
        this.reset("Check the drive and try again.");
        return;
      }
      const spaceError = storageIssue(required, free);
      if (spaceError) return this.arm(false, spaceError);
      const signature = probe && JSON.stringify([probe.profile, probe.mediaId, probe.bdPolarity, probe.freeBlocks, probe.capacityBlocks]);
      if (!job.drive.isVirtual) {
        if (probe && (probe.vendor !== job.drive.vendor || probe.product !== job.drive.product || probe.revision !== job.drive.revision)) {
          this.arm(false, "Check the selected drive.");
          return;
        }
        if (probe && !probe.ready && !probe.isBlank && ([1, 2].includes(probe.discStatus) ||
            (probe.profile === 0 && probe.warning?.includes("0x0000")))) {
          this.used.delete(job.drive.id);
        }
        if (!manual && probe?.isBlank && probe.detectedFormat === job.format && (probe.ready || probe.bdPolarity === "lth")) {
          const paused = autoPause(applyQueuedProfile(job, probe), probe);
          if (paused) return this.arm(false, probe.bdPolarity === "lth" ? "Auto paused. Use a single-layer 25 GB HTL BD-R." : paused);
        }
        if (!probe || !signature || !blankForJob(job, probe)) {
          const message = probe?.warning || `Insert a matching blank ${medium[job.format]}.`;
          if (this.fuse) this.arm(false, message);
          else this.reset(message);
          return;
        }
        // Optional media ID and capacity responses can disappear on a retry.
        // Missing data alone cannot demonstrate that the disc was replaced.
        const used = this.used.get(job.drive.id);
        if (!manual && used && used.profile === probe.profile &&
            (!used.mediaId || !probe.mediaId || used.mediaId === probe.mediaId)) {
          this.reset("Remove the printed disc and insert a new blank.");
          return;
        }
        if (!manual) {
          if (this.fuse && this.fuse.signature !== signature) {
            this.arm(false, "The disc changed.");
            return;
          }
          if (!this.fuse) {
            this.fuse = { started: now, last: now, wall: Date.now(), signature };
            this.countdown = fuseMs / 1000;
            this.status = "";
            this.io.changed();
            return;
          }
          if (began - this.fuse.started < fuseMs) return;
        }
      }
      this.activeId = job.id;
      this.reset();
      const result = await this.io.submit(applyQueuedProfile(job, probe), probe);
      if (result?.stage !== "completed" || !!result.isVirtual !== job.drive.isVirtual) {
        this.arm(false, result?.message || "Print stopped.");
        return;
      }
      this.jobs = this.jobs.slice(1);
      if (job.token) this.io.release(job.token);
      if (result.ejected === true) this.used.delete(job.drive.id);
      else if (!job.drive.isVirtual && probe) this.used.set(job.drive.id, { profile: probe.profile, mediaId: probe.mediaId });
      const next = this.jobs[0];
      if (!next || next.drive.isVirtual || !matchesWriter(next, this.io.selected())) this.arm(false);
    } catch (error) {
      if (generation === this.generation || this.activeId === job.id) this.arm(false, String(error));
    } finally {
      this.activeId = null;
      this.checking = false;
      this.io.changed();
    }
  }
}
