import { useLayoutEffect, useRef, type KeyboardEvent, type ReactNode } from "react";
import type { MacosTemplateId } from "../lib/opticalParity";
import { STARTER_CATALOG } from "../lib/starterCatalog";
import {
  IconArrowUpRight, IconChevronRight, IconChevronUp, IconDisc, IconHelp,
  IconMessageSquare, IconSettings, IconSparkles, IconTray, TemplateIcon,
} from "./Icons";

export type FooterMenu = "library" | "templates" | "help" | null;

interface SidebarToolsProps {
  menu: FooterMenu;
  updateAction?: ReactNode;
  onMenuChange: (menu: FooterMenu) => void;
  pendingTemplate: MacosTemplateId | null;
  onSelectTemplate: (id: MacosTemplateId) => void;
  onOpenAssets: () => void;
  onOpenHardware: () => void;
  onSendFeedback: () => void;
  onOpenSettings: () => void;
}

export function SidebarTools({
  menu, updateAction, onMenuChange, pendingTemplate, onSelectTemplate, onOpenAssets,
  onOpenHardware, onSendFeedback, onOpenSettings,
}: SidebarToolsProps) {
  const popup = useRef<HTMLDivElement>(null);
  const trigger = useRef<HTMLElement | null>(null);
  const startAtEnd = useRef(false);
  const libraryOpen = menu === "library" || menu === "templates";

  useLayoutEffect(() => {
    if (!menu) {
      trigger.current = null;
      return;
    }
    // Browse Templates also opens this picker directly from the empty layer list.
    if (!trigger.current && document.activeElement instanceof HTMLElement) {
      trigger.current = document.activeElement;
    }
    const items = popup.current?.querySelectorAll("button");
    if (items?.length) items[startAtEnd.current ? items.length - 1 : 0].focus();
    startAtEnd.current = false;
  }, [menu]);

  function close() {
    onMenuChange(null);
    trigger.current?.focus();
  }

  function menuButton(name: "library" | "help", expanded: boolean) {
    return {
      "aria-haspopup": "menu" as const,
      "aria-expanded": expanded,
      onClick: (event: React.MouseEvent<HTMLButtonElement>) => {
        trigger.current = event.currentTarget;
        if (expanded) close();
        else onMenuChange(name);
      },
      onKeyDown: (event: KeyboardEvent<HTMLButtonElement>) => {
        if (event.key !== "ArrowDown" && event.key !== "ArrowUp") return;
        event.preventDefault();
        event.stopPropagation();
        trigger.current = event.currentTarget;
        startAtEnd.current = event.key === "ArrowUp";
        onMenuChange(name);
      },
    };
  }

  function navigate(event: KeyboardEvent<HTMLDivElement>) {
    if (event.key === "Control" || event.key === "Meta" || event.key === "Alt") return;
    if (event.ctrlKey || event.metaKey || event.altKey) {
      close();
      return;
    }
    event.stopPropagation();
    if (event.key === "Escape" || event.key === "Tab") {
      if (event.key === "Escape") event.preventDefault();
      close();
      return;
    }
    const items = Array.from(event.currentTarget.querySelectorAll("button"));
    const index = items.findIndex((item) => item === document.activeElement);
    switch (event.key) {
      case "ArrowUp": items[(index + items.length - 1) % items.length].focus(); break;
      case "ArrowDown": items[(index + 1) % items.length].focus(); break;
      case "Home": items[0].focus(); break;
      case "End": items[items.length - 1].focus(); break;
      case "ArrowRight": if (menu === "library" && index === 0) onMenuChange("templates"); break;
      case "ArrowLeft": if (menu === "templates") onMenuChange("library"); break;
      default: return;
    }
    event.preventDefault();
  }

  return (
    <div
      className="sidebar-tools"
      onClick={(event) => event.stopPropagation()}
      onBlur={(event) => {
        if (menu && event.relatedTarget && !event.currentTarget.contains(event.relatedTarget)) {
          onMenuChange(null);
        }
      }}
    >
      <button type="button" className="sidebar-footer-btn" title="Library" {...menuButton("library", libraryOpen)}>
        Library <IconChevronUp size={11} />
      </button>
      {updateAction}
      <button type="button" className="sidebar-footer-btn" title="Help" aria-label="Help" {...menuButton("help", menu === "help")}>
        <IconHelp size={17} />
      </button>
      <button type="button" className="sidebar-footer-btn" title="Settings (Ctrl+,)" aria-label="Settings"
        onClick={() => { onMenuChange(null); onOpenSettings(); }}>
        <IconSettings size={17} />
      </button>
      {menu && (
        <div
          key={menu}
          ref={popup}
          role="menu"
          aria-label={menu === "templates" ? "Starter Templates" : menu === "help" ? "Help" : "Library"}
          className={`menu-popover ${menu === "templates" ? "templates-popover-rich" : "sidebar-tools-menu"}`}
          onKeyDown={navigate}
        >
          {menu === "library" ? (
            <>
              <button type="button" role="menuitem" tabIndex={-1} className="menu-item" aria-haspopup="menu"
                title="Load a ready-to-customize holographic disc template" onClick={() => onMenuChange("templates")}>
                <IconSparkles /> Templates <IconChevronRight size={12} />
              </button>
              <button type="button" role="menuitem" tabIndex={-1} className="menu-item"
                title="Browse imported and generated 3D models saved for reuse" onClick={() => { close(); onOpenAssets(); }}>
                <IconTray /> Saved 3D Assets
              </button>
            </>
          ) : menu === "help" ? (
            <>
              <button type="button" role="menuitem" tabIndex={-1} className="menu-item"
                title="Recommended USB BD-R burners, blank discs & viewing lights" onClick={() => { close(); onOpenHardware(); }}>
                <IconDisc /> Hardware Guide <IconArrowUpRight size={12} />
              </button>
              <button type="button" role="menuitem" tabIndex={-1} className="menu-item"
                title="Send feedback, ideas, or bug reports" onClick={() => { close(); onSendFeedback(); }}>
                <IconMessageSquare /> Send Feedback <IconArrowUpRight size={12} />
              </button>
            </>
          ) : (
            <>
              <div className="template-popover-header">Starter Templates</div>
              {STARTER_CATALOG.map((tpl) => (
                <button key={tpl.id} type="button" role="menuitem" tabIndex={-1} className="template-popover-row"
                  aria-busy={pendingTemplate === tpl.id} onClick={() => onSelectTemplate(tpl.id)}>
                  <span className="template-popover-thumb"><TemplateIcon symbol={tpl.symbol} size={15} /></span>
                  <span className="template-popover-copy">
                    <span className="template-popover-title">{tpl.title}</span>
                    <span className="template-popover-sub">{tpl.subtitle}</span>
                  </span>
                </button>
              ))}
            </>
          )}
        </div>
      )}
    </div>
  );
}
