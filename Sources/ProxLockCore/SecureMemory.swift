import Darwin
import Foundation

/// A heap-allocated sensitive byte buffer that is guaranteed to be zeroized with `memset_s`
/// on explicit `wipe()` and on `deinit`. Never exposes contents via `description`.
public final class SecureBytes: CustomStringConvertible, CustomDebugStringConvertible, @unchecked Sendable {
    private var storage: UnsafeMutablePointer<UInt8>?
    public private(set) var count: Int
    private let capacity: Int

    public init(copying bytes: UnsafeRawBufferPointer) {
        let len = bytes.count
        self.count = len
        self.capacity = max(len, 1)
        let ptr = UnsafeMutablePointer<UInt8>.allocate(capacity: self.capacity)
        ptr.initialize(repeating: 0, count: self.capacity)
        if len > 0, let base = bytes.baseAddress {
            memcpy(ptr, base, len)
        }
        self.storage = ptr
    }

    public convenience init(utf8Bytes: inout [UInt8]) {
        let copy: SecureBytes = utf8Bytes.withUnsafeBytes { raw in
            SecureBytes(copying: raw)
        }
        Self.wipeArray(&utf8Bytes)
        self.init(adopting: copy)
    }

    private init(adopting other: SecureBytes) {
        self.storage = other.storage
        self.count = other.count
        self.capacity = other.capacity
        other.storage = nil
        other.count = 0
    }

    deinit {
        wipe()
    }

    public var isEmpty: Bool {
        count == 0
    }

    public func withUnsafeBytes<R>(_ body: (UnsafeRawBufferPointer) throws -> R) rethrows -> R {
        guard let ptr = storage, count > 0 else {
            return try body(UnsafeRawBufferPointer(start: nil, count: 0))
        }
        return try body(UnsafeRawBufferPointer(start: ptr, count: count))
    }

    public func wipe() {
        guard let ptr = storage else { return }
        _ = memset_s(ptr, capacity, 0, capacity)
        ptr.deallocate()
        storage = nil
        count = 0
    }

    public static func wipeArray(_ array: inout [UInt8]) {
        guard !array.isEmpty else { return }
        let byteCount = array.count
        array.withUnsafeMutableBytes { raw in
            if let base = raw.baseAddress {
                _ = memset_s(base, byteCount, 0, byteCount)
            }
        }
        array.removeAll(keepingCapacity: false)
    }

    public static func wipeUInt16Array(_ array: inout [UInt16]) {
        guard !array.isEmpty else { return }
        let byteCount = array.count * MemoryLayout<UInt16>.stride
        array.withUnsafeMutableBytes { raw in
            if let base = raw.baseAddress {
                _ = memset_s(base, byteCount, 0, byteCount)
            }
        }
        array.removeAll(keepingCapacity: false)
    }

    public static func wipeMutableData(_ data: inout Data) {
        guard !data.isEmpty else { return }
        let byteCount = data.count
        data.withUnsafeMutableBytes { raw in
            if let base = raw.baseAddress {
                _ = memset_s(base, byteCount, 0, byteCount)
            }
        }
        data.removeAll(keepingCapacity: false)
    }

    /// Converts UTF-8 bytes into UTF-16 code units grouped by Unicode scalar (keeping surrogate
    /// pairs together) so `CGEvent.keyboardSetUnicodeString` injects each character safely without
    /// ever splitting a surrogate pair. Callers must wipe each returned chunk with `wipeUInt16Array`.
    public func extractUTF16ScalarChunks() -> [[UInt16]]? {
        guard let ptr = storage, count > 0 else { return [] }
        let buffer = UnsafeBufferPointer(start: ptr, count: count)
        var decoder = UTF8()
        var iterator = buffer.makeIterator()
        var chunks: [[UInt16]] = []

        while true {
            switch decoder.decode(&iterator) {
            case let .scalarValue(scalar):
                chunks.append(Array(scalar.utf16))
            case .emptyInput:
                return chunks
            case .error:
                for i in chunks.indices {
                    Self.wipeUInt16Array(&chunks[i])
                }
                return nil
            }
        }
    }

    public var description: String { "<SecureBytes redacted>" }
    public var debugDescription: String { "<SecureBytes redacted>" }
}
