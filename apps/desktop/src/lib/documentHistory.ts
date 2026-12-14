import type { MediaFileInput, MediaPosition } from "@holodisc/optical/isoWriter";
import type { MixtapeDiskFile } from "../tauriBridge";
import type { StudioDocument } from "./studioTypes";

// Keep native paths and browser file handles out of serialized artwork.
// Checkpoints share references, never the contents of media files.
export interface StudioMedia {
  mediaFiles: MediaFileInput[];
  diskMixtapeFiles: MixtapeDiskFile[];
  mediaPosition: MediaPosition;
}

function emptyMedia(): StudioMedia {
  return { mediaFiles: [], diskMixtapeFiles: [], mediaPosition: "inner" };
}

interface Snapshot {
  doc: StudioDocument;
  media: StudioMedia;
}

type Edit = (doc: StudioDocument) => StudioDocument;
export type LayerMove =
  | { type: "beginMove"; id: string }
  | { type: "previewMove" | "finishMove"; id: string; radiusMm: number; angleDeg: number }
  | { type: "cancelMove" };

type Action =
  | LayerMove
  | { type: "open"; doc: StudioDocument }
  | { type: "calibration"; doc: StudioDocument }
  | { type: "media"; target: StudioMedia; patch: Partial<StudioMedia> }
  | { type: "edit" | "update"; edit: Edit }
  | { type: "undo" | "redo" };

interface History extends Snapshot {
  undoStack: Snapshot[];
  redoStack: Snapshot[];
  moving?: { id: string; before: StudioDocument };
}

export function newHistory(doc: StudioDocument): History {
  return { doc, media: emptyMedia(), undoStack: [], redoStack: [] };
}

function withValidFrameTarget(doc: StudioDocument): StudioDocument {
  const frameTarget = doc.animation?.flipbookLayerId;
  if (frameTarget && !doc.layers.some(layer => layer.id === frameTarget && layer.kind === "design2D")) {
    // Deleting an image or converting it to a model detaches its sequence. Undo restores both.
    return { ...doc, animation: undefined };
  }
  return doc;
}

function commit(h: History, before: StudioDocument, doc: StudioDocument, media = h.media): History {
  if (doc === before && media === h.media) return { ...h, doc, moving: undefined };
  return {
    doc: withValidFrameTarget(doc), media,
    undoStack: [...h.undoStack.slice(-29), { doc: before, media: h.media }], redoStack: [],
  };
}

// A move previews many positions, but only pointer-up can add one history entry.
// A project switch invalidates both the gesture and the previous document's history.
export function documentHistory(h: History, action: Action): History {
  const { undoStack, redoStack, moving, media } = h;
  const before = moving?.before ?? h.doc;
  switch (action.type) {
    case "open":
      return newHistory(action.doc);
    case "calibration":
      return commit(h, before, action.doc, emptyMedia());
    case "media":
      // An asynchronous file picker may return after a project switch or preview.
      if (action.target !== media) return h;
      return commit(h, before, before, { ...media, ...action.patch });
    case "beginMove":
      return { ...h, doc: before, moving: { id: action.id, before } };
    case "previewMove":
    case "finishMove": {
      if (!moving || action.id !== moving.id) return h;
      const { id, radiusMm, angleDeg } = action;
      const layer = before.layers.find(item => item.id === id);
      const doc = !layer || (layer.radiusMm === radiusMm && layer.angleDeg === angleDeg)
        ? before
        : { ...before, layers: before.layers.map(item => item === layer ? { ...item, radiusMm, angleDeg } : item) };
      return action.type === "finishMove" ? commit(h, before, doc) : { ...h, doc };
    }
    case "cancelMove":
      return moving ? { doc: before, media, undoStack, redoStack } : h;
    case "edit":
      return commit(h, before, action.edit(before));
    case "update": {
      const doc = withValidFrameTarget(action.edit(before));
      return { doc, media, undoStack, redoStack: doc === before ? redoStack : [] };
    }
    case "undo":
    case "redo": {
      const current = { doc: before, media };
      if (moving) return { ...current, undoStack, redoStack };
      if (action.type === "undo") {
        const previous = undoStack.at(-1);
        return previous ? { ...previous, undoStack: undoStack.slice(0, -1), redoStack: [current, ...redoStack] } : h;
      }
      const next = redoStack[0];
      return next ? { ...next, undoStack: [...undoStack, current], redoStack: redoStack.slice(1) } : h;
    }
  }
}
