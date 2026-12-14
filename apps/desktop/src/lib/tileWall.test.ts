import { describe, expect, it } from "vitest";
import { documentHistory, newHistory } from "./documentHistory";
import { createDocumentFromTemplate } from "./studioEngine";
import { analyzeTileWallCoverage, completedTileUpdate, findNextPendingTile, normalizeTileGrid } from "./tileWall";

const wall = {
  ...createDocumentFromTemplate("blank"),
  tileGrid: normalizeTileGrid({
    enabled: true, activeCol: 2, activeRow: 1, tileStatus: { A1: "skipped" },
  }),
};
const writer = { isVirtual: false };

describe("Tile wall burn checklist", () => {
  it("marks the submitted physical tile and keeps other statuses intact", () => {
    const tile = completedTileUpdate(wall, writer, "completed")!;
    const { doc } = documentHistory(newHistory(wall), { type: "update", edit: tile.apply });
    expect(doc).toBe(tile.written);
    expect(doc.tileGrid?.tileStatus).toEqual({ A1: "skipped", B3: "burned" });
    expect(wall.tileGrid.tileStatus).toEqual({ A1: "skipped" });
  });

  it("never advances a dry run, a calibration ring or a missing drive", () => {
    expect(completedTileUpdate(wall, { isVirtual: true }, "completed")).toBeNull();
    expect(completedTileUpdate(wall, writer, "completed", 18_000)).toBeNull();
    expect(completedTileUpdate(wall, undefined, "completed")).toBeNull();
    expect(completedTileUpdate({ ...wall, tileGrid: undefined }, writer, "completed")).toBeNull();
  });

  it("offers the next pending tile after a physical write and stops after the last tile", () => {
    const first = { ...wall, tileGrid: normalizeTileGrid({
      enabled: true, rows: 1, cols: 3, activeCol: 2, tileStatus: { A1: "skipped" },
    }) };
    const grid = completedTileUpdate(first, writer, "completed")!.written.tileGrid!;
    const next = findNextPendingTile(analyzeTileWallCoverage([], true, grid), 2, 0, 3);
    expect(next?.label).toBe("A2");
    const last = { ...wall, tileGrid: { ...grid, activeCol: 1 } };
    const finished = completedTileUpdate(last, writer, "completed")!.written.tileGrid!;
    expect(findNextPendingTile(analyzeTileWallCoverage([], true, finished), 1, 0, 3)).toBeNull();
  });

  it.each(["failed", "cancelled", "finalizing"] as const)("leaves %s jobs unmarked", stage => {
    expect(completedTileUpdate(wall, writer, stage)).toBeNull();
  });

  it("keeps background results off another project, an edited document or a new selection", () => {
    const tile = completedTileUpdate(wall, writer, "completed")!;
    for (const current of [
      structuredClone(wall),
      { ...wall, lightAzimuthDeg: wall.lightAzimuthDeg + 1 },
      { ...wall, tileGrid: { ...wall.tileGrid, activeCol: 0 } },
    ]) {
      const { doc } = documentHistory(newHistory(current), { type: "update", edit: tile.apply });
      expect(doc).toBe(current);
      expect(doc).not.toBe(tile.written);
      expect(doc.tileGrid?.tileStatus).toEqual({ A1: "skipped" });
    }
  });
});
