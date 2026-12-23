import AppKit
import CryptoKit
import Darwin
import Foundation
import os
import ProxLockCore
import Security

private enum ProxLockUpdateError: LocalizedError {
    case ineligibleInstallLocation(String)
    case networkFailure(String)
    case verificationFailed(String)
    case toolFailed(String)

    var errorDescription: String? {
        switch self {
        case let .ineligibleInstallLocation(msg),
             let .networkFailure(msg),
             let .verificationFailed(msg),
             let .toolFailed(msg):
            return msg
        }
    }
}

/// Fail-closed URLSession delegate that pins every HTTP redirect (on both manifest fetch and
/// zip download) strictly to HTTPS `github.com/jn04dev/proxlock/...` or GitHub's
/// official release-asset CDN hosts (`objects.githubusercontent.com`, `release-assets.githubusercontent.com`).
private final class PinnedGitHubSessionDelegate: NSObject, URLSessionTaskDelegate, URLSessionDownloadDelegate, @unchecked Sendable {
    private static let maxRedirects = 5

    private let lock = NSLock()
    private var redirectCount = 0
    private let maxBytes: Int64
    private let onProgress: (@Sendable (Double) -> Void)?
    private var downloadContinuation: CheckedContinuation<URL, Error>?
    private var earlyResult: Result<URL, Error>?
    private let destinationURL: URL?

    init(
        maxBytes: Int64 = ProxLockReleaseManifest.maxAllowedZipBytes,
        destinationURL: URL? = nil,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) {
        self.maxBytes = maxBytes
        self.destinationURL = destinationURL
        self.onProgress = onProgress
        super.init()
    }

    func setContinuation(_ continuation: CheckedContinuation<URL, Error>) {
        lock.lock()
        let result = earlyResult
        if result == nil {
            downloadContinuation = continuation
        }
        lock.unlock()
        if let result {
            continuation.resume(with: result)
        }
    }

    /// A download can be cancelled before it starts, so a result without a continuation is kept.
    func completeDownload(with result: Result<URL, Error>) {
        lock.lock()
        let cont = downloadContinuation
        downloadContinuation = nil
        if cont == nil, earlyResult == nil {
            earlyResult = result
        }
        lock.unlock()
        cont?.resume(with: result)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        lock.lock()
        redirectCount += 1
        let count = redirectCount
        lock.unlock()

        guard count <= Self.maxRedirects,
              let url = request.url,
              ProxLockReleaseManifest.isAllowedRedirectURL(url) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        if totalBytesWritten > maxBytes || (totalBytesExpectedToWrite > 0 && totalBytesExpectedToWrite > maxBytes) {
            downloadTask.cancel()
            completeDownload(with: .failure(ProxLockUpdateError.verificationFailed("Update archive exceeded maximum allowed size.")))
            return
        }
        if totalBytesExpectedToWrite > 0 {
            let fraction = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
            onProgress?(min(1.0, max(0.0, fraction)))
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let http = downloadTask.response as? HTTPURLResponse,
              (200...299).contains(http.statusCode) else {
            let code = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? -1
            completeDownload(with: .failure(ProxLockUpdateError.networkFailure("Download failed (HTTP \(code)).")))
            return
        }
        if let finalURL = downloadTask.currentRequest?.url,
           !ProxLockReleaseManifest.isAllowedRedirectURL(finalURL) {
            completeDownload(with: .failure(ProxLockUpdateError.verificationFailed("Download redirected to disallowed host.")))
            return
        }
        guard let destinationURL else {
            completeDownload(with: .failure(ProxLockUpdateError.verificationFailed("Missing download destination.")))
            return
        }
        do {
            try? FileManager.default.removeItem(at: destinationURL)
            try FileManager.default.moveItem(at: location, to: destinationURL)
            completeDownload(with: .success(destinationURL))
        } catch {
            completeDownload(with: .failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            completeDownload(with: .failure(error))
        }
    }
}

/// Lean, zero-dependency native macOS in-app updater pulling signed releases from
/// `jn04dev/proxlock` with fail-closed HTTPS host pinning, SHA-256, Mach-O `arm64`
/// slice, Apple-anchored `SecStaticCode` + Designated Requirement + Hardened Runtime verification,
/// and staged swap with backup and rollback.
@MainActor
final class ProxLockUpdater {
    private nonisolated static let stagingDirectoryPrefix = "proxlock-update-"
    private nonisolated static let maxManifestBytes = 64 * 1024
    private nonisolated static let maxDiagnosticLogBytes: off_t = 256 * 1024

    /// Literal detached swap + relaunch script accepting strictly positional parameters (`$1..$4`)
    /// with zero Swift string interpolation.
    nonisolated static let swapScript = """
    trap '' HUP
    set -eu
    cd /
    PID="$1"
    STAGED="$2"
    TARGET="$3"
    STAGING_DIR="$4"
    BACKUP="${TARGET}.bak-${PID}"

    log() {
      /bin/echo "[proxlock-updater $(/bin/date -u '+%Y-%m-%dT%H:%M:%SZ')] $*" 2>/dev/null || true
    }

    log "start pid=$PID target=$TARGET staged=$STAGED"

    case "$PID" in
      ''|*[!0-9]*)
        log "error: invalid pid"
        exit 1
        ;;
    esac

    if [ -L "$STAGED" ] || [ -L "$TARGET" ] || [ -L "$STAGING_DIR" ]; then
      log "error: refusing symlink path"
      exit 1
    fi

    if ! [ -d "$STAGED" ] || ! [ -d "$TARGET" ] || ! [ -d "$STAGING_DIR" ]; then
      log "error: missing staged, target, or staging directory"
      exit 1
    fi

    i=0
    while [ "$i" -lt 300 ]; do
      if ! /bin/kill -0 "$PID" 2>/dev/null; then
        break
      fi
      /bin/sleep 0.1
      i=$((i + 1))
    done

    if /bin/kill -0 "$PID" 2>/dev/null; then
      log "error: parent pid $PID did not exit within 30s"
      exit 1
    fi
    log "parent pid $PID exited after ${i}x100ms"

    if [ -L "$BACKUP" ]; then
      log "error: refusing symlink backup path"
      if [ ! -L "$TARGET" ] && [ -d "$TARGET" ]; then
        /usr/bin/open -g -n "$TARGET" 2>/dev/null || true
      fi
      exit 1
    fi
    /bin/rm -rf "$BACKUP"
    if ! /bin/mv "$TARGET" "$BACKUP"; then
      log "error: backup mv failed; relaunching existing target"
      if [ ! -L "$TARGET" ] && [ -d "$TARGET" ]; then
        /usr/bin/open -g -n "$TARGET" 2>/dev/null || true
      fi
      exit 1
    fi
    if ! /bin/mv "$STAGED" "$TARGET"; then
      /bin/rm -rf "$TARGET" || true
      /bin/mv "$BACKUP" "$TARGET" || true
      log "error: swap mv failed; restored backup"
      if [ ! -L "$TARGET" ] && [ -d "$TARGET" ]; then
        /usr/bin/open -g -n "$TARGET" 2>/dev/null || true
      fi
      exit 1
    fi
    log "swapped bundle cleanly"

    /bin/rm -rf "$BACKUP" "$STAGING_DIR" || true
    log "relaunching $TARGET"
    /usr/bin/open -g -n "$TARGET"
    log "done"
    """

    /// The steps of an install that reach outside this process, so tests can stand in for them.
    struct InstallSteps {
        var findInstalledApp: @MainActor () throws -> URL = { try ProxLockUpdater.validateInstallTargetBundle() }
        var download: @Sendable (_ release: ValidatedProxLockRelease, _ zipURL: URL, _ onProgress: @escaping @Sendable (Double) -> Void) async throws -> Void = {
            try await ProxLockUpdater.downloadReleaseArchive(from: $0.downloadURL, to: $1, expectedMaxBytes: $0.manifest.sizeBytes, onProgress: $2)
        }
        var verify: @Sendable (_ release: ValidatedProxLockRelease, _ zipURL: URL, _ stagingDir: URL) throws -> URL = {
            try ProxLockUpdater.verifyAndExtractUpdate(zipURL: $1, stagingDir: $2, validated: $0, hostOSVersion: ProxLockUpdater.currentHostOSVersion)
        }
        var launchSwapper: @MainActor (_ stagedApp: URL, _ installedApp: URL, _ stagingDir: URL) throws -> Void = {
            try ProxLockUpdater.spawnDetachedSwapHelper(
                parentPid: ProcessInfo.processInfo.processIdentifier, stagedApp: $0, targetApp: $1, stagingDir: $2
            )
        }
        var quit: @MainActor () -> Void = {
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + .milliseconds(1500)) {
                Darwin._exit(0)
            }
            NSApp.terminate(nil)
        }
    }

    private let logger = Logger(subsystem: "com.jn04dev.proxlock", category: "Updater")
    private let fetchManifest: @Sendable () async throws -> ProxLockReleaseManifest?
    private let installSteps: InstallSteps
    private let canRestart: () -> Bool
    private let onPrepareTerminate: () -> Void
    private var schedule = ProxLockUpdateSchedule(startingAt: Date())
    private(set) var activeTask: Task<Void, Never>?
    private var taskGeneration: UInt64 = 0
    private var isLaunchingSwapper = false
    /// The release being installed without a click, if any.
    private var automaticInstall: ProxLockReleaseManifest?

    private(set) var state: ProxLockUpdateState = .idle {
        didSet {
            if state != oldValue {
                onStateChanged?(state)
            }
        }
    }

    var onStateChanged: ((ProxLockUpdateState) -> Void)?
    var installsAutomatically = false {
        didSet {
            if !installsAutomatically {
                abandonAutomaticInstall()
            }
        }
    }

    /// - Parameter canRestart: Whether ProxLock can restart right now without being asked.
    init(
        fetchManifest: @escaping @Sendable () async throws -> ProxLockReleaseManifest? = { try await ProxLockUpdater.fetchManifest() },
        installSteps: InstallSteps = InstallSteps(),
        canRestart: @escaping () -> Bool,
        onPrepareTerminate: @escaping () -> Void
    ) {
        self.fetchManifest = fetchManifest
        self.installSteps = installSteps
        self.canRestart = canRestart
        self.onPrepareTerminate = onPrepareTerminate
        Task.detached(priority: .utility) {
            Self.cleanupStaleStagingDirectories()
        }
    }

    var currentVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.0.0"
    }

    var currentBuild: Int {
        Int((Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "") ?? 0
    }

    nonisolated static var currentHostOSVersion: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    static var requiredHostArchitecture: String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "unknown"
        #endif
    }

    /// Called every second while ProxLock runs.
    func tick(at now: Date) {
        guard activeTask == nil, !isLaunchingSwapper else { return }
        switch schedule.nextAction(
            at: now,
            state: state,
            installsAutomatically: installsAutomatically,
            canRestart: canRestart()
        ) {
        case .check:
            checkForUpdates(userInitiated: false)
        case .install(let release):
            installUpdate(release, automatically: true)
        case nil:
            break
        }
    }

    func stop() {
        taskGeneration &+= 1
        activeTask?.cancel()
        activeTask = nil
        automaticInstall = nil
    }

    /// Leaves an install that was started with a click alone.
    private func abandonAutomaticInstall() {
        guard let release = automaticInstall, !isLaunchingSwapper else { return }
        stop()
        state = .available(release)
    }

    func handleUserAction() {
        switch state {
        case .available(let release):
            installUpdate(release, automatically: false)
        case .idle, .upToDate, .failed:
            checkForUpdates(userInitiated: true)
        case .checking, .downloading, .verifying, .installing:
            break
        }
    }

    func checkForUpdates(userInitiated: Bool) {
        guard !isLaunchingSwapper else { return }
        switch state {
        case .checking, .downloading, .verifying, .installing:
            return
        case .idle, .upToDate, .available, .failed:
            break
        }

        if userInitiated {
            state = .checking
        }

        let installedVersion = currentVersion
        let installedBuild = currentBuild
        let hostOS = Self.currentHostOSVersion
        let requiredArch = Self.requiredHostArchitecture

        taskGeneration &+= 1
        let gen = taskGeneration
        activeTask?.cancel()
        activeTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.taskGeneration == gen {
                    self.activeTask = nil
                }
            }

            do {
                let manifest = try await self.fetchManifest()
                try Task.checkCancellation()
                guard self.taskGeneration == gen else { return }

                switch manifest?.validateForInstall(
                    currentVersion: installedVersion,
                    currentBuild: installedBuild,
                    hostOSVersion: hostOS,
                    requiredArch: requiredArch
                ) {
                case .success(let validated):
                    self.state = .available(validated.manifest)
                case nil, .failure(.notNewer):
                    self.state = .upToDate
                case .failure(let error):
                    if userInitiated {
                        self.state = .failed(error.localizedDescription)
                    } else if case .checking = self.state {
                        self.state = .idle
                    }
                }
            } catch is CancellationError {
                guard self.taskGeneration == gen else { return }
                if case .checking = self.state {
                    self.state = .idle
                }
            } catch {
                guard !Task.isCancelled, self.taskGeneration == gen else { return }
                if userInitiated {
                    self.state = .failed(error.localizedDescription)
                } else if case .checking = self.state {
                    self.state = .idle
                }
            }
        }
    }

    private func installUpdate(_ release: ProxLockReleaseManifest, automatically: Bool) {
        guard !isLaunchingSwapper else { return }

        let targetAppURL: URL
        do {
            targetAppURL = try installSteps.findInstalledApp()
        } catch {
            state = .failed(error.localizedDescription)
            return
        }

        let validated: ValidatedProxLockRelease
        switch release.validateForInstall(
            currentVersion: currentVersion,
            currentBuild: currentBuild,
            hostOSVersion: Self.currentHostOSVersion,
            requiredArch: Self.requiredHostArchitecture
        ) {
        case .success(let ok):
            validated = ok
        case .failure(let error):
            state = .failed(error.localizedDescription)
            return
        }

        state = .downloading(release, progress: 0)
        taskGeneration &+= 1
        let gen = taskGeneration
        activeTask?.cancel()
        automaticInstall = automatically ? release : nil
        let steps = installSteps
        activeTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.taskGeneration == gen {
                    self.activeTask = nil
                    self.automaticInstall = nil
                }
            }

            var stagingDir: URL?
            var handedOff = false
            defer {
                if !handedOff, let stagingDir {
                    try? FileManager.default.removeItem(at: stagingDir)
                }
            }

            do {
                let dir = try Self.createPrivateStagingDirectory()
                stagingDir = dir
                let zipURL = dir.appendingPathComponent("update.zip", isDirectory: false)

                try await steps.download(validated, zipURL) { [weak self] fraction in
                    Task { @MainActor [weak self] in
                        guard let self,
                              self.taskGeneration == gen,
                              case .downloading(let activeRel, let existing) = self.state,
                              activeRel == release else {
                            return
                        }
                        self.state = .downloading(release, progress: max(existing, fraction))
                    }
                }
                try Task.checkCancellation()
                guard self.taskGeneration == gen else { return }

                self.state = .verifying(release)
                let stagedAppURL = try await Task.detached(priority: .userInitiated) {
                    try steps.verify(validated, zipURL, dir)
                }.value
                try Task.checkCancellation()
                guard self.taskGeneration == gen, !self.isLaunchingSwapper else { return }
                if automatically, !(self.installsAutomatically && self.canRestart()) {
                    self.state = .available(release) // the moment has passed, so try again later
                    return
                }

                self.isLaunchingSwapper = true
                self.state = .installing(release)

                // Spawn detached swap helper FIRST (it waits for our PID to exit before touching
                // TARGET) so a spawn failure never leaves ProxLock's lock engine stopped.
                try steps.launchSwapper(stagedAppURL, targetAppURL, dir)
                handedOff = true
                self.onPrepareTerminate()
                self.logger.info("Handed off update v\(release.version, privacy: .public) to detached swapper")
                steps.quit()
            } catch is CancellationError {
                guard self.taskGeneration == gen else { return }
                self.isLaunchingSwapper = false
                self.state = .available(release)
            } catch {
                guard self.taskGeneration == gen else { return }
                self.isLaunchingSwapper = false
                // Losing the connection is no news during an automatic update: it is tried again later.
                self.state = automatically && error is URLError ? .available(release) : .failed(error.localizedDescription)
            }
        }
    }

    // MARK: - Network Helpers (Strict HTTPS Pinning)

    nonisolated static func makePinnedConfiguration(timeout: TimeInterval) -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = max(timeout, 60)
        return config
    }

    /// Returns `nil` when no release is published: GitHub then answers 404 for the manifest.
    nonisolated static func fetchManifest(
        configuration: URLSessionConfiguration = ProxLockUpdater.makePinnedConfiguration(timeout: 15)
    ) async throws -> ProxLockReleaseManifest? {
        let delegate = PinnedGitHubSessionDelegate(maxBytes: Int64(Self.maxManifestBytes))
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: ProxLockReleaseManifest.manifestURL)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("ProxLock-Updater", forHTTPHeaderField: "User-Agent")

        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ProxLockUpdateError.networkFailure("Invalid update server response.")
        }
        guard http.statusCode != 404 else { return nil }
        guard (200...299).contains(http.statusCode) else {
            throw ProxLockUpdateError.networkFailure("Update check failed (HTTP \(http.statusCode)).")
        }
        if let finalURL = response.url, !ProxLockReleaseManifest.isAllowedRedirectURL(finalURL) {
            throw ProxLockUpdateError.verificationFailed("Update manifest redirected to disallowed host.")
        }
        if response.expectedContentLength > Int64(Self.maxManifestBytes) {
            throw ProxLockUpdateError.verificationFailed("Update manifest exceeds size limit.")
        }
        var data = Data()
        data.reserveCapacity(min(Int(max(0, response.expectedContentLength)), Self.maxManifestBytes))
        for try await byte in bytes {
            if data.count >= Self.maxManifestBytes {
                throw ProxLockUpdateError.verificationFailed("Update manifest exceeds size limit.")
            }
            data.append(byte)
        }
        do {
            return try JSONDecoder().decode(ProxLockReleaseManifest.self, from: data)
        } catch {
            throw ProxLockUpdateError.verificationFailed("Update manifest could not be parsed.")
        }
    }

    nonisolated static func downloadReleaseArchive(
        from url: URL,
        to destinationURL: URL,
        expectedMaxBytes: Int64,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws {
        guard ProxLockReleaseManifest.isAllowedDownloadURL(url) else {
            throw ProxLockUpdateError.verificationFailed("Disallowed download URL.")
        }
        let byteCap = min(expectedMaxBytes, ProxLockReleaseManifest.maxAllowedZipBytes)
        let delegate = PinnedGitHubSessionDelegate(
            maxBytes: byteCap,
            destinationURL: destinationURL,
            onProgress: onProgress
        )
        let session = URLSession(configuration: makePinnedConfiguration(timeout: 30), delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("ProxLock-Updater", forHTTPHeaderField: "User-Agent")

        // Created up front: starting a task in a session that a cancellation already closed would crash.
        let task = session.downloadTask(with: request)
        _ = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
                delegate.setContinuation(continuation)
                task.resume()
            }
        } onCancel: {
            delegate.completeDownload(with: .failure(CancellationError()))
            task.cancel()
        }
    }

    // MARK: - Fail-Closed Local Verification

    private static func validateInstallTargetBundle() throws -> URL {
        let bundleURL = Bundle.main.bundleURL.standardizedFileURL
        guard bundleURL.pathExtension == "app" else {
            throw ProxLockUpdateError.ineligibleInstallLocation(
                "Run ProxLock from /Applications/ProxLock.app to install updates."
            )
        }

        var st = stat()
        guard lstat(bundleURL.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else {
            throw ProxLockUpdateError.ineligibleInstallLocation(
                "Move ProxLock.app to /Applications first to install updates."
            )
        }

        let resolvedPath = bundleURL.resolvingSymlinksInPath().standardizedFileURL.path
        if bundleURL.path.hasPrefix("/Volumes/")
            || resolvedPath.hasPrefix("/Volumes/")
            || bundleURL.path.contains("/AppTranslocation/")
            || resolvedPath.contains("/AppTranslocation/") {
            throw ProxLockUpdateError.ineligibleInstallLocation(
                "Move ProxLock.app to /Applications first to install updates."
            )
        }

        let parentDir = bundleURL.deletingLastPathComponent()
        guard Darwin.access(parentDir.path, W_OK | X_OK) == 0,
              FileManager.default.isWritableFile(atPath: parentDir.path),
              Darwin.access(bundleURL.path, W_OK) == 0 else {
            throw ProxLockUpdateError.ineligibleInstallLocation(
                "Move ProxLock.app to /Applications first to install updates."
            )
        }
        return bundleURL
    }

    private static func createPrivateStagingDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
            "\(Self.stagingDirectoryPrefix)\(UUID().uuidString)",
            isDirectory: true
        )
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: NSNumber(value: 0o700)]
        )
        guard chmod(dir.path, mode_t(0o700)) == 0 else {
            try? FileManager.default.removeItem(at: dir)
            throw ProxLockUpdateError.verificationFailed("Could not lock down staging permissions.")
        }
        return dir
    }

    private nonisolated static func cleanupStaleStagingDirectories() {
        let tempDir = FileManager.default.temporaryDirectory
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: tempDir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }
        let cutoff = Date().addingTimeInterval(-600)
        for url in entries where url.lastPathComponent.hasPrefix(Self.stagingDirectoryPrefix) {
            var st = stat()
            guard lstat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { continue }
            let modDate = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if modDate < cutoff {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    private nonisolated static func verifyAndExtractUpdate(
        zipURL: URL,
        stagingDir: URL,
        validated: ValidatedProxLockRelease,
        hostOSVersion: String
    ) throws -> URL {
        let release = validated.manifest

        // 1) Exact regular-file size check
        var zipStat = stat()
        guard lstat(zipURL.path, &zipStat) == 0, (zipStat.st_mode & S_IFMT) == S_IFREG else {
            throw ProxLockUpdateError.verificationFailed("Downloaded update archive is invalid.")
        }
        guard Int64(zipStat.st_size) == release.sizeBytes else {
            throw ProxLockUpdateError.verificationFailed("Downloaded size does not match release manifest.")
        }

        // 2) Streaming SHA-256 verification
        let actualSHA = try streamingSHA256Hex(of: zipURL)
        guard actualSHA == validated.sha256Hex else {
            throw ProxLockUpdateError.verificationFailed("Downloaded update failed SHA-256 verification.")
        }

        // 3) Clean extraction with ditto into private 0700 directory
        let extractDir = stagingDir.appendingPathComponent("extract", isDirectory: true)
        try FileManager.default.createDirectory(
            at: extractDir,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: NSNumber(value: 0o700)]
        )
        guard try runTool("/usr/bin/ditto", arguments: ["-x", "-k", zipURL.path, extractDir.path]) == 0 else {
            throw ProxLockUpdateError.toolFailed("Archive extraction failed.")
        }

        // 4) Real ProxLock.app directory + zero escaping/absolute symlinks
        let stagedApp = extractDir.appendingPathComponent("ProxLock.app", isDirectory: true)
        guard isRealDirectory(stagedApp) else {
            throw ProxLockUpdateError.verificationFailed("Archive did not contain ProxLock.app.")
        }
        try verifyNoEscapingSymlinks(in: stagedApp)

        // 5) Info.plist verification
        let contentsDir = stagedApp.appendingPathComponent("Contents", isDirectory: true)
        let infoPlistURL = contentsDir.appendingPathComponent("Info.plist", isDirectory: false)
        guard isRealDirectory(contentsDir), isRealRegularFile(infoPlistURL) else {
            throw ProxLockUpdateError.verificationFailed("Extracted app is missing Info.plist.")
        }
        let plistData = try Data(contentsOf: infoPlistURL)
        guard let plist = try PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any] else {
            throw ProxLockUpdateError.verificationFailed("Extracted Info.plist is unreadable.")
        }
        guard (plist["CFBundleIdentifier"] as? String) == ProxLockReleaseManifest.expectedBundleID,
              (plist["CFBundleShortVersionString"] as? String) == release.version,
              Int((plist["CFBundleVersion"] as? String) ?? "") == release.build,
              (plist["CFBundleExecutable"] as? String) == ProxLockReleaseManifest.expectedExecutableName else {
            throw ProxLockUpdateError.verificationFailed("Extracted Info.plist does not match release manifest.")
        }
        if let minSys = plist["LSMinimumSystemVersion"] as? String,
           let cmp = ProxLockReleaseManifest.compareVersions(hostOSVersion, minSys),
           cmp < 0 {
            throw ProxLockUpdateError.verificationFailed("Update requires macOS \(minSys) or newer.")
        }

        // 6) Verify Mach-O arm64 slice
        let macOSDir = contentsDir.appendingPathComponent("MacOS", isDirectory: true)
        let execURL = macOSDir.appendingPathComponent(ProxLockReleaseManifest.expectedExecutableName, isDirectory: false)
        guard isRealDirectory(macOSDir), isRealRegularFile(execURL) else {
            throw ProxLockUpdateError.verificationFailed("Extracted app is missing executable.")
        }
        guard containsARM64Code(execURL) else {
            throw ProxLockUpdateError.verificationFailed("Update binary lacks required arm64 slice.")
        }

        // 7) Cryptographic Apple-anchored signature verification via Security.framework:
        //    verifies stagedApp against BOTH an explicit Apple-anchored requirement pinned to
        //    identifier + TeamIdentifier AND the running app's own Designated Requirement
        //    (blocks forged self-signed certs and preserves Login Keychain ACL + TCC continuity).
        try verifyCryptographicCodeSignature(of: stagedApp)

        // Defense-in-depth strict deep verification via codesign CLI.
        guard try runTool("/usr/bin/codesign", arguments: ["--verify", "--deep", "--strict", stagedApp.path]) == 0 else {
            throw ProxLockUpdateError.verificationFailed("Code signature integrity verification failed.")
        }

        // 8) Strip quarantine attribute if present
        _ = try? runTool("/usr/bin/xattr", arguments: ["-dr", "com.apple.quarantine", stagedApp.path])

        return stagedApp
    }

    private nonisolated static func verifyCryptographicCodeSignature(of stagedApp: URL) throws {
        var staticCodeRef: SecStaticCode?
        let createStatus = SecStaticCodeCreateWithPath(stagedApp as CFURL, [], &staticCodeRef)
        guard createStatus == errSecSuccess, let staticCode = staticCodeRef else {
            throw ProxLockUpdateError.verificationFailed("Could not inspect update code signature.")
        }

        let strictFlags = SecCSFlags(
            rawValue: kSecCSStrictValidate | kSecCSCheckNestedCode | kSecCSCheckAllArchitectures
        )

        // 1) Inspect the running app's own code identity, Team Identifier, and Designated Requirement
        // (fail-closed: requires a valid non-empty Apple Team ID on the running app, and pins updates
        // to the same Apple-anchored Team ID and Designated Requirement to preserve Keychain/TCC ACLs).
        var selfCodeRef: SecCode?
        guard SecCodeCopySelf([], &selfCodeRef) == errSecSuccess, let selfCode = selfCodeRef else {
            throw ProxLockUpdateError.verificationFailed("Could not inspect running app code identity.")
        }
        var selfStaticRef: SecStaticCode?
        guard SecCodeCopyStaticCode(selfCode, [], &selfStaticRef) == errSecSuccess,
              let selfStaticCode = selfStaticRef else {
            throw ProxLockUpdateError.verificationFailed("Could not resolve running app static code.")
        }
        var selfInfoRef: CFDictionary?
        guard SecCodeCopySigningInformation(
            selfStaticCode,
            SecCSFlags(rawValue: kSecCSSigningInformation),
            &selfInfoRef
        ) == errSecSuccess,
              let selfInfo = selfInfoRef as? [String: Any],
              let expectedTeamID = selfInfo[kSecCodeInfoTeamIdentifier as String] as? String,
              expectedTeamID.count == 10,
              expectedTeamID.unicodeScalars.allSatisfy({ ($0 >= "A" && $0 <= "Z") || ($0 >= "0" && $0 <= "9") }) else {
            throw ProxLockUpdateError.verificationFailed("Running app lacks a valid Apple Team Identifier; automatic updates require a team-signed build.")
        }

        // 2) Explicit Apple-anchored requirement pinned to bundle identifier + running app's Team ID.
        let appleAnchoredReqString = "anchor apple generic and identifier \"\(ProxLockReleaseManifest.expectedBundleID)\" and certificate leaf[subject.OU] = \"\(expectedTeamID)\""
        var appleReqRef: SecRequirement?
        guard SecRequirementCreateWithString(appleAnchoredReqString as CFString, [], &appleReqRef) == errSecSuccess,
              let appleReq = appleReqRef else {
            throw ProxLockUpdateError.verificationFailed("Could not build Apple-anchored signature requirement.")
        }
        guard SecStaticCodeCheckValidity(staticCode, strictFlags, appleReq) == errSecSuccess else {
            throw ProxLockUpdateError.verificationFailed("Update failed Apple-anchored code signature verification.")
        }

        // 3) Running app's own Designated Requirement (preserves Keychain ACL and TCC identity).
        var selfReqRef: SecRequirement?
        guard SecCodeCopyDesignatedRequirement(selfStaticCode, [], &selfReqRef) == errSecSuccess,
              let selfReq = selfReqRef else {
            throw ProxLockUpdateError.verificationFailed("Could not read running app designated requirement.")
        }
        guard SecStaticCodeCheckValidity(staticCode, strictFlags, selfReq) == errSecSuccess else {
            throw ProxLockUpdateError.verificationFailed("Update signature does not match current app signing identity.")
        }

        // 4) Inspect candidate signing dictionary for Identifier, TeamIdentifier, and Hardened Runtime flag.
        var infoRef: CFDictionary?
        guard SecCodeCopySigningInformation(
            staticCode,
            SecCSFlags(rawValue: kSecCSSigningInformation),
            &infoRef
        ) == errSecSuccess,
              let info = infoRef as? [String: Any] else {
            throw ProxLockUpdateError.verificationFailed("Could not read update signing metadata.")
        }

        let identifier = info[kSecCodeInfoIdentifier as String] as? String
        let teamID = info[kSecCodeInfoTeamIdentifier as String] as? String
        let flagsNumber = info[kSecCodeInfoFlags as String] as? NSNumber
        let codeFlags = flagsNumber?.uint32Value ?? 0
        let hasHardenedRuntime = (codeFlags & SecCodeSignatureFlags.runtime.rawValue) != 0

        guard identifier == ProxLockReleaseManifest.expectedBundleID,
              teamID == expectedTeamID,
              hasHardenedRuntime else {
            throw ProxLockUpdateError.verificationFailed("Update signature identity or hardened runtime flag mismatch.")
        }
    }

    private nonisolated static func streamingSHA256Hex(of fileURL: URL) throws -> String {
        var hasher = SHA256()
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        while true {
            let chunk = try handle.read(upToCount: 65_536)
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private nonisolated static func verifyNoEscapingSymlinks(in appBundleURL: URL) throws {
        let canonicalRoot = appBundleURL.resolvingSymlinksInPath().standardizedFileURL.path
        let rootPrefix = canonicalRoot.hasSuffix("/") ? canonicalRoot : canonicalRoot + "/"

        guard let enumerator = FileManager.default.enumerator(
            at: appBundleURL,
            includingPropertiesForKeys: [.isSymbolicLinkKey],
            options: []
        ) else {
            throw ProxLockUpdateError.verificationFailed("Could not inspect extracted app contents.")
        }

        for case let itemURL as URL in enumerator {
            var st = stat()
            guard lstat(itemURL.path, &st) == 0 else {
                throw ProxLockUpdateError.verificationFailed("Could not stat extracted entry.")
            }
            if (st.st_mode & S_IFMT) == S_IFLNK {
                let rawTarget = try FileManager.default.destinationOfSymbolicLink(atPath: itemURL.path)
                if rawTarget.hasPrefix("/") {
                    throw ProxLockUpdateError.verificationFailed("Archive contains disallowed absolute symlink.")
                }
                let logicalTarget = itemURL
                    .deletingLastPathComponent()
                    .appendingPathComponent(rawTarget)
                    .standardizedFileURL
                    .path
                let resolvedTarget = itemURL.resolvingSymlinksInPath().standardizedFileURL.path
                let logicalOK = (logicalTarget == canonicalRoot || logicalTarget.hasPrefix(rootPrefix))
                let resolvedOK = (resolvedTarget == canonicalRoot || resolvedTarget.hasPrefix(rootPrefix))
                if !logicalOK || !resolvedOK {
                    throw ProxLockUpdateError.verificationFailed("Archive contains escaping symlink.")
                }
            }
        }
    }

    private nonisolated static func isRealDirectory(_ url: URL) -> Bool {
        var st = stat()
        return lstat(url.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
    }

    private nonisolated static func isRealRegularFile(_ url: URL) -> Bool {
        var st = stat()
        return lstat(url.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG
    }

    /// Reads the Mach-O header directly: `/usr/bin/lipo` only works with Apple's developer tools installed.
    nonisolated static func containsARM64Code(_ executable: URL) -> Bool {
        let architectures = CFBundleCopyExecutableArchitecturesForURL(executable as CFURL) as? [Int]
        return architectures?.contains(kCFBundleExecutableArchitectureARM64) ?? false
    }

    /// Runs a tool that ships with macOS and returns its exit code.
    private nonisolated static func runTool(_ executable: String, arguments: [String]) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    private static func openBoundedDiagnosticLogFD() -> Int32 {
        let logsDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
        guard isRealDirectory(logsDir) else {
            return Darwin.open("/dev/null", O_WRONLY | O_CLOEXEC)
        }

        let logURL = logsDir.appendingPathComponent("ProxLock-updater.log", isDirectory: false)
        var st = stat()
        var openFlags = O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK
        if lstat(logURL.path, &st) == 0 {
            guard (st.st_mode & S_IFMT) == S_IFREG else {
                return Darwin.open("/dev/null", O_WRONLY | O_CLOEXEC)
            }
            if st.st_size >= maxDiagnosticLogBytes {
                openFlags = O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK
            }
        }

        let fd = Darwin.open(logURL.path, openFlags, mode_t(0o600))
        guard fd >= 0 else {
            return Darwin.open("/dev/null", O_WRONLY | O_CLOEXEC)
        }
        var fst = stat()
        guard fstat(fd, &fst) == 0, (fst.st_mode & S_IFMT) == S_IFREG else {
            Darwin.close(fd)
            return Darwin.open("/dev/null", O_WRONLY | O_CLOEXEC)
        }
        let flags = fcntl(fd, F_GETFL)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags & ~O_NONBLOCK)
        }
        if fd <= STDERR_FILENO {
            let dupFD = fcntl(fd, F_DUPFD_CLOEXEC, STDERR_FILENO + 1)
            Darwin.close(fd)
            return dupFD >= 0 ? dupFD : Darwin.open("/dev/null", O_WRONLY | O_CLOEXEC)
        }
        return fd
    }

    private static func spawnDetachedSwapHelper(
        parentPid: Int32,
        stagedApp: URL,
        targetApp: URL,
        stagingDir: URL
    ) throws {
        let tempRoot = FileManager.default.temporaryDirectory.standardizedFileURL.path
        let tempPrefix = tempRoot.hasSuffix("/") ? tempRoot : tempRoot + "/"
        let stagedDirPath = stagingDir.standardizedFileURL.path
        guard stagedDirPath.hasPrefix(tempPrefix),
              stagingDir.lastPathComponent.hasPrefix(Self.stagingDirectoryPrefix) else {
            throw ProxLockUpdateError.verificationFailed("Unsafe staging path detected.")
        }

        let logFD = openBoundedDiagnosticLogFD()
        defer {
            if logFD >= 0 { Darwin.close(logFD) }
        }

        var fileActions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&fileActions) == 0 else {
            throw ProxLockUpdateError.toolFailed("Failed to initialize swap helper.")
        }
        defer { posix_spawn_file_actions_destroy(&fileActions) }

        guard posix_spawn_file_actions_addopen(&fileActions, STDIN_FILENO, "/dev/null", O_RDONLY, 0) == 0 else {
            throw ProxLockUpdateError.toolFailed("Failed to configure swap helper stdin.")
        }
        if logFD >= 0 {
            guard posix_spawn_file_actions_adddup2(&fileActions, logFD, STDOUT_FILENO) == 0,
                  posix_spawn_file_actions_adddup2(&fileActions, logFD, STDERR_FILENO) == 0 else {
                throw ProxLockUpdateError.toolFailed("Failed to attach swap helper log.")
            }
        } else {
            guard posix_spawn_file_actions_addopen(&fileActions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0) == 0,
                  posix_spawn_file_actions_addopen(&fileActions, STDERR_FILENO, "/dev/null", O_WRONLY, 0) == 0 else {
                throw ProxLockUpdateError.toolFailed("Failed to configure swap helper stdio.")
            }
        }

        var attr: posix_spawnattr_t?
        guard posix_spawnattr_init(&attr) == 0 else {
            throw ProxLockUpdateError.toolFailed("Failed to initialize swap helper attributes.")
        }
        defer { posix_spawnattr_destroy(&attr) }

        let spawnFlags = Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT)
        guard posix_spawnattr_setflags(&attr, spawnFlags) == 0 else {
            throw ProxLockUpdateError.toolFailed("Failed to configure detached swap session.")
        }

        let argvStrings = [
            "/bin/sh",
            "-c",
            Self.swapScript,
            "_",
            String(parentPid),
            stagedApp.path,
            targetApp.path,
            stagingDir.path
        ]
        let envStrings = [
            "PATH=/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME=\(FileManager.default.homeDirectoryForCurrentUser.path)"
        ]

        var cArgv: [UnsafeMutablePointer<CChar>?] = argvStrings.map { strdup($0) }
        cArgv.append(nil)
        defer { for ptr in cArgv { free(ptr) } }

        var cEnv: [UnsafeMutablePointer<CChar>?] = envStrings.map { strdup($0) }
        cEnv.append(nil)
        defer { for ptr in cEnv { free(ptr) } }

        var childPid: pid_t = 0
        let status = posix_spawn(&childPid, "/bin/sh", &fileActions, &attr, &cArgv, &cEnv)
        guard status == 0 else {
            throw ProxLockUpdateError.toolFailed("Failed to launch update swapper (errno \(status)).")
        }
    }
}
