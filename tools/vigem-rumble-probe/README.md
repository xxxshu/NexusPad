# ViGEm DS4 Touch and Dual-Target Rumble Probe

This probe is the mandatory feasibility gate for NexusPad DS4 touch and game-rumble support.
It compiles the vendored final archived ViGEmClient source at commit
`b66d02d57e32cc8595369c53418b843e958649b4` and validates both virtual targets.

It checks:

- DS4 HID consumer-visible single-touch and dual-touch coordinates.
- Stable slots, tracking wrap, per-finger release, three-report history, and all-up.
- Touchpad button down, a 32 ms pulse, and release via `special 0x02`.
- Buttons, sticks, triggers, timestamp, gyro, and acceleration in the same extended report.
- Xbox 360 nonzero and zero motor notifications.
- DS4 nonzero and zero full output reports.
- One DS4 legacy callback cross-check of the raw report offsets.
- Xbox/DS4 feedback isolation while both targets exist.
- Repeated target create, stimulate, stop, and destroy cycles.

Run a short diagnostic first:

```powershell
.\tools\vigem-rumble-probe\build-and-run.ps1 -Cycles 3
```

Run the full admission gate:

```powershell
.\tools\vigem-rumble-probe\build-and-run.ps1 -Cycles 100
```

Logs are written to `%LOCALAPPDATA%\NexusPad\debug\vigem-rumble-probe` and bind
the result to the ViGEmBus driver version, vendored SDK commit, NexusPad app
version, target architecture, and touch case version. DS4 touch capability must
remain disabled unless the 100-cycle run ends with `DS4_TOUCH=PASS`,
`XBOX_FEEDBACK=PASS`, `DS4_FEEDBACK=PASS`, `ROUTE_ISOLATION=PASS`, and `GATE=PASS`.
