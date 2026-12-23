import Foundation
import ProxLockCore
import Testing
@testable import ProxLockApp

/// Answers every request itself, so these tests never reach GitHub.
private final class StubServer: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var status = 200
    nonisolated(unsafe) static var body = Data()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: Self.status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor
@Suite("ProxLockUpdater checks")
struct UpdaterCheckTests {
    private static let release = ProxLockReleaseManifest(
        version: "9999.0.0", build: 999_999_999, minMacOS: "14.0", arch: "arm64",
        sha256: String(repeating: "a", count: 64), sizeBytes: 2_000_000,
        downloadUrl: "https://github.com/jn04dev/proxlock/releases/download/proxlock-v9999.0.0/ProxLock-v9999.0.0-arm64.zip"
    )

    private final class Server: @unchecked Sendable {
        var answer: Result<ProxLockReleaseManifest?, URLError>
        init(_ answer: Result<ProxLockReleaseManifest?, URLError>) { self.answer = answer }
    }

    private func makeUpdater(_ server: Server, canRestart: Bool = false) -> ProxLockUpdater {
        ProxLockUpdater(
            fetchManifest: { try server.answer.get() },
            canRestart: { canRestart },
            onPrepareTerminate: { Issue.record("A test must never reach the restart") }
        )
    }

    private func settle(_ updater: ProxLockUpdater) async throws -> ProxLockUpdateState {
        try await Task.sleep(for: .milliseconds(100))
        return updater.state
    }

    @Test("No published release is not an error, but a broken server is")
    func missingReleaseIsNotAnError() async throws {
        let configuration = ProxLockUpdater.makePinnedConfiguration(timeout: 5)
        configuration.protocolClasses = [StubServer.self]

        StubServer.status = 404
        StubServer.body = Data("Not Found".utf8)
        #expect(try await ProxLockUpdater.fetchManifest(configuration: configuration) == nil)

        StubServer.status = 200
        StubServer.body = try JSONEncoder().encode(Self.release)
        #expect(try await ProxLockUpdater.fetchManifest(configuration: configuration) == Self.release)

        StubServer.status = 500
        await #expect(throws: (any Error).self) {
            try await ProxLockUpdater.fetchManifest(configuration: configuration)
        }
    }

    @Test("Checking by hand says up to date when there is no release, and explains a failed check")
    func manualCheck() async throws {
        let server = Server(.success(nil))
        let updater = makeUpdater(server)
        updater.handleUserAction()
        #expect(updater.state == .checking)
        #expect(try await settle(updater) == .upToDate)

        server.answer = .failure(URLError(.notConnectedToInternet))
        updater.handleUserAction()
        guard case .failed = try await settle(updater) else {
            Issue.record("Being offline must not look like being up to date")
            return
        }
    }

    @Test("A background check finds an update, keeps it while offline, and drops it once withdrawn")
    func backgroundChecks() async throws {
        let server = Server(.success(Self.release))
        let updater = makeUpdater(server)
        let start = Date()

        updater.tick(at: start)
        #expect(try await settle(updater) == .idle)
        updater.tick(at: start.addingTimeInterval(10))
        #expect(try await settle(updater) == .available(Self.release))

        server.answer = .failure(URLError(.notConnectedToInternet))
        updater.tick(at: start.addingTimeInterval(7 * 3600))
        #expect(try await settle(updater) == .available(Self.release))

        server.answer = .success(nil)
        updater.tick(at: start.addingTimeInterval(14 * 3600))
        #expect(try await settle(updater) == .upToDate)
    }

    @Test("Installs by itself only when switched on and a restart is fine")
    func automaticInstall() async throws {
        func stateAfterUpdateIsFound(switchedOn: Bool, canRestart: Bool) async throws -> ProxLockUpdateState {
            let updater = makeUpdater(Server(.success(Self.release)), canRestart: canRestart)
            updater.installsAutomatically = switchedOn
            updater.tick(at: Date().addingTimeInterval(10))
            #expect(try await settle(updater) == .available(Self.release))
            updater.tick(at: Date().addingTimeInterval(20))
            return updater.state
        }
        #expect(try await stateAfterUpdateIsFound(switchedOn: false, canRestart: true) == .available(Self.release))
        #expect(try await stateAfterUpdateIsFound(switchedOn: true, canRestart: false) == .available(Self.release))

        // The test process is not an app in /Applications, so a started install stops at that check.
        guard case .failed(let reason) = try await stateAfterUpdateIsFound(switchedOn: true, canRestart: true) else {
            Issue.record("The install did not start")
            return
        }
        #expect(reason.contains("/Applications"))
    }
}
