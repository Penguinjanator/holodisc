export type Flags = Record<string, string | boolean | string[]>;
const REPEATABLE = new Set(["media"]);

export function parseArgs(argv: string[]): { command: string; flags: Flags } {
  const [command = "help", ...rest] = argv;
  const flags: Flags = {};
  for (let i = 0; i < rest.length; i++) {
    const token = rest[i];
    if (!token.startsWith("--")) throw new Error(`unexpected argument: ${token}`);
    const key = token.slice(2);
    const next = rest[i + 1];
    if (next === undefined || next.startsWith("--")) {
      if (REPEATABLE.has(key)) throw new Error(`--${key} needs a path`);
      flags[key] = true;
    } else if (REPEATABLE.has(key)) {
      flags[key] = [...((flags[key] as string[] | undefined) ?? []), next];
      i++;
    } else {
      flags[key] = next;
      i++;
    }
  }
  return { command, flags };
}

export function str(flags: Flags, key: string, fallback: string): string {
  const v = flags[key];
  return typeof v === "string" ? v : fallback;
}
