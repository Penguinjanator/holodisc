import { expect, test } from "vitest";
import { calibrationStep, type Observation } from "@holodisc/optical/calibrationAgent";

test("only explicit checks lead to drive setup, never directly to a write or saved trim", () => {
  const pages: Observation[] = ["start", "spokes", "rings", "still", "other", "failed", "retake"];
  for (const page of pages) {
    const step = calibrationStep(page);
    for (const { id } of step.actions) {
      expect([...pages, "check", "photo"]).toContain(id);
      if (id === "check") expect(["start", "other"]).toContain(page);
    }
    expect(step).not.toHaveProperty("trim");
  }
  expect(calibrationStep("still").actions).toEqual([]);
  expect(calibrationStep("failed").actions).toEqual([]);
  expect(calibrationStep("spokes").actions.map(a => a.id)).toEqual(["photo"]);
  expect(calibrationStep("retake").actions[0].id).toBe("photo");
});

test.each([
  ["Error: SCSI sense 5/72/03", "closing"],
  ["Error: CLOSE SESSION", "closing"],
  ["Error: failed verification READ(10)", "verify"],
  ["Error: permission denied", "permissions"],
  ["Error: power calibration area error", "supported media"],
  ["", "Burn History"],
])("routes local failure %s", (error, hint) => {
  const step = calibrationStep("failed", error);
  expect(step.prompt).toContain(hint);
  expect(step.actions).toEqual([]);
});
