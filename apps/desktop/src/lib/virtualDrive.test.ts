import { expect, test } from "vitest";
import { driveForFormat } from "./virtualDrive";

test("dry runs follow the project format without switching physical drives", () => {
  for (const format of ["bdr", "dvdr", "cdr700"] as const) {
    for (const id of ["virtual://bdr", "virtual://dvdr", "virtual://cdr700"]) {
      expect(driveForFormat(id, format)).toBe(`virtual://${format}`);
    }
    for (const id of ["", "E:", "/dev/sr0"]) expect(driveForFormat(id, format)).toBe(id);
  }
});
