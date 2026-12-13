import { useEffect, useLayoutEffect, useRef, useState } from "react";
import {
  applyDesignAgentOperations,
  DESIGN_AGENT_FOLLOW_UP_ACTIONS,
  DESIGN_AGENT_STARTER_ACTIONS,
  runDiscDesignAgentTurn,
  type DesignAgentDeferredRequest,
  type DesignAgentTurnMessage,
} from "../lib/discDesignAgent";
import type { StudioDocument } from "../lib/studioTypes";
import {
  IconArrowUp,
  IconCubeTransparent,
  IconFilm,
  IconListChecks,
  IconSettings,
  IconSparkles,
  IconSun,
  IconTrash,
  IconUndo,
} from "./Icons";

interface DesignAgentPanelProps {
  doc: StudioDocument;
  geminiApiKey: string;
  openaiApiKey: string;
  anthropicApiKey?: string;
  meshyApiKey: string;
  onCommitDoc: (next: StudioDocument) => void;
  onDeferredRequests: (requests: DesignAgentDeferredRequest[]) => void;
  onOpenSettings: () => void;
  onOpenReview?: () => void;
  onUndo?: () => void;
  canUndo?: boolean;
}

function starterPromptIcon(index: number) {
  switch (index % 4) {
    case 0:
      return <IconSparkles size={13} className="accent-icon" />;
    case 1:
      return <IconCubeTransparent size={13} className="accent-icon" />;
    case 2:
      return <IconFilm size={13} className="accent-icon" />;
    default:
      return <IconSun size={13} className="accent-icon" />;
  }
}

export function DesignAgentPanel({
  doc,
  geminiApiKey,
  openaiApiKey,
  anthropicApiKey = "",
  meshyApiKey,
  onCommitDoc,
  onDeferredRequests,
  onOpenSettings,
  onOpenReview,
  onUndo,
  canUndo = false,
}: DesignAgentPanelProps) {
  const [backend, setBackend] = useState<"gemini" | "openai" | "anthropic">(
    geminiApiKey.trim()
      ? "gemini"
      : openaiApiKey.trim()
        ? "openai"
        : anthropicApiKey.trim()
          ? "anthropic"
          : "gemini",
  );
  const [prompt, setPrompt] = useState("");
  const [messages, setMessages] = useState<DesignAgentTurnMessage[]>([]);
  const [busy, setBusy] = useState(false);

  // A result computed for a previous project must never replace a newly opened one.
  const currentDoc = useRef<StudioDocument | null>(doc);
  useLayoutEffect(() => {
    currentDoc.current = doc;
    return () => { currentDoc.current = null; };
  }, [doc]);

  // Auto-select a newly configured provider as soon as keys are saved in Settings
  useEffect(() => {
    const currentHasKey =
      (backend === "gemini" && geminiApiKey.trim().length > 0) ||
      (backend === "openai" && openaiApiKey.trim().length > 0) ||
      (backend === "anthropic" && anthropicApiKey.trim().length > 0);
    if (!currentHasKey) {
      if (geminiApiKey.trim()) setBackend("gemini");
      else if (openaiApiKey.trim()) setBackend("openai");
      else if (anthropicApiKey.trim()) setBackend("anthropic");
    }
  }, [backend, geminiApiKey, openaiApiKey, anthropicApiKey]);

  const activeKey =
    backend === "gemini"
      ? geminiApiKey.trim()
      : backend === "openai"
        ? openaiApiKey.trim()
        : anthropicApiKey.trim();
  const isConfigured = activeKey.length > 0;

  const submitPrompt = async (text: string) => {
    const clean = text.trim();
    if (!clean || busy) return;
    if (!isConfigured) {
      onOpenSettings();
      return;
    }

    const userMsg: DesignAgentTurnMessage = {
      id: `u-${Date.now().toString(36)}`,
      role: "user",
      content: clean,
    };
    const nextHistory = [...messages, userMsg];
    setMessages(nextHistory);
    setPrompt("");
    setBusy(true);

    try {
      const response = await runDiscDesignAgentTurn({
        prompt: clean,
        doc,
        history: messages,
        backend,
        apiKey: activeKey,
        capabilities: {
          depth3D: geminiApiKey.trim().length > 0,
          meshy3D: meshyApiKey.trim().length > 0,
        },
      });
      if (currentDoc.current !== doc) return;
      const { nextDoc, appliedCount, deferred } = await applyDesignAgentOperations(
        doc,
        response.operations,
      );
      if (currentDoc.current !== doc) return;
      if (appliedCount > 0) {
        onCommitDoc(nextDoc);
      }
      if (deferred.length > 0) {
        onDeferredRequests(deferred);
      }
      setMessages((prev) => [
        ...prev,
        {
          id: `a-${Date.now().toString(36)}`,
          role: "assistant",
          content: response.summary,
          appliedCount,
          deferredCount: deferred.length,
        },
      ]);
    } catch (err) {
      setMessages((prev) => [
        ...prev,
        {
          id: `e-${Date.now().toString(36)}`,
          role: "assistant",
          content: String(err),
          error: String(err),
        },
      ]);
    } finally {
      setBusy(false);
    }
  };

  return (
    <div style={{ display: "flex", flexDirection: "column", height: "100%", minHeight: 0 }}>
      {/* Header Bar (macOS DesignAgentView parity: provider pill left, Review + Settings + Clear right) */}
      <div className="designer-header">
        <div className="designer-provider-pill">
          <IconSparkles size={12} className="accent-icon" />
          <select
            aria-label="AI Designer backend"
            value={backend}
            onChange={(e) => setBackend(e.target.value as "gemini" | "openai" | "anthropic")}
          >
            <option value="gemini">Gemini</option>
            <option value="openai">OpenAI</option>
            <option value="anthropic">Claude</option>
          </select>
        </div>

        <div style={{ display: "flex", alignItems: "center", gap: 4, flexShrink: 0 }}>
          {onOpenReview && (
            <button
              type="button"
              className="btn btn-compact"
              onClick={onOpenReview}
              title="Run Pre-Burn Optical & AI Vision Review"
              style={{ gap: 5, padding: "0 8px", fontSize: 11.5 }}
            >
              <IconListChecks size={13} />
              <span>Review</span>
            </button>
          )}
          <button
            type="button"
            className="stage-icon-btn"
            onClick={onOpenSettings}
            title="AI & API Settings"
            aria-label="AI & API Settings"
          >
            <IconSettings size={14} />
          </button>
          <button
            type="button"
            className="stage-icon-btn"
            onClick={() => setMessages([])}
            disabled={busy || messages.length === 0}
            title="Clear Conversation"
            aria-label="Clear Conversation"
          >
            <IconTrash size={13} />
          </button>
        </div>
      </div>

      {/* Transcript / Empty State */}
      <div
        style={{
          flex: 1,
          minHeight: 160,
          overflowY: "auto",
          padding: "12px 13px",
          display: "flex",
          flexDirection: "column",
          gap: 10,
        }}
      >
        {!isConfigured && (
          <div className="banner-row banner-warn" style={{ flexDirection: "column", alignItems: "flex-start", gap: 8 }}>
            <div style={{ fontSize: 11.5, lineHeight: 1.45 }}>
              Add a {backend === "gemini" ? "Gemini" : backend === "openai" ? "OpenAI" : "Anthropic"} API key in Settings to design and edit discs conversationally.
            </div>
            <button type="button" className="btn btn-compact btn-primary" onClick={onOpenSettings}>
              Open Settings
            </button>
          </div>
        )}

        {messages.length === 0 ? (
          <div style={{ display: "flex", flexDirection: "column", gap: 12 }}>
            <div style={{ display: "flex", flexDirection: "column", gap: 4 }}>
              <div style={{ display: "flex", alignItems: "center", gap: 6, fontSize: 13.5, fontWeight: 600 }}>
                <IconSparkles size={14} className="accent-icon" />
                <span>AI Disc Designer</span>
              </div>
              <div style={{ fontSize: 11.5, color: "var(--muted)", lineHeight: 1.45 }}>
                Describe a hologram layout, dual-state tilt reveal, or 3D centerpiece. Edits apply directly with full undo support.
              </div>
            </div>

            <div style={{ display: "flex", flexDirection: "column", gap: 6 }}>
              <div style={{ fontSize: 11.5, fontWeight: 600, color: "var(--muted)" }}>Try a Prompt</div>
              <div className="designer-prompt-grid">
                {DESIGN_AGENT_STARTER_ACTIONS.map((act, idx) => (
                  <button
                    key={act.id}
                    type="button"
                    className="designer-prompt-tile"
                    disabled={busy}
                    onClick={() => void submitPrompt(act.prompt)}
                  >
                    {starterPromptIcon(idx)}
                    <span>{act.title}</span>
                  </button>
                ))}
              </div>
            </div>
          </div>
        ) : (
          messages.map((m, idx) => {
            const isLatestAssistant = m.role === "assistant" && idx === messages.length - 1;
            return (
              <div
                key={m.id}
                style={{
                  marginLeft: m.role === "user" ? 24 : 0,
                  padding: "9px 11px",
                  borderRadius: "var(--radius-card)",
                  fontSize: 12,
                  lineHeight: 1.45,
                  background:
                    m.role === "user"
                      ? "var(--accent-soft)"
                      : m.error
                        ? "rgba(239, 68, 68, 0.14)"
                        : "var(--panel-2)",
                  border: `1px solid ${
                    m.role === "user"
                      ? "var(--accent-border)"
                      : m.error
                        ? "rgba(239, 68, 68, 0.35)"
                        : "var(--border)"
                  }`,
                }}
              >
                <div>{m.content}</div>
                {m.role === "assistant" && !m.error && (m.appliedCount || m.deferredCount) ? (
                  <div
                    style={{
                      marginTop: 6,
                      display: "flex",
                      alignItems: "center",
                      justifyContent: "space-between",
                      gap: 6,
                      fontSize: 11,
                      color: "var(--muted)",
                    }}
                  >
                    <span>
                      {m.appliedCount ? `Applied ${m.appliedCount} edit${m.appliedCount === 1 ? "" : "s"}` : ""}
                      {m.appliedCount && m.deferredCount ? " · " : ""}
                      {m.deferredCount ? `Queued ${m.deferredCount} AI asset${m.deferredCount === 1 ? "" : "s"}` : ""}
                    </span>
                    {isLatestAssistant && (
                      <div style={{ display: "inline-flex", gap: 4 }}>
                        {onOpenReview && (
                          <button
                            type="button"
                            className="btn btn-compact"
                            onClick={onOpenReview}
                            style={{ height: 22, padding: "0 6px", fontSize: 10.5 }}
                          >
                            Review
                          </button>
                        )}
                        {onUndo && canUndo && (
                          <button
                            type="button"
                            className="btn btn-compact"
                            onClick={onUndo}
                            style={{ height: 22, padding: "0 6px", fontSize: 10.5, gap: 3 }}
                          >
                            <IconUndo size={11} />
                            Undo
                          </button>
                        )}
                      </div>
                    )}
                  </div>
                ) : null}
              </div>
            );
          })
        )}

        {busy && (
          <div style={{ fontSize: 12, color: "var(--muted)", padding: "4px 2px" }}>
            Designing hologram layout...
          </div>
        )}
      </div>

      {/* Composer (macOS DesignAgentView parity: follow-up chips + inline input & circular send + meta footer) */}
      <div
        style={{
          borderTop: "1px solid var(--border)",
          padding: "10px 12px",
          display: "flex",
          flexDirection: "column",
          gap: 7,
          flexShrink: 0,
        }}
      >
        {messages.length > 0 && (
          <div style={{ display: "flex", flexWrap: "wrap", gap: 5 }}>
            {DESIGN_AGENT_FOLLOW_UP_ACTIONS.map((act) => (
              <button
                key={act.id}
                type="button"
                className="btn btn-compact"
                disabled={busy}
                onClick={() => void submitPrompt(act.prompt)}
                style={{ fontSize: 11, height: 24, padding: "0 8px" }}
              >
                {act.title}
              </button>
            ))}
          </div>
        )}

        <div className="designer-composer-row">
          <textarea
            rows={2}
            value={prompt}
            disabled={busy}
            onChange={(e) => setPrompt(e.target.value)}
            onKeyDown={(e) => {
              if (e.key === "Enter" && !e.shiftKey) {
                e.preventDefault();
                void submitPrompt(prompt);
              }
            }}
            placeholder="Describe a disc design or edit…"
            className="text-input"
            style={{
              flex: 1,
              resize: "none",
              minHeight: 48,
              maxHeight: 96,
              fontSize: 12,
              padding: "7px 10px",
              lineHeight: 1.35,
              overflowY: prompt.includes("\n") || prompt.length > 48 ? "auto" : "hidden",
            }}
          />
          <button
            type="button"
            className="designer-send-circle"
            disabled={busy || !prompt.trim()}
            onClick={() => void submitPrompt(prompt)}
            title="Apply Design (Enter)"
            aria-label="Apply Design"
          >
            <IconArrowUp size={14} />
          </button>
        </div>

        <div className="designer-meta-footer">
          <span>
            {doc.layers.length} {doc.layers.length === 1 ? "layer" : "layers"} on disc
          </span>
          <span>Ctrl+Z Undo</span>
        </div>
      </div>
    </div>
  );
}
