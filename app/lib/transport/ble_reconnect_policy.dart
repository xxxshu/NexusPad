bool shouldRetryBleGattSetup(Object error, {required bool isAndroid}) {
  if (!isAndroid) return false;

  final message = error.toString().toLowerCase();
  return message.contains('android-code: 133') ||
      (message.contains('gatt_error') &&
          (message.contains('setnotifyvalue') || message.contains('discover')));
}
