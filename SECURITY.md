# Security Policy

## Reporting a Vulnerability

Please report suspected security vulnerabilities privately via [GitHub Security Advisories](https://github.com/jn04dev/proxlock/security/advisories/new) rather than opening a public issue.

## Security Model & macOS Platform Boundaries

ProxLock is designed as a standalone, zero-iPhone-companion-app macOS utility. Users should understand the following security properties and platform boundaries:

1. **Keychain Storage:** The login password used for automatic unlock is stored strictly in the local macOS Login Keychain (`kSecAttrSynchronizable = false`, never synced to iCloud Keychain) with a `SecAccess` ACL restricted to the signed ProxLock binary. Owned password buffers are wiped with `memset_s`.
2. **Lock-Screen Entry (`CGEvent`):** macOS does not expose a public third-party API to unlock the Lock Screen without an Apple Watch. ProxLock checks `CGSSessionScreenIsLocked` and `kCGSSessionOnConsoleKey` fail-closed before reading Keychain, waking the display, sending each character, and pressing Return, and aborts on `com.apple.screenIsUnlocked`.
3. **BLE Proximity vs. Cryptographic Authentication:** Without a companion iPhone app, proximity detection relies on macOS CoreBluetooth RSSI and OS Bluetooth pairing rather than an application-layer challenge-response protocol. Automatic unlock is a convenience feature intended for trusted environments; disable automatic unlock in high-risk physical environments.
4. **Release Verification:** Update checks pin release download URLs to HTTPS GitHub release endpoints and verify SHA-256 checksums before swapping the app bundle. Automatic installation is off by default and goes through the same checks.
5. **Learned Signal:** To suggest limits, ProxLock counts how often it sees each signal strength while the Mac is unlocked and in use. It stores one count per dBm value and one total of seconds in `UserDefaults` on this Mac, with no times, device identifiers or history. Choosing another iPhone, forgetting it, or **Learned signal** in Settings deletes the counts. Suggestions never lower the unlock limit and are never applied without a click.
