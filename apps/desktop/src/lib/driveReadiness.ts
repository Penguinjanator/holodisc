import type { DiscFormat } from "@holodisc/optical/dvd";
import type { DiscProbe, OpticalDrive } from "../tauriBridge";

type Probe = Pick<DiscProbe, "ready" | "detectedFormat" | "isBlank" | "profileName" | "warning" | "bdPolarity">;
type Drive = Pick<OpticalDrive, "id" | "isVirtual">;
const media = { bdr: "single-layer 25 GB HTL BD-R", dvdr: "4.7 GB DVD-R or DVD+R", cdr700: "CD-R or CD-RW" };

// Only the first successful scan may pick a physical drive automatically.
// Losing the user's writer must never redirect a subsequent burn to another.
export function driveAfterScan(previous: string | null, list: (Drive & Pick<OpticalDrive, "product" | "displayName">)[]) {
  if (previous === null) {
    const writer = list.find((d) => !d.isVirtual && !/virtual/i.test(d.product + " " + d.displayName))
      ?? list.find((d) => !d.isVirtual);
    if (writer) return writer.id;
  } else if (list.some((drive) => drive.id === previous)) {
    return previous;
  }
  return list.find((d) => d.isVirtual)?.id ?? "";
}

// Keep the toolbar, both burn buttons and the submit handler in agreement.
// The native writer still checks the inserted disc under exclusive access.
export function driveReadiness(
  drive: Drive | undefined,
  probe: Probe | null,
  format: DiscFormat,
  error?: string | null,
) {
  const blocked = (label: string, message: string) => ({ canStart: false, label, message });
  if (error) return blocked("Drive unavailable", error);
  if (!drive) return blocked("Select a drive", "Check the drive connection, then select Refresh drives.");
  if (drive.isVirtual) {
    return drive.id === `virtual://${format}`
      ? { canStart: true, label: "Dry-Run Ready", message: "" }
      : blocked("Disc mismatch", "Select the virtual drive for this project.");
  }
  if (!probe) return blocked("Checking drive…", "Checking the drive and disc…");
  if (probe.bdPolarity === "lth") {
    return blocked("Unsupported disc", "LTH BD-R is not supported. Use a single-layer 25 GB HTL BD-R.");
  }
  if (!probe.ready && probe.warning) return blocked("Drive not ready", probe.warning);
  if (!probe.detectedFormat) {
    return blocked("Drive not ready", "The drive did not identify this disc. Insert a supported blank disc and select Refresh drives.");
  }
  if (probe.detectedFormat !== format) {
    return blocked("Disc mismatch", `This project needs a ${media[format]}. The drive contains ${probe.profileName}. Change the project format or insert a matching blank disc and select Refresh drives.`);
  }
  if (!probe.isBlank) return blocked("Disc not blank", `Insert a blank ${media[format]} and select Refresh drives.`);
  if (!probe.ready) return blocked("Drive not ready", "Cannot check this drive. Select Refresh drives to try again.");
  return { canStart: true, label: `${probe.profileName} Ready`, message: "" };
}
