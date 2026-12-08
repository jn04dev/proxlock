import Foundation
import Testing
@testable import ProxLockCore

@Suite("ProxLockUpdateManifest")
struct ProxLockUpdateManifestTests {
    private static let validSHA = String(repeating: "a", count: 64)
    private static let validURL = "https://github.com/jn04dev/proxlock/releases/download/proxlock-v0.1.4/ProxLock-v0.1.4-arm64.zip"

    private func makeManifest(
        version: String = "0.1.4",
        build: Int = 5,
        minMacOS: String = "14.0",
        arch: String = "arm64",
        sha256: String = ProxLockUpdateManifestTests.validSHA,
        sizeBytes: Int64 = 2_000_000,
        downloadUrl: String = ProxLockUpdateManifestTests.validURL
    ) -> ProxLockReleaseManifest {
        ProxLockReleaseManifest(
            version: version,
            build: build,
            minMacOS: minMacOS,
            arch: arch,
            sha256: sha256,
            sizeBytes: sizeBytes,
            downloadUrl: downloadUrl,
            notes: "Test release"
        )
    }

    @Test("Compares semantic versions strictly and rejects malformed inputs")
    func comparesVersionsStrictly() {
        #expect(ProxLockReleaseManifest.compareVersions("0.1.4", "0.1.3") == 1)
        #expect(ProxLockReleaseManifest.compareVersions("0.2.0", "0.1.9") == 1)
        #expect(ProxLockReleaseManifest.compareVersions("15.0", "14.0.0") == 1)
        #expect(ProxLockReleaseManifest.compareVersions("0.1.3", "0.1.3") == 0)
        #expect(ProxLockReleaseManifest.compareVersions("0.1.2", "0.1.3") == -1)

        #expect(ProxLockReleaseManifest.compareVersions("0.1.3-beta", "0.1.3") == nil)
        #expect(ProxLockReleaseManifest.compareVersions("1", "1.0") == nil)
        #expect(ProxLockReleaseManifest.compareVersions("-1.0.0", "0.1.0") == nil)
    }

    @Test("Rejects same-version installs and downgrades on either version or build")
    func rejectsDowngradesAndSameVersion() {
        #expect(makeManifest(version: "0.1.4", build: 5).isNewer(thanVersion: "0.1.3", build: 4))
        #expect(makeManifest(version: "0.1.3", build: 5).isNewer(thanVersion: "0.1.3", build: 4))
        #expect(!makeManifest(version: "0.1.3", build: 4).isNewer(thanVersion: "0.1.3", build: 4))
        #expect(!makeManifest(version: "0.1.2", build: 5).isNewer(thanVersion: "0.1.3", build: 4))
        #expect(!makeManifest(version: "0.1.4", build: 3).isNewer(thanVersion: "0.1.3", build: 4))
        #expect(!makeManifest(version: "0.1.4", build: 0).isNewer(thanVersion: "0.1.3", build: 4))
    }

    @Test("Pins download URLs strictly to HTTPS jn04dev/proxlock releases zip assets")
    func pinsDownloadURLHostAndRepo() {
        #expect(ProxLockReleaseManifest.isAllowedDownloadURL(URL(string: Self.validURL)!))

        let rejected = [
            "http://github.com/jn04dev/proxlock/releases/download/proxlock-v0.1.4/ProxLock-v0.1.4-arm64.zip",
            "https://evil.example.com/jn04dev/proxlock/releases/download/proxlock-v0.1.4/ProxLock.zip",
            "https://github.com/otheruser/JN-App-Development/releases/download/proxlock-v0.1.4/ProxLock.zip",
            "https://github.com/jn04dev/proxlock/releases/download/../other/ProxLock.zip",
            "https://github.com:8443/jn04dev/proxlock/releases/download/proxlock-v0.1.4/ProxLock.zip",
            "https://user@github.com/jn04dev/proxlock/releases/download/proxlock-v0.1.4/ProxLock.zip",
            "https://github.com/jn04dev/proxlock/releases/download/proxlock-v0.1.4/ProxLock.dmg"
        ]
        for raw in rejected {
            let url = URL(string: raw)!
            #expect(!ProxLockReleaseManifest.isAllowedDownloadURL(url), "Should reject \(raw)")
        }
    }

    @Test("Pins redirect targets strictly to HTTPS GitHub repo or official release-asset CDN hosts")
    func pinsRedirectURLs() {
        let allowed = [
            "https://github.com/jn04dev/proxlock/releases/download/proxlock-v0.1.4/ProxLock-v0.1.4-arm64.zip",
            "https://objects.githubusercontent.com/github-production-release-asset-2e65be/12345/asset",
            "https://release-assets.githubusercontent.com/github-production-release-asset/9999999/abc"
        ]
        for raw in allowed {
            #expect(ProxLockReleaseManifest.isAllowedRedirectURL(URL(string: raw)!), "Should allow \(raw)")
        }

        let blocked = [
            "http://objects.githubusercontent.com/github-production-release-asset/1/2",
            "https://raw.githubusercontent.com/jn04dev/proxlock/main/file.zip",
            "https://github.com/attacker/repo/releases/download/v1/a.zip",
            "https://attacker.com/objects.githubusercontent.com/file.zip"
        ]
        for raw in blocked {
            #expect(!ProxLockReleaseManifest.isAllowedRedirectURL(URL(string: raw)!), "Should block \(raw)")
        }
    }

    @Test("Parses JSON manifest and validates full fail-closed install checks")
    func decodesAndValidatesManifest() throws {
        let json = """
        {
          "version": "0.1.4",
          "build": 5,
          "minMacOS": "14.0",
          "arch": "arm64",
          "sha256": "\(Self.validSHA.uppercased())",
          "sizeBytes": 2048576,
          "downloadUrl": "\(Self.validURL)",
          "notes": "Bug fixes"
        }
        """
        let decoded = try JSONDecoder().decode(ProxLockReleaseManifest.self, from: Data(json.utf8))
        let result = decoded.validateForInstall(currentVersion: "0.1.3", currentBuild: 4, hostOSVersion: "15.2.0", requiredArch: "arm64")
        switch result {
        case .success(let validated):
            #expect(validated.sha256Hex == Self.validSHA)
            #expect(validated.downloadURL.absoluteString == Self.validURL)
        case .failure(let err):
            Issue.record("Unexpected validation failure: \(err)")
        }

        #expect(makeManifest(arch: "x86_64").validateForInstall(currentVersion: "0.1.3", currentBuild: 4, hostOSVersion: "15.2.0") == .failure(.unsupportedArchitecture("x86_64")))
        #expect(makeManifest(minMacOS: "16.0").validateForInstall(currentVersion: "0.1.3", currentBuild: 4, hostOSVersion: "15.2.0") == .failure(.incompatibleOS(required: "16.0", host: "15.2.0")))
        #expect(makeManifest(sha256: "not-hex").validateForInstall(currentVersion: "0.1.3", currentBuild: 4, hostOSVersion: "15.2.0") == .failure(.invalidSHA256))
        #expect(makeManifest(sizeBytes: 0).validateForInstall(currentVersion: "0.1.3", currentBuild: 4, hostOSVersion: "15.2.0") == .failure(.invalidSize(0)))
    }
}
