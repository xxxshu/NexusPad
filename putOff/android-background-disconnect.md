# Android background disconnection after several seconds

## Task name

Android background connection retention on Android 16

## Status

- Status: paused at the user's request
- Paused on: 2026-11-05

## Reason for pausing

The user has ended this investigation for now. Android 16 LAN disconnects after the app is left in the background for several seconds, while the tested Android 11 phone retained LAN, USB, and Bluetooth sessions during the user's tests. The user suspects vendor/system background-management policy may explain the difference. That cause is plausible but unconfirmed, and no further investigation is requested now.

## Attempts and results

- The Flutter lifecycle path was changed so `paused`/`hidden` do not intentionally end an active session; `detached` remains the explicit disconnect boundary.
- Mobile heartbeat and Android USB keep-alive mechanisms, including a foreground service and wake/Wi-Fi locks, were added and built. They did not establish reliable background retention on the earlier test baseline.
- Desktop WebSocket Ping/Pong handling was corrected after a separate PIN-reset regression; the PIN behavior was confirmed fixed. This did not prove background retention was fixed.
- Android 11 OPPO PCLM10: the user tested gamepad operation and background retention over LAN, USB, and Bluetooth without an active disconnect.
- Android 16 OnePlus PKR110: the user completed the LAN background-retention test and observed an active disconnect after several seconds.
- Android 16 USB background retention was not tested because USB connection was unavailable during that test window. The user later reported USB connectivity restored, but no background-retention result was provided.
- Android 16 Bluetooth background retention was not tested.
- No synchronized Android/desktop logs were captured for the Android 16 LAN disconnect.

## Current blocker

The Android 16 result has not been localized to the app lifecycle, Android/vendor process management, LAN transport, or desktop liveness handling. The comparison also changes both phone model and Android version, and does not control the devices' background settings.

## Recovery conditions

Resume only when the user explicitly asks to continue this task. Before another device test, confirm the target phone and exact system/app versions, make wireless ADB available for observation, and collect synchronized phone and desktop logs. Test Android 16 USB retention separately from its already-restored connection function.

## Related issue report

- [Android background disconnect report](../device-issues/android-background-disconnect.md)

## Related files and memories

- `app/lib/services/ws_service.dart`
- `app/lib/screens/connection_screen.dart`
- `app/lib/transport/ws_channel.dart`
- `app/lib/transport/usb_channel.dart`
- `app/android/app/src/main/kotlin/com/nexuspad/nexuspad_app/MainActivity.kt`
- `app/android/app/src/main/kotlin/com/nexuspad/nexuspad_app/UsbHostPlugin.kt`
- `src-tauri/src/server.rs`
- `src-tauri/src/usb.rs`
- [Mobile connection state](../memory/mobile-03-connection-state.md)
- [Mobile transports](../memory/mobile-04-transports.md)
- [Android native layer](../memory/mobile-08-android-native.md)
- [Desktop server sessions](../memory/desktop-03-server-session-protocol.md)
- [Desktop USB AOA/WinUSB](../memory/desktop-06-usb-aoa-winusb.md)
