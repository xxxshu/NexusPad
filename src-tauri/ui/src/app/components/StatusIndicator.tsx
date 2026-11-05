import { motion } from "motion/react";
import type { ConnectionPhase } from "./UsbSessionButton";
import { useI18n } from "../i18n";

interface StatusIndicatorProps {
  phase?: ConnectionPhase;
  deviceName?: string;
}

export function StatusIndicator({ phase = "disconnected", deviceName }: StatusIndicatorProps) {
  const { t } = useI18n();
  const connected = phase === "connected";
  const ready = phase === "ready";
  const connecting = phase === "connecting";
  const displayName = deviceName || t("device");
  const dotColor = connected ? "#22c55e" : ready ? "#f59e0b" : connecting ? "#3283FF" : "#e53e3e";
  const statusText = connected ? t("connected") : ready ? t("ready") : connecting ? t("connecting") : t("disconnected");
  const statusColor = connected ? "#0062AB" : ready ? "#b45309" : connecting ? "#0062AB" : "#e53e3e";
  const stateText = connected ? t("activeState") : ready ? t("readyState") : connecting ? t("connectingState") : t("idleState");

  return (
    <div
      style={{
        padding: "14px 18px",
        background: "#EBF6FF",
        borderRadius: "12px",
        border: "1px solid rgba(0,98,171,0.12)",
        display: "flex",
        alignItems: "center",
        gap: "10px",
        userSelect: "none",
      }}
    >
      {/* pulsing dot */}
      <div style={{ position: "relative", flexShrink: 0, width: 10, height: 10 }}>
        <div
          style={{
            width: 10,
            height: 10,
            borderRadius: "50%",
            background: dotColor,
            transition: "background 0.4s",
          }}
        />
        {phase !== "disconnected" && (
          <motion.div
            animate={{ scale: [1, 1.9, 1], opacity: [0.5, 0, 0.5] }}
            transition={{ duration: 2, repeat: Infinity, ease: "easeInOut" }}
            style={{
              position: "absolute",
              inset: 0,
              borderRadius: "50%",
              background: connected ? "rgba(34,197,94,0.45)" : connecting ? "rgba(50,131,255,0.35)" : "rgba(245,158,11,0.35)",
            }}
          />
        )}
      </div>

      {/* text */}
      <div style={{ display: "flex", alignItems: "center", gap: 5, fontFamily: "system-ui, sans-serif" }}>
        <span style={{ color: "#003472", fontSize: 13, fontWeight: 500 }}>{displayName}</span>
        <span style={{ color: statusColor, fontSize: 13, transition: "color 0.2s" }}>
          {statusText}
        </span>
      </div>

      <div style={{ marginLeft: "auto", color: "#c5dff0", fontSize: 11, letterSpacing: "0.06em", fontFamily: "system-ui" }}>
        {stateText}
      </div>
    </div>
  );
}
