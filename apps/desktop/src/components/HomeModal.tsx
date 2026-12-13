import { STUDIO_TEMPLATES, type TemplateId } from "../lib/studioTypes";
import { openExternalUrl } from "../tauriBridge";
import { IconArrowUpRight, IconClose, IconDisc, IconSettings } from "./Icons";

interface HomeModalProps {
  open: boolean;
  isTauri: boolean;
  onSelectTemplate: (template: TemplateId) => void;
  onOpenProjectFile: () => void;
  onOpenProjectFolder: () => void;
  onOpenSettings: () => void;
  onClose: () => void;
}

export function HomeModal({
  open,
  isTauri,
  onSelectTemplate,
  onOpenProjectFile,
  onOpenProjectFolder,
  onOpenSettings,
  onClose,
}: HomeModalProps) {
  if (!open) return null;

  return (
    <div
      className="modal-backdrop"
      role="dialog"
      aria-modal="true"
      aria-label="HoloDisc Home"
      onMouseDown={(e) => {
        if (e.target === e.currentTarget) onClose();
      }}
    >
      <div className="modal-card modal-home">
        <div className="modal-header">
          <div className="home-brand-row">
            <div className="brand-mark" aria-hidden="true">
              <div className="brand-mark-hole" />
            </div>
            <h2>HoloDisc Studio</h2>
          </div>
          <div className="home-header-actions">
            <button
              type="button"
              className="btn"
              onClick={onOpenProjectFolder}
              disabled={!isTauri}
            >
              Open .holodisc Folder
            </button>
            <button
              type="button"
              className="btn"
              onClick={onOpenProjectFile}
              disabled={!isTauri}
            >
              Open project.json
            </button>
            <button
              type="button"
              className="btn"
              onClick={() => void openExternalUrl("https://www.holodisc.app/#hardware")}
            >
              <span>Hardware Guide</span>
              <IconArrowUpRight size={12} />
            </button>
            <button
              type="button"
              className="icon-btn"
              onClick={onOpenSettings}
              title="Settings"
              aria-label="Settings"
            >
              <IconSettings size={15} />
            </button>
            <button type="button" className="icon-btn" onClick={onClose} aria-label="Close Home">
              <IconClose />
            </button>
          </div>
        </div>

        <div className="template-grid">
          {STUDIO_TEMPLATES.map((tpl) => (
            <button
              key={tpl.id}
              type="button"
              className="template-card"
              onClick={() => onSelectTemplate(tpl.id)}
            >
              <div className="template-icon">
                <IconDisc size={22} />
              </div>
              <div className="template-title">{tpl.title}</div>
              <div className="template-summary">{tpl.summary}</div>
            </button>
          ))}
        </div>
      </div>
    </div>
  );
}
