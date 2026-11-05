enum BleBondStatus { unknown, none, bonding, bonded }

class BleAdvertisementObservation<T> {
  BleAdvertisementObservation({
    required this.endpoint,
    required this.remoteId,
    required this.advertisedName,
    required this.platformName,
    required this.serviceUuids,
    required this.manufacturerData,
    required this.serviceData,
    required this.connectable,
    required this.rssi,
    required this.lastSeen,
    this.bondStatus = BleBondStatus.unknown,
  });

  final T endpoint;
  final String remoteId;
  final String advertisedName;
  final String platformName;
  final Iterable<String> serviceUuids;
  final Map<int, List<int>> manufacturerData;
  final Map<String, List<int>> serviceData;
  final bool connectable;
  final int rssi;
  final DateTime lastSeen;
  final BleBondStatus bondStatus;

  String get displayName {
    final advertised = advertisedName.trim();
    if (advertised.isNotEmpty) return advertised;
    final platform = platformName.trim();
    return platform.isNotEmpty ? platform : remoteId;
  }

  String get fingerprint {
    final name = advertisedName.trim().isNotEmpty
        ? advertisedName.trim().toLowerCase()
        : platformName.trim().toLowerCase();
    final services = serviceUuids.map((uuid) => uuid.toLowerCase()).toList()
      ..sort();
    final manufacturers = manufacturerData.entries.toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    final serviceEntries = serviceData.entries.toList()
      ..sort((a, b) => a.key.compareTo(b.key));

    // A service UUID alone is shared by every NexusPad desktop. Without any
    // advertised identity data, grouping by it could merge different hosts.
    if (name.isEmpty && manufacturers.isEmpty && serviceEntries.isEmpty) {
      return 'remote:${remoteId.toLowerCase()}';
    }

    return <String>[
      'name:$name',
      'services:${services.join(',')}',
      'manufacturer:${manufacturers.map((e) => '${e.key}:${_hex(e.value)}').join(',')}',
      'service-data:${serviceEntries.map((e) => '${e.key.toLowerCase()}:${_hex(e.value)}').join(',')}',
      'connectable:$connectable',
    ].join('|');
  }
}

class BleLogicalDevice<T> {
  BleLogicalDevice({
    required this.fingerprint,
    required List<BleAdvertisementObservation<T>> candidates,
  }) : candidates = List.unmodifiable(candidates);

  final String fingerprint;
  final List<BleAdvertisementObservation<T>> candidates;

  BleAdvertisementObservation<T> get primary => candidates.first;
  String get displayName => primary.displayName;
  int get rssi => primary.rssi;
}

List<BleLogicalDevice<T>> groupBleObservations<T>(
  Iterable<BleAdvertisementObservation<T>> observations,
) {
  final latestByRemoteId = <String, BleAdvertisementObservation<T>>{};
  for (final observation in observations) {
    final current = latestByRemoteId[observation.remoteId];
    if (current == null || observation.lastSeen.isAfter(current.lastSeen)) {
      latestByRemoteId[observation.remoteId] = observation;
    }
  }

  final grouped = <String, List<BleAdvertisementObservation<T>>>{};
  for (final observation in latestByRemoteId.values) {
    grouped.putIfAbsent(observation.fingerprint, () => []).add(observation);
  }

  final devices = grouped.entries.map((entry) {
    entry.value.sort(_compareCandidates);
    return BleLogicalDevice<T>(fingerprint: entry.key, candidates: entry.value);
  }).toList();
  devices.sort((a, b) => _compareCandidates(a.primary, b.primary));
  return devices;
}

int _compareCandidates<T>(
  BleAdvertisementObservation<T> a,
  BleAdvertisementObservation<T> b,
) {
  final bondComparison = _bondRank(
    b.bondStatus,
  ).compareTo(_bondRank(a.bondStatus));
  if (bondComparison != 0) return bondComparison;

  final connectableComparison = (b.connectable ? 1 : 0).compareTo(
    a.connectable ? 1 : 0,
  );
  if (connectableComparison != 0) return connectableComparison;

  final rssiComparison = b.rssi.compareTo(a.rssi);
  if (rssiComparison != 0) return rssiComparison;

  final seenComparison = b.lastSeen.compareTo(a.lastSeen);
  if (seenComparison != 0) return seenComparison;
  return a.remoteId.compareTo(b.remoteId);
}

int _bondRank(BleBondStatus status) => switch (status) {
  BleBondStatus.bonded => 3,
  BleBondStatus.bonding => 2,
  BleBondStatus.none => 1,
  BleBondStatus.unknown => 0,
};

String _hex(Iterable<int> bytes) {
  return bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
}
