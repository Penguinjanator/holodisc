import type { StudioDocument } from "./studioTypes";

type Edit = (doc: StudioDocument) => StudioDocument;
export type LayerMove =
  | { type: "beginMove"; id: string }
  | { type: "previewMove" | "finishMove"; id: string; radiusMm: number; angleDeg: number }
  | { type: "cancelMove" };

type Action =
  | LayerMove
  | { type: "open"; doc: StudioDocument }
  | { type: "edit" | "update"; edit: Edit }
  | { type: "undo" | "redo" };

interface History {
  doc: StudioDocument;
  undoStack: StudioDocument[];
  redoStack: StudioDocument[];
  moving?: { id: string; before: StudioDocument };
}

export function newHistory(doc: StudioDocument): History {
  return { doc, undoStack: [], redoStack: [] };
}

function commit(h: History, before: StudioDocument, doc: StudioDocument): History {
  if (doc === before) return { ...h, doc, moving: undefined };
  return { doc, undoStack: [...h.undoStack.slice(-29), before], redoStack: [] };
}

// A move previews many positions, but only pointer-up can add one history entry.
// A project switch invalidates both the gesture and the previous document's history.
export function documentHistory(h: History, action: Action): History {
  const { undoStack, redoStack, moving } = h;
  const before = moving?.before ?? h.doc;
  switch (action.type) {
    case "open":
      return newHistory(action.doc);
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
      return moving ? { doc: before, undoStack, redoStack } : h;
    case "edit":
      return commit(h, before, action.edit(before));
    case "update": {
      const doc = action.edit(before);
      return { doc, undoStack, redoStack: doc === before ? redoStack : [] };
    }
    case "undo":
    case "redo": {
      if (moving) return { doc: before, undoStack, redoStack };
      if (action.type === "undo") {
        const doc = undoStack.at(-1);
        return doc ? { doc, undoStack: undoStack.slice(0, -1), redoStack: [before, ...redoStack] } : h;
      }
      const doc = redoStack[0];
      return doc ? { doc, undoStack: [...undoStack, before], redoStack: redoStack.slice(1) } : h;
    }
  }
}
