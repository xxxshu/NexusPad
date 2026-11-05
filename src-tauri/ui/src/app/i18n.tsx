import { createContext, useContext, useMemo, useState, type ReactNode } from "react";

export type Language = "zh" | "en" | "ja";
export const supportedLanguages: readonly Language[] = ["zh", "en", "ja"];
export const languagePreferenceKey = "nexuspad.ui_language";

export function normalizeLanguage(raw?: string | null): Language | null {
  if (!raw) return null;
  const language = raw.trim().toLowerCase().replaceAll("_", "-").split("-", 1)[0];
  return supportedLanguages.includes(language as Language) ? language as Language : null;
}

export function resolveDeviceLanguage(locales: readonly string[] = navigator.languages): Language {
  return normalizeLanguage(locales[0] ?? navigator.language) ?? "en";
}

const messages: Record<Language, Record<string, string>> = {
  zh: {
    settings: "设置", back: "返回", minimize: "最小化", maximize: "最大化", close: "关闭",
    general: "通用", diagnostics: "诊断", about: "关于", language: "语言", interfaceLanguage: "界面语言",
    chinese: "中文", english: "English", japanese: "日本語", portSettings: "端口设置", listenPort: "监听端口",
    restartToApply: "重启服务后生效", reset: "重置", customShortcut: "自定义快捷键", imeShortcut: "输入法切换快捷键",
    imeHint: "当手机端中/EN键不起作用时，配置适合你电脑的快捷键", default: "默认", save: "保存",
    customExample: "自定义，如 ctrl+shift", windowBehavior: "窗口行为", autostart: "开机自启",
    minimizeTray: "关闭时最小化到托盘", gamepadDriver: "手柄驱动", vigemDriver: "ViGEmBus 驱动",
    createVirtualController: "让 NexusPad 创建虚拟手柄控制器", checking: "检测中...", installed: "已安装",
    notInstalled: "✗ 未安装", installing: "正在安装...", installVigem: "安装 ViGEmBus", usbConnection: "USB 连接",
    usbDriver: "USB 驱动", usbDriverHint: "Windows USB 传输驱动", needsCheck: "⚠ 需要检查", diagnosticsTitle: "手柄性能测量",
    idle: "空闲", locked: "已锁定", unlocked: "未锁定", rumbleRate: "Hz 真实回报率", resetMetrics: "重置",
    generalRateHint: "真实回报率 = 手柄状态（按键/摇杆/扳机）真正变化的速率；传输帧率 = 链路上所有手柄帧（含重复）的速率。",
    sourceRate: "手机源采样速率", peakRate: "峰值回报率", rawRate: "传输帧率", latencyP50: "端到端延迟 p50",
    latencyP95: "端到端延迟 p95", latencyP99: "端到端延迟 p99", latencyMax: "端到端延迟 最大", clockSync: "时钟同步",
    rtt: "链路 RTT", changedFrames: "状态变化 / 总帧", aboutVersion: "版本信息", desktopVersion: "桌面端",
    changelog: "更新日志", feedback: "问题反馈", anonymousFeedback: "匿名反馈", noPersonalInfo: "不会收集任何个人信息",
    noContact: "不填写联系方式", contactHint: "填写联系方式，便于我们跟进您的反馈（可选）", contactPlaceholder: "邮箱 / 微信 / 其他联系方式",
    feedbackPlaceholder: "描述您遇到的问题或建议...", comingSoon: "即将开放", submitFeedback: "提交反馈",
    exitTitle: "当前仍处于连接状态", exitMessage: "关闭软件会断开当前设备连接，是否确认退出？", cancel: "取消", confirmExit: "确认退出",
    imeSaved: "✓ 已保存（下次启动服务生效）", imeSaveFailed: "保存失败: ", version: "版本",
    connectionMode: "连接模式", lan: "局域网", bluetooth: "蓝牙", startService: "点击开启服务",
    scanQr: "扫描二维码继续", pairingHint: "输入上方配对码", activeState: "活动", readyState: "就绪", connectingState: "连接中", idleState: "空闲", wirelessInput: "无线输入",
    stopService: "点击停止服务", waitingBluetooth: "等待蓝牙设备连接", starting: "启动中...",
    portBusy: "端口 {port} 已被占用", startupFailed: "启动失败", device: "设备", connected: "连接成功",
    ready: "就绪", connecting: "正在连接", disconnected: "未连接", usbConnecting: "正在连接",
    usbWaitReady: "连接手机并等待 USB 就绪", usbReady: "USB 已就绪，可以开始连接",
    usbSessionConnecting: "正在建立 NexusPad USB 会话", usbStopHint: "点击停止并断开当前连接",
    endpointLatencyHint: "端到端延迟 = 手机端打帧时刻到桌面接收并提交虚拟手柄的全程（不含物理按键行程与系统输入管线）。支持 USB / WiFi / BLE，连接后操作手柄即可自动测量。手机源采样速率为应用实际拿到的状态变化速率；真实回报率与之相等即表示链路无损。",
  },
  en: {
    settings: "Settings", back: "Back", minimize: "Minimize", maximize: "Maximize", close: "Close",
    general: "General", diagnostics: "Diagnostics", about: "About", language: "Language", interfaceLanguage: "Interface language",
    chinese: "中文", english: "English", japanese: "日本語", portSettings: "Port", listenPort: "Listen port",
    restartToApply: "Applies after service restart", reset: "Reset", customShortcut: "Custom shortcut", imeShortcut: "Input method shortcut",
    imeHint: "Configure a shortcut for your computer when the phone's 中/EN key does not work", default: "Default", save: "Save",
    customExample: "Custom, e.g. ctrl+shift", windowBehavior: "Window behavior", autostart: "Start with system",
    minimizeTray: "Minimize to tray on close", gamepadDriver: "Gamepad driver", vigemDriver: "ViGEmBus driver",
    createVirtualController: "Let NexusPad create virtual gamepad controllers", checking: "Checking...", installed: "Installed",
    notInstalled: "✗ Not installed", installing: "Installing...", installVigem: "Install ViGEmBus", usbConnection: "USB connection",
    usbDriver: "USB driver", usbDriverHint: "Windows USB transport driver", needsCheck: "⚠ Check required", diagnosticsTitle: "Gamepad performance",
    idle: "Idle", locked: "Locked", unlocked: "Not locked", rumbleRate: "Hz actual report rate", resetMetrics: "Reset",
    generalRateHint: "Actual report rate measures changed gamepad states; transport rate includes every frame, including repeats.",
    sourceRate: "Phone source rate", peakRate: "Peak report rate", rawRate: "Transport rate", latencyP50: "End-to-end latency p50",
    latencyP95: "End-to-end latency p95", latencyP99: "End-to-end latency p99", latencyMax: "End-to-end latency max", clockSync: "Clock sync",
    rtt: "Link RTT", changedFrames: "Changed / total frames", aboutVersion: "Version", desktopVersion: "Desktop",
    changelog: "Changelog", feedback: "Feedback", anonymousFeedback: "Anonymous feedback", noPersonalInfo: "No personal information is collected",
    noContact: "No contact details", contactHint: "Add contact details so we can follow up (optional)", contactPlaceholder: "Email / WeChat / other contact",
    feedbackPlaceholder: "Describe the issue or suggestion...", comingSoon: "Coming soon", submitFeedback: "Submit feedback",
    exitTitle: "A connection is still active", exitMessage: "Closing will disconnect the current device. Exit anyway?", cancel: "Cancel", confirmExit: "Exit",
    imeSaved: "✓ Saved (takes effect after the next service start)", imeSaveFailed: "Save failed: ", version: "Version",
    connectionMode: "Connection mode", lan: "LAN", bluetooth: "Bluetooth", startService: "Click to start service",
    scanQr: "Scan the QR code to continue", pairingHint: "Enter the pairing code above", activeState: "ACTIVE", readyState: "READY", connectingState: "CONNECTING", idleState: "IDLE", wirelessInput: "Wireless Input",
    stopService: "Click to stop service", waitingBluetooth: "Waiting for Bluetooth device", starting: "Starting...",
    portBusy: "Port {port} is already in use", startupFailed: "Startup failed", device: "Device", connected: "Connected",
    ready: "Ready", connecting: "Connecting", disconnected: "Disconnected", usbConnecting: "Connecting",
    usbWaitReady: "Connect the phone and wait for USB ready", usbReady: "USB ready; start the connection",
    usbSessionConnecting: "Establishing NexusPad USB session", usbStopHint: "Click to stop and disconnect",
    endpointLatencyHint: "End-to-end latency covers the path from the phone frame timestamp to desktop receipt and virtual gamepad submission (excluding physical button travel and the OS input pipeline). USB, WiFi and BLE are supported; operate the gamepad after connecting to measure automatically. Phone source rate is the actual changed-state rate observed by the app; matching report rate indicates no link loss.",
  },
  ja: {
    settings: "設定", back: "戻る", minimize: "最小化", maximize: "最大化", close: "閉じる",
    general: "一般", diagnostics: "診断", about: "情報", language: "言語", interfaceLanguage: "表示言語",
    chinese: "中文", english: "English", japanese: "日本語", portSettings: "ポート設定", listenPort: "待受ポート",
    restartToApply: "サービス再起動後に反映", reset: "リセット", customShortcut: "カスタムショートカット", imeShortcut: "入力方式切替ショートカット",
    imeHint: "スマートフォンの中/ENキーが効かない場合にPC用のショートカットを設定", default: "既定", save: "保存",
    customExample: "カスタム（例: ctrl+shift）", windowBehavior: "ウィンドウ動作", autostart: "システム起動時に開始",
    minimizeTray: "閉じるとトレイに最小化", gamepadDriver: "ゲームパッドドライバー", vigemDriver: "ViGEmBus ドライバー",
    createVirtualController: "NexusPad が仮想ゲームパッドを作成できるようにします", checking: "確認中...", installed: "インストール済み",
    notInstalled: "✗ 未インストール", installing: "インストール中...", installVigem: "ViGEmBus をインストール", usbConnection: "USB 接続",
    usbDriver: "USB ドライバー", usbDriverHint: "Windows USB 転送ドライバー", needsCheck: "⚠ 要確認", diagnosticsTitle: "ゲームパッド性能",
    idle: "待機", locked: "ロック済み", unlocked: "未ロック", rumbleRate: "Hz 実レポートレート", resetMetrics: "リセット",
    generalRateHint: "実レポートレートは状態が変化した速度、転送レートは重複を含む全フレームの速度です。",
    sourceRate: "スマホ入力レート", peakRate: "ピークレート", rawRate: "転送レート", latencyP50: "エンドツーエンド遅延 p50",
    latencyP95: "エンドツーエンド遅延 p95", latencyP99: "エンドツーエンド遅延 p99", latencyMax: "エンドツーエンド遅延 最大", clockSync: "クロック同期",
    rtt: "リンク RTT", changedFrames: "変化 / 総フレーム", aboutVersion: "バージョン情報", desktopVersion: "デスクトップ",
    changelog: "更新履歴", feedback: "フィードバック", anonymousFeedback: "匿名フィードバック", noPersonalInfo: "個人情報は収集しません",
    noContact: "連絡先を入力しない", contactHint: "フォローアップ用の連絡先（任意）", contactPlaceholder: "メール / WeChat / その他",
    feedbackPlaceholder: "問題や提案を入力...", comingSoon: "近日公開", submitFeedback: "送信",
    exitTitle: "接続中のデバイスがあります", exitMessage: "終了すると現在の接続が切断されます。終了しますか？", cancel: "キャンセル", confirmExit: "終了",
    imeSaved: "✓ 保存しました（次回サービス起動時に反映）", imeSaveFailed: "保存失敗: ", version: "バージョン",
    connectionMode: "接続方式", lan: "ローカルネットワーク", bluetooth: "Bluetooth", startService: "クリックしてサービスを開始",
    scanQr: "QRコードをスキャンして続行", pairingHint: "上のペアリングコードを入力", activeState: "アクティブ", readyState: "準備完了", connectingState: "接続中", idleState: "待機", wirelessInput: "ワイヤレス入力",
    stopService: "クリックしてサービスを停止", waitingBluetooth: "Bluetoothデバイスの接続を待機中", starting: "起動中...",
    portBusy: "ポート {port} は使用中です", startupFailed: "起動に失敗しました", device: "デバイス", connected: "接続済み",
    ready: "準備完了", connecting: "接続中", disconnected: "未接続", usbConnecting: "接続中",
    usbWaitReady: "スマートフォンを接続してUSBの準備完了を待つ", usbReady: "USB準備完了、接続を開始できます",
    usbSessionConnecting: "NexusPad USBセッションを確立中", usbStopHint: "クリックして停止・切断",
    endpointLatencyHint: "エンドツーエンド遅延は、スマートフォンのフレーム時刻からデスクトップ受信・仮想ゲームパッド送信までを示します（物理ボタンの移動とOS入力経路を除く）。USB / WiFi / BLEに対応し、接続後に操作すると自動測定します。スマホ入力レートはアプリが実際に取得した状態変化レートです。実レポートレートが一致すればリンク損失はありません。",
  },
};

type I18nContextValue = { language: Language; setLanguage: (language: Language) => void; t: (key: string) => string };
const I18nContext = createContext<I18nContextValue | null>(null);

export function LanguageProvider({ children }: { children: ReactNode }) {
  const [language, setLanguageState] = useState<Language>(() => {
    try { return normalizeLanguage(localStorage.getItem(languagePreferenceKey)) ?? resolveDeviceLanguage(); }
    catch { return resolveDeviceLanguage(); }
  });
  const setLanguage = (next: Language) => {
    setLanguageState(next);
    try { localStorage.setItem(languagePreferenceKey, next); } catch { /* storage may be unavailable */ }
  };
  const value = useMemo(() => ({
    language,
    setLanguage,
    t: (key: string) => messages[language][key] ?? messages.en[key] ?? key,
  }), [language]);
  return <I18nContext.Provider value={value}>{children}</I18nContext.Provider>;
}

export function useI18n(): I18nContextValue {
  const value = useContext(I18nContext);
  if (!value) throw new Error("useI18n must be used inside LanguageProvider");
  return value;
}
