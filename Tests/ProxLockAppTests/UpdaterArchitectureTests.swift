import Foundation
import Testing
@testable import ProxLockApp

@Suite("ProxLockUpdater architecture check")
struct UpdaterArchitectureTests {
    @Test("Recognizes arm64 code and rejects a file that is not a program")
    func detectsARM64Code() {
        #expect(ProxLockUpdater.containsARM64Code(URL(fileURLWithPath: "/usr/bin/codesign")))
        #expect(!ProxLockUpdater.containsARM64Code(URL(fileURLWithPath: "/etc/hosts")))
    }
}
