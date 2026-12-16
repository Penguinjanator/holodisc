import { failureDetails } from "./burnReport";
import { isBdPreset } from "./driveProfiles";
import type { Outcome } from "./burnHistory";

const result = {
  "Clear image": "clear",
  "Only rings": "rings",
  "No image": "blank",
  "Curved lines": "distorted",
  "Ghosting": "ghosting",
} as const satisfies Record<Outcome, string>;

// Older receipts contain display text, not structured fields. Recheck local
// storage at the boundary. Never forward a whole log, project or raw error.
const fields = [
  /^HoloDisc [\d.]+ · (windows|linux|macos|unknown)$/,
  /^Drive: [a-z0-9 ._()+#-]{1,97} · Firmware: [a-z0-9 ._()+#-]{1,48}$/i,
  /^Disc: [a-z0-9 ._()+#-]{1,48} · Media ID: [a-z0-9 ._()+#-]{1,48}( · (HTL|LTH|HTL\/LTH unknown))?$/i,
  /^Selected speed: (Max|\d+×)$/,
  /^Requested [\d,]+ kB\/s · (Drive rates unavailable|Drive start [\d,]+ kB\/s · End [\d,]+ kB\/s)$/,
  /^Stage: (unknown|probing|settingSpeed|calibrating|writing|synchronizing|closingTrack|finalizing|ejecting|completed|cancelled|failed) · \d+ bytes written$/,
  /^Light: -?[\d.]+° \/ -?[\d.]+°$/,
  /^\d+ views · (uprightTopArc|sector6|tangential)$/,
  /^\d+ s · [\d.]+ MiB\/s · \d+ \/ \d+ bytes$/,
  /^Result: (completed|failed|cancelled) · (ejected|ejection unconfirmed)$/,
  /^Write command: WRITE\(10\)$/,
  /^Disc capacity: \d+ blocks$/,
  /^Maximum speed: \d+ kB\/s$/,
];

function allowedSetting(value: string) {
  return /^(Drive test|stereoParallax3D|sculpted3D|crispHologram|lab|band|track|quickRing|halfDisc|full|dvdR47|cdR700|Trim -?[\d.]+°)$/.test(value)
    || isBdPreset(value);
}

export function shareableBurnDetails(report: string) {
  return report.split("\n").flatMap(line => {
    if (line.startsWith("Error: ")) return ["Error: " + failureDetails(line.slice(7))];
    if (fields.some(pattern => pattern.test(line))) return [line];
    return line.split(" · ").every(allowedSetting) ? [line] : [];
  }).join("\n").slice(0, 1500);
}

export function burnReportUrl(details: string, outcome?: Outcome, failed = false) {
  const url = new URL("https://www.holodisc.app/report");
  if (failed) url.searchParams.set("result", "failed");
  else if (outcome) url.searchParams.set("result", result[outcome]);
  // The fragment stays out of the web request and server access logs.
  const safe = shareableBurnDetails(details);
  if (safe) url.hash = "details=" + encodeURIComponent(safe);
  return url.href;
}
