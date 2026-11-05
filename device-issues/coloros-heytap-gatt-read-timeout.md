# ColorOS/HeyTap GATT read timeout on OnePlus PKR110

## Status

- Attribution: confirmed on the tested device and software build by an A/B isolation test.
- NexusPad symptom: every BLE connection is terminated by Windows after about 31 seconds.
- Performance symptom: independent. Restoring Android high-priority parameters, 2M PHY, and MTU 517 restored smooth input but did not change the disconnect timing.

## Affected environment

| Item | Value |
| --- | --- |
| Phone | OnePlus PKR110 / OnePlus Ace 5 Pro |
| Android | Android 16, API 36 |
| System build | `PKR110_16.0.7.200(CN01)` |
| Vendor package | `com.heytap.accessory` |
| Vendor package version | `16.34.16` (`versionCode 160340016`) |
| Windows | 25H2, build `26200.8875` |
| Bluetooth adapter | MediaTek `VID_13D3/PID_3563` |

## Reproduction

1. Start the NexusPad Windows GATT server.
2. Connect from the NexusPad Android app and complete `ble_hello -> ctrl_ok`.
3. Use the touchpad or gamepad normally.
4. At about 31 seconds, Windows terminates the BLE link.
5. Reconnect; the same timing repeats.

## Protocol evidence

Windows BTHPORT ETW and Android Bluetooth state agree on the following sequence:

1. NexusPad service discovery, notification subscription, and application handshake succeed.
2. Windows also enumerates GATT services exposed by the Android phone.
3. Android advertises vendor service `0xBB15`; its readable characteristic `0x9890` has attribute handle `0x0115`.
4. Windows sends `ATT Read Request (0x0A)` for handle `0x0115`.
5. Android does not return an ATT response.
6. Windows sends HCI Disconnect after 30.002 seconds in one run and 30.004 seconds in another.
7. Android records the disconnect as `REMOTE_USER_TERMINATED_CONNECTION (0x13)` because the Windows host initiated it.

`dumpsys bluetooth_manager` reports `Requests: 1` and maps handle `277` (`0x0115`) to characteristic `00009890-0000-1000-8000-00805f9b34fb` under service `0000bb15-0000-1000-8000-00805f9b34fb`.

The same dump shows `com.heytap.accessory` running persistently with privileged Bluetooth permissions and scanning UUIDs from the same `0x98xx/0x99xx` family. The temporary isolation test below subsequently confirmed causality on this device and software build.

## Ruled-out NexusPad causes

- Android connection priority, PHY, and MTU negotiation.
- Windows `GattSession` retention and `MaintainConnection`.
- NexusPad RX `WriteWithoutResponse` handling.
- Application handshake and downlink fragmentation.
- Phone-initiated disconnect.

Removing Windows `GattSession` did not alter the failure. The unresolved request remained a read of the phone's vendor characteristic, not a NexusPad characteristic.

## Temporary isolation test

Authorized command:

```text
adb shell am force-stop com.heytap.accessory
```

Expected impact:

- Temporarily stops the ColorOS/HeyTap accessory and interconnection framework.
- Does not clear application data.
- Does not remove Bluetooth bonds.
- May temporarily affect ColorOS device interconnection and accessory discovery.
- A phone restart restores the package and its services.

Verification procedure:

1. Confirm the package process is no longer running.
2. Confirm service `0xBB15` is no longer present, or record if the system immediately restarts it.
3. Manually connect NexusPad and test continuously for more than 60 seconds.
4. Disconnect and reconnect once, then test for another 60 seconds.
5. Capture ETW again if the link still terminates.

## Isolation result

### Force-stop attempt

The authorized `am force-stop` command completed successfully, but it did not produce an isolated state:

- ColorOS system bindings immediately restarted `com.heytap.accessory` and `com.heytap.accessory:service`.
- Package state returned to `stopped=false`.
- Service `0xBB15` and characteristic `0x9890` were immediately registered again under a new GATT server ID.
- The pending GATT request remained visible as `Requests: 1`.

No NexusPad connection test should be interpreted as an isolation result while this service remains registered.

### Next controlled step

Temporarily disable the package for user 0, test, and restore it afterward:

```text
adb shell pm disable-user --user 0 com.heytap.accessory
adb shell pm enable com.heytap.accessory
```

This remains data-preserving and does not clear Bluetooth bonds, but it has a broader temporary effect than force-stop. The user explicitly approved this temporary test before execution.

### Disable-user result

Temporarily disabling `com.heytap.accessory` for Android user 0 produced all expected isolation effects:

- both HeyTap accessory processes stopped;
- the package entered the `disabled-user` state;
- GATT service `0xBB15` and characteristic `0x9890` disappeared from Android's GATT handle map;
- NexusPad remained connected and usable for more than two minutes, instead of disconnecting at about 31 seconds;
- the isolation ETW trace covered about 128.9 seconds and contained neither the problematic ATT read of handle `0x0115` nor a Windows-originated HCI Disconnect command;
- the final disconnect was reported as remote reason `0x13` after the user's test, rather than the previous fixed-time Windows disconnect.

This A/B result confirms that the repeatable 31-second disconnect is caused by the ColorOS/HeyTap accessory GATT service path on the tested phone build. It does not establish that every ColorOS version or device has the same defect.

### Restore result

After the test, `com.heytap.accessory` was re-enabled. Its processes restarted and `0xBB15`/`0x9890` were registered again. No application data, Bluetooth bond, or pairing record was cleared.

## Workarounds

1. Temporarily run `adb shell pm disable-user --user 0 com.heytap.accessory` before using NexusPad, then restore it with `adb shell pm enable com.heytap.accessory` afterward.
2. Prefer a corresponding ColorOS device-interconnection/accessory setting if the installed build exposes one; the exact setting path has not yet been verified.
3. Update or roll back the ColorOS/HeyTap accessory component when an appropriate vendor build is available.
4. Report the defect to the device vendor with the ETW evidence and the `0xBB15`/`0x9890` handle mapping.

## References

- Android documents that Android devices can expose system GATT services and act as the GATT Server: <https://source.android.com/docs/core/connect/bluetooth/os-identification>
- Main remediation plan: `plan/ble-connection-remediation-plan.md`
