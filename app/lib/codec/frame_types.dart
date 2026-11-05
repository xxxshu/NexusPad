/// TLV 帧类型常量
///
/// 帧格式: [1B type][2B length (big-endian)][NB payload]
class FrameType {
  /// 控制帧 — JSON payload (认证、审批等)
  static const int control = 0x01;

  /// 输入帧 — 纯二进制 (触控板 move/scroll 等高频操作)
  static const int input = 0x02;

  /// 手柄帧 — 纯二进制 (摇杆+扳机+按钮+陀螺仪模式标志)
  static const int gamepad = 0x03;

  /// 系统帧 — JSON payload (IME、ViGEm 状态等)
  static const int system = 0x04;

  /// 游戏震动反馈 — [version, large, small, leaseMs, sequence]
  static const int rumble = 0x05;

  /// MotionSampleV1 — 独立六轴传感器快照
  static const int motion = 0x06;

  /// 心跳帧 — 无 payload
  /// BLE MotionRecordV1, always small enough for the default 20-byte payload.
  static const int bleMotion = 0x07;

  /// BLE fragmentation envelope for ordered control frames.
  static const int bleFragment = 0x08;

  /// TouchSampleV1, fixed 22-byte payload.
  static const int touch = 0x09;

  /// BLE TouchRecordV1, fixed 15-byte record.
  static const int bleTouch = 0x0A;

  static const int heartbeat = 0xFF;
}

/// 输入帧子类型 (payload 第一个字节)
class InputSubType {
  static const int move = 0x01;
  static const int scroll = 0x02;
}
