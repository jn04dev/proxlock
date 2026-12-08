import Foundation

public enum AppleDeviceKind: Int, Comparable, Equatable, Sendable {
    case iPhone = 0
    case watch = 1
    case iPad = 2
    case other = 3
    case mac = 4
    case accessory = 5

    public static func < (lhs: AppleDeviceKind, rhs: AppleDeviceKind) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Pure-Swift Apple hardware identifier table mapping GATT `0x180A/0x2A24` Model Number strings
/// (e.g. `iPhone13,4`, `iPhone17,2`, `Mac16,10`) to human-friendly names.
public enum AppleDeviceModels {
    private static let modelTable: [String: String] = [
        // iPhone
        "iPhone10,1": "iPhone 8",
        "iPhone10,4": "iPhone 8",
        "iPhone10,2": "iPhone 8 Plus",
        "iPhone10,5": "iPhone 8 Plus",
        "iPhone10,3": "iPhone X",
        "iPhone10,6": "iPhone X",
        "iPhone11,2": "iPhone XS",
        "iPhone11,4": "iPhone XS Max",
        "iPhone11,6": "iPhone XS Max",
        "iPhone11,8": "iPhone XR",
        "iPhone12,1": "iPhone 11",
        "iPhone12,3": "iPhone 11 Pro",
        "iPhone12,5": "iPhone 11 Pro Max",
        "iPhone12,8": "iPhone SE (2nd gen)",
        "iPhone13,1": "iPhone 12 mini",
        "iPhone13,2": "iPhone 12",
        "iPhone13,3": "iPhone 12 Pro",
        "iPhone13,4": "iPhone 12 Pro Max",
        "iPhone14,2": "iPhone 13 Pro",
        "iPhone14,3": "iPhone 13 Pro Max",
        "iPhone14,4": "iPhone 13 mini",
        "iPhone14,5": "iPhone 13",
        "iPhone14,6": "iPhone SE (3rd gen)",
        "iPhone14,7": "iPhone 14",
        "iPhone14,8": "iPhone 14 Plus",
        "iPhone15,2": "iPhone 14 Pro",
        "iPhone15,3": "iPhone 14 Pro Max",
        "iPhone15,4": "iPhone 15",
        "iPhone15,5": "iPhone 15 Plus",
        "iPhone16,1": "iPhone 15 Pro",
        "iPhone16,2": "iPhone 15 Pro Max",
        "iPhone17,1": "iPhone 16 Pro",
        "iPhone17,2": "iPhone 16 Pro Max",
        "iPhone17,3": "iPhone 16",
        "iPhone17,4": "iPhone 16 Plus",
        "iPhone17,5": "iPhone 16e",
        "iPhone18,1": "iPhone 17 Pro",
        "iPhone18,2": "iPhone 17 Pro Max",
        "iPhone18,3": "iPhone 17",
        "iPhone18,4": "iPhone Air",

        // Apple Watch
        "Watch5,1": "Apple Watch Series 5",
        "Watch5,2": "Apple Watch Series 5",
        "Watch5,3": "Apple Watch Series 5",
        "Watch5,4": "Apple Watch Series 5",
        "Watch5,9": "Apple Watch SE",
        "Watch5,10": "Apple Watch SE",
        "Watch5,11": "Apple Watch SE",
        "Watch5,12": "Apple Watch SE",
        "Watch6,1": "Apple Watch Series 6",
        "Watch6,2": "Apple Watch Series 6",
        "Watch6,3": "Apple Watch Series 6",
        "Watch6,4": "Apple Watch Series 6",
        "Watch6,6": "Apple Watch Series 7",
        "Watch6,7": "Apple Watch Series 7",
        "Watch6,8": "Apple Watch Series 7",
        "Watch6,9": "Apple Watch Series 7",
        "Watch6,10": "Apple Watch SE (2nd gen)",
        "Watch6,11": "Apple Watch SE (2nd gen)",
        "Watch6,12": "Apple Watch SE (2nd gen)",
        "Watch6,13": "Apple Watch SE (2nd gen)",
        "Watch6,14": "Apple Watch Series 8",
        "Watch6,15": "Apple Watch Series 8",
        "Watch6,16": "Apple Watch Series 8",
        "Watch6,17": "Apple Watch Series 8",
        "Watch6,18": "Apple Watch Ultra",
        "Watch7,1": "Apple Watch Series 9",
        "Watch7,2": "Apple Watch Series 9",
        "Watch7,3": "Apple Watch Series 9",
        "Watch7,4": "Apple Watch Series 9",
        "Watch7,5": "Apple Watch Ultra 2",
        "Watch7,8": "Apple Watch Series 10",
        "Watch7,9": "Apple Watch Series 10",
        "Watch7,10": "Apple Watch Series 10",
        "Watch7,11": "Apple Watch Series 10",
        "Watch7,12": "Apple Watch Ultra 3",

        // Apple Silicon Macs (common office models so Macs stand apart from iPhones)
        "Mac14,2": "MacBook Air (M2)",
        "Mac14,3": "Mac mini (M2)",
        "Mac14,5": "MacBook Pro (M2 Max)",
        "Mac14,6": "MacBook Pro (M2 Max)",
        "Mac14,7": "MacBook Pro (M2)",
        "Mac14,9": "MacBook Pro (M2 Pro)",
        "Mac14,10": "MacBook Pro (M2 Pro)",
        "Mac14,12": "Mac mini (M2 Pro)",
        "Mac14,13": "Mac Studio (M2 Max)",
        "Mac14,14": "Mac Studio (M2 Ultra)",
        "Mac14,15": "MacBook Air 15\" (M2)",
        "Mac15,3": "MacBook Pro (M3)",
        "Mac15,6": "MacBook Pro (M3 Pro)",
        "Mac15,7": "MacBook Pro (M3 Max)",
        "Mac15,8": "MacBook Pro (M3 Max)",
        "Mac15,9": "MacBook Pro (M3 Max)",
        "Mac15,10": "MacBook Pro (M3 Pro)",
        "Mac15,11": "MacBook Pro (M3 Max)",
        "Mac15,12": "MacBook Air (M3)",
        "Mac15,13": "MacBook Air 15\" (M3)",
        "Mac16,1": "MacBook Pro (M4)",
        "Mac16,5": "MacBook Pro (M4 Max)",
        "Mac16,6": "MacBook Pro (M4 Pro)",
        "Mac16,7": "MacBook Pro (M4 Pro)",
        "Mac16,8": "MacBook Pro (M4 Max)",
        "Mac16,10": "Mac mini (M4)",
        "Mac16,11": "Mac mini (M4 Pro)",
        "Mac16,12": "MacBook Air (M4)",
        "Mac16,13": "MacBook Air 15\" (M4)"
    ]

    private static let genericNames: Set<String> = [
        "iphone",
        "ipad",
        "mac",
        "macbook",
        "macbook pro",
        "macbook air",
        "mac mini",
        "apple watch",
        "ipod",
        "apple device"
    ]

    /// Resolves a raw Apple GATT Model Number (e.g. `iPhone13,4`) to its marketing name (`iPhone 12 Pro Max`).
    public static func friendlyName(for modelIdentifier: String) -> String? {
        let trimmed = modelIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return modelTable[trimmed]
    }

    /// True when the Bluetooth peripheral/GATT name is just a generic class label like `"iPhone"` or `"Mac"`.
    public static func isGenericDeviceName(_ name: String) -> Bool {
        genericNames.contains(name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    /// Classifies a discovered peripheral for deterministic picker ordering (iPhones first, Macs/accessories last).
    public static func deviceKind(
        modelIdentifier: String?,
        name: String,
        continuityCategory: String? = nil
    ) -> AppleDeviceKind {
        if let model = modelIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !model.isEmpty {
            if model.hasPrefix("iphone") { return .iPhone }
            if model.hasPrefix("watch") { return .watch }
            if model.hasPrefix("ipad") { return .iPad }
            if model.hasPrefix("mac") { return .mac }
        }

        let lowerName = name.lowercased()
        if lowerName.contains("iphone") { return .iPhone }
        if lowerName.contains("watch") { return .watch }
        if lowerName.contains("ipad") { return .iPad }
        if lowerName == "mac" || lowerName.contains("macbook") || lowerName.contains("mac mini") || lowerName.contains("mac studio") || lowerName.contains("imac") {
            return .mac
        }

        if let category = continuityCategory {
            switch category {
            case "Watch":
                return .watch
            case "Find My", "AirPods", "AirPlay", "iBeacon", "HomeKit", "Siri":
                return .accessory
            default:
                break
            }
        }

        if lowerName.contains("find my") || lowerName.contains("airpods") || lowerName.contains("airtag") {
            return .accessory
        }

        return .other
    }
}
