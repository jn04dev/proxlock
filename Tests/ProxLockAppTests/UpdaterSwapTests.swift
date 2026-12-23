import Foundation
import Testing
@testable import ProxLockApp

/// Launches a dummy app, so it only runs in CI and never on a developer's Mac.
@Suite("ProxLockUpdater swap script", .enabled(if: ProcessInfo.processInfo.environment["CI"] != nil))
struct UpdaterSwapTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("proxlock-swap-\(UUID().uuidString)")

    /// An app that only writes its version to `launched.txt`.
    private func makeApp(at url: URL, version: String) throws {
        let macOS = url.appendingPathComponent("Contents/MacOS")
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        let info: [String: Any] = [
            "CFBundleIdentifier": "com.jn04dev.proxlock.tests.swap", "CFBundleExecutable": "Dummy",
            "CFBundlePackageType": "APPL", "CFBundleShortVersionString": version,
            "LSUIElement": true, "LSArchitecturePriority": ["arm64"]
        ]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: url.appendingPathComponent("Contents/Info.plist"))
        let program = macOS.appendingPathComponent("Dummy")
        try "#!/bin/sh\necho \(version) > '\(folder.path)/launched.txt'\n".write(to: program, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
    }

    private func run(_ program: String, _ arguments: [String]) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process
    }

    @Test("Replaces the installed app, cleans up and starts the new version")
    func swapsAndRelaunches() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let installed = folder.appendingPathComponent("Applications/Dummy.app")
        let staging = folder.appendingPathComponent("staging")
        let staged = staging.appendingPathComponent("Dummy.app")
        try makeApp(at: installed, version: "1.0")
        try makeApp(at: staged, version: "2.0")

        let quitApp = try run("/usr/bin/true", []) // stands in for the ProxLock that has just quit
        let swap = try run("/bin/sh", [
            "-c", ProxLockUpdater.swapScript, "_", String(quitApp.processIdentifier), staged.path, installed.path, staging.path
        ])
        #expect(swap.terminationStatus == 0)

        let info = try Data(contentsOf: installed.appendingPathComponent("Contents/Info.plist"))
        let plist = try #require(try PropertyListSerialization.propertyList(from: info, format: nil) as? [String: Any])
        #expect(plist["CFBundleShortVersionString"] as? String == "2.0")
        #expect(!FileManager.default.fileExists(atPath: staging.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("Applications").path) == ["Dummy.app"])

        let launched = folder.appendingPathComponent("launched.txt")
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: launched.path) {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(try String(contentsOf: launched, encoding: .utf8) == "2.0\n")
    }
}
