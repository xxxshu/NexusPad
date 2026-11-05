import Flutter
import CoreMotion
import Network
import UIKit

private struct Ds4TouchPointV1: Equatable {
  let active: Bool
  let trackingId: UInt8
  let x: UInt16
  let y: UInt16

  func encode() -> [UInt8]? {
    guard trackingId <= 0x7f, x <= 1919, y <= 942 else { return nil }
    return [
      (active ? 0 : 0x80) | trackingId,
      UInt8(x & 0xff),
      UInt8(((y & 0x0f) << 4) | ((x >> 8) & 0x0f)),
      UInt8((y >> 4) & 0xff),
    ]
  }

  static func decode(_ bytes: ArraySlice<UInt8>) -> Ds4TouchPointV1? {
    guard bytes.count == 4 else { return nil }
    let values = Array(bytes)
    let point = Ds4TouchPointV1(
      active: values[0] & 0x80 == 0,
      trackingId: values[0] & 0x7f,
      x: UInt16(values[1]) | (UInt16(values[2] & 0x0f) << 8),
      y: UInt16((values[2] >> 4) & 0x0f) | (UInt16(values[3]) << 4)
    )
    return point.encode() == nil ? nil : point
  }
}

private struct TouchSampleV1Wire: Equatable {
  let sequence: UInt32
  let sampleTimeMicros: UInt64
  let slot1: Ds4TouchPointV1
  let slot2: Ds4TouchPointV1
  let touchpadButtonDown: Bool
  let forceRelease: Bool
}

private enum TouchSampleV1Codec {
  static let version: UInt8 = 1
  static let payloadLength = 22
  static let bleRecordLength = 15
  private static let flagSlot1Active: UInt8 = 1 << 0
  private static let flagSlot2Active: UInt8 = 1 << 1
  private static let flagButtonDown: UInt8 = 1 << 2
  private static let flagForceRelease: UInt8 = 1 << 3

  static func encodePayload(_ sample: TouchSampleV1Wire) -> [UInt8]? {
    guard let slot1 = sample.slot1.encode(), let slot2 = sample.slot2.encode() else { return nil }
    var payload = [UInt8](repeating: 0, count: payloadLength)
    payload[0] = version
    payload[1] =
      (sample.slot1.active ? flagSlot1Active : 0) |
      (sample.slot2.active ? flagSlot2Active : 0) |
      (sample.touchpadButtonDown ? flagButtonDown : 0) |
      (sample.forceRelease ? flagForceRelease : 0)
    putUInt32(&payload, at: 2, value: sample.sequence)
    putUInt64(&payload, at: 6, value: sample.sampleTimeMicros)
    payload.replaceSubrange(14..<18, with: slot1)
    payload.replaceSubrange(18..<22, with: slot2)
    return payload
  }

  static func encodeTlv(_ sample: TouchSampleV1Wire) -> [UInt8]? {
    guard let payload = encodePayload(sample) else { return nil }
    return [0x09, 0x00, UInt8(payloadLength)] + payload
  }

  static func encodeBle(_ sample: TouchSampleV1Wire) -> [UInt8]? {
    guard let payload = encodePayload(sample) else { return nil }
    var record = [UInt8](repeating: 0, count: bleRecordLength)
    record[0] = 0x0a
    record[1] = version
    record[2] = payload[1]
    putUInt16(&record, at: 3, value: UInt16(truncatingIfNeeded: sample.sequence))
    putUInt16(
      &record,
      at: 5,
      value: UInt16(truncatingIfNeeded: sample.sampleTimeMicros / 1_000)
    )
    record.replaceSubrange(7..<11, with: payload[14..<18])
    record.replaceSubrange(11..<15, with: payload[18..<22])
    return record
  }

  static func decodePayload(_ payload: [UInt8]) -> TouchSampleV1Wire? {
    guard payload.count == payloadLength, payload[0] == version, payload[1] & 0xf0 == 0,
          let slot1 = Ds4TouchPointV1.decode(payload[14..<18]),
          let slot2 = Ds4TouchPointV1.decode(payload[18..<22]) else { return nil }
    let flags = payload[1]
    guard slot1.active == (flags & flagSlot1Active != 0),
          slot2.active == (flags & flagSlot2Active != 0) else { return nil }
    let forceRelease = flags & flagForceRelease != 0
    return TouchSampleV1Wire(
      sequence: readUInt32(payload, at: 2),
      sampleTimeMicros: readUInt64(payload, at: 6),
      slot1: forceRelease
        ? Ds4TouchPointV1(active: false, trackingId: slot1.trackingId, x: slot1.x, y: slot1.y)
        : slot1,
      slot2: forceRelease
        ? Ds4TouchPointV1(active: false, trackingId: slot2.trackingId, x: slot2.x, y: slot2.y)
        : slot2,
      touchpadButtonDown: !forceRelease && flags & flagButtonDown != 0,
      forceRelease: forceRelease
    )
  }

  final class Decoder {
    private var latestSequence: UInt32?

    func decode(_ payload: [UInt8]) -> TouchSampleV1Wire? {
      guard let sample = TouchSampleV1Codec.decodePayload(payload) else { return nil }
      if let latestSequence {
        let delta = sample.sequence &- latestSequence
        guard delta != 0, delta < 0x80000000 else { return nil }
      }
      latestSequence = sample.sequence
      return sample
    }
  }

  final class BleDecoder {
    private var latestSequenceLow: UInt16?
    private var extendedSequence: UInt32 = 0
    private var latestTimeLow: UInt16?
    private var extendedTimeMillis: UInt64 = 0

    func decode(_ record: [UInt8]) -> TouchSampleV1Wire? {
      guard record.count == bleRecordLength, record[0] == 0x0a, record[1] == version else {
        return nil
      }
      let sequenceLow = readUInt16(record, at: 3)
      let nextSequence: UInt32
      if let latestSequenceLow {
        let delta = sequenceLow &- latestSequenceLow
        guard delta != 0, delta < 0x8000 else { return nil }
        nextSequence = extendedSequence &+ UInt32(delta)
      } else {
        nextSequence = UInt32(sequenceLow)
      }
      let timeLow = readUInt16(record, at: 5)
      let nextTime: UInt64
      if let latestTimeLow {
        let delta = timeLow &- latestTimeLow
        guard delta < 0x8000 else { return nil }
        nextTime = extendedTimeMillis &+ UInt64(delta)
      } else {
        nextTime = UInt64(timeLow)
      }
      var payload = [UInt8](repeating: 0, count: payloadLength)
      payload[0] = version
      payload[1] = record[2]
      putUInt32(&payload, at: 2, value: nextSequence)
      putUInt64(&payload, at: 6, value: nextTime * 1_000)
      payload.replaceSubrange(14..<18, with: record[7..<11])
      payload.replaceSubrange(18..<22, with: record[11..<15])
      guard let sample = TouchSampleV1Codec.decodePayload(payload) else { return nil }
      self.latestSequenceLow = sequenceLow
      self.extendedSequence = nextSequence
      self.latestTimeLow = timeLow
      self.extendedTimeMillis = nextTime
      return sample
    }
  }

  static func validateGoldenVector() -> Bool {
    let sample = TouchSampleV1Wire(
      sequence: 0x01020304,
      sampleTimeMicros: 0x0102030405060708,
      slot1: Ds4TouchPointV1(active: true, trackingId: 0x2a, x: 0x6ab, y: 0x2cd),
      slot2: Ds4TouchPointV1(active: true, trackingId: 0x7f, x: 1919, y: 942),
      touchpadButtonDown: true,
      forceRelease: false
    )
    let standard: [UInt8] = [
      0x09, 0x00, 0x16, 0x01, 0x07, 0x01, 0x02, 0x03, 0x04,
      0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08,
      0x2a, 0xab, 0xd6, 0x2c, 0x7f, 0x7f, 0xe7, 0x3a,
    ]
    let ble: [UInt8] = [
      0x0a, 0x01, 0x07, 0x03, 0x04, 0x72, 0x2e,
      0x2a, 0xab, 0xd6, 0x2c, 0x7f, 0x7f, 0xe7, 0x3a,
    ]
    guard encodeTlv(sample) == standard, encodeBle(sample) == ble,
          decodePayload(Array(standard.dropFirst(3))) == sample else { return false }

    var malformed = Array(standard.dropFirst(3))
    malformed[1] |= 0x10
    guard decodePayload(malformed) == nil else { return false }
    malformed = Array(standard.dropFirst(3))
    malformed[14] |= 0x80
    guard decodePayload(malformed) == nil else { return false }

    let standardDecoder = Decoder()
    var wrap = sample
    wrap = TouchSampleV1Wire(
      sequence: UInt32.max,
      sampleTimeMicros: 1,
      slot1: wrap.slot1,
      slot2: wrap.slot2,
      touchpadButtonDown: false,
      forceRelease: false
    )
    guard let maxPayload = encodePayload(wrap), standardDecoder.decode(maxPayload) != nil,
          standardDecoder.decode(maxPayload) == nil else { return false }
    wrap = TouchSampleV1Wire(
      sequence: 0,
      sampleTimeMicros: 2,
      slot1: wrap.slot1,
      slot2: wrap.slot2,
      touchpadButtonDown: false,
      forceRelease: false
    )
    guard let zeroPayload = encodePayload(wrap), standardDecoder.decode(zeroPayload) != nil,
          standardDecoder.decode(maxPayload) == nil else { return false }

    let bleDecoder = BleDecoder()
    let beforeWrap = TouchSampleV1Wire(
      sequence: 0xffff,
      sampleTimeMicros: 0xffff * 1_000,
      slot1: sample.slot1,
      slot2: sample.slot2,
      touchpadButtonDown: false,
      forceRelease: false
    )
    let afterWrap = TouchSampleV1Wire(
      sequence: 0,
      sampleTimeMicros: 0x10000 * 1_000,
      slot1: sample.slot1,
      slot2: sample.slot2,
      touchpadButtonDown: false,
      forceRelease: false
    )
    let backwardTime = TouchSampleV1Wire(
      sequence: 1,
      sampleTimeMicros: 0xffff * 1_000,
      slot1: sample.slot1,
      slot2: sample.slot2,
      touchpadButtonDown: false,
      forceRelease: false
    )
    guard let beforeRecord = encodeBle(beforeWrap), let afterRecord = encodeBle(afterWrap),
          let backwardTimeRecord = encodeBle(backwardTime),
          bleDecoder.decode(beforeRecord)?.sequence == 0xffff,
          bleDecoder.decode(beforeRecord) == nil,
          bleDecoder.decode(afterRecord)?.sequence == 0x10000,
          bleDecoder.decode(backwardTimeRecord) == nil,
          bleDecoder.decode(beforeRecord) == nil else { return false }
    return true
  }

  private static func putUInt16(_ target: inout [UInt8], at offset: Int, value: UInt16) {
    target[offset] = UInt8((value >> 8) & 0xff)
    target[offset + 1] = UInt8(value & 0xff)
  }

  private static func putUInt32(_ target: inout [UInt8], at offset: Int, value: UInt32) {
    for index in 0..<4 {
      target[offset + index] = UInt8((value >> UInt32((3 - index) * 8)) & 0xff)
    }
  }

  private static func putUInt64(_ target: inout [UInt8], at offset: Int, value: UInt64) {
    for index in 0..<8 {
      target[offset + index] = UInt8((value >> UInt64((7 - index) * 8)) & 0xff)
    }
  }

  private static func readUInt32(_ source: [UInt8], at offset: Int) -> UInt32 {
    var value: UInt32 = 0
    for index in 0..<4 { value = (value << 8) | UInt32(source[offset + index]) }
    return value
  }

  private static func readUInt16(_ source: [UInt8], at offset: Int) -> UInt16 {
    (UInt16(source[offset]) << 8) | UInt16(source[offset + 1])
  }

  private static func readUInt64(_ source: [UInt8], at offset: Int) -> UInt64 {
    var value: UInt64 = 0
    for index in 0..<8 { value = (value << 8) | UInt64(source[offset + index]) }
    return value
  }
}

private final class Ds4TouchGestureState {
  struct Region {
    let rect: CGRect
    let movementTolerance: CGFloat

    func point(_ value: CGPoint) -> (UInt16, UInt16) {
      let x = max(rect.minX, min(rect.maxX, value.x))
      let y = max(rect.minY, min(rect.maxY, value.y))
      let mappedX = UInt16(max(0, min(1919, Int(((x - rect.minX) / rect.width * 1919).rounded()))))
      let mappedY = UInt16(max(0, min(942, Int(((y - rect.minY) / rect.height * 942).rounded()))))
      return (mappedX, mappedY)
    }
  }

  private struct Slot {
    var id: ObjectIdentifier?
    var trackingId: UInt8 = 0
    var x: UInt16 = 0
    var y: UInt16 = 0
  }

  static let wifiKeepaliveMicros: UInt64 = 20_000
  static let bleKeepaliveMicros: UInt64 = 30_000
  private static let tapMaxMicros: UInt64 = 220_000
  private static let longPressMicros: UInt64 = 350_000
  private static let tapPulseMicros: UInt64 = 32_000

  private let emit: (TouchSampleV1Wire) -> Void
  private var slots = [Slot(), Slot()]
  private var region: Region?
  private var keepaliveMicros = wifiKeepaliveMicros
  private var nextTrackingId: UInt8 = 0
  private var sequence: UInt32 = 0
  private var primary: ObjectIdentifier?
  private var primaryDownMicros: UInt64 = 0
  private var primaryDownPoint = CGPoint.zero
  private var tapCandidate = false
  private var longPress = false
  private var buttonDown = false
  private var pulseReleaseMicros: UInt64?
  private var lastEmitMicros: UInt64?

  init(emit: @escaping (TouchSampleV1Wire) -> Void) { self.emit = emit }

  func configure(region: Region?, keepaliveMicros: UInt64) {
    forceRelease(at: lastEmitMicros ?? 0, emitWhenIdle: false)
    self.region = region
    self.keepaliveMicros = keepaliveMicros
  }

  func owns(_ id: ObjectIdentifier) -> Bool { slots.contains { $0.id == id } }

  func down(_ id: ObjectIdentifier, point: CGPoint, at micros: UInt64) -> Bool {
    guard let region, region.rect.contains(point) else { return false }
    if owns(id) { return true }
    guard let index = slots.firstIndex(where: { $0.id == nil }) else { return false }
    let mapped = region.point(point)
    slots[index] = Slot(id: id, trackingId: allocateTrackingId(), x: mapped.0, y: mapped.1)
    if slots.filter({ $0.id != nil }).count == 1 {
      primary = id
      primaryDownMicros = micros
      primaryDownPoint = point
      tapCandidate = true
      longPress = false
    } else {
      tapCandidate = false
    }
    emitSnapshot(at: micros)
    return true
  }

  func move(_ id: ObjectIdentifier, point: CGPoint, at micros: UInt64) {
    guard let index = slots.firstIndex(where: { $0.id == id }), let region else { return }
    let mapped = region.point(point)
    let changed = slots[index].x != mapped.0 || slots[index].y != mapped.1
    slots[index].x = mapped.0
    slots[index].y = mapped.1
    if id == primary, tapCandidate,
       hypot(point.x - primaryDownPoint.x, point.y - primaryDownPoint.y) > region.movementTolerance {
      tapCandidate = false
    }
    updateTimers(at: micros)
    if changed { emitSnapshot(at: micros) }
  }

  func up(_ id: ObjectIdentifier, point: CGPoint, at micros: UInt64) {
    guard let index = slots.firstIndex(where: { $0.id == id }) else { return }
    move(id, point: point, at: micros)
    let wasPrimary = id == primary
    let tap = wasPrimary && tapCandidate && !longPress && micros &- primaryDownMicros <= Self.tapMaxMicros
    slots[index].id = nil
    if wasPrimary {
      primary = nil
      tapCandidate = false
      if longPress { longPress = false; buttonDown = false }
    }
    emitSnapshot(at: micros)
    if tap {
      buttonDown = true
      pulseReleaseMicros = micros &+ Self.tapPulseMicros
      emitSnapshot(at: micros)
    }
  }

  func tick(at micros: UInt64) {
    let previousButton = buttonDown
    updateTimers(at: micros)
    if buttonDown != previousButton { emitSnapshot(at: micros); return }
    if (slots.contains { $0.id != nil } || buttonDown),
       lastEmitMicros.map({ micros &- $0 >= keepaliveMicros }) ?? true {
      emitSnapshot(at: micros)
    }
  }

  func forceRelease(at micros: UInt64, emitWhenIdle: Bool = true) {
    let hadState = slots.contains { $0.id != nil } || buttonDown
    for index in slots.indices { slots[index].id = nil }
    primary = nil
    tapCandidate = false
    longPress = false
    buttonDown = false
    pulseReleaseMicros = nil
    if hadState || emitWhenIdle { emitSnapshot(at: micros, forceRelease: true) }
  }

  private func updateTimers(at micros: UInt64) {
    if tapCandidate, !longPress, primary != nil,
       micros &- primaryDownMicros >= Self.longPressMicros {
      tapCandidate = false
      longPress = true
      buttonDown = true
    }
    if let release = pulseReleaseMicros, micros >= release {
      pulseReleaseMicros = nil
      buttonDown = false
    }
  }

  private func emitSnapshot(at micros: UInt64, forceRelease: Bool = false) {
    emit(TouchSampleV1Wire(
      sequence: sequence,
      sampleTimeMicros: micros,
      slot1: wire(slots[0]),
      slot2: wire(slots[1]),
      touchpadButtonDown: buttonDown,
      forceRelease: forceRelease
    ))
    sequence &+= 1
    lastEmitMicros = micros
  }

  private func wire(_ slot: Slot) -> Ds4TouchPointV1 {
    Ds4TouchPointV1(active: slot.id != nil, trackingId: slot.trackingId, x: slot.x, y: slot.y)
  }

  private func allocateTrackingId() -> UInt8 {
    for _ in 0..<128 {
      let candidate = nextTrackingId
      nextTrackingId = (nextTrackingId &+ 1) & 0x7f
      if !slots.contains(where: { $0.id != nil && $0.trackingId == candidate }) { return candidate }
    }
    preconditionFailure("two DS4 touch slots cannot exhaust tracking ids")
  }
}

private enum MotionSampleV1Codec {
  static let payloadLength = 28

  static func encodeGoldenVector() -> [UInt8] {
    encode(
      sequence: 0x01020304,
      timestampMicros: 0x0102030405060708,
      gyro: MotionVector3(x: 1, y: -0.5, z: 0.25),
      acceleration: MotionVector3(x: 9.8125, y: -4, z: 0.5),
      calibration: 2,
      precision: 1
    )
  }

  static func encode(
    sequence: UInt32,
    timestampMicros: UInt64,
    gyro: MotionVector3,
    acceleration: MotionVector3?,
    calibration: UInt8,
    precision: UInt8 = 0
  ) -> [UInt8] {
    var frame = [UInt8](repeating: 0, count: 31)
    frame[0] = 0x06
    putUInt16(&frame, at: 1, value: UInt16(payloadLength))
    frame[3] = 0x01
    frame[4] = acceleration == nil ? 0x01 : 0x03
    putUInt32(&frame, at: 5, value: sequence)
    putUInt64(&frame, at: 9, value: timestampMicros)
    putInt16(&frame, at: 17, value: fixed16(gyro.x, scale: 4096))
    putInt16(&frame, at: 19, value: fixed16(gyro.y, scale: 4096))
    putInt16(&frame, at: 21, value: fixed16(gyro.z, scale: 4096))
    putInt16(&frame, at: 23, value: fixed16(acceleration?.x ?? 0, scale: 256))
    putInt16(&frame, at: 25, value: fixed16(acceleration?.y ?? 0, scale: 256))
    putInt16(&frame, at: 27, value: fixed16(acceleration?.z ?? 0, scale: 256))
    frame[29] = calibration
    frame[30] = precision
    return frame
  }

  static func validateGoldenVector() -> Bool {
    encodeGoldenVector() == [
      0x06, 0x00, 0x1c, 0x01, 0x03, 0x01, 0x02, 0x03, 0x04,
      0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08,
      0x10, 0x00, 0xf8, 0x00, 0x04, 0x00,
      0x09, 0xd0, 0xfc, 0x00, 0x00, 0x80, 0x02, 0x01,
    ]
  }

  private static func putUInt16(_ target: inout [UInt8], at offset: Int, value: UInt16) {
    target[offset] = UInt8((value >> 8) & 0xff)
    target[offset + 1] = UInt8(value & 0xff)
  }

  private static func fixed16(_ value: Float, scale: Float) -> Int16 {
    let scaled = Int((value * scale).rounded())
    return Int16(max(Int(Int16.min), min(Int(Int16.max), scaled)))
  }

  private static func putInt16(_ target: inout [UInt8], at offset: Int, value: Int16) {
    putUInt16(&target, at: offset, value: UInt16(bitPattern: value))
  }

  private static func putUInt32(_ target: inout [UInt8], at offset: Int, value: UInt32) {
    for index in 0..<4 {
      target[offset + index] = UInt8((value >> UInt32((3 - index) * 8)) & 0xff)
    }
  }

  private static func putUInt64(_ target: inout [UInt8], at offset: Int, value: UInt64) {
    for index in 0..<8 {
      target[offset + index] = UInt8((value >> UInt64((7 - index) * 8)) & 0xff)
    }
  }
}

private final class WifiUdpFastPath {
  private static let headerSize = 32
  private static let period = DispatchTimeInterval.milliseconds(4)

  private let queue = DispatchQueue(label: "com.nexuspad.wifi-fast-tx", qos: .userInteractive)
  private let lock = NSLock()
  private var connection: NWConnection?
  private var timer: DispatchSourceTimer?
  private var token = Data(repeating: 0, count: 16)
  private var latestGamepad: Data?
  private var latestMotion: Data?
  private var latestTouch: Data?
  private var sequence: UInt32 = 0
  private var generation: UInt64 = 0
  private var ready = false
  private var sendPending = false

  func configure(host: String, port: Int, tokenHex: String) -> Bool {
    guard !host.isEmpty,
          port > 0, port <= Int(UInt16.max),
          let endpointPort = NWEndpoint.Port(rawValue: UInt16(port)),
          let decodedToken = Self.decodeToken(tokenHex) else { return false }

    stop()

    let nextConnection = NWConnection(
      host: NWEndpoint.Host(host),
      port: endpointPort,
      using: .udp
    )
    let nextTimer = DispatchSource.makeTimerSource(queue: queue)

    lock.lock()
    generation &+= 1
    let currentGeneration = generation
    connection = nextConnection
    timer = nextTimer
    token = decodedToken
    latestGamepad = nil
    latestMotion = nil
    latestTouch = nil
    sequence = 0
    ready = false
    sendPending = false
    lock.unlock()

    nextConnection.stateUpdateHandler = { [weak self] state in
      self?.updateConnectionState(state, generation: currentGeneration)
    }
    nextTimer.schedule(deadline: .now(), repeating: Self.period, leeway: .milliseconds(1))
    nextTimer.setEventHandler { [weak self] in
      self?.sendLatest(generation: currentGeneration)
    }
    nextConnection.start(queue: queue)
    nextTimer.resume()
    return true
  }

  func publishGamepad(_ frame: Data) -> Bool {
    guard frame.count == 16, frame.first == 0x03 else { return false }
    lock.lock()
    defer { lock.unlock() }
    guard ready, connection != nil else { return false }
    latestGamepad = frame
    if frame[15] != 0x01 { latestMotion = nil }
    return true
  }

  func publishMotion(_ frame: Data) -> Bool {
    guard frame.count == 31, frame.first == 0x06 else { return false }
    lock.lock()
    defer { lock.unlock() }
    guard ready, connection != nil, latestGamepad != nil else { return false }
    latestMotion = frame
    return true
  }

  func publishTouch(_ frame: Data) -> Bool {
    guard frame.count == 25, frame.first == 0x09 else { return false }
    lock.lock()
    defer { lock.unlock() }
    guard ready, connection != nil, latestGamepad != nil else { return false }
    latestTouch = frame
    return true
  }

  func stop() {
    lock.lock()
    generation &+= 1
    let oldConnection = connection
    let oldTimer = timer
    connection = nil
    timer = nil
    latestGamepad = nil
    latestMotion = nil
    latestTouch = nil
    ready = false
    sendPending = false
    lock.unlock()
    oldTimer?.cancel()
    oldConnection?.cancel()
  }

  static func validateGoldenVector() -> Bool {
    let token = Data([
      0x00, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77,
      0x88, 0x99, 0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff,
    ])
    let packet = encodePacket(
      token: token,
      sequence: 0x01020304,
      sampleTimeMicros: 0x0102030405060708,
      gamepad: Data([0x03, 0x00, 0x01, 0x7f]),
      motion: Data([0x06, 0x00, 0x01, 0x55]),
      touch: Data([0x09, 0x00, 0x01, 0x33])
    )
    return Array(packet) == [
      0x4e, 0x50, 0x01, 0x07,
      0x00, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77,
      0x88, 0x99, 0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff,
      0x01, 0x02, 0x03, 0x04,
      0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08,
      0x03, 0x00, 0x01, 0x7f, 0x06, 0x00, 0x01, 0x55, 0x09, 0x00, 0x01, 0x33,
    ]
  }

  private func updateConnectionState(_ state: NWConnection.State, generation: UInt64) {
    lock.lock()
    guard self.generation == generation else {
      lock.unlock()
      return
    }
    switch state {
    case .ready:
      ready = true
    case .failed, .cancelled:
      ready = false
      latestGamepad = nil
      latestMotion = nil
      latestTouch = nil
    default:
      break
    }
    lock.unlock()
  }

  private func sendLatest(generation: UInt64) {
    lock.lock()
    guard self.generation == generation,
          ready,
          !sendPending,
          let connection,
          let gamepad = latestGamepad else {
      lock.unlock()
      return
    }
    let motion = latestMotion
    let touch = latestTouch
    let packetSequence = sequence
    sequence &+= 1
    let packetToken = token
    sendPending = true
    lock.unlock()

    let packet = Self.encodePacket(
      token: packetToken,
      sequence: packetSequence,
      sampleTimeMicros: touch.map(Self.touchTimestampMicros)
        ?? motion.map(Self.motionTimestampMicros)
        ?? DispatchTime.now().uptimeNanoseconds / 1_000,
      gamepad: gamepad,
      motion: motion,
      touch: touch
    )
    connection.send(content: packet, completion: .contentProcessed { [weak self] error in
      self?.completeSend(error: error, generation: generation)
    })
  }

  private func completeSend(error: NWError?, generation: UInt64) {
    lock.lock()
    guard self.generation == generation else {
      lock.unlock()
      return
    }
    sendPending = false
    if error != nil {
      ready = false
      latestGamepad = nil
      latestMotion = nil
      latestTouch = nil
    }
    lock.unlock()
  }

  private static func encodePacket(
    token: Data,
    sequence: UInt32,
    sampleTimeMicros: UInt64,
    gamepad: Data,
    motion: Data?,
    touch: Data?
  ) -> Data {
    var packet = Data(capacity: headerSize + gamepad.count + (motion?.count ?? 0) + (touch?.count ?? 0))
    let flags: UInt8 = 0x01 | (motion == nil ? 0 : 0x02) | (touch == nil ? 0 : 0x04)
    packet.append(contentsOf: [0x4e, 0x50, 0x01, flags])
    packet.append(token)
    appendUInt32(sequence, to: &packet)
    appendUInt64(sampleTimeMicros, to: &packet)
    packet.append(gamepad)
    if let motion { packet.append(motion) }
    if let touch { packet.append(touch) }
    return packet
  }

  private static func motionTimestampMicros(_ frame: Data) -> UInt64 {
    frame[9...16].reduce(0) { ($0 << 8) | UInt64($1) }
  }

  private static func touchTimestampMicros(_ frame: Data) -> UInt64 {
    frame[9...16].reduce(0) { ($0 << 8) | UInt64($1) }
  }

  private static func decodeToken(_ value: String) -> Data? {
    guard value.count == 32 else { return nil }
    var bytes = [UInt8]()
    bytes.reserveCapacity(16)
    var index = value.startIndex
    for _ in 0..<16 {
      let next = value.index(index, offsetBy: 2)
      guard let byte = UInt8(value[index..<next], radix: 16) else { return nil }
      bytes.append(byte)
      index = next
    }
    return Data(bytes)
  }

  private static func appendUInt32(_ value: UInt32, to data: inout Data) {
    for index in (0..<4).reversed() {
      data.append(UInt8((value >> UInt32(index * 8)) & 0xff))
    }
  }

  private static func appendUInt64(_ value: UInt64, to data: inout Data) {
    for index in (0..<8).reversed() {
      data.append(UInt8((value >> UInt64(index * 8)) & 0xff))
    }
  }
}

private struct MotionVector3 {
  var x: Float
  var y: Float
  var z: Float

  var magnitude: Float { sqrt(x * x + y * y + z * z) }

  static func + (lhs: MotionVector3, rhs: MotionVector3) -> MotionVector3 {
    MotionVector3(x: lhs.x + rhs.x, y: lhs.y + rhs.y, z: lhs.z + rhs.z)
  }

  static func - (lhs: MotionVector3, rhs: MotionVector3) -> MotionVector3 {
    MotionVector3(x: lhs.x - rhs.x, y: lhs.y - rhs.y, z: lhs.z - rhs.z)
  }

  static func * (lhs: MotionVector3, rhs: Float) -> MotionVector3 {
    MotionVector3(x: lhs.x * rhs, y: lhs.y * rhs, z: lhs.z * rhs)
  }
}

private struct StickVector: Equatable {
  var x: Float
  var y: Float

  var magnitude: Float { sqrt(x * x + y * y) }
}

private struct GyroStickSettings {
  var sensitivityX: Float = 1
  var sensitivityY: Float = 1
  var invertX = false
  var invertY = false
  var deadzone: Float = 0.025
  var stickAntiDeadzone: Float = 0
  var responseExponent: Float = 1
}

private enum GyroStickMapper {
  static func map(
    horizontal: Float,
    vertical: Float,
    settings: GyroStickSettings
  ) -> StickVector {
    let raw = StickVector(
      x: horizontal * max(0, settings.sensitivityX) * (settings.invertX ? -1 : 1),
      y: vertical * max(0, settings.sensitivityY) * (settings.invertY ? -1 : 1)
    )
    let deadzone = max(0, min(0.99, settings.deadzone))
    guard raw.magnitude > deadzone else { return StickVector(x: 0, y: 0) }
    let normalized = max(0, min(1, (raw.magnitude - deadzone) / (1 - deadzone)))
    let curved = Float(pow(Double(normalized), Double(max(0.25, min(4, settings.responseExponent)))))
    let anti = max(0, min(0.95, settings.stickAntiDeadzone))
    let outputMagnitude = anti + (1 - anti) * curved
    return StickVector(
      x: raw.x * outputMagnitude / raw.magnitude,
      y: raw.y * outputMagnitude / raw.magnitude
    )
  }

  static func fuse(manual: StickVector, gyro: StickVector) -> StickVector {
    if gyro.x == 0, gyro.y == 0 { return manual }
    return radialClamp(StickVector(x: manual.x + gyro.x, y: manual.y + gyro.y))
  }

  static func radialClamp(_ value: StickVector) -> StickVector {
    guard value.magnitude > 1 else { return value }
    return StickVector(x: value.x / value.magnitude, y: value.y / value.magnitude)
  }

  static func validate() -> Bool {
    let manual = StickVector(x: 0.37, y: -0.82)
    guard fuse(manual: manual, gyro: StickVector(x: 0, y: 0)) == manual else { return false }
    let saturated = fuse(
      manual: StickVector(x: 0.8, y: 0),
      gyro: StickVector(x: 0.8, y: 0.8)
    )
    return abs(saturated.magnitude - 1) < 0.0001 &&
      abs(saturated.x / saturated.y - 2) < 0.0001
  }
}

private final class GyroSignalProcessor {
  private let calibrationSampleCount = 48
  private var calibrationWindow: [MotionVector3] = []
  private var smoothed = MotionVector3(x: 0, y: 0, z: 0)
  private var hasOutput = false
  private(set) var bias = MotionVector3(x: 0, y: 0, z: 0)
  private(set) var calibrated = false

  func reset() {
    calibrationWindow.removeAll(keepingCapacity: true)
    smoothed = MotionVector3(x: 0, y: 0, z: 0)
    hasOutput = false
    bias = MotionVector3(x: 0, y: 0, z: 0)
    calibrated = false
  }

  func process(_ input: MotionVector3) -> MotionVector3 {
    let raw = clamp(input, maximum: 20)
    observe(raw)
    let corrected = raw - bias
    let alpha = 0.35 + min(1, corrected.magnitude / 3) * 0.55
    if hasOutput {
      smoothed = smoothed * (1 - alpha) + corrected * alpha
    } else {
      smoothed = corrected
      hasOutput = true
    }
    return smoothed
  }

  private func observe(_ value: MotionVector3) {
    calibrationWindow.append(value)
    guard calibrationWindow.count >= calibrationSampleCount else { return }
    let scale = 1 / Float(calibrationWindow.count)
    let mean = calibrationWindow.reduce(MotionVector3(x: 0, y: 0, z: 0), +) * scale
    let variance = calibrationWindow.reduce(MotionVector3(x: 0, y: 0, z: 0)) { result, value in
      let delta = value - mean
      return result + MotionVector3(
        x: delta.x * delta.x,
        y: delta.y * delta.y,
        z: delta.z * delta.z
      )
    } * scale
    if mean.magnitude <= 0.15,
       variance.x <= 0.0004,
       variance.y <= 0.0004,
       variance.z <= 0.0004 {
      bias = calibrated ? bias * 0.98 + mean * 0.02 : mean
      calibrated = true
    }
    calibrationWindow.removeAll(keepingCapacity: true)
  }

  private func clamp(_ value: MotionVector3, maximum: Float) -> MotionVector3 {
    guard value.magnitude > maximum else { return value }
    return value * (maximum / value.magnitude)
  }

  static func validate() -> Bool {
    let processor = GyroSignalProcessor()
    let expectedBias = MotionVector3(x: 0.02, y: -0.01, z: 0.005)
    var output = expectedBias
    for _ in 0..<72 { output = processor.process(expectedBias) }
    guard processor.calibrated, output.magnitude < 0.001 else { return false }

    let moving = GyroSignalProcessor()
    for index in 0..<96 {
      _ = moving.process(MotionVector3(x: index.isMultiple(of: 2) ? 1 : -1, y: 0, z: 0))
    }
    return !moving.calibrated
  }
}

private struct NativePadState: Equatable {
  var lx: Float = 0
  var ly: Float = 0
  var rx: Float = 0
  var ry: Float = 0
  var lt: Float = 0
  var rt: Float = 0
  var buttons: UInt16 = 0
}

private struct NativeStickRegion {
  let id: String
  let center: CGPoint
  let maxRadius: CGFloat
  let activationRadius: CGFloat

  func contains(_ point: CGPoint) -> Bool {
    let dx = point.x - center.x
    let dy = point.y - center.y
    return dx * dx + dy * dy <= activationRadius * activationRadius
  }

  func axes(at point: CGPoint) -> (Float, Float) {
    guard maxRadius > 0 else { return (0, 0) }
    var dx = point.x - center.x
    var dy = point.y - center.y
    let distance = sqrt(dx * dx + dy * dy)
    if distance > maxRadius, distance > 0 {
      dx = dx / distance * maxRadius
      dy = dy / distance * maxRadius
    }
    return (
      Float(max(-1, min(1, dx / maxRadius))),
      Float(max(-1, min(1, dy / maxRadius)))
    )
  }
}

private struct NativeTriggerRegion {
  let id: String
  let rect: CGRect

  func value(at point: CGPoint, linear: Bool) -> Float {
    guard linear, rect.width > 0 else { return 1 }
    let fraction = id == "lt"
      ? (point.x - rect.minX) / rect.width
      : (rect.maxX - point.x) / rect.width
    return Float(max(0, min(1, fraction)))
  }
}

private struct NativeButtonRegion {
  let bit: Int
  let rect: CGRect
}

private struct NativeGamepadConfig {
  var linearTriggers = false
  var gyroMode = "off"
  var gyroStickSettings = GyroStickSettings()
  var sticks: [String: NativeStickRegion] = [:]
  var triggers: [NativeTriggerRegion] = []
  var buttons: [NativeButtonRegion] = []
  var dpads: [CGRect] = []
  var touch: Ds4TouchGestureState.Region?

  var hasControls: Bool {
    !sticks.isEmpty || !triggers.isEmpty || !buttons.isEmpty || !dpads.isEmpty || touch != nil
  }
}

private final class NativeTouchRecognizer: UIGestureRecognizer {
  weak var input: NativeGamepadInputPlugin?
  private var activeTouches: Set<ObjectIdentifier> = []

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
    for touch in touches {
      activeTouches.insert(ObjectIdentifier(touch))
      input?.touchBegan(touch)
    }
    state = state == .possible ? .began : .changed
  }

  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
    for touch in touches {
      let samples = event.coalescedTouches(for: touch) ?? [touch]
      input?.touchMoved(touch, samples: samples)
    }
    state = .changed
  }

  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
    for touch in touches {
      input?.touchEnded(touch)
      activeTouches.remove(ObjectIdentifier(touch))
    }
    state = activeTouches.isEmpty ? .ended : .changed
  }

  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
    for touch in touches {
      activeTouches.remove(ObjectIdentifier(touch))
    }
    input?.touchesCancelled()
    state = activeTouches.isEmpty ? .cancelled : .changed
  }

  override func reset() {
    super.reset()
    activeTouches.removeAll()
  }

  override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool {
    false
  }

  override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool {
    false
  }
}

final class NativeGamepadInputPlugin: NSObject, FlutterPlugin {
  private let channel: FlutterMethodChannel
  private let hostViewProvider: () -> UIView?
  private weak var hostView: UIView?
  private var recognizer: NativeTouchRecognizer?
  private var config = NativeGamepadConfig()
  private var enabled = false
  private var transport = "wifi"
  private var points: [ObjectIdentifier: CGPoint] = [:]
  private var leftOwner: ObjectIdentifier?
  private var rightOwner: ObjectIdentifier?
  private var leftTriggerOwner: ObjectIdentifier?
  private var rightTriggerOwner: ObjectIdentifier?
  private var lastState: NativePadState?
  private var manualState = NativePadState()
  private var latestGyroStick = StickVector(x: 0, y: 0)
  private let wifiUdpFastPath = WifiUdpFastPath()
  private let gyroProcessor = GyroSignalProcessor()
  private let motionManager = CMMotionManager()
  private let motionQueue: OperationQueue = {
    let queue = OperationQueue()
    queue.name = "NPMotionSampler"
    queue.maxConcurrentOperationCount = 1
    queue.qualityOfService = .userInteractive
    return queue
  }()
  private let pendingMotionLock = NSLock()
  private var pendingMotion: (UInt32, UInt64, MotionVector3, MotionVector3?)?
  private var motionDrainScheduled = false
  private var latestAcceleration: MotionVector3?
  private var motionSequence: UInt32 = 0
  private var motionOrientation: UIInterfaceOrientation = .landscapeRight
  private var motionRunning = false
  private lazy var touchGesture = Ds4TouchGestureState { [weak self] sample in
    self?.publishTouch(sample)
  }
  private var touchTimer: Timer?

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "com.nexuspad.gamepad/native",
      binaryMessenger: registrar.messenger()
    )
    let instance = NativeGamepadInputPlugin(
      channel: channel,
      hostViewProvider: { registrar.viewController()?.view }
    )
    registrar.addMethodCallDelegate(instance, channel: channel)
    DispatchQueue.main.async {
      instance.attach(to: registrar.viewController()?.view)
    }
  }

  private init(
    channel: FlutterMethodChannel,
    hostViewProvider: @escaping () -> UIView?
  ) {
    self.channel = channel
    self.hostViewProvider = hostViewProvider
    super.init()
    assert(TouchSampleV1Codec.validateGoldenVector())
    assert(MotionSampleV1Codec.validateGoldenVector())
    assert(WifiUdpFastPath.validateGoldenVector())
    assert(GyroStickMapper.validate())
    assert(GyroSignalProcessor.validate())
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(applicationDidEnterBackground),
      name: UIApplication.didEnterBackgroundNotification,
      object: nil
    )
  }

  deinit {
    touchTimer?.invalidate()
    stopMotionUpdates()
    wifiUdpFastPath.stop()
    NotificationCenter.default.removeObserver(self)
  }

  @objc private func applicationDidEnterBackground() {
    guard enabled else { return }
    stopMotionUpdates()
    wifiUdpFastPath.stop()
    latestGyroStick = StickVector(x: 0, y: 0)
    publish(NativePadState(), force: true)
    setEnabled(false)
    channel.invokeMethod("gamepadClosed", arguments: nil)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "configureSharedGamepad":
      guard let args = call.arguments as? [String: Any],
            let next = parseConfig(args) else {
        result(false)
        return
      }
      config = next
      transport = validatedTransport(args["transport"])
      touchGesture.configure(
        region: next.touch,
        keepaliveMicros: transport == "ble"
          ? Ds4TouchGestureState.bleKeepaliveMicros
          : Ds4TouchGestureState.wifiKeepaliveMicros
      )
      if transport != "wifi" { wifiUdpFastPath.stop() }
      resetState()
      attach(to: hostView ?? hostViewProvider())
      result(true)

    case "setSharedGamepadEnabled":
      let args = call.arguments as? [String: Any]
      transport = validatedTransport(args?["transport"])
      if transport != "wifi" { wifiUdpFastPath.stop() }
      setEnabled(args?["enabled"] as? Bool ?? false)
      result(true)

    case "configureWifiUdp":
      guard let args = call.arguments as? [String: Any],
            let host = args["host"] as? String,
            let port = (args["port"] as? NSNumber)?.intValue,
            let token = args["token"] as? String else {
        result(false)
        return
      }
      result(wifiUdpFastPath.configure(host: host, port: port, tokenHex: token))

    case "stopWifiUdp":
      wifiUdpFastPath.stop()
      result(nil)

    case "stopSharedGamepad":
      stopMotionUpdates()
      wifiUdpFastPath.stop()
      latestGyroStick = StickVector(x: 0, y: 0)
      publish(NativePadState(), force: true)
      setEnabled(false)
      result(nil)

    case "setGameRumbleEnabled", "gameRumble", "stopGameRumble":
      result(nil)

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func attach(to view: UIView?) {
    guard let view else { return }
    hostView = view
    if recognizer?.view === view { return }
    if let recognizer, let oldView = recognizer.view {
      oldView.removeGestureRecognizer(recognizer)
    }
    let recognizer = NativeTouchRecognizer(target: nil, action: nil)
    recognizer.input = self
    recognizer.cancelsTouchesInView = false
    recognizer.delaysTouchesBegan = false
    recognizer.delaysTouchesEnded = false
    view.addGestureRecognizer(recognizer)
    self.recognizer = recognizer
  }

  private func setEnabled(_ value: Bool) {
    attach(to: hostView ?? hostViewProvider())
    if enabled, !value {
      touchGesture.forceRelease(at: nowMicros(), emitWhenIdle: false)
    }
    enabled = value && config.hasControls
    resetState()
    updateTouchTimer()
    if enabled, config.gyroMode != "off" {
      startMotionUpdates()
    } else {
      stopMotionUpdates()
    }
  }

  private func updateTouchTimer() {
    touchTimer?.invalidate()
    touchTimer = nil
    guard enabled, config.touch != nil else { return }
    touchTimer = Timer.scheduledTimer(withTimeInterval: 0.008, repeats: true) { [weak self] _ in
      guard let self, self.enabled else { return }
      self.touchGesture.tick(at: self.nowMicros())
    }
  }

  private func startMotionUpdates() {
    stopMotionUpdates()
    guard motionManager.isGyroAvailable else { return }
    motionOrientation = hostView?.window?.windowScene?.interfaceOrientation ?? .landscapeRight
    motionSequence = 0
    latestAcceleration = nil
    motionRunning = true
    motionManager.gyroUpdateInterval = 0.001
    motionManager.accelerometerUpdateInterval = 0.001
    if motionManager.isAccelerometerAvailable {
      motionManager.startAccelerometerUpdates(to: motionQueue) { [weak self] data, _ in
        guard let self, self.motionRunning, let acceleration = data?.acceleration else { return }
        self.latestAcceleration = self.screenVector(
          x: Float(acceleration.x) * 9.80665,
          y: Float(acceleration.y) * 9.80665,
          z: Float(acceleration.z) * 9.80665
        )
      }
    }
    motionManager.startGyroUpdates(to: motionQueue) { [weak self] data, _ in
      guard let self, self.motionRunning, let data else { return }
      self.motionSequence &+= 1
      let rotation = data.rotationRate
      let gyro = self.screenVector(
        x: Float(rotation.x),
        y: Float(rotation.y),
        z: Float(rotation.z)
      )
      self.enqueueMotion(
        sequence: self.motionSequence,
        timestampMicros: UInt64(max(0, data.timestamp) * 1_000_000),
        gyro: gyro,
        acceleration: self.latestAcceleration
      )
    }
  }

  private func stopMotionUpdates() {
    motionRunning = false
    motionManager.stopGyroUpdates()
    motionManager.stopAccelerometerUpdates()
    pendingMotionLock.lock()
    pendingMotion = nil
    motionDrainScheduled = false
    pendingMotionLock.unlock()
    latestAcceleration = nil
  }

  private func enqueueMotion(
    sequence: UInt32,
    timestampMicros: UInt64,
    gyro: MotionVector3,
    acceleration: MotionVector3?
  ) {
    pendingMotionLock.lock()
    pendingMotion = (sequence, timestampMicros, gyro, acceleration)
    let shouldSchedule = !motionDrainScheduled
    if shouldSchedule { motionDrainScheduled = true }
    pendingMotionLock.unlock()
    if shouldSchedule {
      DispatchQueue.main.async { [weak self] in self?.drainLatestMotion() }
    }
  }

  private func drainLatestMotion() {
    pendingMotionLock.lock()
    let sample = pendingMotion
    pendingMotion = nil
    pendingMotionLock.unlock()

    if let sample, enabled, config.gyroMode != "off" {
      let processed = gyroProcessor.process(sample.2)
      if config.gyroMode == "right_stick" {
        latestGyroStick = GyroStickMapper.map(
          horizontal: processed.y,
          vertical: processed.x,
          settings: config.gyroStickSettings
        )
        publishCurrent(force: false)
      } else if config.gyroMode == "ds4_motion" {
        let frame = Data(MotionSampleV1Codec.encode(
          sequence: sample.0,
          timestampMicros: sample.1,
          gyro: processed,
          acceleration: sample.3,
          calibration: gyroProcessor.calibrated ? 2 : 1
        ))
        if transport != "wifi" || !wifiUdpFastPath.publishMotion(frame) {
          channel.invokeMethod("motionFrame", arguments: FlutterStandardTypedData(bytes: frame))
        }
      }
    }

    pendingMotionLock.lock()
    let hasPending = pendingMotion != nil
    if !hasPending { motionDrainScheduled = false }
    pendingMotionLock.unlock()
    if hasPending {
      DispatchQueue.main.async { [weak self] in self?.drainLatestMotion() }
    }
  }

  private func screenVector(x: Float, y: Float, z: Float) -> MotionVector3 {
    switch motionOrientation {
    case .landscapeRight:
      return MotionVector3(x: y, y: -x, z: z)
    case .landscapeLeft:
      return MotionVector3(x: -y, y: x, z: z)
    case .portraitUpsideDown:
      return MotionVector3(x: -x, y: -y, z: z)
    default:
      return MotionVector3(x: x, y: y, z: z)
    }
  }

  fileprivate func touchBegan(_ touch: UITouch) {
    guard enabled, let view = hostView else { return }
    let id = ObjectIdentifier(touch)
    let point = touch.location(in: view)
    if touchGesture.down(id, point: point, at: touchMicros(touch)) { return }
    points[id] = point
    acquire(id, at: point)
    recomputeAndPublish(force: true)
  }

  fileprivate func touchMoved(_ touch: UITouch, samples: [UITouch]) {
    guard enabled, let view = hostView else { return }
    let id = ObjectIdentifier(touch)
    if touchGesture.owns(id) {
      for sample in samples {
        touchGesture.move(id, point: sample.location(in: view), at: touchMicros(sample))
      }
      return
    }
    for sample in samples {
      let point = sample.location(in: view)
      points[id] = point
      acquire(id, at: point)
      recomputeAndPublish(force: false)
    }
  }

  fileprivate func touchEnded(_ touch: UITouch) {
    guard enabled else { return }
    let id = ObjectIdentifier(touch)
    if touchGesture.owns(id), let view = hostView {
      touchGesture.up(id, point: touch.location(in: view), at: touchMicros(touch))
      return
    }
    points.removeValue(forKey: id)
    release(id)
    recomputeAndPublish(force: true)
  }

  fileprivate func touchesCancelled() {
    guard enabled else { return }
    touchGesture.forceRelease(at: nowMicros(), emitWhenIdle: false)
    resetState()
    recomputeAndPublish(force: true)
  }

  private func publishTouch(_ sample: TouchSampleV1Wire) {
    guard let bytes = TouchSampleV1Codec.encodeTlv(sample) else { return }
    let frame = Data(bytes)
    if transport != "wifi" || !wifiUdpFastPath.publishTouch(frame) {
      channel.invokeMethod("touchFrame", arguments: FlutterStandardTypedData(bytes: frame))
    }
  }

  private func touchMicros(_ touch: UITouch) -> UInt64 {
    UInt64(max(0, touch.timestamp) * 1_000_000)
  }

  private func nowMicros() -> UInt64 {
    DispatchTime.now().uptimeNanoseconds / 1_000
  }

  private func acquire(_ id: ObjectIdentifier, at point: CGPoint) {
    if config.linearTriggers {
      if leftTriggerOwner == nil,
         config.triggers.first(where: { $0.id == "lt" })?.rect.contains(point) == true {
        leftTriggerOwner = id
        return
      }
      if rightTriggerOwner == nil,
         config.triggers.first(where: { $0.id == "rt" })?.rect.contains(point) == true {
        rightTriggerOwner = id
        return
      }
    }
    if leftOwner == nil, config.sticks["left"]?.contains(point) == true {
      leftOwner = id
      return
    }
    if rightOwner == nil, config.sticks["right"]?.contains(point) == true {
      rightOwner = id
    }
  }

  private func release(_ id: ObjectIdentifier) {
    if leftOwner == id { leftOwner = nil }
    if rightOwner == id { rightOwner = nil }
    if leftTriggerOwner == id { leftTriggerOwner = nil }
    if rightTriggerOwner == id { rightTriggerOwner = nil }
  }

  private func recomputeAndPublish(force: Bool) {
    var state = NativePadState()
    for (id, point) in points {
      if id == leftOwner, let stick = config.sticks["left"] {
        (state.lx, state.ly) = stick.axes(at: point)
      } else if id == rightOwner, let stick = config.sticks["right"] {
        (state.rx, state.ry) = stick.axes(at: point)
      }

      for trigger in config.triggers {
        let owns = trigger.id == "lt" ? id == leftTriggerOwner : id == rightTriggerOwner
        if (config.linearTriggers && owns) || (!config.linearTriggers && trigger.rect.contains(point)) {
          if trigger.id == "lt" {
            state.lt = trigger.value(at: point, linear: config.linearTriggers)
          } else {
            state.rt = trigger.value(at: point, linear: config.linearTriggers)
          }
        }
      }

      let triggerOwns = config.linearTriggers && (id == leftTriggerOwner || id == rightTriggerOwner)
      if !triggerOwns {
        for button in config.buttons where button.bit >= 0 && button.bit < 16 && button.rect.contains(point) {
          state.buttons |= UInt16(1 << button.bit)
        }
        for rect in config.dpads where rect.contains(point) {
          applyDpad(rect, point: point, state: &state)
        }
      }
    }
    publish(state, force: force)
  }

  private func applyDpad(_ rect: CGRect, point: CGPoint, state: inout NativePadState) {
    guard rect.width > 0, rect.height > 0 else { return }
    let x = point.x - rect.minX
    let y = point.y - rect.minY
    let cellX = rect.width / 3
    let cellY = rect.height / 3
    let middleX = x >= cellX && x <= cellX * 2
    let middleY = y >= cellY && y <= cellY * 2
    if middleX && y <= cellY { state.buttons |= UInt16(1 << 4) }
    if middleX && y >= cellY * 2 { state.buttons |= UInt16(1 << 5) }
    if middleY && x <= cellX { state.buttons |= UInt16(1 << 6) }
    if middleY && x >= cellX * 2 { state.buttons |= UInt16(1 << 7) }
  }

  private func publish(_ state: NativePadState, force: Bool) {
    manualState = state
    publishCurrent(force: force)
  }

  private func publishCurrent(force: Bool) {
    var output = manualState
    if config.gyroMode == "right_stick" {
      let fused = GyroStickMapper.fuse(
        manual: StickVector(x: output.rx, y: output.ry),
        gyro: latestGyroStick
      )
      output.rx = fused.x
      output.ry = fused.y
    }
    if !force, output == lastState { return }
    lastState = output
    let frame = encode(output)
    if transport != "wifi" || !wifiUdpFastPath.publishGamepad(frame) {
      channel.invokeMethod("gamepadFrame", arguments: FlutterStandardTypedData(bytes: frame))
    }
    // Keep the Flutter controls in sync with native hit testing as well as
    // forwarding the frame to the desktop.  In particular, this drives the
    // shared D-pad/face-button highlight when a finger slides between targets
    // without lifting (the input frame remains native-owned).
    channel.invokeMethod("gamepadVisualState", arguments: FlutterStandardTypedData(bytes: frame))
  }

  private func encode(_ state: NativePadState) -> Data {
    var frame = [UInt8](repeating: 0, count: 16)
    frame[0] = 0x03
    frame[1] = 0x00
    frame[2] = 0x0D
    putInt16(&frame, at: 3, value: axis(state.lx))
    putInt16(&frame, at: 5, value: axis(state.ly))
    putInt16(&frame, at: 7, value: axis(state.rx))
    putInt16(&frame, at: 9, value: axis(state.ry))
    frame[11] = UInt8(max(0, min(255, Int(state.lt * 255))))
    frame[12] = UInt8(max(0, min(255, Int(state.rt * 255))))
    frame[13] = UInt8((state.buttons >> 8) & 0xFF)
    frame[14] = UInt8(state.buttons & 0xFF)
    frame[15] = config.gyroMode == "ds4_motion" ? 1 : (config.gyroMode == "right_stick" ? 2 : 0)
    return Data(frame)
  }

  private func axis(_ value: Float) -> Int16 {
    Int16(max(-32767, min(32767, Int(value * 32767))))
  }

  private func putInt16(_ frame: inout [UInt8], at offset: Int, value: Int16) {
    let bits = UInt16(bitPattern: value)
    frame[offset] = UInt8((bits >> 8) & 0xFF)
    frame[offset + 1] = UInt8(bits & 0xFF)
  }

  private func resetState() {
    points.removeAll()
    leftOwner = nil
    rightOwner = nil
    leftTriggerOwner = nil
    rightTriggerOwner = nil
    lastState = nil
    manualState = NativePadState()
    latestGyroStick = StickVector(x: 0, y: 0)
    gyroProcessor.reset()
  }

  private func parseConfig(_ args: [String: Any]) -> NativeGamepadConfig? {
    var next = NativeGamepadConfig()
    next.linearTriggers = args["linearTriggers"] as? Bool ?? false
    let gamepadType = args["gamepadType"] as? String ?? "xbox"
    let gyro = args["gyro"] as? [String: Any] ?? [:]
    let requestedMode = gyro["mode"] as? String ?? "off"
    if requestedMode == "right_stick" || (requestedMode == "ds4_motion" && gamepadType == "ps") {
      next.gyroMode = requestedMode
    }
    next.gyroStickSettings = GyroStickSettings(
      sensitivityX: Float(number(gyro["sensitivityX"]) ?? 1),
      sensitivityY: Float(number(gyro["sensitivityY"]) ?? 1),
      invertX: gyro["invertX"] as? Bool ?? false,
      invertY: gyro["invertY"] as? Bool ?? false,
      deadzone: Float(number(gyro["deadzone"]) ?? 0.025),
      stickAntiDeadzone: Float(number(gyro["stickAntiDeadzone"]) ?? 0),
      responseExponent: Float(number(gyro["responseExponent"]) ?? 1)
    )

    for item in args["sticks"] as? [[String: Any]] ?? [] {
      guard let id = item["id"] as? String,
            id == "left" || id == "right",
            let cx = number(item["cx"]),
            let cy = number(item["cy"]),
            let maxRadius = number(item["maxR"]) else { continue }
      let activationRadius = number(item["activationR"]) ?? maxRadius * 2
      next.sticks[id] = NativeStickRegion(
        id: id,
        center: CGPoint(x: cx, y: cy),
        maxRadius: maxRadius,
        activationRadius: activationRadius
      )
    }

    for item in args["triggers"] as? [[String: Any]] ?? [] {
      guard let id = item["id"] as? String,
            id == "lt" || id == "rt",
            let rect = parseRect(item) else { continue }
      next.triggers.append(NativeTriggerRegion(id: id, rect: rect))
    }
    for item in args["buttons"] as? [[String: Any]] ?? [] {
      guard let bit = item["bit"] as? Int,
            let rect = parseRect(item) else { continue }
      next.buttons.append(NativeButtonRegion(bit: bit, rect: rect))
    }
    for item in args["dpads"] as? [[String: Any]] ?? [] {
      if let rect = parseRect(item) { next.dpads.append(rect) }
    }
    if gamepadType == "ps", let item = args["touchpad"] as? [String: Any],
       let rect = parseRect(item) {
      let defaultTolerance = max(8, min(14, min(rect.width, rect.height) * 0.03))
      next.touch = Ds4TouchGestureState.Region(
        rect: rect,
        movementTolerance: number(item["movementTolerance"]) ?? defaultTolerance
      )
    }
    return next.hasControls ? next : nil
  }

  private func parseRect(_ item: [String: Any]) -> CGRect? {
    guard let left = number(item["left"]),
          let top = number(item["top"]),
          let right = number(item["right"]),
          let bottom = number(item["bottom"]),
          right > left, bottom > top else { return nil }
    return CGRect(x: left, y: top, width: right - left, height: bottom - top)
  }

  private func number(_ value: Any?) -> CGFloat? {
    if let value = value as? NSNumber { return CGFloat(truncating: value) }
    if let value = value as? String, let parsed = Double(value) { return CGFloat(parsed) }
    return nil
  }

  private func validatedTransport(_ value: Any?) -> String {
    let candidate = value as? String ?? "wifi"
    return ["usb", "wifi", "ble"].contains(candidate) ? candidate : "wifi"
  }
}
