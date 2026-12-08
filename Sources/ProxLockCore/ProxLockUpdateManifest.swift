import Foundation

public struct ProxLockReleaseManifest: Codable, Equatable, Sendable {
    public static let releaseRepo = "jn04dev/proxlock"
    public static let manifestURL = URL(
        string: "https://github.com/jn04dev/proxlock/releases/download/proxlock-latest/proxlock-latest.json"
    )!
    public static let expectedBundleID = "com.jn04dev.proxlock"
    public static let expectedExecutableName = "ProxLock"
    public static let expectedArchitecture = "arm64"
    public static let maxAllowedZipBytes: Int64 = 100 * 1024 * 1024

    private static let allowedRepoDownloadPathPrefix = "/jn04dev/proxlock/releases/download/"
    private static let allowedRepoPathPrefix = "/jn04dev/proxlock/"
    private static let allowedCDNRedirectHosts: Set<String> = [
        "objects.githubusercontent.com",
        "release-assets.githubusercontent.com"
    ]

    public let version: String
    public let build: Int
    public let minMacOS: String
    public let arch: String
    public let sha256: String
    public let sizeBytes: Int64
    public let downloadUrl: String
    public let notes: String?

    public init(
        version: String,
        build: Int,
        minMacOS: String,
        arch: String,
        sha256: String,
        sizeBytes: Int64,
        downloadUrl: String,
        notes: String? = nil
    ) {
        self.version = version
        self.build = build
        self.minMacOS = minMacOS
        self.arch = arch
        self.sha256 = sha256
        self.sizeBytes = sizeBytes
        self.downloadUrl = downloadUrl
        self.notes = notes
    }

    public var normalizedSHA256: String? {
        let trimmed = sha256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard trimmed.count == 64,
              trimmed.unicodeScalars.allSatisfy({
                  ($0 >= "0" && $0 <= "9") || ($0 >= "a" && $0 <= "f")
              }) else {
            return nil
        }
        return trimmed
    }

    public var validatedDownloadURL: URL? {
        guard let url = URL(string: downloadUrl),
              Self.isAllowedDownloadURL(url) else {
            return nil
        }
        return url
    }

    /// Strict numeric version comparison (`major.minor` or `major.minor.patch`, non-negative integers only).
    public static func compareVersions(_ lhs: String, _ rhs: String) -> Int? {
        guard let left = parseVersionComponents(lhs),
              let right = parseVersionComponents(rhs) else {
            return nil
        }
        let maxCount = max(left.count, right.count)
        for index in 0..<maxCount {
            let l = index < left.count ? left[index] : 0
            let r = index < right.count ? right[index] : 0
            if l != r {
                return l < r ? -1 : 1
            }
        }
        return 0
    }

    /// Returns true strictly for genuine upgrades; rejects equal versions/builds and any downgrade
    /// on either semver or integer `CFBundleVersion`.
    public func isNewer(thanVersion currentVersion: String, build currentBuild: Int) -> Bool {
        guard build > 0, currentBuild >= 0 else { return false }
        guard let cmp = Self.compareVersions(version, currentVersion) else { return false }
        if cmp < 0 || build < currentBuild {
            return false
        }
        return cmp > 0 || build > currentBuild
    }

    public func isCompatibleWithOSVersion(_ hostOSVersion: String) -> Bool {
        guard let cmp = Self.compareVersions(hostOSVersion, minMacOS) else {
            return false
        }
        return cmp >= 0
    }

    /// Validates that a release download URL strictly targets HTTPS `github.com/jn04dev/proxlock/releases/download/.../*.zip`.
    public static func isAllowedDownloadURL(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return false
        }
        guard components.scheme?.lowercased() == "https",
              components.user == nil,
              components.password == nil,
              components.port == nil,
              components.host?.lowercased() == "github.com" else {
            return false
        }
        let rawPath = components.percentEncodedPath
        guard rawPath.hasPrefix(allowedRepoDownloadPathPrefix),
              !rawPath.contains(".."),
              !rawPath.contains("//"),
              rawPath.lowercased().hasSuffix(".zip") else {
            return false
        }
        let pathComponents = url.pathComponents
        guard !pathComponents.contains("..") else { return false }
        return true
    }

    /// Validates HTTPS redirect targets for both manifest fetch and zip download.
    /// Allows only `github.com/jn04dev/proxlock/...` or GitHub's official release-asset CDN hosts.
    public static func isAllowedRedirectURL(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return false
        }
        guard components.scheme?.lowercased() == "https",
              components.user == nil,
              components.password == nil,
              components.port == nil,
              let host = components.host?.lowercased() else {
            return false
        }

        if host == "github.com" {
            let rawPath = components.percentEncodedPath
            return rawPath.hasPrefix(allowedRepoPathPrefix)
                && !rawPath.contains("..")
                && !rawPath.contains("//")
                && !url.pathComponents.contains("..")
        }

        return allowedCDNRedirectHosts.contains(host)
    }

    /// Full fail-closed manifest validation before any download or install begins.
    public func validateForInstall(
        currentVersion: String,
        currentBuild: Int,
        hostOSVersion: String,
        requiredArch: String = ProxLockReleaseManifest.expectedArchitecture
    ) -> Result<ValidatedProxLockRelease, ProxLockUpdateValidationError> {
        guard Self.compareVersions(version, "0.0.0") != nil, build > 0 else {
            return .failure(.invalidVersion)
        }
        guard isNewer(thanVersion: currentVersion, build: currentBuild) else {
            return .failure(.notNewer)
        }
        guard arch.lowercased() == requiredArch.lowercased() else {
            return .failure(.unsupportedArchitecture(arch))
        }
        guard isCompatibleWithOSVersion(hostOSVersion) else {
            return .failure(.incompatibleOS(required: minMacOS, host: hostOSVersion))
        }
        guard let sha = normalizedSHA256 else {
            return .failure(.invalidSHA256)
        }
        guard sizeBytes > 0, sizeBytes <= Self.maxAllowedZipBytes else {
            return .failure(.invalidSize(sizeBytes))
        }
        guard let url = validatedDownloadURL else {
            return .failure(.disallowedDownloadURL(downloadUrl))
        }
        return .success(ValidatedProxLockRelease(manifest: self, downloadURL: url, sha256Hex: sha))
    }

    private static func parseVersionComponents(_ version: String) -> [Int]? {
        let trimmed = version.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3 else { return nil }
        var nums: [Int] = []
        nums.reserveCapacity(parts.count)
        for part in parts {
            guard !part.isEmpty,
                  part.unicodeScalars.allSatisfy({ $0 >= "0" && $0 <= "9" }),
                  let value = Int(part),
                  value >= 0 else {
                return nil
            }
            nums.append(value)
        }
        return nums
    }
}

public struct ValidatedProxLockRelease: Equatable, Sendable {
    public let manifest: ProxLockReleaseManifest
    public let downloadURL: URL
    public let sha256Hex: String
}

public enum ProxLockUpdateValidationError: Error, Equatable, Sendable, LocalizedError {
    case invalidVersion
    case notNewer
    case unsupportedArchitecture(String)
    case incompatibleOS(required: String, host: String)
    case invalidSHA256
    case invalidSize(Int64)
    case disallowedDownloadURL(String)

    public var errorDescription: String? {
        switch self {
        case .invalidVersion:
            return "Update manifest has an invalid version or build number."
        case .notNewer:
            return "No newer ProxLock update is available."
        case let .unsupportedArchitecture(arch):
            return "Update architecture '\(arch)' does not match this Mac."
        case let .incompatibleOS(required, host):
            return "Update requires macOS \(required) or newer (this Mac runs \(host))."
        case .invalidSHA256:
            return "Update manifest has an invalid SHA-256 digest."
        case let .invalidSize(size):
            return "Update archive size (\(size) bytes) is outside allowed bounds."
        case .disallowedDownloadURL:
            return "Update download URL failed host/repository pinning validation."
        }
    }
}

public enum ProxLockUpdateState: Equatable, Sendable {
    case idle
    case checking
    case upToDate
    case available(ProxLockReleaseManifest)
    case downloading(ProxLockReleaseManifest, progress: Double)
    case verifying(ProxLockReleaseManifest)
    case installing(ProxLockReleaseManifest)
    case failed(String)
}
