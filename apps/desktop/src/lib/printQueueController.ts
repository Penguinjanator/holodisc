import { useLayoutEffect, useReducer, useRef, useState } from "react";
import {
  isTauriRuntime, listDrives, probeDrive, stagingFreeBytes, releaseQueueFiles, snapshotQueueFiles,
  type BurnProgress, type BurnSpeed, type DiscProbe, type OpticalDrive,
} from "../tauriBridge";
import {
  identifiedDrive, selectedForJob, printJob, PrintQueue, queueLimit, type PrintJob, type PrintQueueControls,
} from "./printQueue";
import type { StudioImage } from "./studioBurn";

type Options = {
  drive?: OpticalDrive;
  probe: DiscProbe | null;
  image: StudioImage | null;
  speed: BurnSpeed;
  ejectAfter: boolean;
  paused: boolean;
  busy: () => boolean;
  submit: (job: PrintJob, probe: DiscProbe | null) => Promise<BurnProgress | undefined>;
  report: (error: unknown) => void;
};

export function usePrintQueue(options: Options): PrintQueueControls & { ejected: (id: string) => void } {
  const [, update] = useReducer(value => value + 1, 0);
  const current = useRef(options);
  const sequence = useRef(0);
  const mounted = useRef(false);
  const [queue] = useState(() => new PrintQueue({
    selected: () => current.current.drive,
    available: () => mounted.current && !document.hidden && document.hasFocus() && !current.current.paused && !current.current.busy(),
    inspect: async id => {
      const drive = (await listDrives()).find(item => item.id === id);
      return { drive, probe: drive && !drive.isVirtual ? await probeDrive(id) : null };
    },
    freeBytes: stagingFreeBytes,
    submit: (job, probe) => current.current.submit(job, probe),
    release: token => { void releaseQueueFiles(token).catch(current.current.report); },
    changed: () => { if (mounted.current) update(); },
  }));
  const { drive, image, speed, probe, ejectAfter, paused } = options;
  const head = queue.jobs[0];
  const selected = !!head && selectedForJob(head, drive);
  const busy = options.busy();
  useLayoutEffect(() => { current.current = options; });
  useLayoutEffect(() => {
    mounted.current = true;
    const visibility = () => {
      if (!queue.activeId && (queue.checking || queue.countdown !== null)) queue.reset();
    };
    document.addEventListener("visibilitychange", visibility);
    window.addEventListener("blur", visibility);
    return () => {
      mounted.current = false;
      queue.arm(false);
      document.removeEventListener("visibilitychange", visibility);
      window.removeEventListener("blur", visibility);
    };
  }, [queue]);
  useLayoutEffect(() => {
    if (!selected && queue.auto) queue.arm(false);
    if (paused || busy || !selected) {
      if (!queue.activeId && (queue.checking || queue.countdown !== null)) queue.reset();
      return;
    }
    if (!queue.auto) return;
    const timer = window.setInterval(() => void queue.check(), 1000);
    return () => window.clearInterval(timer);
  }, [queue, queue.auto, selected, paused, busy]);

  const addHint = !isTauriRuntime() ? "Open HoloDisc Desktop to queue a print."
    : !image || image.emptyArtwork ? "Check the project before adding it."
    : !drive || !identifiedDrive(drive, image.doc.format) ? "Select a drive."
    : queue.jobs.length >= queueLimit ? "The queue is full." : undefined;
  const autoHint = !head ? "Add a project first." : head.drive.isVirtual ? "Auto needs a physical drive."
    : !selected ? "Select the queued drive." : undefined;
  const canPrint = selected && !paused && !busy && !head.copying && !queue.auto && !queue.checking;
  return {
    ejected: queue.ejected,
    jobs: queue.jobs, auto: queue.auto, activeId: queue.activeId, countdown: queue.countdown,
    status: head?.copying ? "Copying files…" : queue.status || (head && !selected ? "Select the queued drive." : ""),
    canAdd: !addHint, addHint, canPrint, canAuto: !autoHint, autoHint,
    add(sheetSpeed, sheetProfile) {
      if (addHint || !image || !drive) return false;
      const job = printJob(String(++sequence.current), image, drive, probe, speed, ejectAfter, sheetSpeed, sheetProfile);
      if (!queue.add(job)) return false;
      if (job.copying) {
        void snapshotQueueFiles(job.diskMixtapeFiles).then(({ token, files }) => {
          if (!mounted.current || !queue.jobs.includes(job)) return releaseQueueFiles(token);
          job.token = token;
          job.diskMixtapeFiles = files;
          job.copying = false;
          update();
        }).catch(error => {
          queue.remove(job.id);
          current.current.report(error);
        });
      }
      return true;
    },
    remove: id => queue.remove(id),
    printNext: () => { if (canPrint) void queue.check(true); },
    setAuto: enabled => queue.arm(enabled),
    cancelCountdown: () => queue.arm(false),
  };
}
