import Foundation
import Testing
@testable import ProxLockCore

@Suite("SecureMemory")
struct SecureMemoryTests {
    @Test("Wipes source array and redacts descriptions")
    func wipesSourceArrayAndRedactsDescriptions() {
        var raw = Array("TopSecret!".utf8)
        let secure = SecureBytes(utf8Bytes: &raw)

        #expect(raw.isEmpty)
        #expect(secure.count == 10)
        #expect(secure.description == "<SecureBytes redacted>")
        #expect(secure.debugDescription == "<SecureBytes redacted>")

        secure.wipe()
        #expect(secure.isEmpty)
        #expect(secure.count == 0)
    }

    @Test("Splits UTF-8 including non-BMP surrogate pairs cleanly into UTF-16 scalar chunks")
    func splitsUTF16SurrogatePairsCleanly() throws {
        // Includes ASCII, accented Latin (BMP), and a 4-byte emoji (UTF-16 surrogate pair).
        var raw = Array("Aé🔐".utf8)
        let secure = SecureBytes(utf8Bytes: &raw)
        var chunks = try #require(secure.extractUTF16ScalarChunks())

        #expect(chunks.count == 3)
        #expect(chunks[0] == [0x0041]) // 'A'
        #expect(chunks[1] == [0x00E9]) // 'é'
        #expect(chunks[2].count == 2)  // Surrogate pair kept intact
        #expect(chunks[2] == Array("🔐".utf16))

        for i in chunks.indices {
            SecureBytes.wipeUInt16Array(&chunks[i])
            #expect(chunks[i].isEmpty)
        }
        secure.wipe()
    }

    @Test("Rejects invalid UTF-8 cleanly")
    func rejectsInvalidUTF8() {
        var invalid: [UInt8] = [0xFF, 0xFE, 0xFD]
        let secure = SecureBytes(utf8Bytes: &invalid)
        #expect(secure.extractUTF16ScalarChunks() == nil)
        secure.wipe()
    }
}
