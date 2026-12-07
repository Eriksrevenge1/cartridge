// Compiled with ../AocFolder.swift by test_aoc.py: which DLC folders a .nup's build takes (--aoc-dir), by the script's rules (stage_external_dlc). Prints one line per failure, then a count
import Foundation

nonisolated(unsafe) var fails = 0, checks = 0
func check(_ c: Bool, _ what: String) { checks += 1; if !c { fails += 1; print("FAIL \(what)") } }
func folder(_ names: [String], dirs: [String] = []) -> URL {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent("aoc_check-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    for n in names { FileManager.default.createFile(atPath: d.appendingPathComponent(n).path, contents: Data([0])) }
    for n in dirs { try! FileManager.default.createDirectory(at: d.appendingPathComponent(n), withIntermediateDirectories: true) }
    return d
}
@main
enum AocCheck {
    static func main() {
        var made: [URL] = []
        func run(_ names: [String], dirs: [String] = []) -> AocFolder.Check { let d = folder(names, dirs: dirs); made.append(d); return AocFolder.check(d) }
        check(run(["1.img", "2.img", "2000.img"]) == AocFolder.Check(images: 3, problem: nil), "1, 2 and 2000 are taken")
        check(run(["1.IMG", "notes.txt", "._1.img"]) == AocFolder.Check(images: 1, problem: nil), ".img in any case; other files and AppleDouble ._ files are left out")
        check(run(["1.img"], dirs: ["2.img"]).images == 1, "a folder named like an image is not one")
        check(run(["01.img"]).problem != nil, "a leading zero is refused, as the script does")
        check(run(["0.img"]).problem != nil && run(["2001.img"]).problem != nil, "indices outside 1-2000 are refused")
        check(run(["dlc.img"]).problem != nil, "a name that is not an index is refused")
        check(run([]).problem != nil && run(["readme.txt"]).problem != nil, "a folder without images is refused")
        check(AocFolder.check(URL(fileURLWithPath: "/nonexistent/aoc")).problem?.contains("gone") ?? false, "a missing folder is named")
        check(run(["Pokopia DLC [0400A3A01EE4D001].nsp"]) == AocFolder.Check(images: 0, nsps: 1, problem: nil), "a folder of DLC NSPs is taken (the build extracts them with the keys)")
        check(run(["1.img", "a.nsp", "._b.nsp"]) == AocFolder.Check(images: 1, nsps: 1, problem: nil), "images and NSPs together; AppleDouble ._ files left out")
        check(AocFolder.summary(AocFolder.Check(images: 1, problem: nil)) == "1 DLC" && AocFolder.summary(AocFolder.Check(images: 3, nsps: 1, problem: nil)) == "4 DLC", "the summary counts")
        for d in made { try? FileManager.default.removeItem(at: d) }
        print("aoc_check: \(checks) checks, \(fails) failed")
        exit(fails == 0 ? 0 : 1)
    }
}
