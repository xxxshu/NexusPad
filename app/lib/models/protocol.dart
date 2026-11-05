import 'dart:convert';
import 'dart:typed_data';

import '../codec/frame_types.dart';
import '../codec/tlv_codec.dart';

// ============================================================================
// ClientMsg — 发送到服务端的消息
// ====================================================================

/// 所有客户端消息的基类
sealed class ClientMsg {
  Map<String, dynamic> toJson();
  String encode() => jsonEncode(toJson());
}

/// 鼠标移动（增量值，整数像素）
class CMove extends ClientMsg {
  final int x, y;
  CMove(this.x, this.y);
  @override
  Map<String, dynamic> toJson() => {'a': 'mv', 'x': x, 'y': y};

  /// 纯二进制编码 (type=0x02 输入帧 payload): [1B sub=0x01][2B x][2B y]
  Uint8List encodeBinary() {
    final buf = ByteData(5);
    buf.setUint8(0, InputSubType.move);
    buf.setInt16(1, x, Endian.big);
    buf.setInt16(3, y, Endian.big);
    return buf.buffer.asUint8List();
  }

  /// TLV 帧封装，可直接发送
  Uint8List encodeTlv() => TlvCodec.encode(FrameType.input, encodeBinary());
}

/// 点击: b=1 左键, b=2 中键, b=3 右键
class CClick extends ClientMsg {
  final int b;
  CClick([this.b = 1]);
  @override
  Map<String, dynamic> toJson() => {'a': 'clk', 'b': b};
}

/// 双击
class CDblClick extends ClientMsg {
  @override
  Map<String, dynamic> toJson() => {'a': 'dbl'};
}

/// 鼠标按下（拖拽开始）
class CMouseDown extends ClientMsg {
  final int b;
  CMouseDown([this.b = 1]);
  @override
  Map<String, dynamic> toJson() => {'a': 'md', 'b': b};
}

/// 鼠标抬起（拖拽结束）
class CMouseUp extends ClientMsg {
  final int b;
  CMouseUp([this.b = 1]);
  @override
  Map<String, dynamic> toJson() => {'a': 'mu', 'b': b};
}

/// 滚动: y=垂直, x=水平
class CScroll extends ClientMsg {
  final double x, y;
  CScroll(this.x, this.y);
  @override
  Map<String, dynamic> toJson() => {'a': 'scr', 'x': x, 'y': y};

  /// 纯二进制编码 (type=0x02 输入帧 payload): [1B sub=0x02][2B x][2B y]
  Uint8List encodeBinary() {
    final buf = ByteData(5);
    buf.setUint8(0, InputSubType.scroll);
    buf.setInt16(1, x.round().toInt(), Endian.big);
    buf.setInt16(3, y.round().toInt(), Endian.big);
    return buf.buffer.asUint8List();
  }

  /// TLV 帧封装，可直接发送
  Uint8List encodeTlv() => TlvCodec.encode(FrameType.input, encodeBinary());
}

/// 缩放: m=log-ratio (>0 放大, <0 缩小)
class CPinchZoom extends ClientMsg {
  final double m;
  CPinchZoom(this.m);
  @override
  Map<String, dynamic> toJson() => {'a': 'pz', 'm': m};
}

/// PIN 认证
class CAuth extends ClientMsg {
  final String pin;
  CAuth(this.pin);
  @override
  Map<String, dynamic> toJson() => {'a': 'auth', 'pin': pin};
}

/// 设备审批响应: r="accept" 或 "reject"
class CApprovalResp extends ClientMsg {
  final String r;
  CApprovalResp(this.r);
  @override
  Map<String, dynamic> toJson() => {'a': 'approval_resp', 'r': r};
}

/// 按键: k="Return", "ctrl+c" 等
class CKey extends ClientMsg {
  final String k;
  CKey(this.k);
  @override
  Map<String, dynamic> toJson() => {'a': 'key', 'k': k};
}

/// 按键（按下+释放，经过 IME 拦截）
class CKeyPress extends ClientMsg {
  final String k;
  CKeyPress(this.k);
  @override
  Map<String, dynamic> toJson() => {'a': 'kp', 'k': k};
}

/// 文本输入（拼音候选上屏等）
class CTypeText extends ClientMsg {
  final String t;
  CTypeText(this.t);
  @override
  Map<String, dynamic> toJson() => {'a': 'type', 't': t};
}

/// 退格: n=连续删除次数
class CBackspace extends ClientMsg {
  final int n;
  CBackspace([this.n = 1]);
  @override
  Map<String, dynamic> toJson() => {'a': 'bs', 'n': n};
}

/// 请求物理 IME 切换键
class CImeToggle extends ClientMsg {
  @override
  Map<String, dynamic> toJson() => {'a': 'ime_toggle'};
}

/// 请求刷新 IME 状态
class CImeRefresh extends ClientMsg {
  @override
  Map<String, dynamic> toJson() => {'a': 'ime_refresh'};
}

/// 检测 ViGEmBus 驱动状态
class CVigemCheck extends ClientMsg {
  @override
  Map<String, dynamic> toJson() => {'a': 'vigem'};
}

/// 请求创建虚拟手柄: t = "xbox" | "ps" (DualShock 4) | "custom"
class CGamepadConnect extends ClientMsg {
  final String t;
  CGamepadConnect(this.t);
  @override
  Map<String, dynamic> toJson() => {'a': 'gc', 't': t};
}

/// 手柄状态快照 (摇杆+扳机+按钮位掩码)
class CGamepadState extends ClientMsg {
  final double lx, ly, rx, ry; // -1.0 ~ 1.0
  final double lt, rt; // 0.0 ~ 1.0
  final int b; // 按钮位掩码
  final int gyroFlag;
  CGamepadState(
    this.lx,
    this.ly,
    this.rx,
    this.ry,
    this.lt,
    this.rt,
    this.b, {
    this.gyroFlag = 0,
  });
  @override
  Map<String, dynamic> toJson() => {
    'a': 'gp',
    'lx': lx,
    'ly': ly,
    'rx': rx,
    'ry': ry,
    'lt': lt,
    'rt': rt,
    'b': b,
  };

  /// 纯二进制编码 (type=0x03 手柄帧 payload):
  /// [2B lx][2B ly][2B rx][2B ry][1B lt][1B rt][2B buttons][1B gyro_flag]
  /// v2 扩展: [8B 手机端 wall-clock micros 时间戳]（端到端延迟测量）
  Uint8List encodeBinary() {
    final buf = ByteData(21);
    buf.setInt16(0, (lx.clamp(-1.0, 1.0) * 32767).toInt(), Endian.big);
    buf.setInt16(2, (ly.clamp(-1.0, 1.0) * 32767).toInt(), Endian.big);
    buf.setInt16(4, (rx.clamp(-1.0, 1.0) * 32767).toInt(), Endian.big);
    buf.setInt16(6, (ry.clamp(-1.0, 1.0) * 32767).toInt(), Endian.big);
    buf.setUint8(8, (lt.clamp(0.0, 1.0) * 255).toInt());
    buf.setUint8(9, (rt.clamp(0.0, 1.0) * 255).toInt());
    buf.setUint16(10, b & 0xFFFF, Endian.big);
    buf.setUint8(12, gyroFlag & 0xFF);
    buf.setUint64(13, DateTime.now().microsecondsSinceEpoch, Endian.big);
    return buf.buffer.asUint8List();
  }

  /// TLV 帧封装，可直接发送
  Uint8List encodeTlv() => TlvCodec.encode(FrameType.gamepad, encodeBinary());
}

class Ds4TouchPointV1 {
  const Ds4TouchPointV1({
    required this.active,
    required this.trackingId,
    required this.x,
    required this.y,
  });

  final bool active;
  final int trackingId;
  final int x;
  final int y;

  Uint8List? encode() {
    if (trackingId < 0 ||
        trackingId > 0x7f ||
        x < 0 ||
        x > 1919 ||
        y < 0 ||
        y > 942) {
      return null;
    }
    return Uint8List.fromList(<int>[
      (active ? 0 : 0x80) | trackingId,
      x & 0xff,
      ((y & 0x0f) << 4) | ((x >> 8) & 0x0f),
      (y >> 4) & 0xff,
    ]);
  }

  static Ds4TouchPointV1? decode(List<int> bytes) {
    if (bytes.length != 4) return null;
    final point = Ds4TouchPointV1(
      active: bytes[0] & 0x80 == 0,
      trackingId: bytes[0] & 0x7f,
      x: bytes[1] | ((bytes[2] & 0x0f) << 8),
      y: ((bytes[2] >> 4) & 0x0f) | (bytes[3] << 4),
    );
    return point.encode() == null ? null : point;
  }

  Ds4TouchPointV1 copyWith({bool? active}) => Ds4TouchPointV1(
    active: active ?? this.active,
    trackingId: trackingId,
    x: x,
    y: y,
  );
}

class TouchSampleV1 {
  const TouchSampleV1({
    required this.sequence,
    required this.sampleTimeMicros,
    required this.slot1,
    required this.slot2,
    this.touchpadButtonDown = false,
    this.forceRelease = false,
  });

  static const int version = 1;
  static const int payloadLength = 22;
  static const int flagSlot1Active = 1 << 0;
  static const int flagSlot2Active = 1 << 1;
  static const int flagButtonDown = 1 << 2;
  static const int flagForceRelease = 1 << 3;
  static const int _flagsMask = 0x0f;

  final int sequence;
  final int sampleTimeMicros;
  final Ds4TouchPointV1 slot1;
  final Ds4TouchPointV1 slot2;
  final bool touchpadButtonDown;
  final bool forceRelease;

  int get flags =>
      (slot1.active ? flagSlot1Active : 0) |
      (slot2.active ? flagSlot2Active : 0) |
      (touchpadButtonDown ? flagButtonDown : 0) |
      (forceRelease ? flagForceRelease : 0);

  Uint8List? encodeBinary() {
    final first = slot1.encode();
    final second = slot2.encode();
    if (first == null || second == null || sampleTimeMicros < 0) return null;
    final payload = Uint8List(payloadLength);
    final data = ByteData.sublistView(payload);
    payload[0] = version;
    payload[1] = flags;
    data.setUint32(2, sequence & 0xffffffff, Endian.big);
    data.setUint64(6, sampleTimeMicros, Endian.big);
    payload.setRange(14, 18, first);
    payload.setRange(18, 22, second);
    return payload;
  }

  Uint8List? encodeTlv() {
    final payload = encodeBinary();
    return payload == null ? null : TlvCodec.encode(FrameType.touch, payload);
  }

  static TouchSampleV1? decodeBinary(Uint8List payload) {
    if (payload.length != payloadLength ||
        payload[0] != version ||
        payload[1] & ~_flagsMask != 0) {
      return null;
    }
    final first = Ds4TouchPointV1.decode(payload.sublist(14, 18));
    final second = Ds4TouchPointV1.decode(payload.sublist(18, 22));
    if (first == null || second == null) return null;
    final flags = payload[1];
    if (first.active != (flags & flagSlot1Active != 0) ||
        second.active != (flags & flagSlot2Active != 0)) {
      return null;
    }
    final forceRelease = flags & flagForceRelease != 0;
    final data = ByteData.sublistView(payload);
    return TouchSampleV1(
      sequence: data.getUint32(2, Endian.big),
      sampleTimeMicros: data.getUint64(6, Endian.big),
      slot1: forceRelease ? first.copyWith(active: false) : first,
      slot2: forceRelease ? second.copyWith(active: false) : second,
      touchpadButtonDown: !forceRelease && flags & flagButtonDown != 0,
      forceRelease: forceRelease,
    );
  }
}

class TouchSampleV1Decoder {
  int? _latestSequence;

  TouchSampleV1? decode(Uint8List payload) {
    final sample = TouchSampleV1.decodeBinary(payload);
    if (sample == null) return null;
    final latest = _latestSequence;
    if (latest != null) {
      final delta = (sample.sequence - latest) & 0xffffffff;
      if (delta == 0 || delta >= 0x80000000) return null;
    }
    _latestSequence = sample.sequence;
    return sample;
  }
}

class BleTouchRecordV1 {
  static const int length = 15;

  static Uint8List? encode(TouchSampleV1 sample) {
    final payload = sample.encodeBinary();
    if (payload == null) return null;
    final record = Uint8List(length);
    final data = ByteData.sublistView(record);
    record[0] = FrameType.bleTouch;
    record[1] = TouchSampleV1.version;
    record[2] = payload[1];
    data.setUint16(3, sample.sequence & 0xffff, Endian.big);
    data.setUint16(5, (sample.sampleTimeMicros ~/ 1000) & 0xffff, Endian.big);
    record.setRange(7, 11, payload, 14);
    record.setRange(11, 15, payload, 18);
    return record;
  }
}

class BleTouchRecordV1Decoder {
  int? _latestSequenceLow;
  int _extendedSequence = 0;
  int? _latestTimeLow;
  int _extendedTimeMillis = 0;

  TouchSampleV1? decode(Uint8List record) {
    if (record.length != BleTouchRecordV1.length ||
        record[0] != FrameType.bleTouch ||
        record[1] != TouchSampleV1.version) {
      return null;
    }
    final data = ByteData.sublistView(record);
    final sequenceLow = data.getUint16(3, Endian.big);
    final latestSequenceLow = _latestSequenceLow;
    final nextSequence = latestSequenceLow == null
        ? sequenceLow
        : _extendedSequence + ((sequenceLow - latestSequenceLow) & 0xffff);
    if (latestSequenceLow != null) {
      final delta = (sequenceLow - latestSequenceLow) & 0xffff;
      if (delta == 0 || delta >= 0x8000) return null;
    }
    final timeLow = data.getUint16(5, Endian.big);
    final latestTimeLow = _latestTimeLow;
    final timeDelta = latestTimeLow == null
        ? 0
        : (timeLow - latestTimeLow) & 0xffff;
    if (latestTimeLow != null && timeDelta >= 0x8000) return null;
    final nextTime = latestTimeLow == null
        ? timeLow
        : _extendedTimeMillis + timeDelta;
    final payload = Uint8List(TouchSampleV1.payloadLength);
    final payloadData = ByteData.sublistView(payload);
    payload[0] = TouchSampleV1.version;
    payload[1] = record[2];
    payloadData.setUint32(2, nextSequence & 0xffffffff, Endian.big);
    payloadData.setUint64(6, nextTime * 1000, Endian.big);
    payload.setRange(14, 18, record, 7);
    payload.setRange(18, 22, record, 11);
    final sample = TouchSampleV1.decodeBinary(payload);
    if (sample == null) return null;
    _latestSequenceLow = sequenceLow;
    _extendedSequence = nextSequence & 0xffffffff;
    _latestTimeLow = timeLow;
    _extendedTimeMillis = nextTime;
    return sample;
  }
}

class MotionSampleV1 {
  const MotionSampleV1({
    required this.sequence,
    required this.sampleTimeMicros,
    required this.gyroX,
    required this.gyroY,
    required this.gyroZ,
    required this.accelX,
    required this.accelY,
    required this.accelZ,
    this.flags = flagGyroscope | flagAccelerometer,
    this.calibration = 0,
    this.precision = 0,
  });

  static const int version = 1;
  static const int payloadLength = 28;
  static const int flagGyroscope = 1 << 0;
  static const int flagAccelerometer = 1 << 1;
  static const double gyroScale = 4096.0;
  static const double accelerationScale = 256.0;

  final int sequence;
  final int sampleTimeMicros;
  final double gyroX, gyroY, gyroZ;
  final double accelX, accelY, accelZ;
  final int flags;
  final int calibration;
  final int precision;

  static int _fixed16(double value, double scale) =>
      (value * scale).round().clamp(-32768, 32767);

  Uint8List encodeBinary() {
    final data = ByteData(payloadLength);
    data.setUint8(0, version);
    data.setUint8(1, flags & 0xFF);
    data.setUint32(2, sequence & 0xFFFFFFFF, Endian.big);
    data.setUint64(6, sampleTimeMicros, Endian.big);
    data.setInt16(14, _fixed16(gyroX, gyroScale), Endian.big);
    data.setInt16(16, _fixed16(gyroY, gyroScale), Endian.big);
    data.setInt16(18, _fixed16(gyroZ, gyroScale), Endian.big);
    data.setInt16(20, _fixed16(accelX, accelerationScale), Endian.big);
    data.setInt16(22, _fixed16(accelY, accelerationScale), Endian.big);
    data.setInt16(24, _fixed16(accelZ, accelerationScale), Endian.big);
    data.setUint8(26, calibration & 0xFF);
    data.setUint8(27, precision & 0xFF);
    return data.buffer.asUint8List();
  }

  Uint8List encodeTlv() => TlvCodec.encode(FrameType.motion, encodeBinary());

  static MotionSampleV1? decodeBinary(Uint8List payload) {
    if (payload.length != payloadLength || payload[0] != version) return null;
    final data = ByteData.sublistView(payload);
    return MotionSampleV1(
      sequence: data.getUint32(2, Endian.big),
      sampleTimeMicros: data.getUint64(6, Endian.big),
      gyroX: data.getInt16(14, Endian.big) / gyroScale,
      gyroY: data.getInt16(16, Endian.big) / gyroScale,
      gyroZ: data.getInt16(18, Endian.big) / gyroScale,
      accelX: data.getInt16(20, Endian.big) / accelerationScale,
      accelY: data.getInt16(22, Endian.big) / accelerationScale,
      accelZ: data.getInt16(24, Endian.big) / accelerationScale,
      flags: payload[1],
      calibration: payload[26],
      precision: payload[27],
    );
  }
}

class BleMotionRecordV1 {
  static const int length = 18;

  static Uint8List? encodeFromMotionTlv(Uint8List frame) {
    if (frame.length != 3 + MotionSampleV1.payloadLength ||
        frame[0] != FrameType.motion ||
        frame[1] != 0 ||
        frame[2] != MotionSampleV1.payloadLength ||
        frame[3] != MotionSampleV1.version) {
      return null;
    }

    final source = ByteData.sublistView(frame);
    final record = Uint8List(length);
    final target = ByteData.sublistView(record);
    record[0] = FrameType.bleMotion;
    final hasAcceleration = (frame[4] & MotionSampleV1.flagAccelerometer) != 0;
    record[1] =
        (hasAcceleration ? 1 : 0) |
        ((frame[29] & 0x03) << 1) |
        ((frame[30] & 0x03) << 3);
    target.setUint16(2, source.getUint32(5, Endian.big) & 0xffff, Endian.big);
    target.setUint16(
      4,
      (source.getUint64(9, Endian.big) ~/ 1000) & 0xffff,
      Endian.big,
    );
    record.setRange(6, 12, frame, 17);
    record.setRange(12, 18, frame, 23);
    return record;
  }
}

class BleFragmentV1 {
  static const int headerLength = 3;
  static const int flagStart = 1 << 0;
  static const int flagEnd = 1 << 1;

  static List<Uint8List> encode(
    Uint8List payload, {
    required int maxPayload,
    required int messageId,
  }) {
    if (payload.isEmpty || maxPayload <= headerLength) {
      throw ArgumentError('BLE fragment payload is too small');
    }
    final chunkLength = maxPayload - headerLength;
    final records = <Uint8List>[];
    for (var offset = 0; offset < payload.length; offset += chunkLength) {
      final end = (offset + chunkLength).clamp(0, payload.length);
      final record = Uint8List(headerLength + end - offset);
      record[0] = FrameType.bleFragment;
      record[1] = messageId & 0xff;
      record[2] =
          (offset == 0 ? flagStart : 0) | (end == payload.length ? flagEnd : 0);
      record.setRange(headerLength, record.length, payload, offset);
      records.add(record);
    }
    return records;
  }
}

class BleFragmentV1Decoder {
  static const int maxMessageLength = 4096;

  int? _messageId;
  final BytesBuilder _payload = BytesBuilder(copy: false);

  Uint8List? push(List<int> record) {
    if (record.length <= BleFragmentV1.headerLength ||
        record[0] != FrameType.bleFragment ||
        record[2] & ~(BleFragmentV1.flagStart | BleFragmentV1.flagEnd) != 0) {
      reset();
      return null;
    }

    final messageId = record[1];
    final flags = record[2];
    if (flags & BleFragmentV1.flagStart != 0) {
      _payload.clear();
      _messageId = messageId;
    } else if (_messageId != messageId) {
      reset();
      return null;
    }

    if (_payload.length + record.length - BleFragmentV1.headerLength >
        maxMessageLength) {
      reset();
      return null;
    }
    _payload.add(record.sublist(BleFragmentV1.headerLength));

    if (flags & BleFragmentV1.flagEnd == 0) return null;
    final complete = _payload.takeBytes();
    _messageId = null;
    return complete;
  }

  void reset() {
    _messageId = null;
    _payload.clear();
  }
}

/// 手机源采样速率上报（每 ~2s，供桌面诊断页「手机源采样速率」自证链路零损耗）
class CSrcRate extends ClientMsg {
  final int hz;
  CSrcRate(this.hz);
  @override
  Map<String, dynamic> toJson() => {'a': 'src_rate', 'hz': hz};
}

class CCapabilities extends ClientMsg {
  CCapabilities({
    this.protocolVersion = 1,
    this.motionVersion = MotionSampleV1.version,
    this.ds4Motion = false,
    this.gyroStick = false,
    this.udpFastPath = false,
    this.bleFastRecord = false,
    this.gyroscope = false,
    this.accelerometer = false,
    this.touchVersion = TouchSampleV1.version,
    this.ds4Touch = false,
    this.bleTouch = false,
    this.bleMtu,
    this.blePhy,
  });

  final int protocolVersion;
  final int motionVersion;
  final bool ds4Motion;
  final bool gyroStick;
  final bool udpFastPath;
  final bool bleFastRecord;
  final bool gyroscope;
  final bool accelerometer;
  final int touchVersion;
  final bool ds4Touch;
  final bool bleTouch;
  final int? bleMtu;
  final String? blePhy;

  @override
  Map<String, dynamic> toJson() => <String, dynamic>{
    'a': 'caps',
    'v': protocolVersion,
    'motion_v': motionVersion,
    'ds4_motion': ds4Motion,
    'gyro_stick': gyroStick,
    'udp': udpFastPath,
    'ble_fast': bleFastRecord,
    'gyro': gyroscope,
    'accel': accelerometer,
    'touch_v': touchVersion,
    'ds4_touch': ds4Touch,
    'ble_touch': bleTouch,
    if (bleMtu != null) 'ble_mtu': bleMtu,
    if (blePhy != null) 'ble_phy': blePhy,
  };
}

/// 销毁虚拟手柄
class CGamepadDisconnect extends ClientMsg {
  @override
  Map<String, dynamic> toJson() => {'a': 'gd'};
}

/// 主动结束当前控制会话。
class CSessionDisconnect extends ClientMsg {
  @override
  Map<String, dynamic> toJson() => {'a': 'disconnect'};
}


// ============================================================================
// ServerMsg — 从服务端接收的消息
// ====================================================================

/// 所有服务端消息的基类
sealed class ServerMsg {
  static ServerMsg fromJson(Map<String, dynamic> json) {
    switch (json['a']) {
      case 'ctrl_ok':
        return SCtrlOk(
          proot: json['proot'] as bool?,
          transport: json['transport'] as String?,
          nonce: json['nonce'] as String?,
        );
      case 'wait':
        return SWait(reason: json['reason'] as String?);
      case 'approval_req':
        return SApprovalReq(ip: json['ip'] as String? ?? '');
      case 'auth_required':
        return SAuthRequired();
      case 'auth_fail':
        return SAuthFail();
      case 'ime_init':
        return SImeInit(status: json['status'] as String? ?? 'EN');
      case 'vigem':
        return SVigemStatus(installed: json['installed'] as bool? ?? false);
      case 'caps':
        return SCapabilities.fromJson(json);
      default:
        return SUnknown(json['a'] as String? ?? 'unknown');
    }
  }
}

/// 连接成功，开始控制
class SCtrlOk extends ServerMsg {
  final bool? proot;
  final String? transport;
  final String? nonce;
  SCtrlOk({this.proot, this.transport, this.nonce});
}

/// 等待（被拒绝/超时/忙/等待审批）
class SWait extends ServerMsg {
  final String? reason; // "busy" | "kicked" | "rejected" | "timeout" | null
  SWait({this.reason});
}

/// 设备审批请求（有新设备想接管）
class SApprovalReq extends ServerMsg {
  final String ip;
  SApprovalReq({required this.ip});
}

/// 需要 PIN 认证
class SAuthRequired extends ServerMsg {}

/// 认证失败
class SAuthFail extends ServerMsg {}

/// IME 初始状态
class SImeInit extends ServerMsg {
  final String status; // "EN" | "ZH"
  SImeInit({required this.status});
}

/// ViGEmBus 驱动检测结果
class SVigemStatus extends ServerMsg {
  final bool installed;
  SVigemStatus({required this.installed});
}

class SCapabilities extends ServerMsg {
  SCapabilities({
    required this.protocolVersion,
    required this.motionVersion,
    required this.ds4Motion,
    required this.gyroStick,
    required this.udpFastPath,
    required this.bleFastRecord,
    required this.touchVersion,
    required this.ds4Touch,
    required this.bleTouch,
    required this.udpPort,
    required this.udpToken,
  });

  factory SCapabilities.fromJson(Map<String, dynamic> json) => SCapabilities(
    protocolVersion: json['v'] as int? ?? 0,
    motionVersion: json['motion_v'] as int? ?? 0,
    ds4Motion: json['ds4_motion'] as bool? ?? false,
    gyroStick: json['gyro_stick'] as bool? ?? false,
    udpFastPath: json['udp'] as bool? ?? false,
    bleFastRecord: json['ble_fast'] as bool? ?? false,
    touchVersion: json['touch_v'] as int? ?? 0,
    ds4Touch: json['ds4_touch'] as bool? ?? false,
    bleTouch: json['ble_touch'] as bool? ?? false,
    udpPort: json['udp_port'] as int?,
    udpToken: json['udp_token'] as String?,
  );

  final int protocolVersion;
  final int motionVersion;
  final bool ds4Motion;
  final bool gyroStick;
  final bool udpFastPath;
  final bool bleFastRecord;
  final int touchVersion;
  final bool ds4Touch;
  final bool bleTouch;
  final int? udpPort;
  final String? udpToken;
}

/// 未知消息类型
class SUnknown extends ServerMsg {
  final String type;
  SUnknown(this.type);
}
