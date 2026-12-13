import { CD_INNER_RADIUS_MM, CD_OUTER_RADIUS_MM } from "@holodisc/optical/cd";
import { DVD_INNER_RADIUS_MM, DVD_OUTER_RADIUS_MM, type DiscFormat } from "@holodisc/optical/dvd";
import { INNER_RADIUS_MM, OUTER_RADIUS_MM } from "@holodisc/optical/params";

// The preset describes the medium, independent of the selected preview ring or smart trim.
export const fullCoverageMm = {
  bdr: OUTER_RADIUS_MM - INNER_RADIUS_MM,
  dvdr: DVD_OUTER_RADIUS_MM - DVD_INNER_RADIUS_MM,
  cdr700: CD_OUTER_RADIUS_MM - CD_INNER_RADIUS_MM,
} satisfies Record<DiscFormat, number>;

export function fullCoverageLabel(format: DiscFormat): string {
  return `Full ${fullCoverageMm[format]} mm`;
}
