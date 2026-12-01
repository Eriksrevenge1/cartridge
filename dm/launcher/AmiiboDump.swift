// An amiibo dump's checks for Cartridge's collection (Amiibo.swift), apart so the test (tests/amiibo_check.swift) compiles it alone: the reader's check
// (dm/host/hle_sdk16.c dm_amiibo_scan, dm/host/amiibo_dir.h) and a file name from a figure's name
import Foundation

enum AmiiboDump {
    /// The model ID of a dump the reader takes (dm_amiibo_scan's check), nil for anything else
    static func model(of data: Data) -> String? {
        guard data.count >= 520, data.count <= 4096 else { return nil }
        let b = [UInt8](data.prefix(0x60))
        guard b[0x0C] == 0xF1, b[0x0D] == 0x10, b[0x0E] == 0xFF, b[0x0F] == 0xEE, b[0x5B] == 0x02 else { return nil }
        return b[0x54...0x5B].map { String(format: "%02x", $0) }.joined()
    }

    /// A file name from a figure's name: no path separators or leading dots, at most 80 characters
    static func fileName(_ name: String) -> String {
        var s = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-").trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasPrefix(".") { s.removeFirst() }
        if s.isEmpty { s = "amiibo" }
        return String(s.prefix(80))
    }

}
