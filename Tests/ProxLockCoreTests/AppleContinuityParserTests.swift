import Foundation
import Testing
@testable import ProxLockCore

@Suite("AppleContinuityParser")
struct AppleContinuityParserTests {
    @Test("Identifies Apple company ID 0x004C and parses Continuity subtypes")
    func parsesContinuitySubtypes() {
        #expect(AppleContinuityParser.isAppleManufacturerData(Data([0x4C, 0x00, 0x10, 0x05])))
        #expect(!AppleContinuityParser.isAppleManufacturerData(Data([0x06, 0x00, 0x10])))
        #expect(!AppleContinuityParser.isAppleManufacturerData(Data([0x4C])))

        #expect(AppleContinuityParser.continuityCategory(from: Data([0x4C, 0x00, 0x10, 0x05])) == "Nearby Info")
        #expect(AppleContinuityParser.continuityCategory(from: Data([0x4C, 0x00, 0x07, 0x19])) == "AirPods")
        #expect(AppleContinuityParser.continuityCategory(from: Data([0x4C, 0x00, 0x0C, 0x0E])) == "Handoff")
        #expect(AppleContinuityParser.continuityCategory(from: Data([0x4C, 0x00, 0x0B, 0x02])) == "Watch")
        #expect(AppleContinuityParser.continuityCategory(from: Data([0x4C, 0x00, 0x12, 0x19])) == "Find My")
        #expect(AppleContinuityParser.continuityCategory(from: Data([0x4C, 0x00, 0xFE])) == nil)
    }

    @Test("Sanitizes raw GATT UTF-8 bytes by trimming NULs and control characters")
    func sanitizesGattStrings() {
        let padded = Data("iPhone17,2\0\0".utf8)
        #expect(AppleContinuityParser.sanitizeGattString(padded) == "iPhone17,2")

        let dirty = Data("  My\u{0007} iPhone\n".utf8)
        #expect(AppleContinuityParser.sanitizeGattString(dirty) == "My iPhone")

        #expect(AppleContinuityParser.sanitizeGattString(Data([0x00, 0x00])) == nil)
        #expect(AppleContinuityParser.sanitizeGattString(Data([0xFF, 0xFE])) == nil)
    }

    @Test("Maps Apple GATT model identifiers to friendly marketing names")
    func mapsFriendlyModelNames() {
        #expect(AppleDeviceModels.friendlyName(for: "iPhone13,4") == "iPhone 12 Pro Max")
        #expect(AppleDeviceModels.friendlyName(for: "iPhone17,2") == "iPhone 16 Pro Max")
        #expect(AppleDeviceModels.friendlyName(for: "Mac16,10") == "Mac mini (M4)")
        #expect(AppleDeviceModels.friendlyName(for: "UnknownDevice9,9") == nil)
        #expect(AppleDeviceModels.isGenericDeviceName("iPhone"))
        #expect(AppleDeviceModels.isGenericDeviceName("  Mac  "))
        #expect(!AppleDeviceModels.isGenericDeviceName("Desk iPhone"))
    }

    @Test("Composes human-readable names using friendly Apple models and replacing bare generic names")
    func composesDisplayNames() {
        let id = UUID(uuidString: "11111111-2222-4333-8444-555555555555")!

        let genericIPhone = AppleContinuityParser.composeDisplayName(
            uuid: id,
            gattName: nil,
            modelNumber: "iPhone13,4",
            peripheralName: "iPhone",
            advertisedName: nil,
            continuityCategory: "Nearby Info",
            isApple: true
        )
        #expect(genericIPhone.displayName == "iPhone 12 Pro Max")
        #expect(genericIPhone.isNamed)

        let full = AppleContinuityParser.composeDisplayName(
            uuid: id,
            gattName: "My iPhone",
            modelNumber: "iPhone17,2",
            peripheralName: nil,
            advertisedName: nil,
            continuityCategory: "Nearby Info",
            isApple: true
        )
        #expect(full.displayName == "My iPhone (iPhone 16 Pro Max)")
        #expect(full.isNamed)

        let modelOnly = AppleContinuityParser.composeDisplayName(
            uuid: id,
            gattName: nil,
            modelNumber: "iPhone17,2",
            peripheralName: nil,
            advertisedName: nil,
            continuityCategory: "Nearby Info",
            isApple: true
        )
        #expect(modelOnly.displayName == "iPhone 16 Pro Max (11111111)")
        #expect(modelOnly.isNamed)

        let categoryFallback = AppleContinuityParser.composeDisplayName(
            uuid: id,
            gattName: nil,
            modelNumber: nil,
            peripheralName: nil,
            advertisedName: nil,
            continuityCategory: "AirPods",
            isApple: true
        )
        #expect(categoryFallback.displayName == "Apple AirPods (11111111)")
        #expect(!categoryFallback.isNamed)
    }

    @Test("Picker GATT probe filter skips Find My, AirPods, non-connectable, and weak hallway beacons")
    func filtersPickerProbeCandidates() {
        #expect(AppleContinuityParser.shouldProbeForPicker(
            isTarget: false,
            isSystemConnected: false,
            isConnectable: true,
            isApple: true,
            continuityCategory: "Nearby Info",
            rssi: -47
        ))
        #expect(!AppleContinuityParser.shouldProbeForPicker(
            isTarget: false,
            isSystemConnected: false,
            isConnectable: true,
            isApple: true,
            continuityCategory: "Find My",
            rssi: -52
        ))
        #expect(!AppleContinuityParser.shouldProbeForPicker(
            isTarget: false,
            isSystemConnected: false,
            isConnectable: true,
            isApple: true,
            continuityCategory: "AirPods",
            rssi: -48
        ))
        #expect(!AppleContinuityParser.shouldProbeForPicker(
            isTarget: false,
            isSystemConnected: false,
            isConnectable: true,
            isApple: true,
            continuityCategory: "Nearby Info",
            rssi: -82
        ))
        #expect(!AppleContinuityParser.shouldProbeForPicker(
            isTarget: false,
            isSystemConnected: false,
            isConnectable: false,
            isApple: true,
            continuityCategory: "Nearby Info",
            rssi: -45
        ))
        #expect(AppleContinuityParser.shouldProbeForPicker(
            isTarget: true,
            isSystemConnected: false,
            isConnectable: false,
            isApple: false,
            continuityCategory: nil,
            rssi: nil
        ))
    }

    @Test("Sorts selected target, bonded, OS-connected, and iPhones above Macs and anonymous rotating beacons")
    func sortsPickerDevicesPredictably() {
        let now = Date()
        let selectedID = UUID()
        let bondedID = UUID()
        let osConnectedID = UUID()
        let namedIPhoneID = UUID()
        let nearbyMacID = UUID()
        let anonymousStrongID = UUID()

        let devices = [
            DiscoveredBleDevice(id: anonymousStrongID, name: "Apple Nearby Info (CAFEBABE)", rssi: -45, isAppleDevice: true, isConnected: false, lastSeenAt: now, continuityCategory: "Nearby Info", isNamedDevice: false),
            DiscoveredBleDevice(id: nearbyMacID, name: "Mac mini (M4)", rssi: -55, isAppleDevice: true, isConnected: false, lastSeenAt: now, modelIdentifier: "Mac16,10", isNamedDevice: true),
            DiscoveredBleDevice(id: namedIPhoneID, name: "iPhone 12 Pro Max", rssi: -68, isAppleDevice: true, isConnected: false, lastSeenAt: now, modelIdentifier: "iPhone13,4", isNamedDevice: true),
            DiscoveredBleDevice(id: osConnectedID, name: "OS iPhone", rssi: -74, isAppleDevice: true, isConnected: true, lastSeenAt: now, modelIdentifier: "iPhone17,2", isNamedDevice: true),
            DiscoveredBleDevice(id: bondedID, name: "Paired iPhone", rssi: -72, isAppleDevice: true, isConnected: false, lastSeenAt: now, modelIdentifier: "iPhone13,4", isNamedDevice: true, isBonded: true),
            DiscoveredBleDevice(id: selectedID, name: "Saved Target", rssi: nil, isAppleDevice: true, isConnected: false, lastSeenAt: now, isNamedDevice: true)
        ]

        let sorted = AppleContinuityParser.sortPickerDevices(devices, selectedTargetID: selectedID)
        #expect(sorted.map(\.id) == [selectedID, bondedID, osConnectedID, namedIPhoneID, nearbyMacID, anonymousStrongID])
    }
}
