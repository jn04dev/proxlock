import Foundation
import ProxLockCore
import Testing
@testable import ProxLockApp

/// Runs the real install flow with stand-ins for the download, the checks, the swap and quitting.
@MainActor
@Suite("ProxLockUpdater installs")
struct UpdaterInstallTests {
    private nonisolated static let release = ProxLockReleaseManifest(
        version: "9999.0.0", build: 999_999_999, minMacOS: "14.0", arch: "arm64",
        sha256: String(repeating: "a", count: 64), sizeBytes: 2_000_000,
        downloadUrl: "https://github.com/jn04dev/proxlock/releases/download/proxlock-v9999.0.0/ProxLock-v9999.0.0-arm64.zip"
    )

    /// A download that has started and finishes when the test says so.
    private final class Install {
        var canRestart = true
        var swaps = 0
        var quits = 0
        private(set) var stagingDir: URL?
        private let started = AsyncStream<URL>.makeStream()
        private let mayFinish = AsyncStream<Void>.makeStream()

        @MainActor
        func makeUpdater() -> ProxLockUpdater {
            var steps = ProxLockUpdater.InstallSteps()
            steps.findInstalledApp = { URL(fileURLWithPath: "/Applications/ProxLock.app") }
            steps.download = { [started, mayFinish] _, zipURL, _ in
                started.continuation.yield(zipURL.deletingLastPathComponent())
                for await _ in mayFinish.stream { break }
            }
            steps.verify = { _, _, stagingDir in stagingDir.appendingPathComponent("ProxLock.app") }
            steps.launchSwapper = { [unowned self] _, _, _ in self.swaps += 1 }
            steps.quit = { [unowned self] in self.quits += 1 }
            return ProxLockUpdater(
                fetchManifest: { UpdaterInstallTests.release },
                installSteps: steps,
                canRestart: { [unowned self] in self.canRestart },
                onPrepareTerminate: {}
            )
        }

        @MainActor
        func waitForDownload() async {
            for await dir in started.stream {
                stagingDir = dir
                break
            }
        }

        func finishDownload() { mayFinish.continuation.yield() }
    }

    /// Finds the update, starts installing it and returns the running install.
    private func start(_ install: Install, byHand: Bool) async throws -> (ProxLockUpdater, Task<Void, Never>) {
        let updater = install.makeUpdater()
        updater.installsAutomatically = true
        updater.tick(at: Date().addingTimeInterval(10))
        await updater.activeTask?.value
        #expect(updater.state == .available(Self.release))
        if byHand {
            updater.handleUserAction()
        } else {
            updater.tick(at: Date().addingTimeInterval(20))
        }
        let task = try #require(updater.activeTask)
        await install.waitForDownload()
        return (updater, task)
    }

    private func stagingDirIsGone(_ install: Install) throws -> Bool {
        !FileManager.default.fileExists(atPath: try #require(install.stagingDir).path)
    }

    @Test("An automatic install that stays allowed is handed to the swapper")
    func automaticInstallCompletes() async throws {
        let install = Install()
        let (updater, task) = try await start(install, byHand: false)
        install.finishDownload()
        await task.value
        #expect(install.swaps == 1)
        #expect(install.quits == 1)
        #expect(updater.state == .installing(Self.release))
        try FileManager.default.removeItem(at: #require(install.stagingDir)) // the swapper would do this
    }

    @Test("Switching automatic updates off mid-download abandons the install")
    func switchingOffAbandonsAutomaticInstall() async throws {
        let install = Install()
        let (updater, task) = try await start(install, byHand: false)
        updater.installsAutomatically = false
        #expect(updater.state == .available(Self.release))
        #expect(updater.activeTask == nil)

        install.finishDownload()
        await task.value
        #expect(install.swaps == 0)
        #expect(install.quits == 0)
        #expect(updater.state == .available(Self.release))
        #expect(try stagingDirIsGone(install))
    }

    @Test("Switching automatic updates off leaves an install started with a click alone")
    func switchingOffKeepsManualInstall() async throws {
        let install = Install()
        install.canRestart = false // only matters for automatic installs
        let (updater, task) = try await start(install, byHand: true)
        updater.installsAutomatically = false
        install.finishDownload()
        await task.value
        #expect(install.swaps == 1)
        #expect(install.quits == 1)
        try FileManager.default.removeItem(at: #require(install.stagingDir))
    }

    @Test("An iPhone that leaves mid-download stops the automatic restart")
    func leavingDuringDownloadStopsRestart() async throws {
        let install = Install()
        let (updater, task) = try await start(install, byHand: false)
        install.canRestart = false
        install.finishDownload()
        await task.value
        #expect(install.swaps == 0)
        #expect(updater.state == .available(Self.release))
        #expect(try stagingDirIsGone(install))
    }

    @Test("A download cancelled before it starts ends cleanly and never reaches the network", .timeLimit(.minutes(1)))
    func cancelledBeforeDownloadStarts() async throws {
        let url = try #require(URL(string: Self.release.downloadUrl))
        let zipURL = FileManager.default.temporaryDirectory.appendingPathComponent("proxlock-test-\(UUID().uuidString).zip")
        let download = Task { @MainActor in
            try await ProxLockUpdater.downloadReleaseArchive(from: url, to: zipURL, expectedMaxBytes: 2_000_000) { _ in }
        }
        download.cancel() // the task can't have started: this test holds the main actor
        await #expect(throws: CancellationError.self) { try await download.value }
        #expect(!FileManager.default.fileExists(atPath: zipURL.path))
    }
}
