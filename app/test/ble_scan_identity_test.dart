import 'package:flutter_test/flutter_test.dart';
import 'package:nexuspad_app/transport/ble_scan_identity.dart';

void main() {
  final now = DateTime.utc(2026, 8, 11, 12);

  BleAdvertisementObservation<String> observation({
    required String endpoint,
    required String remoteId,
    String advertisedName = 'XXXSHU',
    Map<int, List<int>> manufacturerData = const {},
    Map<String, List<int>> serviceData = const {},
    bool connectable = true,
    int rssi = -60,
    BleBondStatus bondStatus = BleBondStatus.none,
    Duration age = Duration.zero,
  }) {
    return BleAdvertisementObservation<String>(
      endpoint: endpoint,
      remoteId: remoteId,
      advertisedName: advertisedName,
      platformName: '',
      serviceUuids: const ['4e5c0001-f2cb-4931-a20c-7b1981273948'],
      manufacturerData: manufacturerData,
      serviceData: serviceData,
      connectable: connectable,
      rssi: rssi,
      lastSeen: now.subtract(age),
      bondStatus: bondStatus,
    );
  }

  test('groups rotating addresses with the same advertisement identity', () {
    final devices = groupBleObservations([
      observation(endpoint: 'public', remoteId: 'AA:BB:CC:97:8C'),
      observation(endpoint: 'alias', remoteId: 'AA:BB:CC:1E:3A'),
    ]);

    expect(devices, hasLength(1));
    expect(devices.single.candidates, hasLength(2));
  });

  test('keeps hosts with different advertisement data separate', () {
    final devices = groupBleObservations([
      observation(
        endpoint: 'first',
        remoteId: 'one',
        manufacturerData: const {
          1: [1, 2],
        },
      ),
      observation(
        endpoint: 'second',
        remoteId: 'two',
        manufacturerData: const {
          1: [1, 3],
        },
      ),
    ]);

    expect(devices, hasLength(2));
  });

  test('does not merge anonymous hosts using only the shared service UUID', () {
    final devices = groupBleObservations([
      observation(endpoint: 'first', remoteId: 'one', advertisedName: ''),
      observation(endpoint: 'second', remoteId: 'two', advertisedName: ''),
    ]);

    expect(devices, hasLength(2));
  });

  test('prefers bonded, connectable, stronger and newer candidates', () {
    final devices = groupBleObservations([
      observation(endpoint: 'strong', remoteId: 'strong', rssi: -30),
      observation(
        endpoint: 'bonded',
        remoteId: 'bonded',
        rssi: -90,
        bondStatus: BleBondStatus.bonded,
      ),
    ]);

    expect(devices.single.primary.endpoint, 'bonded');
  });

  test('keeps only the newest observation for each remote address', () {
    final devices = groupBleObservations([
      observation(
        endpoint: 'old',
        remoteId: 'same',
        rssi: -90,
        age: const Duration(seconds: 1),
      ),
      observation(endpoint: 'new', remoteId: 'same', rssi: -40),
    ]);

    expect(devices.single.candidates, hasLength(1));
    expect(devices.single.primary.endpoint, 'new');
  });
}
