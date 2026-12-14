import Foundation

/// The SMC's fans and sensors as text, read-only: for `bluezoned probe` and a failed fan check's report.
public enum Probe {
    public static func fans(_ smc: SMCAccess) -> [String] {
        let count = smc.byte("FNum")
        var lines = ["Fans (FNum): \(count.map(String.init) ?? "absent")"]
        for index in 0..<Int(min(count ?? 0, 4)) {
            for suffix in ["Ac", "Tg", "Mn", "Mx", "Md", "md"] { lines.append("  " + describe(.fan(index, suffix), smc)) }
        }
        return lines + ["  " + describe("Ftst", smc)]
    }

    public static func sensors(_ smc: SMCAccess) -> [String] {
        ["Temperatures and power:"] + (["TCMz", "TCMb", "TPDX", "TH0x", "TVA0", "PSTR"] as [SMCKey]).map { "  " + describe($0, smc) }
    }

    /// One key: name, type, size, attributes and value, or why there's no value.
    static func describe(_ key: SMCKey, _ smc: SMCAccess) -> String {
        guard let info = smc.info(key) else { return "\(key)  absent" }
        let head = "\(key)  \(info.type.description.trimmingCharacters(in: .whitespaces))  \(info.size)  "
            + "attr 0x\(String(info.attributes, radix: 16))"
        guard let bytes = smc.read(key) else { return head + "  unreadable" }
        let value = switch info.type {
        case SMCKeyInfo.float where bytes.count == 4: Double(SMCValue.float(bytes)).formatted(.number.grouping(.never).precision(.fractionLength(0...3)))
        case "ui8 ", "ui16", "ui32", "flag": String(SMCValue.unsigned(bytes))
        default: bytes.map { String(format: "%02x", $0) }.joined()
        }
        return head + "  " + value
    }

    /// A string from `sysctl`: `hw.model`, `kern.osversion` (macOS's build).
    public static func sysctl(_ name: String) -> String {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return "unknown" }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctlbyname(name, &bytes, &size, nil, 0) == 0 else { return "unknown" }
        return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }
}
