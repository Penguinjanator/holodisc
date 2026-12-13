// A slider keeps focus after a drag, but has no native text undo history.
const controls = new Set(["range", "checkbox", "radio", "button", "submit", "reset", "color", "file", "image"]);

export function isTextEntry(target: { tagName: string; type?: string; isContentEditable?: boolean } | null) {
  return Boolean(target?.isContentEditable) || target?.tagName === "TEXTAREA" ||
    (target?.tagName === "INPUT" && !controls.has(target.type ?? "text"));
}
