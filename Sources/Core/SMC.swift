import Foundation
import IOKit

/// A four-character SMC key such as `TCMz`, as the SMC numbers it (the characters big-endian in a UInt32).
public struct SMCKey: Hashable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let code: UInt32

    public init(code: UInt32) { self.code = code }

    /// A name that isn't four bytes (`F10Md`, from a fan count the SMC got wrong) names no key: code 0, which no SMC
    /// has and `SMC.writable` refuses. Nothing on the way to a release may trap on what the hardware says.
    public init(_ name: String) {
        code = name.utf8.count == 4 ? name.utf8.reduce(0) { $0 << 8 | UInt32($1) } : 0
    }

    public init(stringLiteral name: String) { self.init(name) }

    public var description: String {
        String(decoding: (0..<4).map { UInt8(truncatingIfNeeded: code >> (24 - 8 * $0)) }, as: UTF8.self)
    }

    /// Fan `index`'s key with the given suffix: `fan(0, "Ac")` is `F0Ac`.
    public static func fan(_ index: Int, _ suffix: String) -> SMCKey { SMCKey("F\(index)\(suffix)") }
}

/// A key's size in bytes, its type (itself a four-character code, `flt `, `ui8 `…) and attribute bits.
public struct SMCKeyInfo: Equatable, Sendable {
    public var size: Int
    public var type: SMCKey
    public var attributes: UInt8

    public init(size: Int, type: SMCKey, attributes: UInt8 = 0x80) {
        self.size = size
        self.type = type
        self.attributes = attributes
    }

    public static let float: SMCKey = "flt "
    public static let uint8: SMCKey = "ui8 "
}

/// What Bluezone needs of the SMC: key information, reads, enumeration, and writes to the fan keys. `SMC` is the
/// machine's; the tests use a simulated one.
public protocol SMCAccess: AnyObject {
    func info(_ key: SMCKey) -> SMCKeyInfo?
    /// The key's raw bytes (as many as its size), `nil` if it can't be read.
    func read(_ key: SMCKey) -> [UInt8]?
    /// Writes a key's raw bytes and returns the SMC's result: 0 is success. Only fan mode and target keys are ever
    /// written (`SMC.writable`).
    func write(_ key: SMCKey, _ bytes: [UInt8]) -> UInt8
    /// The number of keys, for enumeration.
    func keyCount() -> Int
    func key(at index: Int) -> SMCKey?
}

public extension SMCAccess {
    /// A `flt` key's value, `nil` if this Mac doesn't have it, it has another type, or it isn't a finite number.
    func float(_ key: SMCKey) -> Double? {
        guard let info = info(key), info.type == SMCKeyInfo.float, info.size == 4, let bytes = read(key),
              bytes.count >= 4 else { return nil }
        let value = Double(SMCValue.float(bytes))
        return value.isFinite ? value : nil
    }

    /// A `ui8` key's value.
    func byte(_ key: SMCKey) -> UInt8? {
        guard let info = info(key), info.type == SMCKeyInfo.uint8, info.size == 1, let bytes = read(key),
              let byte = bytes.first else { return nil }
        return byte
    }

    /// Writes a `flt` key, refusing a key of another type.
    func write(_ key: SMCKey, float value: Double) -> UInt8 {
        guard let info = info(key), info.type == SMCKeyInfo.float, info.size == 4 else { return SMC.refused }
        return write(key, SMCValue.bytes(Float(value)))
    }

    /// Writes a `ui8` key, refusing a key of another type.
    func write(_ key: SMCKey, byte value: UInt8) -> UInt8 {
        guard let info = info(key), info.type == SMCKeyInfo.uint8, info.size == 1 else { return SMC.refused }
        return write(key, [value])
    }

    /// Every key, in the SMC's order.
    func allKeys() -> [SMCKey] { (0..<keyCount()).compactMap { key(at: $0) } }

    /// Fan <index>'s mode key as a `ui8`: `F<i>Md`, or `F<i>md` on generations that spell it so. `nil` past fan 10,
    /// which no four-character key can number.
    func modeKey(_ index: Int) -> SMCKey? {
        guard (0..<10).contains(index) else { return nil }
        return [SMCKey.fan(index, "Md"), .fan(index, "md")].first {
            info($0).map { $0.type == SMCKeyInfo.uint8 && $0.size == 1 } == true
        }
    }

    /// Hands fans to macOS by their mode keys: mode 0 written to each, whatever it reads (a mode 1 written earlier may
    /// not show yet), then read back every 100 ms until every one has read 0 five times in a row. A round with no
    /// such run in 2 s (a mode read anything else, or couldn't be read) is followed by another: up to 3, 0.5 s and
    /// 1 s apart, at most about 7.5 s in all. Returns whether they settled at 0. The controller, the guard and the
    /// commands all release through here.
    func release(modes: [SMCKey], wait: (Double) -> Void) -> Bool {
        for round in 0..<3 {
            if round > 0 { wait(0.5 * Double(round)) }
            for mode in modes { _ = write(mode, byte: 0) }
            var zeros = 0
            for _ in 0..<20 {
                wait(0.1)
                zeros = modes.allSatisfy({ byte($0) == 0 }) ? zeros + 1 : 0
                if zeros == 5 { return true }
            }
        }
        return false
    }
}

/// How SMC values are laid out: `flt` little-endian IEEE single, integers big-endian.
public enum SMCValue {
    public static func float(_ bytes: [UInt8]) -> Float {
        Float(bitPattern: UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24)
    }

    public static func bytes(_ value: Float) -> [UInt8] {
        let bits = value.bitPattern
        return (0..<4).map { UInt8(truncatingIfNeeded: bits >> (8 * $0)) }
    }

    /// An unsigned integer of 1 to 8 bytes, big-endian.
    public static func unsigned(_ bytes: [UInt8]) -> UInt64 {
        bytes.prefix(8).reduce(0) { $0 << 8 | UInt64($1) }
    }
}

/// The machine's System Management Controller, through the `AppleSMC` user client. Reading needs no privilege;
/// writing needs root and is limited to fan mode (`F0Md`, `F0md`) and fan target (`F0Tg`) keys. Not thread-safe:
/// each queue that uses the SMC opens its own.
public final class SMC: SMCAccess {
    /// The result of a write that wasn't attempted: a key outside `writable`, a type mismatch, or not root.
    public static let refused: UInt8 = 0xff
    /// The result of a write the kernel call itself failed.
    public static let failed: UInt8 = 0xfe

    private var connection: io_connect_t = 0
    private var cache: [SMCKey: SMCKeyInfo] = [:]

    public init?() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }
        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == KERN_SUCCESS else { return nil }
    }

    deinit { IOServiceClose(connection) }

    /// The only keys a write may name: a fan's mode or target.
    public static func writable(_ key: SMCKey) -> Bool {
        let name = Array(key.description.utf8)
        guard name[0] == UInt8(ascii: "F"), (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(name[1]) else { return false }
        let suffix = String(decoding: name[2...], as: UTF8.self)
        return suffix == "Md" || suffix == "md" || suffix == "Tg"
    }

    // The kernel's SMCKeyData_t, 80 bytes, built by offset (Swift's layout of the C struct differs): key at 0,
    // keyInfo.dataSize at 28, keyInfo.dataType at 32, keyInfo.dataAttributes at 36, result at 40, data8 (the
    // command) at 42, data32 (an index) at 44, bytes at 48.
    private enum Command: UInt8 { case read = 5, write = 6, keyAtIndex = 8, keyInfo = 9 }

    public func info(_ key: SMCKey) -> SMCKeyInfo? {
        if let known = cache[key] { return known }
        var input = [UInt8](repeating: 0, count: 80)
        Self.put(key.code, into: &input, at: 0)
        input[42] = Command.keyInfo.rawValue
        guard let output = call(input), output[40] == 0 else { return nil }
        let info = SMCKeyInfo(size: Int(Self.get(output, at: 28)), type: SMCKey(code: Self.get(output, at: 32)),
                              attributes: output[36])
        cache[key] = info
        return info
    }

    public func read(_ key: SMCKey) -> [UInt8]? {
        guard let info = info(key), (1...32).contains(info.size) else { return nil }
        var input = [UInt8](repeating: 0, count: 80)
        Self.put(key.code, into: &input, at: 0)
        Self.put(UInt32(info.size), into: &input, at: 28)
        input[42] = Command.read.rawValue
        guard let output = call(input), output[40] == 0 else { return nil }
        return Array(output[48..<48 + info.size])
    }

    public func write(_ key: SMCKey, _ bytes: [UInt8]) -> UInt8 {
        guard Self.writable(key), geteuid() == 0, let info = info(key), info.size == bytes.count,
              (1...32).contains(bytes.count) else { return Self.refused }
        var input = [UInt8](repeating: 0, count: 80)
        Self.put(key.code, into: &input, at: 0)
        Self.put(UInt32(info.size), into: &input, at: 28)
        input[42] = Command.write.rawValue
        input.replaceSubrange(48..<48 + bytes.count, with: bytes)
        guard let output = call(input) else { return Self.failed }
        return output[40]
    }

    public func keyCount() -> Int {
        guard let bytes = read("#KEY") else { return 0 }
        return Int(min(SMCValue.unsigned(bytes), 65536))                // a count the SMC got wrong isn't a trap
    }

    public func key(at index: Int) -> SMCKey? {
        var input = [UInt8](repeating: 0, count: 80)
        Self.put(UInt32(index), into: &input, at: 44)
        input[42] = Command.keyAtIndex.rawValue
        guard let output = call(input), output[40] == 0 else { return nil }
        return SMCKey(code: Self.get(output, at: 0))
    }

    private func call(_ input: [UInt8]) -> [UInt8]? {
        var output = [UInt8](repeating: 0, count: 80)
        var size = 80
        let result = input.withUnsafeBytes { i in
            output.withUnsafeMutableBytes { o in
                IOConnectCallStructMethod(connection, 2, i.baseAddress, 80, o.baseAddress, &size)
            }
        }
        return result == KERN_SUCCESS ? output : nil
    }

    private static func put(_ value: UInt32, into bytes: inout [UInt8], at offset: Int) {
        withUnsafeBytes(of: value) { for (index, byte) in $0.enumerated() { bytes[offset + index] = byte } }
    }

    private static func get(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        bytes[offset..<offset + 4].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
    }
}
