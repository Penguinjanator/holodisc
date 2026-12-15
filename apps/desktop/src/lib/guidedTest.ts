import { matchMediaId } from "@holodisc/optical/bdStock";
import { opticalImageInfo, type BurnSpeed, type DiscProbe, type OpticalDrive } from "../tauriBridge";
import { profileKey } from "./driveProfiles";
import { blankForJob } from "./printQueue";

// A project preset is not evidence of the blank in the drive.
export function guidedTestPlan(drive: OpticalDrive | undefined, probe: DiscProbe | null, speed: BurnSpeed) {
  const stock = matchMediaId(probe?.mediaId ?? "");
  const key = profileKey(drive, probe, speed);
  if (!drive || !probe || !stock || !key) return null;
  const clusters = opticalImageInfo(stock).clusters;
  if (!blankForJob({ drive, format: "bdr", blocks: clusters * 32, speed }, probe)) return null;
  return { stock, key, clusters };
}
