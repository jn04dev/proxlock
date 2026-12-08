import Foundation

/// Pure-Swift Apple Continuity manufacturer-data parser and BLE picker naming/sorting helpers.
/// Kept in `ProxLockCore` with zero CoreBluetooth dependency so all classification and sorting
/// invariants are deterministically unit-tested.
public enum AppleContinuityParser {
    public static let appleCompanyIDLo: UInt8 = 0x4C
    public static let appleCompanyIDHi: UInt8 = 0x00

    public static func isAppleManufacturerData(_ data: Data) -> Bool {
        guard data.count >= 2 else { return false }
        return data[data.startIndex] == appleCompanyIDLo
            && data[data.startIndex + 1] == appleCompanyIDHi
    }

    /// Parses the primary Apple Continuity TLV message type byte (byte index 2 after `0x4C 0x00`).
    public static func continuityCategory(from data: Data) -> String? {
        guard isAppleManufacturerData(data), data.count >= 3 else {
            return nil
        }
        let subtype = data[data.startIndex + 2]
        switch subtype {
        case 0x02:
            return "iBeacon"
        case 0x05:
            return "AirDrop"
        case 0x06:
            return "HomeKit"
        case 0x07:
            return "AirPods"
        case 0x08:
            return "Siri"
        case 0x09:
            return "AirPlay"
        case 0x0B:
            return "Watch"
        case 0x0C:
            return "Handoff"
        case 0x0D:
            return "Tethering"
        case 0x0E:
            return "Hotspot"
        case 0x0F:
            return "Nearby Action"
        case 0x10:
            return "Nearby Info"
        case 0x12:
            return "Find My"
        default:
            return nil
        }
    }

    /// Sanitizes raw UTF-8 GATT characteristic bytes (`0x2A00` Device Name or `0x2A24` Model Number).
    public static func sanitizeGattString(_ data: Data) -> String? {
        // Trim trailing NUL bytes often present in fixed-size BLE GATT buffers.
        var bytes = [UInt8](data)
        while bytes.last == 0 {
            bytes.removeLast()
        }
        guard !bytes.isEmpty,
              let raw = String(bytes: bytes, encoding: .utf8) else {
            return nil
        }
        let cleaned = raw
            .unicodeScalars
            .filter { !CharacterSet.controlCharacters.contains($0) }
            .map(String.init)
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        return String(cleaned.prefix(64))
    }

    private static let nonPhoneProbeSkipCategories: Set<String> = [
        "Find My",
        "AirPods",
        "AirPlay",
        "iBeacon",
        "HomeKit",
        "Siri"
    ]

    public static let pickerProbeMinimumRssi: Int = -75

    /// Pure decision rule for whether a discovered peripheral is worth a short GATT metadata probe
    /// while the device picker is open. Prevents weak hallway devices and non-phone accessories
    /// (Find My tags, AirPods, AirPlay speakers) from clogging the bounded probe queue before the
    /// user's desk iPhone can resolve its model name.
    public static func shouldProbeForPicker(
        isTarget: Bool,
        isSystemConnected: Bool,
        isConnectable: Bool,
        isApple: Bool,
        continuityCategory: String?,
        rssi: Int?
    ) -> Bool {
        if isTarget || isSystemConnected {
            return true
        }
        guard isConnectable, isApple else {
            return false
        }
        if let category = continuityCategory, nonPhoneProbeSkipCategories.contains(category) {
            return false
        }
        guard let rssi, RssiFilter.isValidSample(rssi), rssi >= pickerProbeMinimumRssi else {
            return false
        }
        return true
    }

    /// Builds a human-readable device name, preferring friendly Apple model names (e.g.
    /// `iPhone13,4` -> `iPhone 12 Pro Max`) + custom GATT/peripheral names over generic labels or
    /// anonymous rotating beacons.
    public static func composeDisplayName(
        uuid: UUID,
        gattName: String?,
        modelNumber: String?,
        peripheralName: String?,
        advertisedName: String?,
        continuityCategory: String?,
        isApple: Bool
    ) -> (displayName: String, isNamed: Bool) {
        let shortID = String(uuid.uuidString.prefix(8))
        let primaryName = firstNonEmpty([gattName, peripheralName, advertisedName])
        let rawModel = firstNonEmpty([modelNumber])
        let friendlyModel = rawModel.map { AppleDeviceModels.friendlyName(for: $0) ?? $0 }

        if let primaryName {
            if let friendlyModel {
                if AppleDeviceModels.isGenericDeviceName(primaryName) {
                    return (friendlyModel, true)
                }
                if !primaryName.localizedCaseInsensitiveContains(friendlyModel)
                    && (rawModel == nil || !primaryName.localizedCaseInsensitiveContains(rawModel!)) {
                    return ("\(primaryName) (\(friendlyModel))", true)
                }
            }
            return (primaryName, true)
        }

        if let friendlyModel {
            return ("\(friendlyModel) (\(shortID))", true)
        }

        if let continuityCategory {
            return ("Apple \(continuityCategory) (\(shortID))", false)
        }

        return (isApple ? "Apple Device (\(shortID))" : "BLE Device (\(shortID))", false)
    }

    /// Deterministic ordering for the device picker:
    /// 1. Currently selected target device
    /// 2. Cryptographically BLE-bonded devices (`isBonded == true`)
    /// 3. System-connected / OS-known devices (`isConnected == true`)
    /// 4. Device class priority: iPhone -> Apple Watch -> iPad -> other -> Mac -> accessory
    /// 5. Named / GATT-resolved devices over anonymous rotating beacons
    /// 6. Apple devices over generic BLE
    /// 7. Strongest RSSI descending, then name ascending
    public static func sortPickerDevices(
        _ devices: [DiscoveredBleDevice],
        selectedTargetID: UUID?
    ) -> [DiscoveredBleDevice] {
        devices.sorted { lhs, rhs in
            if lhs.id == selectedTargetID { return true }
            if rhs.id == selectedTargetID { return false }

            if lhs.isBonded != rhs.isBonded { return lhs.isBonded }
            if lhs.isConnected != rhs.isConnected { return lhs.isConnected }

            let lhsKind = AppleDeviceModels.deviceKind(
                modelIdentifier: lhs.modelIdentifier,
                name: lhs.name,
                continuityCategory: lhs.continuityCategory
            )
            let rhsKind = AppleDeviceModels.deviceKind(
                modelIdentifier: rhs.modelIdentifier,
                name: rhs.name,
                continuityCategory: rhs.continuityCategory
            )
            let lhsPersonalRank = (lhsKind == .iPhone) ? 0 : ((lhsKind == .watch) ? 1 : 2)
            let rhsPersonalRank = (rhsKind == .iPhone) ? 0 : ((rhsKind == .watch) ? 1 : 2)
            if lhsPersonalRank != rhsPersonalRank { return lhsPersonalRank < rhsPersonalRank }

            if lhs.isNamedDevice != rhs.isNamedDevice { return lhs.isNamedDevice }
            if lhsKind != rhsKind { return lhsKind < rhsKind }
            if lhs.isAppleDevice != rhs.isAppleDevice { return lhs.isAppleDevice }

            let lhsRssi = lhs.rssi ?? -120
            let rhsRssi = rhs.rssi ?? -120
            if lhsRssi != rhsRssi { return lhsRssi > rhsRssi }

            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    public static func looksLikeIPhone(_ device: DiscoveredBleDevice) -> Bool {
        AppleDeviceModels.deviceKind(
            modelIdentifier: device.modelIdentifier,
            name: device.name,
            continuityCategory: device.continuityCategory
        ) == .iPhone
    }

    private static func firstNonEmpty(_ candidates: [String?]) -> String? {
        for candidate in candidates {
            if let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
                return trimmed
            }
        }
        return nil
    }
}
