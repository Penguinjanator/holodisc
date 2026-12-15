// The offline guide can inspect a local report and route to the photo picker
// or drive check. It has no write, profile, network or trim-setting capability.
export type Observation = "start" | "rings" | "still" | "spokes" | "other" | "failed" | "retake";
export type GuideAction = Observation | "check" | "photo";
type Step = { prompt: string; actions: { id: GuideAction; label: string }[]; showReport?: boolean };

function diagnose(report: string) {
  if (/failed verification|READ\(10\)|readback failed/i.test(report))
    return "The drive couldn’t verify the data. Check the report before using another disc.";
  if (/CLOSE (TRACK|SESSION)|5\/72\/03|unclosed data track|incomplete track/i.test(report))
    return "The drive reported a closing error. Changing trim won’t fix it. Keep the disc and share the report.";
  if (/permission denied|access denied/i.test(report))
    return "Check drive permissions and close other burning apps before trying again.";
  if (/power calibration area error|incompatible format/i.test(report))
    return "Check the drive’s supported media and speeds. Image calibration won’t fix this drive error.";
  return "Check the failed burn in Burn History before trying again. A failed write can’t tell us the trim.";
}

export function calibrationStep(observation: Observation, failedReport = ""): Step {
  const spokes = { id: "spokes", label: "Five groups of spokes" } as const;
  const check = { id: "check", label: "Check my drive" } as const;
  const photo = { id: "photo", label: "Import photo…" } as const;
  const failed = { id: "failed", label: "Burn error" } as const;
  switch (observation) {
    case "start": return { prompt: "What do you see?", actions: [
      spokes, { id: "rings", label: "Only circles" }, { id: "other", label: "Another pattern" },
      failed, { id: "check", label: "I haven’t made a test" },
    ] };
    case "rings": return {
      prompt: "Tilt the shiny side under one small white LED. Rotate the disc slowly.",
      actions: [spokes, { id: "still", label: "Still only circles" }, failed],
    };
    case "still": return {
      prompt: "Keep this disc. Share a short video as you tilt it and the matching burn report. Don’t change trim or burn another disc.",
      actions: [], showReport: true,
    };
    case "failed": return { prompt: diagnose(failedReport), actions: [], showReport: true };
    case "other": return {
      prompt: "Artwork and the Spiral Calibration template use different patterns. Look for an existing five-ring BD-R test first.",
      actions: [spokes, check],
    };
    case "spokes": return {
      prompt: "Photograph the five-ring BD-R straight on. Crop a square to the rim, at least 640 pixels wide. All five groups must be visible.",
      actions: [photo],
    };
    case "retake": return {
      prompt: "Use the same disc. Move the light to clear glare, center the hub and include the full rim.",
      actions: [photo, { id: "rings", label: "Only circles" }, { id: "other", label: "Another pattern" }],
    };
    default: return { prompt: "Check the disc before continuing.", actions: [] };
  }
}
