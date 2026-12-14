import { useEffect, useState } from "react";
import { UpdateSettings, type UpdateState } from "./AppUpdates";
import type { DiscFormat } from "@holodisc/optical/dvd";
import { openExternalUrl, type BurnSpeed, type HostPlatformInfo } from "../tauriBridge";
import {
  IconArrowUpRight,
  IconClose,
  IconCoffee,
  IconCopy,
  IconCubeTransparent,
  IconDisc,
  IconInfo,
  IconKey,
  IconMessageSquare,
  IconPaintBrush,
  IconPlug,
  IconSparkles,
} from "./Icons";

export const HOLODISC_API_KEYS_STORAGE_KEY = "holodisc.apiKeys.v1";
export const HOLODISC_DRIVE_PREFS_STORAGE_KEY = "holodisc.drivePrefs.v1";
export const HOLODISC_REVIEW_PREFS_STORAGE_KEY = "holodisc.reviewPrefs.v1";
export const HOLODISC_DEPTH_PREFS_STORAGE_KEY = "holodisc.depthPrefs.v1";
export const HOLODISC_THEME_STORAGE_KEY = "holodisc.theme.v1";
export const HOLODISC_MCP_READONLY_STORAGE_KEY = "holodisc.mcp.readOnlyMode";

export type ApiProviderId = "openai" | "anthropic" | "gemini" | "meshy";

export interface StoredApiKeys {
  openai: string;
  anthropic: string;
  gemini: string;
  meshy: string;
}

export type ThemeMode = "dark" | "light" | "system";

export type SettingsTabId =
  | "opticalDrive"
  | "mcpServer"
  | "aiApis"
  | "depthModels"
  | "agents"
  | "appearance"
  | "about";

export type McpClientId =
  | "claudeCode"
  | "claudeDesktop"
  | "cursor"
  | "codex"
  | "antigravity";

export interface McpClientEntry {
  id: McpClientId;
  name: string;
  configPath: string;
  detected?: boolean;
  connected?: boolean;
}

export interface McpSettingsStatus {
  executablePath?: string;
  setupError?: string;
  readOnly?: boolean;
  clients?: McpClientEntry[];
}

export interface ReviewCouncilPrefs {
  enabledProviders: {
    openai: boolean;
    anthropic: boolean;
    gemini: boolean;
  };
  autoReviewBeforeBurn: boolean;
  preferredDesignerProvider: "auto" | "openai" | "anthropic" | "gemini";
}

export interface DepthModelPrefs {
  defaultResolution: 64 | 96 | 128;
  preferGeminiBoost: boolean;
}

export interface DrivePrefs {
  defaultFormat: DiscFormat;
  defaultSpeed: BurnSpeed;
  ejectAfter: boolean;
  smartTrimOuterRing: boolean;
}

export interface SettingsModalProps {
  updates: UpdateState;
  open: boolean;
  defaultFormat: DiscFormat;
  defaultSpeed: BurnSpeed;
  ejectAfter: boolean;
  hostPlatform: HostPlatformInfo | null;
  onDefaultFormatChange: (fmt: DiscFormat) => void;
  onDefaultSpeedChange: (speed: BurnSpeed) => void;
  onEjectAfterChange: (v: boolean) => void;
  onClose: () => void;
  // Optional extended Phase 3 props
  initialTab?: SettingsTabId;
  theme?: ThemeMode;
  onThemeChange?: (theme: ThemeMode) => void;
  mcpStatus?: McpSettingsStatus | null;
  onInstallMcpClient?: (clientId: McpClientId, readOnly: boolean) => Promise<void> | void;
  onCopyMcpSnippet?: (kind: "json" | "cli", text: string) => void;
  onApiKeysChange?: (keys: StoredApiKeys) => void;
}

export function loadStoredApiKeys(): StoredApiKeys {
  const empty: StoredApiKeys = { openai: "", anthropic: "", gemini: "", meshy: "" };
  if (typeof window === "undefined") return empty;
  try {
    const raw = window.localStorage.getItem(HOLODISC_API_KEYS_STORAGE_KEY);
    if (!raw) return empty;
    const parsed = JSON.parse(raw) as Partial<StoredApiKeys>;
    return {
      openai: typeof parsed.openai === "string" ? parsed.openai.trim() : "",
      anthropic: typeof parsed.anthropic === "string" ? parsed.anthropic.trim() : "",
      gemini: typeof parsed.gemini === "string" ? parsed.gemini.trim() : "",
      meshy: typeof parsed.meshy === "string" ? parsed.meshy.trim() : "",
    };
  } catch {
    return empty;
  }
}

export function saveStoredApiKeys(keys: StoredApiKeys): void {
  if (typeof window === "undefined") return;
  try {
    window.localStorage.setItem(
      HOLODISC_API_KEYS_STORAGE_KEY,
      JSON.stringify({
        openai: keys.openai.trim(),
        anthropic: keys.anthropic.trim(),
        gemini: keys.gemini.trim(),
        meshy: keys.meshy.trim(),
      }),
    );
  } catch {
    // Ignore storage quota errors
  }
}

export function redactSecret(text: string, secret?: string | null): string {
  if (!secret || secret.length < 8) return text;
  return text.split(secret).join("[redacted]");
}

export function loadReviewCouncilPrefs(): ReviewCouncilPrefs {
  const fallback: ReviewCouncilPrefs = {
    enabledProviders: { openai: true, anthropic: true, gemini: true },
    autoReviewBeforeBurn: false,
    preferredDesignerProvider: "auto",
  };
  if (typeof window === "undefined") return fallback;
  try {
    const raw = window.localStorage.getItem(HOLODISC_REVIEW_PREFS_STORAGE_KEY);
    if (!raw) return fallback;
    const parsed = JSON.parse(raw) as Partial<ReviewCouncilPrefs>;
    return {
      enabledProviders: {
        openai: parsed.enabledProviders?.openai ?? true,
        anthropic: parsed.enabledProviders?.anthropic ?? true,
        gemini: parsed.enabledProviders?.gemini ?? true,
      },
      autoReviewBeforeBurn: Boolean(parsed.autoReviewBeforeBurn),
      preferredDesignerProvider:
        parsed.preferredDesignerProvider === "openai" ||
        parsed.preferredDesignerProvider === "anthropic" ||
        parsed.preferredDesignerProvider === "gemini"
          ? parsed.preferredDesignerProvider
          : "auto",
    };
  } catch {
    return fallback;
  }
}

export function saveReviewCouncilPrefs(prefs: ReviewCouncilPrefs): void {
  if (typeof window === "undefined") return;
  try {
    window.localStorage.setItem(HOLODISC_REVIEW_PREFS_STORAGE_KEY, JSON.stringify(prefs));
  } catch {
    // Ignore storage errors
  }
}

/** Settings → Depth Models defaults (also read by the Create 3D Hologram dialog). */
export function loadDepthModelPrefs(): DepthModelPrefs {
  const fallback: DepthModelPrefs = { defaultResolution: 96, preferGeminiBoost: false };
  if (typeof window === "undefined") return fallback;
  try {
    const raw = window.localStorage.getItem(HOLODISC_DEPTH_PREFS_STORAGE_KEY);
    if (!raw) return fallback;
    const parsed = JSON.parse(raw) as Partial<DepthModelPrefs>;
    const res =
      parsed.defaultResolution === 64 || parsed.defaultResolution === 128
        ? parsed.defaultResolution
        : 96;
    return {
      defaultResolution: res,
      preferGeminiBoost: Boolean(parsed.preferGeminiBoost),
    };
  } catch {
    return fallback;
  }
}

function saveDepthModelPrefs(prefs: DepthModelPrefs): void {
  if (typeof window === "undefined") return;
  try {
    window.localStorage.setItem(HOLODISC_DEPTH_PREFS_STORAGE_KEY, JSON.stringify(prefs));
  } catch {
    // Ignore
  }
}

/**
 * Settings → Optical Drive "Smart trim unused outer blank ring" (default off, like macOS
 * trimUnusedOuterMargin, so default burn output does not change). A stored value wins.
 */
export function loadDriveSmartTrim(): boolean {
  if (typeof window === "undefined") return false;
  try {
    const raw = window.localStorage.getItem(HOLODISC_DRIVE_PREFS_STORAGE_KEY);
    if (!raw) return false;
    const parsed = JSON.parse(raw) as Partial<DrivePrefs> | null;
    return typeof parsed?.smartTrimOuterRing === "boolean" ? parsed.smartTrimOuterRing : false;
  } catch {
    return false;
  }
}

function saveDrivePrefs(prefs: DrivePrefs): void {
  if (typeof window === "undefined") return;
  try {
    window.localStorage.setItem(HOLODISC_DRIVE_PREFS_STORAGE_KEY, JSON.stringify(prefs));
  } catch {
    // Ignore
  }
}

function loadStoredTheme(): ThemeMode {
  if (typeof window === "undefined") return "dark";
  try {
    const raw = window.localStorage.getItem(HOLODISC_THEME_STORAGE_KEY);
    if (raw === "light" || raw === "system" || raw === "dark") return raw;
    return "dark";
  } catch {
    return "dark";
  }
}

const PREFERS_LIGHT_QUERY = "(prefers-color-scheme: light)";

/** Current OS appearance, used to label the "System" theme as "System (Light)" / "System (Dark)". */
function readSystemPrefersLight(): boolean {
  if (typeof window === "undefined" || typeof window.matchMedia !== "function") return false;
  return window.matchMedia(PREFERS_LIGHT_QUERY).matches;
}

function defaultExecutablePath(os?: string): string {
  if (os === "windows") return "C:\\Program Files\\HoloDisc\\holodisc-mcp.exe";
  if (os === "macos") return "/Applications/HoloDisc.app/Contents/MacOS/holodisc-mcp";
  return "/usr/local/bin/holodisc-mcp";
}

function defaultMcpClients(os?: string): McpClientEntry[] {
  const isWin = os === "windows";
  const isMac = os === "macos";
  return [
    {
      id: "claudeCode",
      name: "Claude Code",
      configPath: isWin ? "%USERPROFILE%\\.claude.json" : "~/.claude.json",
    },
    {
      id: "claudeDesktop",
      name: "Claude Desktop",
      configPath: isWin
        ? "%APPDATA%\\Claude\\claude_desktop_config.json"
        : isMac
          ? "~/Library/Application Support/Claude/claude_desktop_config.json"
          : // Linux honors XDG_CONFIG_HOME; inside Tauri the MCP status reports the resolved path instead.
            "$XDG_CONFIG_HOME/Claude/claude_desktop_config.json (fallback ~/.config/Claude/claude_desktop_config.json)",
    },
    {
      id: "cursor",
      name: "Cursor",
      configPath: isWin ? "%USERPROFILE%\\.cursor\\mcp.json" : "~/.cursor/mcp.json",
    },
    {
      id: "codex",
      name: "Codex",
      configPath: isWin ? "%USERPROFILE%\\.codex\\config.toml" : "~/.codex/config.toml",
    },
    {
      id: "antigravity",
      name: "Antigravity",
      configPath: isWin
        ? "%USERPROFILE%\\.gemini\\antigravity\\mcp_config.json"
        : "~/.gemini/antigravity/mcp_config.json",
    },
  ];
}

const API_PROVIDER_META: ReadonlyArray<{
  id: ApiProviderId;
  label: string;
  purpose: string;
  placeholder: string;
}> = [
  {
    id: "openai",
    label: "OpenAI",
    purpose: "AI Disc Designer and Multi-Agent Pre-Burn Review",
    placeholder: "sk-...",
  },
  {
    id: "anthropic",
    label: "Anthropic",
    purpose: "AI Disc Designer and Multi-Agent Pre-Burn Review",
    placeholder: "sk-ant-...",
  },
  {
    id: "gemini",
    label: "Gemini",
    purpose: "Photo-to-3D Depth Boost, AI Disc Designer, and Multi-Agent Review",
    placeholder: "AIza...",
  },
  {
    id: "meshy",
    label: "Meshy",
    purpose: "Text-to-3D and Image-to-3D mesh generation",
    placeholder: "msy_...",
  },
];

const SETTINGS_TABS: ReadonlyArray<{
  id: SettingsTabId;
  label: string;
}> = [
  { id: "agents", label: "Agents" },
  { id: "mcpServer", label: "MCP Server" },
  { id: "aiApis", label: "AI & APIs" },
  { id: "depthModels", label: "Depth Models" },
  { id: "opticalDrive", label: "Optical Drive" },
  { id: "appearance", label: "Appearance" },
  { id: "about", label: "About" },
];

export function SettingsModal({
  updates,
  open,
  defaultFormat,
  defaultSpeed,
  ejectAfter,
  hostPlatform,
  onDefaultFormatChange,
  onDefaultSpeedChange,
  onEjectAfterChange,
  onClose,
  initialTab,
  theme,
  onThemeChange,
  mcpStatus,
  onInstallMcpClient,
  onCopyMcpSnippet,
  onApiKeysChange,
}: SettingsModalProps) {
  const [activeTab, setActiveTab] = useState<SettingsTabId>(initialTab ?? "agents");
  const [apiKeys, setApiKeys] = useState<StoredApiKeys>(() => loadStoredApiKeys());
  const [draftKeys, setDraftKeys] = useState<Record<ApiProviderId, string>>({
    openai: "",
    anthropic: "",
    gemini: "",
    meshy: "",
  });
  const [editingKey, setEditingKey] = useState<Record<ApiProviderId, boolean>>({
    openai: false,
    anthropic: false,
    gemini: false,
    meshy: false,
  });

  const [smartTrimOuterRing, setSmartTrimOuterRing] = useState<boolean>(() => loadDriveSmartTrim());
  const [reviewPrefs, setReviewPrefs] = useState<ReviewCouncilPrefs>(() => loadReviewCouncilPrefs());
  const [depthPrefs, setDepthPrefs] = useState<DepthModelPrefs>(() => loadDepthModelPrefs());
  const [localTheme, setLocalTheme] = useState<ThemeMode>(() => theme ?? loadStoredTheme());
  const [mcpReadOnly, setMcpReadOnly] = useState<boolean>(() => {
    if (typeof window === "undefined") return false;
    return window.localStorage.getItem(HOLODISC_MCP_READONLY_STORAGE_KEY) === "true";
  });
  const [connectedMcpIds, setConnectedMcpIds] = useState<Record<string, boolean>>({});
  const [installingClient, setInstallingClient] = useState<McpClientId | null>(null);
  const [mcpNotice, setMcpNotice] = useState<{ tone: "ok" | "warn"; text: string } | null>(null);
  const [systemPrefersLight, setSystemPrefersLight] = useState<boolean>(() => readSystemPrefersLight());

  // Follow OS light/dark changes live while mounted, for the About "System (Light)/(Dark)" label.
  useEffect(() => {
    if (typeof window === "undefined" || typeof window.matchMedia !== "function") return;
    const query = window.matchMedia(PREFERS_LIGHT_QUERY);
    const onChange = (event: MediaQueryListEvent) => setSystemPrefersLight(event.matches);
    query.addEventListener("change", onChange);
    return () => query.removeEventListener("change", onChange);
  }, []);

  // Re-read on each open: App also writes the drive prefs key, and a WebView may miss a
  // color-scheme change event while the dialog is closed.
  useEffect(() => {
    if (!open) return;
    setSmartTrimOuterRing(loadDriveSmartTrim());
    setSystemPrefersLight(readSystemPrefersLight());
  }, [open]);

  useEffect(() => {
    if (open) {
      setApiKeys(loadStoredApiKeys());
      setReviewPrefs(loadReviewCouncilPrefs());
      setDepthPrefs(loadDepthModelPrefs());
      setLocalTheme(theme ?? loadStoredTheme());
      if (initialTab) setActiveTab(initialTab);
      setMcpNotice(null);
    }
  }, [open, initialTab, theme]);

  useEffect(() => {
    if (!open) return;
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.key === "Escape") onClose();
    };
    window.addEventListener("keydown", onKeyDown);
    return () => window.removeEventListener("keydown", onKeyDown);
  }, [open, onClose]);

  if (!open) return null;

  const effectiveTheme: ThemeMode = theme ?? localTheme;
  const themeLabel =
    effectiveTheme === "system"
      ? `System (${systemPrefersLight ? "Light" : "Dark"})`
      : effectiveTheme === "light"
        ? "Light"
        : "Dark";
  const executablePath = mcpStatus?.executablePath || defaultExecutablePath(hostPlatform?.os);
  const mcpClients =
    mcpStatus?.clients && mcpStatus.clients.length > 0
      ? mcpStatus.clients
      : defaultMcpClients(hostPlatform?.os);

  const persistDrive = (next: Partial<DrivePrefs>) => {
    saveDrivePrefs({
      defaultFormat: next.defaultFormat ?? defaultFormat,
      defaultSpeed: next.defaultSpeed ?? defaultSpeed,
      ejectAfter: next.ejectAfter ?? ejectAfter,
      smartTrimOuterRing: next.smartTrimOuterRing ?? smartTrimOuterRing,
    });
  };

  const handleFormatSelect = (fmt: DiscFormat) => {
    onDefaultFormatChange(fmt);
    persistDrive({ defaultFormat: fmt });
  };

  const handleSpeedSelect = (spd: BurnSpeed) => {
    onDefaultSpeedChange(spd);
    persistDrive({ defaultSpeed: spd });
  };

  const handleEjectToggle = (checked: boolean) => {
    onEjectAfterChange(checked);
    persistDrive({ ejectAfter: checked });
  };

  const handleSmartTrimToggle = (checked: boolean) => {
    setSmartTrimOuterRing(checked);
    persistDrive({ smartTrimOuterRing: checked });
  };

  const handleSaveKey = (provider: ApiProviderId) => {
    const trimmed = draftKeys[provider].trim();
    if (!trimmed) return;
    const next: StoredApiKeys = { ...apiKeys, [provider]: trimmed };
    setApiKeys(next);
    saveStoredApiKeys(next);
    onApiKeysChange?.(next);
    setDraftKeys((prev) => ({ ...prev, [provider]: "" }));
    setEditingKey((prev) => ({ ...prev, [provider]: false }));
  };

  const handleClearKey = (provider: ApiProviderId) => {
    const next: StoredApiKeys = { ...apiKeys, [provider]: "" };
    setApiKeys(next);
    saveStoredApiKeys(next);
    onApiKeysChange?.(next);
    setDraftKeys((prev) => ({ ...prev, [provider]: "" }));
    setEditingKey((prev) => ({ ...prev, [provider]: false }));
  };

  const updateReviewPrefs = (next: ReviewCouncilPrefs) => {
    setReviewPrefs(next);
    saveReviewCouncilPrefs(next);
  };

  const updateDepthPrefs = (next: DepthModelPrefs) => {
    setDepthPrefs(next);
    saveDepthModelPrefs(next);
  };

  const handleThemeSelect = (next: ThemeMode) => {
    setLocalTheme(next);
    try {
      window.localStorage.setItem(HOLODISC_THEME_STORAGE_KEY, next);
    } catch {
      // Ignore
    }
    if (onThemeChange) {
      onThemeChange(next);
    } else if (typeof document !== "undefined") {
      if (next === "system") {
        document.documentElement.removeAttribute("data-theme");
      } else {
        document.documentElement.setAttribute("data-theme", next);
      }
    }
  };

  const mcpJsonSnippet = JSON.stringify(
    {
      mcpServers: {
        holodisc: {
          command: executablePath,
          args: mcpReadOnly ? ["--read-only"] : [],
        },
      },
    },
    null,
    2,
  );

  const mcpCliCommand = `claude mcp add holodisc -- "${executablePath}"${mcpReadOnly ? " --read-only" : ""}`;

  const copyText = async (kind: "json" | "cli", text: string, label: string) => {
    try {
      await navigator.clipboard.writeText(text);
      onCopyMcpSnippet?.(kind, text);
      setMcpNotice({ tone: "ok", text: label });
    } catch {
      setMcpNotice({ tone: "warn", text: "Clipboard access unavailable in this context." });
    }
  };

  const handleConnectMcpClient = async (client: McpClientEntry) => {
    setMcpNotice(null);
    setInstallingClient(client.id);
    try {
      if (onInstallMcpClient) {
        await onInstallMcpClient(client.id, mcpReadOnly);
        setConnectedMcpIds((prev) => ({ ...prev, [client.id]: true }));
        setMcpNotice({
          tone: "ok",
          text: `Connected ${client.name}. Restart ${client.name} if it is already open.`,
        });
      } else {
        const snippet =
          client.id === "claudeCode"
            ? mcpCliCommand
            : client.id === "codex"
              ? `[mcp_servers.holodisc]\ncommand = "${executablePath}"\nargs = [${mcpReadOnly ? '"--read-only"' : ""}]`
              : mcpJsonSnippet;
        await navigator.clipboard.writeText(snippet);
        onCopyMcpSnippet?.(client.id === "claudeCode" ? "cli" : "json", snippet);
        setConnectedMcpIds((prev) => ({ ...prev, [client.id]: true }));
        setMcpNotice({
          tone: "ok",
          text: `Copied ${client.name} MCP config to clipboard (${client.configPath}).`,
        });
      }
    } catch (err) {
      const msg = err instanceof Error ? err.message : "Could not connect client.";
      setMcpNotice({ tone: "warn", text: `${client.name}: ${msg}` });
    } finally {
      setInstallingClient(null);
    }
  };

  const renderTabIcon = (id: SettingsTabId) => {
    switch (id) {
      case "agents":
        return <IconSparkles size={14} />;
      case "mcpServer":
        return <IconPlug size={14} />;
      case "aiApis":
        return <IconKey size={14} />;
      case "depthModels":
        return <IconCubeTransparent size={14} />;
      case "opticalDrive":
        return <IconDisc size={14} />;
      case "appearance":
        return <IconPaintBrush size={14} />;
      case "about":
        return <IconInfo size={14} />;
    }
  };

  return (
    <div
      className="modal-backdrop"
      role="dialog"
      aria-modal="true"
      aria-label="Settings"
      onMouseDown={(e) => {
        if (e.target === e.currentTarget) onClose();
      }}
    >
      <div
        className="modal-card"
        style={{
          width: "min(760px, 94vw)",
          height: "min(560px, 88vh)",
        }}
      >
        <div
          className="modal-header"
          style={{
            display: "flex",
            alignItems: "center",
            justifyContent: "space-between",
            padding: "13px 16px",
            borderBottom: "1px solid var(--border)",
            flexShrink: 0,
          }}
        >
          <h2 style={{ margin: 0, fontSize: 15, fontWeight: 600 }}>Settings</h2>
          <button type="button" className="icon-btn" onClick={onClose} aria-label="Close Settings">
            <IconClose />
          </button>
        </div>

        <div
          style={{
            display: "grid",
            gridTemplateColumns: "184px 1fr",
            flex: 1,
            minHeight: 0,
            overflow: "hidden",
          }}
        >
          {/* Left 7-Section Sidebar (uses .layer-row so Fluent 3px accent rail & Adwaita selection apply natively) */}
          <nav
            aria-label="Settings sections"
            style={{
              borderRight: "1px solid var(--border)",
              padding: "12px 10px",
              display: "flex",
              flexDirection: "column",
              gap: 3,
              overflowY: "auto",
              background: "var(--seg-track)",
            }}
          >
            {SETTINGS_TABS.map((tab) => {
              const selected = activeTab === tab.id;
              return (
                <button
                  key={tab.id}
                  type="button"
                  onClick={() => setActiveTab(tab.id)}
                  className={`layer-row ${selected ? "layer-row-active" : ""}`}
                  style={{
                    appearance: "none",
                    border: "1px solid transparent",
                    width: "100%",
                    color: selected ? "var(--text)" : "var(--muted)",
                    fontWeight: selected ? 600 : 500,
                    textAlign: "left",
                  }}
                >
                  <span
                    className={`layer-icon ${selected ? "layer-icon-active" : ""}`}
                  >
                    {renderTabIcon(tab.id)}
                  </span>
                  <span>{tab.label}</span>
                </button>
              );
            })}
          </nav>

          {/* Right Detail Pane */}
          <div className="settings-body" style={{ flex: 1, minHeight: 0 }}>
            {activeTab === "opticalDrive" && (
              <>
                <div className="settings-group">
                  <h3>Optical Drive &amp; Burn Defaults</h3>
                  <div
                    className="boxed-list"
                    style={{
                      padding: 12,
                      borderRadius: 10,
                      background: "var(--panel-2)",
                      border: "1px solid var(--border)",
                    }}
                  >
                    <div className="settings-row boxed-list-row">
                      <span>Default Disc Format</span>
                      <div className="segmented settings-inline-control">
                        <button
                          type="button"
                          className={`btn ${defaultFormat === "bdr" ? "btn-active" : ""}`}
                          onClick={() => handleFormatSelect("bdr")}
                        >
                          BD-R 25 GB
                        </button>
                        <button
                          type="button"
                          className={`btn ${defaultFormat === "dvdr" ? "btn-active" : ""}`}
                          onClick={() => handleFormatSelect("dvdr")}
                        >
                          DVD-R 4.7 GB
                        </button>
                        <button
                          type="button"
                          className={`btn ${defaultFormat === "cdr700" ? "btn-active" : ""}`}
                          onClick={() => handleFormatSelect("cdr700")}
                        >
                          CD-R / CD-RW
                        </button>
                      </div>
                    </div>

                    <div className="settings-row boxed-list-row">
                      <span>Default Write Speed</span>
                      <select
                        className="settings-inline-control"
                        aria-label="Default Write Speed"
                        value={defaultSpeed}
                        onChange={(e) => handleSpeedSelect(e.target.value as BurnSpeed)}
                      >
                        <option value="x2">2×</option>
                        <option value="x4">4×</option>
                        <option value="x6">6×</option>
                        <option value="x8">8× (DVD-R)</option>
                        <option value="max">Drive maximum</option>
                      </select>
                    </div>

                    <label className="checkbox-row boxed-list-row">
                      <input
                        type="checkbox"
                        checked={ejectAfter}
                        onChange={(e) => handleEjectToggle(e.target.checked)}
                      />
                      <span>Auto-eject disc when burn completes</span>
                    </label>

                    <label className="checkbox-row boxed-list-row">
                      <input
                        type="checkbox"
                        checked={smartTrimOuterRing}
                        onChange={(e) => handleSmartTrimToggle(e.target.checked)}
                      />
                      <span>Smart trim unused outer blank ring on full discs</span>
                    </label>
                  </div>
                </div>

                <div className="settings-group">
                  <h3>Transport &amp; Hardware</h3>
                  <div
                    style={{
                      display: "grid",
                      gridTemplateColumns: "1fr 1fr",
                      gap: 8,
                    }}
                  >
                    <div className="metric-card">
                      <span className="metric-label">SCSI Transport</span>
                      <span className="metric-value">
                        {hostPlatform?.transportName ?? "Virtual SCSI MMC-5"}
                      </span>
                    </div>
                    <div className="metric-card">
                      <span className="metric-label">Device Path Format</span>
                      <span className="metric-value mono-code">
                        {hostPlatform?.deviceExample ?? "virtual://bdr"}
                      </span>
                    </div>
                  </div>
                  <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center" }}>
                    <span style={{ fontSize: 12, color: "var(--muted)" }}>
                      Verified drives, HTL/LTH BD-R media stock, and burn calibration notes.
                    </span>
                    <button
                      type="button"
                      className="btn btn-compact"
                      onClick={() => void openExternalUrl("https://www.holodisc.app/#hardware")}
                    >
                      <span>Hardware Guide</span>
                      <IconArrowUpRight size={11} />
                    </button>
                  </div>
                </div>
              </>
            )}

            {activeTab === "mcpServer" && (
              <>
                <div className="settings-group">
                  <h3>Headless Studio MCP</h3>
                  <p style={{ margin: 0, fontSize: 12, color: "var(--muted)", lineHeight: 1.45 }}>
                    Agents can edit projects, check approximate layer placement and test a virtual
                    drive. Use HoloDisc Studio to review, export and burn artwork. Only the original
                    CD calibration template supports ISO export and burning through MCP.
                  </p>

                  {mcpStatus?.setupError && (
                    <div className="notice notice-warn" role="status">{mcpStatus.setupError}</div>
                  )}
                  <div
                    style={{
                      padding: 12,
                      borderRadius: 10,
                      background: "var(--panel-2)",
                      border: "1px solid var(--border)",
                      display: "flex",
                      flexDirection: "column",
                      gap: 10,
                    }}
                  >
                    <div style={{ display: "flex", flexDirection: "column", gap: 3 }}>
                      <span style={{ fontSize: 12, fontWeight: 500 }}>Executable Path</span>
                      <code
                        className="mono-code"
                        style={{
                          padding: "6px 8px",
                          borderRadius: 6,
                          background: "var(--surface-input, var(--panel-2))",
                          border: "1px solid var(--border)",
                          color: "var(--text)",
                          overflow: "hidden",
                          textOverflow: "ellipsis",
                          whiteSpace: "nowrap",
                        }}
                      >
                        {executablePath}
                      </code>
                    </div>

                    <label className="checkbox-row">
                      <input
                        type="checkbox"
                        checked={mcpReadOnly}
                        onChange={(e) => {
                          const v = e.target.checked;
                          setMcpReadOnly(v);
                          try {
                            window.localStorage.setItem(HOLODISC_MCP_READONLY_STORAGE_KEY, String(v));
                          } catch {
                            // Ignore
                          }
                        }}
                      />
                      <span>Read-only mode (--read-only, disables burning and file writes)</span>
                    </label>

                    <div style={{ display: "flex", gap: 8, flexWrap: "wrap" }}>
                      <button
                        type="button"
                        className="btn btn-compact"
                        disabled={Boolean(mcpStatus?.setupError)}
                        onClick={() =>
                          void copyText("json", mcpJsonSnippet, "Copied MCP JSON config to clipboard.")
                        }
                      >
                        <IconCopy size={12} />
                        <span>Copy JSON Config</span>
                      </button>
                      <button
                        type="button"
                        className="btn btn-compact"
                        disabled={Boolean(mcpStatus?.setupError)}
                        onClick={() =>
                          void copyText("cli", mcpCliCommand, "Copied Claude CLI command to clipboard.")
                        }
                      >
                        <IconCopy size={12} />
                        <span>Copy CLI Command</span>
                      </button>
                    </div>
                  </div>

                  {mcpNotice && (
                    <div className={`notice ${mcpNotice.tone === "ok" ? "notice-ok" : "notice-warn"}`}>
                      {mcpNotice.text}
                    </div>
                  )}
                </div>

                <div className="settings-group">
                  <h3>One-Click Connect</h3>
                  <div className="media-list">
                    {mcpClients.map((client) => {
                      const isConnected = Boolean(client.connected || connectedMcpIds[client.id]);
                      const isBusy = installingClient === client.id;
                      return (
                        <div
                          key={client.id}
                          style={{
                            display: "flex",
                            alignItems: "center",
                            justifyContent: "space-between",
                            gap: 10,
                            padding: "9px 11px",
                            borderRadius: 8,
                            background: "var(--panel-2)",
                            border: "1px solid var(--border)",
                          }}
                        >
                          <div style={{ minWidth: 0, display: "flex", flexDirection: "column", gap: 2 }}>
                            <div style={{ display: "flex", alignItems: "center", gap: 6 }}>
                              <span style={{ fontSize: 12.5, fontWeight: 500 }}>{client.name}</span>
                              {isConnected && (
                                <span
                                  style={{
                                    width: 7,
                                    height: 7,
                                    borderRadius: "50%",
                                    background: "var(--success)",
                                    display: "inline-block",
                                  }}
                                  title="Connected"
                                />
                              )}
                            </div>
                            <span
                              className="mono-code"
                              title={client.configPath}
                              style={{
                                color: "var(--muted)",
                                overflow: "hidden",
                                textOverflow: "ellipsis",
                                whiteSpace: "nowrap",
                              }}
                            >
                              {client.configPath}
                            </span>
                          </div>
                          <button
                            type="button"
                            className={`btn btn-compact ${isConnected ? "" : "btn-primary"}`}
                            disabled={isBusy || Boolean(mcpStatus?.setupError)}
                            onClick={() => void handleConnectMcpClient(client)}
                          >
                            {isBusy ? "Connecting…" : isConnected ? "Reconnect" : "Connect"}
                          </button>
                        </div>
                      );
                    })}
                  </div>
                </div>
              </>
            )}

            {activeTab === "aiApis" && (
              <div className="settings-group">
                <h3>AI &amp; API Keys</h3>
                <p style={{ margin: 0, fontSize: 12, color: "var(--muted)", lineHeight: 1.45 }}>
                  Stored locally in your private app profile. Keys are masked, sent only to their
                  official API endpoints, and never logged.
                </p>

                <div style={{ display: "flex", flexDirection: "column", gap: 10 }}>
                  {API_PROVIDER_META.map((provider) => {
                    const configured = Boolean(apiKeys[provider.id]);
                    const isEditing = editingKey[provider.id] || !configured;
                    return (
                      <div
                        key={provider.id}
                        style={{
                          padding: 12,
                          borderRadius: 10,
                          background: "var(--panel-2)",
                          border: "1px solid var(--border)",
                          display: "flex",
                          flexDirection: "column",
                          gap: 8,
                        }}
                      >
                        <div
                          style={{
                            display: "flex",
                            alignItems: "center",
                            justifyContent: "space-between",
                            gap: 10,
                          }}
                        >
                          <div style={{ display: "flex", flexDirection: "column", gap: 2 }}>
                            <span style={{ fontSize: 13, fontWeight: 600 }}>{provider.label}</span>
                            <span style={{ fontSize: 11.5, color: "var(--muted)" }}>
                              {provider.purpose}
                            </span>
                          </div>
                          {configured && !isEditing && (
                            <div style={{ display: "flex", alignItems: "center", gap: 6 }}>
                              <span
                                style={{
                                  display: "inline-flex",
                                  alignItems: "center",
                                  gap: 5,
                                  fontSize: 11.5,
                                  color: "var(--success)",
                                }}
                              >
                                <span
                                  style={{
                                    width: 6,
                                    height: 6,
                                    borderRadius: "50%",
                                    background: "var(--success)",
                                  }}
                                />
                                Saved
                              </span>
                              <button
                                type="button"
                                className="btn btn-compact"
                                onClick={() =>
                                  setEditingKey((prev) => ({ ...prev, [provider.id]: true }))
                                }
                              >
                                Replace
                              </button>
                              <button
                                type="button"
                                className="btn btn-compact btn-danger"
                                onClick={() => handleClearKey(provider.id)}
                              >
                                Clear
                              </button>
                            </div>
                          )}
                        </div>

                        {isEditing && (
                          <div style={{ display: "flex", alignItems: "center", gap: 6 }}>
                            <input
                              type="password"
                              className="text-input"
                              autoComplete="off"
                              spellCheck={false}
                              aria-label={`${provider.label} API Key`}
                              placeholder={provider.placeholder}
                              value={draftKeys[provider.id]}
                              onChange={(e) =>
                                setDraftKeys((prev) => ({ ...prev, [provider.id]: e.target.value }))
                              }
                              onKeyDown={(e) => {
                                if (e.key === "Enter") handleSaveKey(provider.id);
                              }}
                              style={{ flex: 1 }}
                            />
                            <button
                              type="button"
                              className="btn btn-primary btn-compact"
                              disabled={!draftKeys[provider.id].trim()}
                              onClick={() => handleSaveKey(provider.id)}
                            >
                              Save
                            </button>
                            {configured && (
                              <button
                                type="button"
                                className="btn btn-compact"
                                onClick={() => {
                                  setDraftKeys((prev) => ({ ...prev, [provider.id]: "" }));
                                  setEditingKey((prev) => ({ ...prev, [provider.id]: false }));
                                }}
                              >
                                Cancel
                              </button>
                            )}
                          </div>
                        )}
                      </div>
                    );
                  })}
                </div>
              </div>
            )}

            {activeTab === "depthModels" && (
              <>
                <div className="settings-group">
                  <h3>Depth Relief Engines</h3>
                  <div
                    style={{
                      padding: 12,
                      borderRadius: 10,
                      background: "var(--panel-2)",
                      border: "1px solid var(--border)",
                      display: "flex",
                      flexDirection: "column",
                      gap: 12,
                    }}
                  >
                    <div className="settings-row">
                      <div style={{ display: "flex", flexDirection: "column", gap: 2 }}>
                        <strong style={{ fontSize: 12.5 }}>On-Device Bilateral &amp; Sobel Relief</strong>
                        <span style={{ fontSize: 11.5, color: "var(--muted)" }}>
                          Runs locally with zero uploads. Preserves sharp silhouettes and smooths relief surfaces.
                        </span>
                      </div>
                      <span style={{ fontSize: 11.5, fontWeight: 600, color: "var(--success)" }}>
                        Ready
                      </span>
                    </div>

                    <div
                      style={{
                        height: 1,
                        background: "var(--border)",
                      }}
                    />

                    <div className="settings-row">
                      <div style={{ display: "flex", flexDirection: "column", gap: 2 }}>
                        <strong style={{ fontSize: 12.5 }}>Gemini Vision Depth Boost</strong>
                        <span style={{ fontSize: 11.5, color: "var(--muted)" }}>
                          Optional foreground-background semantic depth prior fused with local edge relief.
                        </span>
                      </div>
                      {apiKeys.gemini ? (
                        <span style={{ fontSize: 11.5, fontWeight: 600, color: "var(--success)" }}>
                          Key Configured
                        </span>
                      ) : (
                        <button
                          type="button"
                          className="btn btn-compact"
                          onClick={() => setActiveTab("aiApis")}
                        >
                          Add Gemini Key
                        </button>
                      )}
                    </div>
                  </div>
                </div>

                <div className="settings-group">
                  <h3>Relief Defaults</h3>
                  <div
                    style={{
                      padding: 12,
                      borderRadius: 10,
                      background: "var(--panel-2)",
                      border: "1px solid var(--border)",
                      display: "flex",
                      flexDirection: "column",
                      gap: 10,
                    }}
                  >
                    <div className="settings-row">
                      <span>Default Mesh Grid Resolution</span>
                      <div className="segmented segmented-3" style={{ width: 200 }}>
                        {([64, 96, 128] as const).map((res) => (
                          <button
                            key={res}
                            type="button"
                            className={`btn btn-compact ${depthPrefs.defaultResolution === res ? "btn-active" : ""}`}
                            onClick={() => updateDepthPrefs({ ...depthPrefs, defaultResolution: res })}
                          >
                            {res}px
                          </button>
                        ))}
                      </div>
                    </div>

                    <label className="checkbox-row">
                      <input
                        type="checkbox"
                        checked={depthPrefs.preferGeminiBoost}
                        disabled={!apiKeys.gemini}
                        onChange={(e) =>
                          updateDepthPrefs({ ...depthPrefs, preferGeminiBoost: e.target.checked })
                        }
                      />
                      <span>Enable Gemini Vision depth boost automatically when available</span>
                    </label>
                  </div>
                </div>
              </>
            )}

            {activeTab === "agents" && (
              <>
                <div className="settings-group">
                  <h3>Review Council Providers</h3>
                  <p style={{ margin: 0, fontSize: 12, color: "var(--muted)", lineHeight: 1.45 }}>
                    Choose which configured AI providers participate in Pre-Burn Multi-Agent Optical
                    Review alongside deterministic optical physics checks.
                  </p>

                  <div
                    style={{
                      padding: 12,
                      borderRadius: 10,
                      background: "var(--panel-2)",
                      border: "1px solid var(--border)",
                      display: "flex",
                      flexDirection: "column",
                      gap: 10,
                    }}
                  >
                    {(
                      [
                        { id: "openai", label: "OpenAI Vision Reviewer" },
                        { id: "anthropic", label: "Anthropic Vision Reviewer" },
                        { id: "gemini", label: "Gemini Vision Reviewer" },
                      ] as const
                    ).map((item) => {
                      const hasKey = Boolean(apiKeys[item.id]);
                      return (
                        <div key={item.id} className="settings-row">
                          <label className="checkbox-row">
                            <input
                              type="checkbox"
                              checked={reviewPrefs.enabledProviders[item.id]}
                              onChange={(e) =>
                                updateReviewPrefs({
                                  ...reviewPrefs,
                                  enabledProviders: {
                                    ...reviewPrefs.enabledProviders,
                                    [item.id]: e.target.checked,
                                  },
                                })
                              }
                            />
                            <span>{item.label}</span>
                          </label>
                          {hasKey ? (
                            <span style={{ fontSize: 11.5, color: "var(--success)" }}>Ready</span>
                          ) : (
                            <button
                              type="button"
                              className="btn btn-compact"
                              onClick={() => setActiveTab("aiApis")}
                            >
                              Add Key
                            </button>
                          )}
                        </div>
                      );
                    })}
                  </div>
                </div>

                <div className="settings-group">
                  <h3>Designer &amp; Pre-Burn Automation</h3>
                  <div
                    style={{
                      padding: 12,
                      borderRadius: 10,
                      background: "var(--panel-2)",
                      border: "1px solid var(--border)",
                      display: "flex",
                      flexDirection: "column",
                      gap: 10,
                    }}
                  >
                    <div className="settings-row">
                      <span>Default AI Designer Provider</span>
                      <select
                        className="settings-inline-control"
                        aria-label="Default AI Designer Provider"
                        value={reviewPrefs.preferredDesignerProvider}
                        onChange={(e) =>
                          updateReviewPrefs({
                            ...reviewPrefs,
                            preferredDesignerProvider: e.target
                              .value as ReviewCouncilPrefs["preferredDesignerProvider"],
                          })
                        }
                      >
                        <option value="auto">Auto (First configured key)</option>
                        <option value="openai">OpenAI</option>
                        <option value="anthropic">Anthropic</option>
                        <option value="gemini">Gemini</option>
                      </select>
                    </div>

                    <label className="checkbox-row">
                      <input
                        type="checkbox"
                        checked={reviewPrefs.autoReviewBeforeBurn}
                        onChange={(e) =>
                          updateReviewPrefs({
                            ...reviewPrefs,
                            autoReviewBeforeBurn: e.target.checked,
                          })
                        }
                      />
                      <span>Prompt for Pre-Burn Optical Review before writing to disc</span>
                    </label>
                  </div>
                </div>
              </>
            )}

            {activeTab === "appearance" && (
              <div className="settings-group">
                <h3>Appearance</h3>
                <div
                  style={{
                    padding: 12,
                    borderRadius: 10,
                    background: "var(--panel-2)",
                    border: "1px solid var(--border)",
                    display: "flex",
                    flexDirection: "column",
                    gap: 12,
                  }}
                >
                  <div className="settings-row">
                    <span>Interface Theme</span>
                    <div className="segmented segmented-3" style={{ width: 230 }}>
                      {(
                        [
                          { id: "dark", label: "Dark" },
                          { id: "light", label: "Light" },
                          { id: "system", label: "System" },
                        ] as const
                      ).map((opt) => (
                        <button
                          key={opt.id}
                          type="button"
                          className={`btn btn-compact ${effectiveTheme === opt.id ? "btn-active" : ""}`}
                          onClick={() => handleThemeSelect(opt.id)}
                        >
                          {opt.label}
                        </button>
                      ))}
                    </div>
                  </div>
                  <p style={{ margin: 0, fontSize: 12, color: "var(--muted)", lineHeight: 1.45 }}>
                    Dark mode keeps the optical disc stage at obsidian black for accurate hologram
                    contrast evaluation.
                  </p>
                </div>
              </div>
            )}

            {activeTab === "about" && (
              <div className="settings-group">
                <h3>About HoloDisc</h3>
                <div className="about-card">
                  <div className="brand-mark" aria-hidden="true">
                    <div className="brand-mark-hole" />
                  </div>
                  <div className="about-meta">
                    <strong>HoloDisc v{updates.controller.installation?.version ?? "2.2.3"}</strong>
                    <span>Made by Cosmo Scharf · Apache-2.0 Open Source · Local-First</span>
                    {hostPlatform && (
                      <span>
                        {hostPlatform.transportName}
                        {hostPlatform.os === "linux"
                          ? ` · Adwaita ${themeLabel}${hostPlatform.desktopEnv ? ` (${hostPlatform.desktopEnv})` : ""}`
                          : hostPlatform.os === "windows"
                            ? ` · Fluent 2 ${themeLabel} (${hostPlatform.arch})`
                            : ` · ${hostPlatform.os} (${hostPlatform.arch})`}
                      </span>
                    )}
                  </div>
                </div>

                <UpdateSettings updates={updates} />
                <div style={{ display: "grid", gridTemplateColumns: "1fr 1fr", gap: 8 }}>
                  <button
                    type="button"
                    className="btn btn-primary"
                    onClick={() => void openExternalUrl("https://buymeacoffee.com/cosmoscharf")}
                  >
                    <IconCoffee size={13} />
                    <span>Buy Me a Coffee</span>
                  </button>
                  <button
                    type="button"
                    className="btn"
                    onClick={() =>
                      void openExternalUrl("https://github.com/blosmo/holodisc/issues")
                    }
                  >
                    <IconMessageSquare size={13} />
                    <span>Send Feedback</span>
                  </button>
                </div>

                <div className="about-link-list">
                  {[
                    { label: "Hardware Guide", url: "https://www.holodisc.app/#hardware" },
                    { label: "Source Code", url: "https://github.com/blosmo/holodisc" },
                    { label: "Portfolio", url: "https://cosmoscharf.com" },
                    { label: "X (@cosmoscharf)", url: "https://x.com/cosmoscharf" },
                  ].map((link) => (
                    <button
                      key={link.label}
                      type="button"
                      className="about-link-row"
                      onClick={() => void openExternalUrl(link.url)}
                    >
                      <span>{link.label}</span>
                      <IconArrowUpRight size={12} className="muted-icon" />
                    </button>
                  ))}
                </div>
              </div>
            )}
          </div>
        </div>
      </div>
    </div>
  );
}
