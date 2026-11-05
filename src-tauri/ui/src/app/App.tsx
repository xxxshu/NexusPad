import { useState, useEffect, useCallback, useRef } from "react";
import { Settings, ArrowLeft, Minus, Square, X } from "lucide-react";
import { motion, AnimatePresence } from "motion/react";
import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import { getCurrentWindow } from "@tauri-apps/api/window";
import { PinButtonModule, PinModuleHandle } from "./components/PinButtonModule";
import { StatusIndicator } from "./components/StatusIndicator";
import { SettingsPanel } from "./components/SettingsPanel";
import { ModeSwitcher, ConnMode } from "./components/ModeSwitcher";
import { UsbSessionButton, ConnectionPhase } from "./components/UsbSessionButton";
import { LanguageProvider, useI18n } from "./i18n";

function WindowControls() {
  const { t } = useI18n();
  const btnStyle: React.CSSProperties = {
    display: "flex", alignItems: "center", justifyContent: "center",
    width: 32, height: 26, border: "none", background: "transparent",
    cursor: "pointer", borderRadius: 4, color: "#5a8fb5", padding: 0,
    transition: "all 0.15s",
  };
  return (
    <div style={{ display: "flex", gap: 2, marginLeft: 8 }}>
      <button style={btnStyle} onClick={() => getCurrentWindow().minimize().catch(() => { })}
        onMouseEnter={e => { e.currentTarget.style.background = "rgba(0,98,171,0.08)"; e.currentTarget.style.color = "#003472"; }}
        onMouseLeave={e => { e.currentTarget.style.background = "transparent"; e.currentTarget.style.color = "#5a8fb5"; }}
        title={t("minimize")}><Minus size={14} /></button>
      <button style={btnStyle} onClick={() => getCurrentWindow().toggleMaximize().catch(() => { })}
        onMouseEnter={e => { e.currentTarget.style.background = "rgba(0,98,171,0.08)"; e.currentTarget.style.color = "#003472"; }}
        onMouseLeave={e => { e.currentTarget.style.background = "transparent"; e.currentTarget.style.color = "#5a8fb5"; }}
        title={t("maximize")}><Square size={12} /></button>
      <button style={{ ...btnStyle }} onClick={() => getCurrentWindow().close().catch(() => { })}
        onMouseEnter={e => { e.currentTarget.style.background = "#e53e3e"; e.currentTarget.style.color = "#fff"; }}
        onMouseLeave={e => { e.currentTarget.style.background = "transparent"; e.currentTarget.style.color = "#5a8fb5"; }}
        title={t("close")}><X size={14} /></button>
    </div>
  );
}

function NexusPadLogo() {
  return (
    <div style={{ display: "flex", alignItems: "center", gap: 10 }}>
      <svg width="56" height="56" viewBox="-20 -10 236 216" fill="none" xmlns="http://www.w3.org/2000/svg">
        {/* Block B — medium navy, upper-right, +14° */}
        <g transform="rotate(14, 150, 50)">
          <path d="M 114,28 C 137,19 171,21 190,33 C 193,48 191,70 186,78 C 162,85 132,83 115,73 C 112,59 112,45 114,28 Z" fill="#003472" />
        </g>
        {/* Block C — yellow accent, lower-right, -22° */}
        <g transform="rotate(-22, 150, 156)">
          <path d="M 121,138 C 141,128 169,130 179,142 C 181,155 179,171 174,179 C 154,187 126,185 119,174 C 117,162 118,150 121,138 Z" fill="#FFEA7C" />
        </g>
        {/* Block A — dominant dark pad, -9°, contains eye */}
        <g transform="rotate(-9, 73, 94)">
          <path d="M 9,50 C 48,39 97,37 141,50 C 144,74 143,107 139,134 C 97,141 46,140 9,131 C 6,109 7,81 9,50 Z" fill="#0d1117" />
          <path d="M 24,92 C 48,60 100,54 126,79 C 106,115 48,118 24,92 Z" fill="white" />
          <path d="M 68,84 C 84,60 112,57 126,79 C 114,105 86,109 68,84 Z" fill="#0d1117" />
          <ellipse cx="90" cy="69" rx="12" ry="11" fill="white" />
          <path d="M 24,92 C 50,62 100,55 126,79 C 100,68 50,66 24,92 Z" fill="#0d1117" />
        </g>
      </svg>
      <div>
        <div style={{ fontSize: 17, fontWeight: 700, letterSpacing: "0.03em", color: "#003472", fontFamily: "system-ui, sans-serif", lineHeight: 1.1 }}>NexusPad</div>
      </div>
    </div>
  );
}

export default function App() {
  return <LanguageProvider><AppContent /></LanguageProvider>;
}

function AppContent() {
  const { t } = useI18n();
  const [view, setView] = useState<"main" | "settings">("main");
  const [deviceName, setDeviceName] = useState<string | undefined>();
  const [connectionPhase, setConnectionPhase] = useState<ConnectionPhase>("disconnected");
  const [connectionMode, setConnectionMode] = useState<ConnMode>("wifi");
  const [serverRunning, setServerRunning] = useState(false);
  const [confirmExit, setConfirmExit] = useState(false);
  const [windowSize, setWindowSize] = useState(() => ({
    width: window.innerWidth,
    height: window.innerHeight,
  }));
  const pinRef = useRef<PinModuleHandle>(null);

  useEffect(() => {
    let unlisten: (() => void) | undefined;
    listen("confirm-exit", () => setConfirmExit(true))
      .then(fn => { unlisten = fn; })
      .catch(() => { });
    return () => unlisten?.();
  }, []);

  const handleConfirmExit = useCallback(async () => {
    await invoke("confirm_exit").catch(() => { });
  }, []);

  // Animated window height — smoothly transitions between views
  useEffect(() => {
    const onResize = () => {
      setWindowSize({ width: window.innerWidth, height: window.innerHeight });
    };
    window.addEventListener("resize", onResize);
    return () => window.removeEventListener("resize", onResize);
  }, []);

  const switchView = useCallback((newView: "main" | "settings") => {
    setView(newView);
  }, []);

  // Load saved connection mode on mount
  useEffect(() => {
    invoke("get_connection_mode")
      .then((mode: any) => setConnectionMode(mode as ConnMode))
      .catch(() => { });
  }, []);

  // Change connection mode (only allowed while server is idle)
  const handleModeChange = useCallback(async (mode: ConnMode) => {
    if (serverRunning) return;
    try {
      await invoke("set_connection_mode", { mode });
      setConnectionMode(mode);
      setConnectionPhase("disconnected");
      setDeviceName(undefined);
    } catch (e) {
      console.error("Failed to set connection mode:", e);
    }
  }, [serverRunning]);

  // Track whether the service is running (used to lock the mode switcher)
  const handlePinStateChange = useCallback(
    (state: "idle" | "qr" | "pin" | "wait" | "done") => {
      setServerRunning(state !== "idle");
      setConnectionPhase(state === "done" ? "connected" : state === "idle" ? "disconnected" : "connecting");
    },
    []
  );

  // Poll for status
  const pollStatus = useCallback(async () => {
    try {
      const status: any = await invoke("get_status");
      // 单一状态源：phase 严格来自 Rust 的 connection_state，
      // 不自行用 device_name/running 推断（避免与 Rust 状态机分叉）。
      const phase = (["disconnected", "ready", "connecting", "connected"].includes(
        status.connection_state,
      )
        ? status.connection_state
        : "disconnected") as ConnectionPhase;
      setConnectionPhase(phase);
      setServerRunning(status.running === true);
      setDeviceName(status.device_name || status.ready_device_name || undefined);
      if (status.pin) pinRef.current?.updatePin(status.pin);
      if (status.connection_mode !== "usb") {
        if (phase === "connected") pinRef.current?.showStop();
        if (!status.running) pinRef.current?.resetToIdle();
      }
    } catch { }
  }, []);

  const handleUsbStart = useCallback(async () => {
    if (connectionPhase !== "ready") return;
    const portInput = document.querySelector('[data-port-input]') as HTMLInputElement | null;
    const port = portInput ? parseInt(portInput.value) : 8765;
    setConnectionPhase("connecting");
    setServerRunning(true);
    try {
      await invoke("start_server_cmd", { port });
      await pollStatus();
    } catch (error) {
      console.error("Failed to start USB session:", error);
      setServerRunning(false);
      await pollStatus();
    }
  }, [connectionPhase, pollStatus]);

  const handleUsbStop = useCallback(async () => {
    try {
      await invoke("stop_server_cmd");
    } finally {
      setServerRunning(false);
      await pollStatus();
    }
  }, [pollStatus]);

  // Listen to Tauri server events
  useEffect(() => {
    const unlistenFns: (() => void)[] = [];

    listen("device-connecting", () => {
      pinRef.current?.showPIN();
      invoke("get_status").then((s: any) => {
        if (s.pin) pinRef.current?.updatePin(s.pin);
      }).catch(() => { });
    }).then(fn => unlistenFns.push(fn));

    listen("device-authenticated", (event: any) => {
      const name = event.payload?.device_name || t("device");
      setConnectionPhase("connected");
      setServerRunning(true);
      setDeviceName(name);
      pinRef.current?.showStop();
    }).then(fn => unlistenFns.push(fn));

    listen("usb-aoa-ready", (event: any) => {
      const name = event.payload?.device_name || "NexusPad AOA";
      setConnectionPhase("connecting");
      setDeviceName(name);
    }).then(fn => unlistenFns.push(fn));

    listen("device-disconnected", (event: any) => {
      const byStop = event.payload?.by_stop === true;
      if (byStop) {
        setServerRunning(false);
        return;
      }
      if (event.payload?.recovering === true) {
        setConnectionPhase("connecting");
        setServerRunning(true);
        setDeviceName(undefined);
        pinRef.current?.showWaiting();
        return;
      }
      setConnectionPhase("disconnected");
      setDeviceName(undefined);
      pinRef.current?.resetToIdle();
      const settle = invoke("stop_server_cmd");
      settle.catch(() => { }).finally(() => {
        setServerRunning(false);
        pinRef.current?.resetToIdle();
        void pollStatus();
      });
    }).then(fn => unlistenFns.push(fn));

    listen("device-connecting-cancelled", () => {
      setTimeout(() => {
        invoke("stop_server_cmd").then(() => {
          pinRef.current?.resetToIdle();
        }).catch(() => {
          pinRef.current?.resetToIdle();
        });
      }, 300);
    }).then(fn => unlistenFns.push(fn));

    pollStatus();
    const interval = setInterval(pollStatus, 750);

    return () => {
      unlistenFns.forEach(fn => fn());
      clearInterval(interval);
    };
  }, [pollStatus, t]);

  const isSettings = view === "settings";
  const isWide = windowSize.width >= 760;
  const contentPadding = isWide ? "24px 28px 26px" : "22px 20px 24px";

  return (
    <div
      style={{
        background: "#ffffff",
        display: "flex",
        flexDirection: "column",
        fontFamily: "system-ui, -apple-system, sans-serif",
        width: "100vw",
        height: "100vh",
        minWidth: 0,
        minHeight: 0,
        overflow: "hidden",
      }}
    >
      <style>{`
        html, body, #root {
          width: 100%;
          height: 100%;
          margin: 0;
          overflow: hidden;
          box-sizing: border-box;
        }
        *, *::before, *::after {
          box-sizing: border-box;
        }
      `}</style>
      {/* header */}
      <div
        data-tauri-drag-region
        style={{
          display: "flex",
          alignItems: "center",
          justifyContent: "space-between",
          padding: "18px 20px 16px",
          borderBottom: "1px solid rgba(0,98,171,0.08)",
          flexShrink: 0,
        }}
      >
        <AnimatePresence mode="wait">
          {!isSettings ? (
            <motion.div key="logo" initial={{ opacity: 0 }} animate={{ opacity: 1 }} exit={{ opacity: 0 }} transition={{ duration: 0.15 }}>
              <NexusPadLogo />
            </motion.div>
          ) : (
            <motion.button
              key="back"
              initial={{ opacity: 0, x: -6 }}
              animate={{ opacity: 1, x: 0 }}
              exit={{ opacity: 0, x: -6 }}
              transition={{ duration: 0.18 }}
              onClick={() => switchView("main")}
              style={{
                display: "flex", alignItems: "center", gap: 6,
                background: "transparent", border: "none",
                color: "#0062AB", fontSize: 14, cursor: "pointer",
                padding: "4px 0", fontWeight: 500,
              }}
            >
              <ArrowLeft size={16} />
              {t("back")}
            </motion.button>
          )}
        </AnimatePresence>

        <div style={{ display: "flex", alignItems: "center" }}>
          <AnimatePresence mode="wait">
            {!isSettings ? (
              <motion.button
                key="settings-btn"
                initial={{ opacity: 0 }}
                animate={{ opacity: 1 }}
                exit={{ opacity: 0 }}
                transition={{ duration: 0.15 }}
                onClick={() => switchView("settings")}
                style={{
                  display: "flex", alignItems: "center", justifyContent: "center",
                  width: 34, height: 34, borderRadius: 9,
                  background: "#EBF6FF", border: "1px solid rgba(0,98,171,0.13)",
                  cursor: "pointer", color: "#5a8fb5", marginRight: 8,
                }}
                onMouseEnter={(e) => {
                  e.currentTarget.style.background = "#dff0fb";
                  e.currentTarget.style.color = "#003472";
                }}
                onMouseLeave={(e) => {
                  e.currentTarget.style.background = "#EBF6FF";
                  e.currentTarget.style.color = "#5a8fb5";
                }}
                title={t("settings")}
              >
                <Settings size={15} />
              </motion.button>
            ) : (
              <motion.div
                key="settings-title"
                initial={{ opacity: 0 }}
                animate={{ opacity: 1 }}
                exit={{ opacity: 0 }}
                transition={{ duration: 0.15 }}
                style={{ color: "#003472", fontSize: 15, fontWeight: 600, letterSpacing: "0.01em", marginRight: 8 }}
              >
                {t("settings")}
              </motion.div>
            )}
          </AnimatePresence>
          <WindowControls />
        </div>
      </div>

      {/* content */}
      <div style={{ position: "relative", flex: 1, minHeight: 0, overflow: "hidden" }}>
        {/* main view — in flow when active */}
        <div
          style={{
            padding: contentPadding,
            display: "flex",
            alignItems: "center",
            justifyContent: "center",
            transition: "opacity 0.2s ease",
            opacity: isSettings ? 0 : 1,
            position: isSettings ? "absolute" : "relative",
            top: 0, left: 0, right: 0,
            height: "100%",
            minHeight: 0,
            overflowY: isSettings ? "hidden" : "auto",
            pointerEvents: isSettings ? "none" : "auto",
          }}
        >
          <div
            style={{
              width: "min(100%, 520px)",
              display: "flex",
              flexDirection: "column",
              gap: 12,
              minWidth: 0,
              margin: "auto",
            }}
          >
            <ModeSwitcher value={connectionMode} onChange={handleModeChange} disabled={serverRunning} />
            {connectionMode === "usb" ? (
              <UsbSessionButton phase={connectionPhase} onStart={handleUsbStart} onStop={handleUsbStop} />
            ) : (
              <PinButtonModule
                ref={pinRef}
                connectionMode={connectionMode === "ble" ? "ble" : "wifi"}
                onStateChange={handlePinStateChange}
                onStopped={() => { setConnectionPhase("disconnected"); setDeviceName(undefined); }}
              />
            )}
            <StatusIndicator phase={connectionPhase} deviceName={deviceName} />
          </div>
        </div>

        {/* settings view — in flow when active */}
        <div
          style={{
            padding: isWide ? "22px 28px 26px" : "20px 20px 24px",
            transition: "opacity 0.2s ease",
            opacity: isSettings ? 1 : 0,
            position: isSettings ? "relative" : "absolute",
            top: 0, left: 0, right: 0,
            height: "100%",
            minHeight: 0,
            pointerEvents: isSettings ? "auto" : "none",
            overflowY: isSettings ? "auto" : "hidden",
          }}
        >
          <SettingsPanel />
        </div>
      </div>

      {/* footer */}
      <div
        style={{
          padding: "10px 20px 14px",
          borderTop: "1px solid rgba(0,98,171,0.06)",
          display: "flex",
          justifyContent: "center",
          flexShrink: 0,
        }}
      >
        <span style={{ color: "#c5dff0", fontSize: 11, letterSpacing: "0.08em", textTransform: "uppercase" }}>
          NexusPad v0.9.6
        </span>
      </div>

      {confirmExit && (
        <div style={{
          position: "fixed", inset: 0, zIndex: 100,
          display: "flex", alignItems: "center", justifyContent: "center",
          background: "rgba(0,20,44,0.28)", backdropFilter: "blur(3px)",
        }}>
          <div style={{
            width: "min(380px, calc(100vw - 36px))", padding: 22,
            background: "#f7fbff", border: "1px solid rgba(0,98,171,0.16)",
            borderRadius: 14, boxShadow: "0 18px 60px rgba(0,52,114,0.22)",
          }}>
            <div style={{ color: "#003472", fontSize: 16, fontWeight: 700 }}>{t("exitTitle")}</div>
            <div style={{ color: "#5a8fb5", fontSize: 13, lineHeight: 1.6, marginTop: 8 }}>
              {t("exitMessage")}
            </div>
            <div style={{ display: "flex", justifyContent: "flex-end", gap: 8, marginTop: 18 }}>
              <button
                onClick={() => setConfirmExit(false)}
                style={{
                  border: "1px solid rgba(0,98,171,0.2)", background: "#fff",
                  color: "#315f80", borderRadius: 7, padding: "7px 14px", cursor: "pointer",
                }}
              >{t("cancel")}</button>
              <button
                onClick={handleConfirmExit}
                style={{
                  border: "none", background: "#d64545", color: "#fff",
                  borderRadius: 7, padding: "7px 14px", cursor: "pointer", fontWeight: 600,
                }}
              >{t("confirmExit")}</button>
            </div>
          </div>
        </div>
      )}
    </div>
  );
}
