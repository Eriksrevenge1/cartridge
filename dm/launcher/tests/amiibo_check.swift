// Compiled with ../AmiiboDump.swift by test_amiibo.py: the dump check and the file names Cartridge's amiibo collection uses. Prints one line per failure, then a count
import Foundation

nonisolated(unsafe) var fails = 0, checks = 0
func check(_ c: Bool, _ what: String) { checks += 1; if !c { fails += 1; print("FAIL \(what)") } }
func dump(_ size: Int, good: Bool = true, model: [UInt8] = [0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x02]) -> Data {
    var b = [UInt8](repeating: 0, count: size)
    if good && size >= 0x60 { b[0x0C] = 0xF1; b[0x0D] = 0x10; b[0x0E] = 0xFF; b[0x0F] = 0xEE; for (i, v) in model.enumerated() { b[0x54 + i] = v } }
    return Data(b)
}
@main
enum AmiiboCheck {
    static func main() {
        check(AmiiboDump.model(of: dump(540)) == "0000000000000002", "Mario's model ID from bytes 0x54-0x5B")
        check(AmiiboDump.model(of: dump(572, model: [0x01, 0x00, 0x00, 0x00, 0x03, 0x4b, 0x09, 0x02])) == "01000000034b0902", "another model, lower-case hex")
        check(AmiiboDump.model(of: dump(520)) != nil && AmiiboDump.model(of: dump(4096)) != nil, "520 and 4096 bytes are taken")
        check(AmiiboDump.model(of: dump(519)) == nil && AmiiboDump.model(of: dump(4097)) == nil, "sizes outside 520-4096 are not")
        check(AmiiboDump.model(of: dump(540, good: false)) == nil, "no NTAG215 header: not a dump")
        check(AmiiboDump.model(of: dump(540, model: [0, 0, 0, 0, 0, 0, 0, 0x03])) == nil, "byte 0x5B must be 0x02")
        check(AmiiboDump.fileName("Mario") == "Mario", "a plain name stays")
        check(AmiiboDump.fileName("Link: Ocarina/Time") == "Link- Ocarina-Time", "separators replaced")
        check(AmiiboDump.fileName("..hidden") == "hidden", "no leading dots (the menu skips hidden files)")
        check(AmiiboDump.fileName("   ") == "amiibo", "an empty name gets one")
        check(AmiiboDump.fileName(String(repeating: "x", count: 200)).count == 80, "at most 80 characters")
        print("amiibo_check: \(checks) checks, \(fails) failed")
        exit(fails == 0 ? 0 : 1)
    }
}
