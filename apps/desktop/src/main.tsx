import { StrictMode } from "react";
import { createRoot } from "react-dom/client";
import { App } from "./App";
import { HOLODISC_THEME_STORAGE_KEY } from "./components/SettingsModal";
import { detectInitialPlatform, setNativeWindowTheme } from "./tauriBridge";
import "./styles.css";

/** Hard cap on the System-mode wait: a hung native theme call must never block the first render. */
const SYSTEM_THEME_SETTLE_TIMEOUT_MS = 800;

function savedThemeMode(): string | null {
  try {
    return window.localStorage.getItem(HOLODISC_THEME_STORAGE_KEY);
  } catch {
    return null; // Storage can be blocked; fall back to the default dark studio.
  }
}

/** Saved Dark / Light / System theme resolved before the first paint (App keeps it in sync after). */
function resolveThemeAttribute(saved: string | null): "light" | "dark" {
  if (saved === "light" || saved === "dark") return saved;
  if (saved === "system") {
    return window.matchMedia?.("(prefers-color-scheme: light)").matches ? "light" : "dark";
  }
  return "dark";
}

/**
 * tauri.conf.json opens the window with "theme": "Dark", and Tauri copies the window theme into the
 * webview's prefers-color-scheme (WebView2 PreferredColorScheme, GTK gtk-application-prefer-dark-theme).
 * In System mode, release it and wait (at most 400 ms) for the query to report the OS theme before the first render.
 */
async function settleSystemColorScheme(): Promise<void> {
  const query = window.matchMedia?.("(prefers-color-scheme: light)");
  if (!query) return;
  const osTheme = await setNativeWindowTheme(null);
  if (osTheme !== "light" || query.matches) return;
  await new Promise<void>((resolve) => {
    // Older WebKit engines only expose the legacy MediaQueryList listener API (same fallback as App).
    const modernListeners = typeof query.addEventListener === "function";
    const done = () => {
      window.clearTimeout(timer);
      if (modernListeners) query.removeEventListener("change", done);
      else query.removeListener(done);
      resolve();
    };
    const timer = window.setTimeout(done, 400);
    if (modernListeners) query.addEventListener("change", done);
    else query.addListener(done);
  });
}

function renderApp(saved: string | null): void {
  document.documentElement.dataset.theme = resolveThemeAttribute(saved);
  createRoot(document.getElementById("root")!).render(
    <StrictMode>
      <App />
    </StrictMode>,
  );
}

document.documentElement.dataset.platform = detectInitialPlatform();
const savedTheme = savedThemeMode();
document.documentElement.dataset.theme = resolveThemeAttribute(savedTheme);
if (savedTheme === "system") {
  const settleTimeout = new Promise<void>((resolve) => {
    window.setTimeout(resolve, SYSTEM_THEME_SETTLE_TIMEOUT_MS);
  });
  void Promise.race([settleSystemColorScheme(), settleTimeout]).then(
    () => renderApp(savedTheme),
    () => renderApp(savedTheme),
  );
} else {
  renderApp(savedTheme);
}
