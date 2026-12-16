import { renderToStaticMarkup } from "react-dom/server";
import { expect, test } from "vitest";
import { STARTER_CATALOG } from "../lib/starterCatalog";
import { AppUpdates } from "../lib/appUpdates";
import { updateBridge } from "../tauriBridge";
import { UpdateButton } from "./AppUpdates";
import { SidebarTools, type FooterMenu } from "./SidebarTools";

function render(menu: FooterMenu, controller?: AppUpdates) {
  const noop = () => {};
  return renderToStaticMarkup(
    <SidebarTools
      menu={menu}
      updateAction={controller && (
        <UpdateButton updates={{ controller, blocked: false, advice: null }} onActivate={noop} />
      )}
      onMenuChange={noop}
      pendingTemplate={null}
      onSelectTemplate={noop}
      onOpenAssets={noop}
      onOpenHardware={noop}
      onSendFeedback={noop}
      onOpenSettings={noop}
    />,
  );
}

test("the collapsed footer has just Library, Help and Settings", () => {
  const html = render(null);
  expect(html.match(/<button /g)).toHaveLength(3);
  expect(html).toMatch(/>Library <svg.*aria-label="Help".*aria-label="Settings"/);
  expect(html).not.toContain('role="menu"');
  expect(html).not.toContain("template-popover-row");
});

test("the icon between Library and Help announces updates and progress without extra rows of text", () => {
  const noop = () => {};
  const updates = new AppUpdates({
    native: updateBridge, read: () => null, write: noop, now: Date.now,
    changed: noop, notify: noop, paused: () => false, openBlocker: () => null, dirty: () => false, saveCopy: async () => {},
  });
  updates.installation = { version: "2.2.2", package: "msi" };
  expect(render(null, updates)).toBe(render(null));
  updates.available = { version: "2.2.3", package: "msi" };
  const html = render(null, updates);
  expect(html.match(/<button /g)).toHaveLength(4);
  expect(html).toMatch(/Library.*aria-label="Update to 2.2.3 and restart".*aria-label="Help".*aria-label="Settings"/);
  expect(html).toContain('title="Save changes to the Projects Library, install HoloDisc 2.2.3 and restart."');
  expect(html).not.toContain(">Update to 2.2.3");
  updates.phase = "downloading";
  updates.percent = 42;
  const progress = render(null, updates);
  expect(progress).toContain('aria-label="Downloading 42%"');
  expect(progress).toContain('stroke-dasharray="42 100"');
  expect(progress).not.toContain(">Downloading");
});

test("Library and Help each expose two distinct actions", () => {
  const library = render("library");
  expect(library).toMatch(/role="menu" aria-label="Library".*Templates.*Saved 3D Assets/);
  expect(library.match(/role="menuitem"/g)).toHaveLength(2);
  const help = render("help");
  expect(help).toMatch(/role="menu" aria-label="Help".*Hardware Guide.*Send Feedback/);
  expect(help.match(/role="menuitem"/g)).toHaveLength(2);
  const templates = render("templates");
  expect(templates.match(/role="menuitem"/g)).toHaveLength(STARTER_CATALOG.length);
  expect(templates).toContain('role="menu" aria-label="Starter Templates"');
});
