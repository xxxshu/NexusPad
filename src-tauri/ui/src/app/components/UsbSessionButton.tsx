import { useState } from "react";
import { LoaderCircle } from "lucide-react";
import { useI18n } from "../i18n";

export type ConnectionPhase = "disconnected" | "ready" | "connecting" | "connected";

interface UsbSessionButtonProps {
  phase: ConnectionPhase;
  onStart: () => Promise<void>;
  onStop: () => Promise<void>;
}

export function UsbSessionButton({ phase, onStart, onStop }: UsbSessionButtonProps) {
  const { t } = useI18n();
  const [actionPending, setActionPending] = useState(false);
  const connecting = phase === "connecting";
  const connected = phase === "connected";
  const disabled = phase === "disconnected" || connecting || actionPending;
  const label = connected ? "STOP" : connecting ? t("usbConnecting") : "START";
  const hint = phase === "disconnected"
    ? t("usbWaitReady")
    : phase === "ready"
      ? t("usbReady")
      : phase === "connecting"
        ? t("usbSessionConnecting")
        : t("usbStopHint");

  return (
    <div
      style={{
        display: "flex",
        flexDirection: "column",
        alignItems: "center",
        gap: 18,
        padding: "28px 36px",
        background: "#EBF6FF",
        borderRadius: 14,
        border: "1px solid rgba(0,98,171,0.12)",
      }}
    >
      <button
        type="button"
        disabled={disabled}
        onClick={() => {
          if (actionPending) return;
          setActionPending(true);
          void (connected ? onStop() : onStart()).finally(() => {
            setActionPending(false);
          });
        }}
        style={{
          width: 240,
          height: 72,
          border: "none",
          borderRadius: 12,
          color: "#fff",
          display: "flex",
          alignItems: "center",
          justifyContent: "center",
          gap: 10,
          cursor: disabled ? "not-allowed" : "pointer",
          fontFamily: "system-ui, sans-serif",
          fontSize: connecting ? 18 : 22,
          fontWeight: 600,
          letterSpacing: connecting ? "0.08em" : "0.14em",
          padding: 0,
          backgroundColor: connected ? "#e53e3e" : disabled ? "#9bb8d6" : "#3283FF",
          opacity: disabled && !connecting ? 0.65 : 1,
          transition: "background-color 0.22s ease, opacity 0.22s ease",
        }}
      >
        {connecting && <LoaderCircle size={20} className="usb-session-spinner" />}
        <span>{label}</span>
      </button>
      <div style={{ color: "#5a8fb5", fontSize: 13, letterSpacing: "0.04em" }}>{hint}</div>
      <style>{`
        @keyframes usb-session-spin { to { transform: rotate(360deg); } }
        .usb-session-spinner { animation: usb-session-spin 0.9s linear infinite; }
      `}</style>
    </div>
  );
}
