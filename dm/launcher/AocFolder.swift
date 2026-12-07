// A Switch 2 game's DLC kept apart from its .nup (a NUP without embedded DLC): a folder of the DLC's RomFS images named <index>.img (1 to 2000), or of its NSPs (the build
// extracts each by its title ID, with prod.keys), which the build
// takes with --aoc-dir (scripts/build_ipa_from_nsp.py stage_external_dlc; docs/launcher.md, Build Games). The folder stays where it is: every rebuild reads it again,
// so Cartridge remembers it per game (Builder.aocDir). Checked here before a build as the script checks it, so a wrong folder is named at once, not minutes in.
// Apart from Builder.swift so the test (tests/aoc_check.swift) compiles it alone.
import Foundation

enum AocFolder {
    struct Check: Equatable {
        var images: Int          // the DLC images the build will take
        var nsps = 0             // the DLC packages (NSPs) it will extract
        var problem: String?     // why the build would refuse the folder; nil when it takes it
    }

    /// What the build makes of dir: its <index>.img images, or why it would stop
    static func check(_ dir: URL) -> Check {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { return Check(images: 0, problem: "The DLC folder is gone: \(dir.path)") }
        // As files_with_suffix lists them: .img in any letter case, not an AppleDouble ._ file, a file
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { n in
            var d: ObjCBool = false
            return !n.hasPrefix("._") && n.lowercased().hasSuffix(".img") && FileManager.default.fileExists(atPath: dir.appendingPathComponent(n).path, isDirectory: &d) && !d.boolValue
        }
        let nsps = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { !$0.hasPrefix("._") && $0.lowercased().hasSuffix(".nsp") }.count
        var seen = Set<Int>(), bad: [String] = [], twice: [String] = []
        for n in names.sorted() {
            let stem = String(n.dropLast(4))   // 1 to 2000 without leading zeros, as the script's [1-9][0-9]{0,3}
            guard stem.range(of: #"^[1-9][0-9]{0,3}$"#, options: .regularExpression) != nil, let i = Int(stem), i <= 2000 else { bad.append(n); continue }
            if !seen.insert(i).inserted { twice.append(n) }
        }
        if !bad.isEmpty { return Check(images: seen.count, problem: "Name each DLC image by its index, 1.img to 2000.img: \(bad.prefix(3).joined(separator: ", "))\(bad.count > 3 ? "…" : "")") }
        if !twice.isEmpty { return Check(images: seen.count, problem: "Two images have the same index: \(twice.joined(separator: ", "))") }
        if seen.isEmpty && nsps == 0 { return Check(images: 0, problem: "No DLC in this folder: it needs the DLC's NSP files, or its RomFS images named 1.img, 2.img, …") }
        return Check(images: seen.count, nsps: nsps, problem: nil)
    }

    /// The line the Build window shows under the folder
    static func summary(_ c: Check) -> String {
        if let p = c.problem { return p }
        let n = c.images + c.nsps
        return n == 1 ? "1 DLC" : "\(n) DLC"
    }
}
