import Foundation
import ProxLockCore
import ServiceManagement

/// Persists non-sensitive ProxLock configuration (selected device UUID/name, thresholds, toggles)
/// in `UserDefaults`. Never stores passwords or secrets.
final class SettingsStore: Sendable {
    private static let configKey = "com.jn04dev.proxlock.config.v1"
    private static let autoUpdateKey = "com.jn04dev.proxlock.autoUpdate"

    func loadConfig() -> ProxLockConfig {
        guard let data = UserDefaults.standard.data(forKey: Self.configKey) else {
            return ProxLockConfig()
        }
        do {
            return try JSONDecoder().decode(ProxLockConfig.self, from: data)
        } catch {
            return ProxLockConfig()
        }
    }

    func saveConfig(_ config: ProxLockConfig) {
        guard let data = try? JSONEncoder().encode(config) else {
            return
        }
        UserDefaults.standard.set(data, forKey: Self.configKey)
    }

    var isAutoUpdateEnabled: Bool {
        UserDefaults.standard.bool(forKey: Self.autoUpdateKey)
    }

    func setAutoUpdate(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: Self.autoUpdateKey)
    }

    var isLaunchAtLoginEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    func setLaunchAtLogin(_ enabled: Bool) throws {
        if enabled {
            if SMAppService.mainApp.status != .enabled {
                try SMAppService.mainApp.register()
            }
        } else {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            }
        }
    }
}
