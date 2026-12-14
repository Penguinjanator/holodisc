import { describe, expect, it } from "vitest";
import { documentHistory as step, newHistory } from "./documentHistory";
import { createDocumentFromTemplate, createShapeLayer } from "./studioEngine";

const primary = createShapeLayer("star", { radiusMm: 42.1, angleDeg: 90 });
const sibling = createShapeLayer("heart", { radiusMm: 40, angleDeg: 215 });
const project = { ...createDocumentFromTemplate("blank"), title: "Three Systems", layers: [primary, sibling] };
const original = newHistory(project);
const begin = { type: "beginMove", id: primary.id } as const;
const drop = { type: "finishMove", id: primary.id, radiusMm: 38.6, angleDeg: 86 } as const;
const edit = { type: "edit", edit: (doc: typeof project) => ({ ...doc, title: doc.title + "!" }) } as const;

describe("Studio project history", () => {
  it("isolates file edits across undo, redo, previews and an asynchronous picker", () => {
    const file = { path: "track.wav", sizeBytes: 3, readSlice: () => Uint8Array.of(1, 2, 3) };
    const attached = step(original, {
      type: "media", target: original.media, patch: { mediaFiles: [file], mediaPosition: "outer" },
    });
    const preview = step(attached, { type: "calibration", doc: createDocumentFromTemplate("blank") });
    expect(preview.media).toEqual({ mediaFiles: [], diskMixtapeFiles: [], mediaPosition: "inner" });
    const stale = { type: "media" as const, target: attached.media, patch: { mediaFiles: [file] } };
    expect(step(preview, stale)).toBe(preview);
    const undo = step(preview, { type: "undo" });
    expect(undo.media).toBe(attached.media);
    expect(undo.media.mediaFiles[0]).toBe(file);
    expect(step(undo, { type: "redo" }).media).toBe(preview.media);
    expect(step(step(undo, begin), drop).media).toBe(undo.media);
    const opened = step(undo, { type: "open", doc: project });
    expect(opened.media.mediaFiles).toHaveLength(0);
    expect(step(opened, stale)).toBe(opened);
    expect(step(opened, { type: "undo" })).toBe(opened);
  });

  it("undoes an entire drag in one step and redoes the release position", () => {
    let drag = step(original, begin);
    for (let frame = 0; frame < 60; frame++) {
      drag = step(drag, { ...drop, type: "previewMove", angleDeg: 90 + frame });
      expect(drag.undoStack).toHaveLength(0);
    }
    const moved = step(drag, drop);
    expect(moved.doc.layers[0]).toEqual({ ...primary, radiusMm: 38.6, angleDeg: 86 });
    expect(moved.doc.layers[1]).toBe(sibling);
    expect(moved.undoStack).toEqual([{ doc: project, media: original.media }]);
    const undone = step(moved, { type: "undo" });
    expect(undone.doc).toBe(project);
    expect(step(undone, { type: "redo" })).toEqual(moved);
  });

  it("commits a quick release before the first animation frame only once", () => {
    const moved = step(step(original, begin), drop);
    expect(moved.undoStack).toEqual([{ doc: project, media: original.media }]);
    expect(step(moved, drop)).toBe(moved);
    expect(step(moved, { ...drop, type: "previewMove" })).toBe(moved);
    expect(step(moved, { type: "cancelMove" })).toBe(moved);
  });

  it("preserves redo on a click, a canceled move or a return to the start", () => {
    const undone = step(step(original, edit), { type: "undo" });
    const base = step(undone, begin);
    const preview = step(base, { ...drop, type: "previewMove" });
    expect(step(base, { type: "cancelMove" })).toEqual(undone);
    expect(step(preview, { type: "cancelMove" })).toEqual(undone);
    expect(step(preview, { type: "undo" })).toEqual(undone);
    expect(step(preview, { ...drop, radiusMm: 42.1, angleDeg: 90 })).toEqual(undone);
    expect(step(preview, drop).redoStack).toHaveLength(0);
    expect(step(base, { ...drop, id: sibling.id })).toBe(base);
  });

  it("never undoes a newly opened project into a starter, old project or stray drag", () => {
    const old = step(step(original, edit), begin);
    const opened = step(old, { type: "open", doc: project });
    expect(opened).toEqual(original);
    expect(step(opened, drop)).toBe(opened);
    expect(step(opened, { type: "undo" })).toBe(opened);
    expect(step(opened, { type: "redo" })).toBe(opened);
    const moved = step(step(opened, begin), drop);
    const back = step(moved, { type: "undo" });
    expect(step(back, { type: "undo" }).doc).toBe(project);
    expect(step(back, { type: "open", doc: project }).redoStack).toHaveLength(0);
  });

  it("discards stale redo after a new inline edit, including a title change", () => {
    const undone = step(step(step(original, begin), drop), { type: "undo" });
    const updated = step(undone, { type: "update", edit: doc => ({ ...doc, title: "Kept" }) });
    expect(step(updated, { type: "redo" }).doc.title).toBe("Kept");
    expect(updated.redoStack).toHaveLength(0);
  });

  it("bounds history to 30 changes and preserves the edit after a move", () => {
    let state = original;
    for (let i = 0; i < 40; i++) state = step(state, edit);
    const moved = step(step(state, begin), drop);
    const changed = step(moved, edit);
    expect(changed.undoStack).toHaveLength(30);
    expect(step(changed, { type: "undo" }).doc).toBe(moved.doc);
    expect(step(step(changed, { type: "undo" }), { type: "undo" }).doc).toBe(state.doc);
  });
});
