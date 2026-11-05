# Android background disconnection after several seconds

## Status

- Investigation paused at the user's request on 2026-11-05.
- The issue is not fixed, and its cause has not been established.
- The user's current hypothesis is that background execution or power-management policy on some phone systems may be involved. This remains unverified.

## Tested devices

| Device | Android | Background-retention result |
| --- | --- | --- |
| OnePlus PKR110 | Android 16, API 36 | LAN session actively disconnects after the app is left in the background for several seconds. |
| OPPO PCLM10 | Android 11 | User tested gamepad operation and background retention over LAN, USB, and Bluetooth; no active disconnect was observed. |

## Test coverage and limits

- The Android 16 result above is for LAN only. The planned USB background-retention test could not be run while USB connection itself was unavailable. The user later reported that USB connectivity had been restored, but did not report an Android 16 USB background-retention result.
- Android 16 Bluetooth background retention was not tested.
- The observations were user-reported. No synchronized Android and desktop logs were collected for the Android 16 LAN disconnect, so the component that initiates or causes the loss is unknown.
- The Android 11 and Android 16 observations are from different phone models and system versions. This is not a controlled OS-version comparison; device configuration and vendor policy may also differ.

## Software context

The mobile lifecycle path was changed so that transient `paused`/`hidden` states do not intentionally end the active session; `detached` remains the explicit lifecycle disconnect boundary. The implementation also includes periodic heartbeats and Android USB keep-alive work documented in the mobile and desktop connection memories. These changes have not demonstrated reliable Android 16 LAN background retention.

The separate Android 16 USB connectivity issue is reported as restored by the user. That does not establish whether USB stays connected when the app is backgrounded.

## Assessment

The difference between the two test phones is consistent with the possibility of an Android vendor background-management policy, but does not prove it. An app-side lifecycle or transport failure and a desktop-side liveness decision have not been ruled out for the Android 16 LAN case.

## Evidence needed if investigation resumes

1. Record the exact Android 16 system build, app version, battery optimization state, and relevant vendor background/autostart settings.
2. Reproduce LAN backgrounding with wireless ADB available and collect phone lifecycle/process/foreground-service logs alongside desktop connection and WebSocket logs.
3. Test Android 16 USB background retention separately now that USB connectivity is restored; do not infer it from LAN behavior.
4. Test Android 16 Bluetooth only if cross-transport coverage is still required.

## References

- [Paused task record](../putOff/android-background-disconnect.md)
- [Mobile connection state](../memory/mobile-03-connection-state.md)
- [Android native layer](../memory/mobile-08-android-native.md)
- [Desktop server sessions](../memory/desktop-03-server-session-protocol.md)
- [Desktop USB AOA/WinUSB](../memory/desktop-06-usb-aoa-winusb.md)
