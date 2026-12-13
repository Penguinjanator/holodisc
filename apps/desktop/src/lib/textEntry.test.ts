import { describe, expect, it } from "vitest";
import { isTextEntry } from "./textEntry";

describe("Studio keyboard shortcuts", () => {
  it("allows document undo after moving the Copies slider or choosing a preset", () => {
    for (const type of ["range", "checkbox", "radio", "color"]) {
      expect(isTextEntry({ tagName: "INPUT", type })).toBe(false);
    }
    expect(isTextEntry({ tagName: "SELECT" })).toBe(false);
    expect(isTextEntry(null)).toBe(false);
  });

  it("preserves native undo in text, number and editable fields", () => {
    for (const type of ["text", "number", "search", "password", undefined]) {
      expect(isTextEntry({ tagName: "INPUT", type })).toBe(true);
    }
    expect(isTextEntry({ tagName: "TEXTAREA" })).toBe(true);
    expect(isTextEntry({ tagName: "DIV", isContentEditable: true })).toBe(true);
  });
});
