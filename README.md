# ProxLock

A lightweight, native Apple Silicon macOS menu-bar utility written in Swift and AppKit that locks your Mac when you walk away with your iPhone and unlocks it when you return.

## Features

- **Zero iPhone companion app required:** Uses macOS CoreBluetooth RSSI monitoring and Apple Continuity discovery (`0x004C`) with OS-level Bluetooth pairing.
- **Deterministic state machine (`ProxLockCore`):** Exponential moving average (EMA) RSSI filtering, configurable hysteresis thresholds, departure confirmation, activity guard (avoids locking while you are actively typing or moving the cursor), and manual-lock guard.
- **Security-conscious unlock pipeline:**
  - Login password stored exclusively in the local macOS Login Keychain (`kSecAttrSynchronizable = false`) with a `SecAccess` ACL scoped to the signed ProxLock binary.
  - Owned password buffers are zeroed via `memset_s`.
  - Fail-closed screen-lock verification (`CGSSessionScreenIsLocked` and `kCGSSessionOnConsoleKey`) before Keychain read, display wake, each typed character, and Return.
  - Consecutive failed-unlock lockout and cooldown protections.
- **Different limits by time:** Optional limits for the days and hours you choose, for example a wider range at the office. The hours may run past midnight. The clock alone never unlocks your Mac.
- **Suggested limits:** After three hours of use, ProxLock can suggest limits just below the signal your iPhone usually has at this Mac. It never suggests unlocking from further away, and changes nothing until you click **Use**.
- **Built-in release verification:** Pinned HTTPS GitHub release manifest and SHA-256 verification for app updates, checked every 6 hours. Turn on **Update automatically** in Settings to install them without a click while your iPhone is nearby.

## The popover

- **One bar for both limits.** Red is out of range, yellow is close to it and green is in range. The needle is your iPhone's live signal. Drag the lock or unlock handle, or the gap between them to move both.
- **The headline says what is happening**, in the same colours: in range, near the edge, locking in 3 seconds, locked or paused.
- **A message with one button** appears only when something needs fixing.
- **Work hours and Other times** appear above the bar once you turn on **Different limits by time** in Settings. The bar shows and changes the one you select.
- **Suggested limits** appear below the bar, with a mark for each on the bar. **Undo** takes them back.
- **Everything else is in Settings**, behind the button at the top right.

## Requirements

- macOS 14.0 (Sonoma) or later on Apple Silicon (`arm64`)
- Swift 6.0 toolchain (for building from source)
- macOS Bluetooth permission and Accessibility permission (for automatic unlock)

## Architecture

- `Sources/ProxLockCore`: Pure Swift deterministic state machine, RSSI filter, Apple Continuity parser, bond verification policy, release manifest validator, and secure memory utilities. Zero AppKit/CoreBluetooth runtime dependencies.
- `Sources/ProxLockUI`: Native AppKit popover interface and controls.
- `Sources/ProxLockApp`: Menu-bar shell (`LSUIElement = true`) wiring CoreBluetooth, Keychain, Accessibility `CGEvent` unlock, screen lock/sleep controls, and updater.
- `Tests/ProxLockCoreTests` & `Tests/ProxLockUITests`: Swift Testing unit and UI layout test suites.

## Building & Testing

```bash
# Run the test suite
swift test

# Save images of the popover in Light and Dark Mode
PROXLOCK_SNAPSHOT_DIR=/tmp/proxlock swift test --filter PopoverLayoutTests

# Build an arm64 release binary
swift build -c release --arch arm64

# Package a signed .app bundle and DMG into ./dist/
./Scripts/build_app.sh .build/arm64-apple-macosx/release/ProxLock
```

Set `DMG_OUT=/path/to/ProxLock.dmg` to override the output DMG location.

## Pairing Your iPhone

For a stable Bluetooth identifier across reconnects, pair your iPhone once in **macOS System Settings -> Bluetooth** (with **Settings -> Bluetooth** open on your iPhone), then open ProxLock's Settings from the menu bar and choose it under **Phone**.

## Security

See [SECURITY.md](SECURITY.md) for the threat model, macOS platform boundaries, and how to report security issues.

## License

MIT. See [LICENSE](LICENSE).
