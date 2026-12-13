import { renderToStaticMarkup } from "react-dom/server";
import { expect, test } from "vitest";
import { MeshyModal } from "./MeshyModal";

function render(panel: "generate" | "saved" | null) {
  return renderToStaticMarkup(
    <MeshyModal
      panel={panel}
      onClose={() => {}}
      onPanelChange={() => {}}
      onAddModel={() => {}}
      onImportNew={() => {}}
      savedList={<p>Stored model</p>}
    />,
  );
}

test("3D opens a single tabbed dialog with a text-only title and direct controls", () => {
  expect(render(null)).toBe("");
  const html = render("generate");
  expect(html).toContain('<h2 id="model-title">3D Model</h2>');
  expect(html.match(/role="tab"/g)).toHaveLength(3);
  expect(html).toMatch(/Text → 3D.*Image → 3D.*Saved/);
  expect(html).toContain('aria-labelledby="model-tab-text"');
  expect(html).toContain('aria-label="Target Polycount"');
  expect(html).not.toContain("<select");
  expect(html).not.toContain("Stored model");
});

test("saved entry opens the same tabs without a generation prompt or credentials", () => {
  const html = render("saved");
  expect(html.match(/role="dialog"/g)).toHaveLength(1);
  expect(html).toContain('<h2 id="model-title">Saved 3D Assets</h2>');
  expect(html).toContain('aria-labelledby="model-tab-saved"');
  expect(html).toContain("Stored model");
  expect(html).toContain("Import 3D / Splat");
  expect(html).not.toMatch(/meshy-prompt|key required|Generate 3D Model/);
});
