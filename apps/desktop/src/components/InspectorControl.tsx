import type { ReactNode } from "react";
import { IconHelp, IconReset } from "./Icons";

interface InspectorFieldProps {
  label: string;
  valueLabel?: string;
  help?: string;
  canReset?: boolean;
  onReset?: () => void;
  children: ReactNode;
}

/**
 * macOS-parity inspector control row:
 * Shows both the reset (↺) button and help (?) icon ONLY on hover/focus of the row container.
 */
export function InspectorField({
  label,
  valueLabel,
  help,
  canReset = false,
  onReset,
  children,
}: InspectorFieldProps) {
  return (
    <div className="field-row hover-tools-container">
      <div className="field-header">
        <span className="field-label-group">
          <span>{label}</span>
          {help && (
            <button
              type="button"
              className="icon-ghost hover-only-tool"
              title={help}
              aria-label={`Help: ${label}`}
            >
              <IconHelp size={12} />
            </button>
          )}
        </span>
        <span className="field-value-group">
          {canReset && onReset && (
            <button
              type="button"
              className="icon-ghost hover-only-tool"
              title={`Reset ${label}`}
              aria-label={`Reset ${label}`}
              onClick={onReset}
            >
              <IconReset size={11} />
            </button>
          )}
          {valueLabel !== undefined && <strong>{valueLabel}</strong>}
        </span>
      </div>
      {children}
    </div>
  );
}
