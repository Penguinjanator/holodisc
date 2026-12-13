import { expect, test } from "vitest";
import { fullCoverageLabel } from "./burnCoverage";

test("the full-width label follows the medium when switching formats", () => {
  expect(fullCoverageLabel("bdr")).toBe("Full 34 mm");
  expect(fullCoverageLabel("cdr700")).toBe("Full 33 mm");
  expect(fullCoverageLabel("dvdr")).toBe("Full 34 mm");
  expect(fullCoverageLabel("cdr700")).toBe("Full 33 mm");
});
