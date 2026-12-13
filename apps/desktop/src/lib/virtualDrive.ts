import type { DiscFormat } from "@holodisc/optical/dvd";

// A virtual drive emulates the project's medium. Never redirect a physical drive.
export function driveForFormat(id: string, format: DiscFormat): string {
  return id.startsWith("virtual://") ? `virtual://${format}` : id;
}
