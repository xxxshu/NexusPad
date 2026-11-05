
  import { Component, type ErrorInfo, type ReactNode } from "react";
  import { createRoot } from "react-dom/client";
  import App from "./app/App.tsx";

  class AppErrorBoundary extends Component<
    { children: ReactNode },
    { failed: boolean }
  > {
    state = { failed: false };

    static getDerivedStateFromError() {
      return { failed: true };
    }

    componentDidCatch(error: Error, info: ErrorInfo) {
      console.error("NexusPad UI failed to render", error, info);
    }

    render() {
      if (!this.state.failed) return this.props.children;
      return (
        <main style={{
          height: "100vh", display: "grid", placeItems: "center",
          padding: 24, boxSizing: "border-box", fontFamily: "system-ui, sans-serif",
          color: "#003472", background: "#f7fbff", textAlign: "center",
        }}>
          <div>
            <h1 style={{ margin: 0, fontSize: 20 }}>NexusPad</h1>
            <p style={{ margin: "10px 0 18px", color: "#5a8fb5", fontSize: 13 }}>
              界面加载失败，请重试。 / Interface failed to load.
            </p>
            <button onClick={() => window.location.reload()} style={{
              border: 0, borderRadius: 7, padding: "8px 16px",
              color: "#fff", background: "#0062ab", cursor: "pointer",
            }}>
              重试 / Retry
            </button>
          </div>
        </main>
      );
    }
  }

  createRoot(document.getElementById("root")!).render(
    <AppErrorBoundary><App /></AppErrorBoundary>,
  );
