import { useState, useEffect } from "react";
import { motion, AnimatePresence } from "motion/react";
import { Activity, Github, ScrollText } from "lucide-react";
import { invoke } from "@tauri-apps/api/core";
import { open } from "@tauri-apps/plugin-shell";
import { useI18n } from "../i18n";

function Toggle({ checked, onChange }: { checked: boolean; onChange: (v: boolean) => void }) {
  return (
    <button
      onClick={() => onChange(!checked)}
      style={{
        width: 44,
        height: 24,
        borderRadius: 12,
        background: checked ? "#08A1F5" : "#c5dff0",
        border: "none",
        cursor: "pointer",
        position: "relative",
        transition: "background 0.25s",
        flexShrink: 0,
        padding: 0,
      }}
    >
      <motion.div
        animate={{ x: checked ? 22 : 2 }}
        transition={{ type: "spring", stiffness: 500, damping: 35 }}
        style={{
          position: "absolute",
          top: 3,
          width: 18,
          height: 18,
          borderRadius: "50%",
          background: "#fff",
          boxShadow: "0 1px 3px rgba(0,0,0,0.18)",
        }}
      />
    </button>
  );
}

function SectionCard({ children }: { children: React.ReactNode }) {
  return (
    <div
      style={{
        background: "#EBF6FF",
        border: "1px solid rgba(0,98,171,0.12)",
        borderRadius: 12,
        padding: "18px 20px",
        display: "flex",
        flexDirection: "column",
        gap: 14,
      }}
    >
      {children}
    </div>
  );
}

function SectionLabel({ label }: { label: string }) {
  return (
    <div style={{ fontSize: 11, fontWeight: 600, letterSpacing: "0.12em", textTransform: "uppercase", color: "#5a8fb5" }}>
      {label}
    </div>
  );
}

function Row({ label, children, hint }: { label: string; children: React.ReactNode; hint?: string }) {
  return (
    <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between", gap: 12 }}>
      <div>
        <div style={{ color: "#003472", fontSize: 13, fontWeight: 500 }}>{label}</div>
        {hint && <div style={{ color: "#5a8fb5", fontSize: 12, marginTop: 1 }}>{hint}</div>}
      </div>
      {children}
    </div>
  );
}

type DriverState = { installed: boolean; version?: string | null };
type DriverStatuses = { vigem: DriverState; usb: DriverState };

type GamepadMetrics = {
  active: boolean;
  transport: string;
  raw_frames: number;
  changed_frames: number;
  report_rate_hz?: number | null;
  raw_rate_hz?: number | null;
  peak_report_rate_hz: number;
  latency_p50_ms?: number | null;
  latency_p95_ms?: number | null;
  latency_p99_ms?: number | null;
  latency_max_ms?: number | null;
  sync_active: boolean;
  rtt_ms?: number | null;
  sync_exchanges: number;
  source_rate_hz?: number | null;
};

function DiagnosticsTab() {
  const { t } = useI18n();
  const [metrics, setMetrics] = useState<GamepadMetrics | null>(null);
  const [resetting, setResetting] = useState(false);

  useEffect(() => {
    let active = true;
    const refresh = () => {
      invoke<GamepadMetrics>("get_gamepad_metrics")
        .then((value) => { if (active) setMetrics(value); })
        .catch(() => { if (active) setMetrics(null); });
    };
    refresh();
    const timer = window.setInterval(refresh, 1000);
    return () => {
      active = false;
      window.clearInterval(timer);
    };
  }, []);

  const number = (value: number | null | undefined, unit: string, digits = 1) =>
    value == null || !Number.isFinite(value) ? "--" : `${value.toFixed(digits)} ${unit}`;
  const transportName = {
    usb: "USB",
    ble: "BLE",
    wifi: "WiFi",
    idle: t("idle"),
  }[metrics?.transport ?? "idle"] ?? metrics?.transport ?? t("idle");

  const reset = () => {
    setResetting(true);
    invoke("reset_gamepad_metrics").finally(() => setResetting(false));
  };

  const rows: [string, string][] = [
    [t("sourceRate"), number(metrics?.source_rate_hz, "Hz")],
    [t("peakRate"), number(metrics?.peak_report_rate_hz, "Hz")],
    [t("rawRate"), number(metrics?.raw_rate_hz, "Hz")],
    [t("latencyP50"), number(metrics?.latency_p50_ms, "ms", 2)],
    [t("latencyP95"), number(metrics?.latency_p95_ms, "ms", 2)],
    [t("latencyP99"), number(metrics?.latency_p99_ms, "ms", 2)],
    [t("latencyMax"), number(metrics?.latency_max_ms, "ms", 2)],
    [t("clockSync"), metrics?.sync_active ? t("locked") : t("unlocked")],
    [t("rtt"), number(metrics?.rtt_ms, "ms", 2)],
    [
      t("changedFrames"),
      metrics ? `${metrics.changed_frames} / ${metrics.raw_frames}` : "--",
    ],
  ];

  return (
    <div style={{ display: "flex", flexDirection: "column", gap: 12 }}>
      <SectionCard>
        <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between", gap: 12 }}>
          <div style={{ display: "flex", alignItems: "center", gap: 8 }}>
            <Activity size={16} color="#0062AB" />
            <SectionLabel label={t("diagnosticsTitle")} />
          </div>
          <div style={{ display: "flex", alignItems: "center", gap: 8 }}>
            <div style={{
              borderRadius: 6,
              padding: "3px 9px",
              fontSize: 11,
              fontWeight: 600,
              color: metrics?.active ? "#166534" : "#5a8fb5",
              background: metrics?.active ? "#dcfce7" : "#fff",
              border: metrics?.active ? "1px solid #86efac" : "1px solid rgba(0,98,171,0.16)",
            }}>
              {transportName}
            </div>
            <button
              onClick={reset}
              disabled={resetting}
              style={{
                borderRadius: 6,
                padding: "3px 10px",
                fontSize: 11,
                fontWeight: 600,
                color: "#0062AB",
                background: "#fff",
                border: "1px solid rgba(0,98,171,0.28)",
                cursor: resetting ? "default" : "pointer",
                opacity: resetting ? 0.5 : 1,
              }}
            >
              {t("resetMetrics")}
            </button>
          </div>
        </div>

        <div style={{
          display: "flex",
          alignItems: "baseline",
          gap: 10,
          padding: "10px 0 6px",
        }}>
          <span style={{
            fontSize: 40,
            fontWeight: 700,
            color: "#003472",
            lineHeight: 1,
            fontVariantNumeric: "tabular-nums",
          }}>
            {metrics?.report_rate_hz != null && Number.isFinite(metrics.report_rate_hz)
              ? metrics.report_rate_hz.toFixed(0)
              : "--"}
          </span>
          <span style={{ color: "#5a8fb5", fontSize: 13, fontWeight: 600 }}>{t("rumbleRate")}</span>
        </div>
        <div style={{ color: "#5a8fb5", fontSize: 12 }}>
          {t("generalRateHint")}
        </div>

        <div style={{ display: "grid", gridTemplateColumns: "minmax(0, 1fr) minmax(0, 1fr)", columnGap: 20 }}>
          {rows.map(([label, value]) => (
            <div key={label} style={{ display: "flex", justifyContent: "space-between", gap: 8, padding: "8px 0", borderBottom: "1px solid rgba(0,98,171,0.08)", minWidth: 0 }}>
              <span style={{ color: "#5a8fb5", fontSize: 12 }}>{label}</span>
              <span style={{ color: "#003472", fontSize: 12, fontWeight: 600, whiteSpace: "nowrap" }}>{value}</span>
            </div>
          ))}
        </div>

        <div style={{ color: "#5a8fb5", fontSize: 12, lineHeight: 1.6 }}>
          {t("endpointLatencyHint")}
        </div>
      </SectionCard>
    </div>
  );
}

function GeneralTab({
  drivers,
  installingVigem,
  installVigem,
}: {
  drivers: DriverStatuses | null;
  installingVigem: boolean;
  installVigem: () => void;
}) {
  const { language, setLanguage, t } = useI18n();
  const [port, setPort] = useState("8765");
  const [portError, setPortError] = useState("");
  const [autoStart, setAutoStart] = useState(false);
  const [minimizeToTray, setMinimizeToTray] = useState(true);
  const [imeKey, setImeKey] = useState("");
  const [imeCustom, setImeCustom] = useState("");
  const [imeStatus, setImeStatus] = useState("");

  const inputStyle: React.CSSProperties = {
    background: "#fff",
    border: "1px solid rgba(0,98,171,0.18)",
    borderRadius: 7,
    color: "#003472",
    fontSize: 13,
    padding: "6px 10px",
    outline: "none",
    fontFamily: "system-ui, sans-serif",
    boxSizing: "border-box",
  };

  // Load initial data
  useEffect(() => {
    invoke("get_status").then((s: any) => {
      if (s.port) setPort(String(s.port));
    }).catch(() => { });
    invoke("get_ime_config").then((cfg: any) => {
      const key = cfg.ime_toggle_key || "";
      setImeKey(key);
      const isPreset = ["", "shift", "ctrl+space", "Caps_Lock"].includes(key);
      if (!isPreset && key) setImeCustom(key);
    }).catch(() => { });
    invoke("get_autostart").then((enabled: any) => {
      setAutoStart(!!enabled);
    }).catch(() => { });
    invoke("get_minimize_to_tray").then((enabled: any) => {
      setMinimizeToTray(!!enabled);
    }).catch(() => { });
  }, []);

  // Port change handler
  function handlePortChange(val: string) {
    setPort(val);
    setPortError("");
  }

  // Autostart toggle
  async function handleAutostartChange(enable: boolean) {
    try {
      await invoke("set_autostart", { enable });
      setAutoStart(enable);
    } catch (e) {
      console.error("Autostart toggle failed:", e);
    }
  }

  // IME save
  async function saveIme() {
    const customVal = imeCustom.trim();
    const keyToSave = customVal || imeKey || null;
    try {
      await invoke("save_ime_config", { ime_toggle_key: keyToSave || null });
      setImeKey(keyToSave || "");
      if (!customVal) setImeCustom("");
      setImeStatus(t("imeSaved"));
      setTimeout(() => setImeStatus(""), 3000);
    } catch (e) {
      setImeStatus(t("imeSaveFailed") + e);
    }
  }

  return (
    <div style={{ display: "flex", flexDirection: "column", gap: 12 }}>
      <SectionCard>
        <SectionLabel label={t("language")} />
        <Row label={t("interfaceLanguage")}>
          <select
            aria-label={t("interfaceLanguage")}
            value={language}
            onChange={(event) => setLanguage(event.target.value as "zh" | "en" | "ja")}
            style={{
              ...inputStyle,
              width: 108,
              cursor: "pointer",
            }}
          >
            <option value="zh">{t("chinese")}</option>
            <option value="en">{t("english")}</option>
            <option value="ja">{t("japanese")}</option>
          </select>
        </Row>
      </SectionCard>

      <SectionCard>
        <SectionLabel label={t("portSettings")} />
        <Row label={t("listenPort")} hint={t("restartToApply")}>
          <div style={{ display: "flex", alignItems: "center", gap: 7 }}>
            <input
              data-port-input
              value={port}
              onChange={(e) => handlePortChange(e.target.value)}
              style={{
                ...inputStyle,
                width: 80,
                textAlign: "center",
                ...(portError ? { borderColor: "#e53e3e", background: "#fff5f5" } : {}),
              }}
            />
            <button
              onClick={() => { setPort("8765"); setPortError(""); }}
              style={{
                background: "#fff",
                border: "1px solid rgba(0,98,171,0.2)",
                borderRadius: 7,
                color: "#0062AB",
                fontSize: 12,
                padding: "5px 10px",
                cursor: "pointer",
              }}
            >
              {t("reset")}
            </button>
          </div>
        </Row>
        {portError && <div style={{ color: "#e53e3e", fontSize: 12 }}>{portError}</div>}
      </SectionCard>

      <SectionCard>
        <SectionLabel label={t("customShortcut")} />
        <div style={{ display: "flex", flexDirection: "column", gap: 10 }}>
          <div>
            <div style={{ color: "#003472", fontSize: 13, fontWeight: 500 }}>{t("imeShortcut")}</div>
            <div style={{ color: "#5a8fb5", fontSize: 12, marginTop: 1 }}>{t("imeHint")}</div>
          </div>
          <div style={{ display: "flex", gap: 6, flexWrap: "wrap" }}>
            {[
              { key: "", label: t("default") },
              { key: "shift", label: "Shift" },
              { key: "ctrl+space", label: "Ctrl+Space" },
              { key: "Caps_Lock", label: "CapsLock" },
            ].map((p) => (
              <button
                key={p.key}
                onClick={() => { setImeKey(p.key); setImeCustom(""); }}
                style={{
                  padding: "6px 12px",
                  border: imeKey === p.key && !imeCustom ? "1px solid #08A1F5" : "1px solid rgba(0,98,171,0.15)",
                  borderRadius: 6,
                  background: imeKey === p.key && !imeCustom ? "#08A1F5" : "#fff",
                  color: imeKey === p.key && !imeCustom ? "#fff" : "#5a8fb5",
                  fontSize: 12,
                  fontWeight: 500,
                  cursor: "pointer",
                  transition: "all .15s",
                  fontFamily: "system-ui, sans-serif",
                }}
              >
                {p.label}
              </button>
            ))}
          </div>
          <div style={{ display: "flex", gap: 8, alignItems: "center" }}>
            <input
              value={imeCustom}
              onChange={(e) => setImeCustom(e.target.value)}
              placeholder={t("customExample")}
              autoComplete="off"
              style={{ ...inputStyle, flex: 1 }}
            />
            <button
              onClick={saveIme}
              style={{
                background: "#08A1F5", border: "none", borderRadius: 6,
                color: "#fff", fontSize: 12, fontWeight: 600,
                padding: "6px 14px", cursor: "pointer",
              }}
            >
              {t("save")}
            </button>
          </div>
          {imeStatus && (
            <div style={{
              fontSize: 11,
              color: imeStatus.startsWith("✓") ? "#22c55e" : "#e53e3e",
            }}>
              {imeStatus}
            </div>
          )}
        </div>
      </SectionCard>

      <SectionCard>
        <SectionLabel label={t("windowBehavior")} />
        <Row label={t("autostart")}>
          <Toggle checked={autoStart} onChange={handleAutostartChange} />
        </Row>
        <div style={{ height: 1, background: "rgba(0,98,171,0.08)" }} />
        <Row label={t("minimizeTray")}>
          <Toggle checked={minimizeToTray} onChange={async (v) => {
            try { await invoke("set_minimize_to_tray", { enable: v }); setMinimizeToTray(v); } catch { }
          }} />
        </Row>
      </SectionCard>

      <SectionCard>
        <SectionLabel label={t("gamepadDriver")} />
        <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between" }}>
          <div>
            <div style={{ color: "#003472", fontSize: 13, fontWeight: 500 }}>{t("vigemDriver")}</div>
            <div style={{ color: "#5a8fb5", fontSize: 12, marginTop: 1 }}>
              {drivers?.vigem.version ? `${t("version")} ${drivers.vigem.version}` : t("createVirtualController")}
            </div>
          </div>
          {drivers === null ? (
            <div style={{ fontSize: 12, color: "#5a8fb5" }}>{t("checking")}</div>
          ) : drivers.vigem.installed ? (
            <div style={{
              background: "#dcfce7", border: "1px solid #86efac", borderRadius: 6,
              color: "#16a34a", fontSize: 12, padding: "3px 10px", fontWeight: 600,
            }}>
              {t("installed")}
            </div>
          ) : (
            <div style={{
              background: "#fee2e2", border: "1px solid #fca5a5", borderRadius: 6,
              color: "#dc2626", fontSize: 12, padding: "3px 10px", fontWeight: 600,
            }}>
              {t("notInstalled")}
            </div>
          )}
        </div>
        {drivers && !drivers.vigem.installed && (
          <button
            onClick={installVigem}
            disabled={installingVigem}
            style={{
              alignSelf: "flex-start", background: "#08A1F5", border: "none",
              borderRadius: 7, color: "#fff", fontSize: 12, padding: "7px 12px",
              cursor: installingVigem ? "wait" : "pointer", fontWeight: 600,
              opacity: installingVigem ? 0.7 : 1,
            }}
          >
            {installingVigem ? t("installing") : t("installVigem")}
          </button>
        )}
      </SectionCard>

      <SectionCard>
        <SectionLabel label={t("usbConnection")} />
        <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between" }}>
          <div>
            <div style={{ color: "#003472", fontSize: 13, fontWeight: 500 }}>{t("usbDriver")}</div>
            <div style={{ color: "#5a8fb5", fontSize: 12, marginTop: 1 }}>
              {drivers?.usb.version ? `${t("version")} ${drivers.usb.version}` : t("usbDriverHint")}
            </div>
          </div>
          {drivers === null ? (
            <div style={{ fontSize: 12, color: "#5a8fb5" }}>{t("checking")}</div>
          ) : drivers.usb.installed ? (
            <div style={{
              background: "#dcfce7", border: "1px solid #86efac", borderRadius: 6,
              color: "#16a34a", fontSize: 12, padding: "3px 10px", fontWeight: 600,
            }}>
              {t("installed")}
            </div>
          ) : (
            <div style={{
              background: "#fef3c7", border: "1px solid #fcd34d", borderRadius: 6,
              color: "#d97706", fontSize: 12, padding: "3px 10px", fontWeight: 600,
            }}>
              {t("needsCheck")}
            </div>
          )}
        </div>
        {drivers && !drivers.vigem.installed && (
          <button
            onClick={installVigem}
            disabled={installingVigem}
            style={{
              alignSelf: "flex-start", background: "#08A1F5", border: "none", borderRadius: 7,
              color: "#fff", fontSize: 12, padding: "7px 12px",
              cursor: installingVigem ? "wait" : "pointer", fontWeight: 600,
              opacity: installingVigem ? 0.7 : 1,
            }}
          >
            {installingVigem ? t("installing") : t("installVigem")}
          </button>
        )}
      </SectionCard>
    </div>
  );
}

function AboutTab() {
  const { t } = useI18n();
  const [version, setVersion] = useState("0.2.0");
  const [anonymous, setAnonymous] = useState(false);
  const [contact, setContact] = useState("");

  useEffect(() => {
    invoke("app_version").then((v: any) => setVersion(v)).catch(() => { });
  }, []);

  const linkBtn: React.CSSProperties = {
    display: "inline-flex", alignItems: "center", gap: 6,
    background: "#fff", border: "1px solid rgba(0,98,171,0.18)",
    borderRadius: 8, color: "#0062AB", fontSize: 13,
    padding: "7px 14px", cursor: "pointer", textDecoration: "none",
  };

  const inputStyle: React.CSSProperties = {
    background: "#fff", border: "1px solid rgba(0,98,171,0.18)",
    borderRadius: 7, color: "#003472", fontSize: 13,
    padding: "7px 10px", outline: "none",
    fontFamily: "system-ui, sans-serif",
    width: "100%", boxSizing: "border-box",
  };

  return (
    <div style={{ display: "flex", flexDirection: "column", gap: 12 }}>
      <SectionCard>
        <SectionLabel label={t("aboutVersion")} />
        <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between" }}>
          <div>
            <div style={{ color: "#003472", fontSize: 13, fontWeight: 500 }}>NexusPad</div>
            <div style={{ color: "#5a8fb5", fontSize: 12, marginTop: 2 }}>{t("version")} {version} · {t("desktopVersion")}</div>
          </div>
          <div
            style={{
              background: "#FFEA7C", border: "none", borderRadius: 6,
              color: "#003472", fontSize: 11, padding: "3px 10px",
              letterSpacing: "0.06em", fontWeight: 600,
            }}
          >
            STABLE
          </div>
        </div>
        <div style={{ height: 1, background: "rgba(0,98,171,0.08)" }} />
        <div style={{ display: "flex", gap: 8 }}>
          <button onClick={() => open("https://github.com/xxxshu/NexusPad")} style={linkBtn}>
            <Github size={13} /> Github
          </button>
          <button onClick={() => open("https://github.com/xxxshu/NexusPad/releases")} style={linkBtn}>
            <ScrollText size={13} /> {t("changelog")}
          </button>
        </div>
      </SectionCard>

      <SectionCard>
        <SectionLabel label={t("feedback")} />
        <Row label={t("anonymousFeedback")} hint={anonymous ? t("noPersonalInfo") : t("noContact")}>
          <Toggle checked={anonymous} onChange={setAnonymous} />
        </Row>
        <AnimatePresence>
          {!anonymous && (
            <motion.div
              initial={{ opacity: 0, height: 0 }}
              animate={{ opacity: 1, height: "auto" }}
              exit={{ opacity: 0, height: 0 }}
              transition={{ duration: 0.22 }}
              style={{ overflow: "hidden" }}
            >
              <div style={{ display: "flex", flexDirection: "column", gap: 6, paddingTop: 2 }}>
                <div style={{ color: "#5a8fb5", fontSize: 12 }}>{t("contactHint")}</div>
                <input value={contact} onChange={(e) => setContact(e.target.value)} placeholder={t("contactPlaceholder")} style={inputStyle} />
              </div>
            </motion.div>
          )}
        </AnimatePresence>
        <div style={{ display: "flex", flexDirection: "column", gap: 7 }}>
          <textarea
            placeholder={t("feedbackPlaceholder")}
            rows={3}
            style={{ ...inputStyle, resize: "none" } as React.CSSProperties}
          />
          <button
            disabled
            title={t("comingSoon")}
            style={{
              alignSelf: "flex-end", background: "#08A1F5", border: "none",
              borderRadius: 8, color: "#fff", fontSize: 13, fontWeight: 600,
              padding: "7px 18px", cursor: "not-allowed", letterSpacing: "0.03em",
              opacity: 0.5,
            }}
          >
            {t("submitFeedback")}
          </button>
        </div>
      </SectionCard>
    </div>
  );
}

export function SettingsPanel() {
  const { t } = useI18n();
  const [tab, setTab] = useState<"general" | "diagnostics" | "about">("general");
  const [drivers, setDrivers] = useState<DriverStatuses | null>(null);
  const [installingVigem, setInstallingVigem] = useState(false);

  function refreshDrivers() {
    invoke("get_driver_status")
      .then((status: any) => setDrivers(status as DriverStatuses))
      .catch(() => setDrivers(null));
  }

  // SettingsPanel is mounted with the app and stays mounted while views and
  // tabs change, so this is the only automatic driver query in the app.
  useEffect(() => {
    refreshDrivers();
  }, []);

  async function installVigem() {
    if (installingVigem) return;
    setInstallingVigem(true);
    try {
      await invoke("install_vigem_driver");
    } catch (e) {
      window.alert(`${t("imeSaveFailed")}${e}`);
    } finally {
      setInstallingVigem(false);
      refreshDrivers();
    }
  }

  return (
    <div style={{ display: "flex", flexDirection: "column", gap: 0 }}>
      {/* tabs */}
      <div style={{ display: "flex", gap: 3, padding: "0 0 14px" }}>
        {(["general", "diagnostics", "about"] as const).map((tabKey) => {
          const labels = { general: t("general"), diagnostics: t("diagnostics"), about: t("about") };
          const active = tab === tabKey;
          return (
            <button
              key={tabKey}
              onClick={() => setTab(tabKey)}
              style={{
                background: active ? "#08A1F5" : "transparent",
                border: active ? "none" : "1px solid rgba(0,98,171,0.15)",
                borderRadius: 8,
                color: active ? "#fff" : "#5a8fb5",
                fontSize: 13,
                fontWeight: active ? 600 : 400,
                padding: "6px 16px",
                cursor: "pointer",
                transition: "all 0.18s",
              }}
            >
              {labels[tabKey]}
            </button>
          );
        })}
      </div>

      {/* content */}
      <div>
        <AnimatePresence mode="wait">
          <motion.div
            key={tab}
            initial={{ opacity: 0, y: 5 }}
            animate={{ opacity: 1, y: 0 }}
            exit={{ opacity: 0, y: -5 }}
            transition={{ duration: 0.16 }}
          >
            {tab === "general" ? (
              <GeneralTab
                drivers={drivers}
                installingVigem={installingVigem}
                installVigem={installVigem}
              />
            ) : tab === "diagnostics" ? <DiagnosticsTab /> : <AboutTab />}
          </motion.div>
        </AnimatePresence>
      </div>
    </div>
  );
}
