// The health check on a game's page: whether the app is whole, whether nxnative (the checkout Cartridge builds from) has changed what this game would be built with since
// its build, and whether there is room to play. "Ready" when nothing is found; otherwise each finding with what to do. The app's Info.plist names the commit it was built
// from (DMCommit) and the shader chain its libraries were translated with (DMChain, dm/gfx/nvn/dmsh_chain.h); the host loads only libraries of its own chain, so a
// newer chain means the game's shaders are rebuilt by a Rebuild.
import Foundation
import SwiftUI

struct HealthFinding: Identifiable, Hashable {
    enum Level { case info, warn, stop }
    let level: Level
    let text: String
    /// what to do is a Rebuild (the space warning is not)
    var rebuild = true
    var id: String { text }
}

/// Each library game's findings, for the shelf: a badge on the cartridges a Rebuild is due for, the reason in their Options panel. Checked again when the library
/// or a build changes (a rebuild ends, an app is replaced)
@MainActor final class HealthStore: ObservableObject {
    static let shared = HealthStore()
    @Published private(set) var findings: [String: [HealthFinding]] = [:]   // by Game.id
    private var stamp = ""
    func refresh(_ games: [Game]) {
        // the engine in use too: findings change when a new one is unpacked or Use the previous engine is turned on
        let s = (Engine.shared.installedDir?.path ?? "-") + ";" + games.map { "\($0.id)|\($0.buildStamp)" }.joined(separator: ",")
        guard s != stamp else { return }
        stamp = s
        Task {
            let out = await Task.detached(priority: .utility) { Dictionary(uniqueKeysWithValues: games.map { ($0.id, Health.check($0)) }) }.value
            if stamp == s { findings = out }
        }
    }
    /// the Rebuild findings of this game (empty when it is up to date)
    func due(_ g: Game?) -> [HealthFinding] { g.flatMap { findings[$0.id] }?.filter(\.rebuild) ?? [] }
    /// the other findings of this game: a newer engine with nothing for it, too little free space (shown in its Options panel, no badge)
    func notes(_ g: Game?) -> [HealthFinding] { g.flatMap { findings[$0.id] }?.filter { !$0.rebuild } ?? [] }
}

enum Health {
    /// A newer engine than the app's (every app carries its own, so it keeps working as it is): a rebuild is asked for, with the badge, only when a change since
    /// its build names this game or every game (ENGINE_FIXES, dm/launcher/engine_fixes.py); otherwise the game page says a newer engine is there, without a badge
    static func engineUpdate(_ g: Game, built: String?, table: String?) -> HealthFinding {
        if let built, let r = fixes(since: built, for: g.titleID, table: table) {
            if !r.named.isEmpty {
                let shown = r.named.prefix(2).joined(separator: "; ") + (r.named.count > 2 ? "; and \(r.named.count - 2) more" : "")
                return HealthFinding(level: .info, text: "An update has fixes for this game (\(shown)): Rebuild to get them.")
            }
            return HealthFinding(level: .info, text: "A newer engine is available (\(r.newer) change\(r.newer == 1 ? "" : "s") since this build). The game works as it is; Rebuild only if you want the latest.", rebuild: false)
        }
        return HealthFinding(level: .info, text: "A newer engine is available. The game works as it is; Rebuild only if you want the latest.", rebuild: false)
    }
    /// The changes since built in ENGINE_FIXES (dm/launcher/engine_fixes.py; newest first, one line per change: commit, its title IDs or *, its title): the titles of
    /// those naming tid or every game, and how many commits are newer; nil when built is not among them (an app from another branch or older than the list)
    static func fixes(since built: String, for tid: String, table: String?) -> (named: [String], newer: Int)? {
        guard let table else { return nil }
        let b = String((built.split(separator: "+").first ?? "").prefix(12)).lowercased()   // "+dirty": built with uncommitted changes, from that commit
        guard b.count >= 7 else { return nil }
        var named: [String] = [], newer = 0, last = ""
        for line in table.split(separator: "\n") {
            let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 3 else { continue }
            if f[0].hasPrefix(b) || b.hasPrefix(f[0]) { return (named, newer) }   // the app's own build: what is above it is newer
            if f[0] != last { newer += 1; last = f[0] }
            let ids = f[1].split(separator: ",").map { $0.uppercased() }
            // * every game, but not one listed as -<id> (engine_fixes_skip.tsv: its build has the change another way)
            if (ids.contains("*") && !ids.contains("-" + tid.uppercased()) || ids.contains(tid.uppercased())) && !f[2].isEmpty && !named.contains(f[2]) { named.append(f[2]) }
        }
        return nil
    }

    /// The space a game needs to start and play: its pipeline cache and save grow in Application Support, on the home drive
    static let minFree: Int64 = 2_000_000_000

    static func check(_ g: Game) -> [HealthFinding] {
        var out: [HealthFinding] = []
        let fm = FileManager.default
        for (path, what) in [("MacOS/nxnative", "its launcher"), ("MacOS/dmhost", "the game's host"), ("Resources/dm/launcher.json", "its settings list")]
            where !fm.fileExists(atPath: g.contents.appendingPathComponent(path).path) {
            out.append(HealthFinding(level: .stop, text: "The app is missing \(what) (\(path)): Rebuild it."))
        }
        if let free = Builder.freeSpace(at: Game.supportRoot), free < minFree {
            out.append(HealthFinding(level: .warn, text: String(format: "Only %.1f GB free on your home drive, where the game keeps its save and caches: free some space before playing.", Double(free) / 1e9), rebuild: false))
        }
        let info = NSDictionary(contentsOf: g.contents.appendingPathComponent("Info.plist"))
        // built with the engine Cartridge carries: an app from another engine version asks for a rebuild (an update brought a newer one)
        // compared by the fingerprint of what reaches a game, not the commit: a Cartridge-only change asks for nothing.
        // An app without one (built before, or from your own checkout) is not judged
        // An app packed with the split fingerprints (DMEngineSharedHash, DMProfile and DMProfileHash; ENGINE_SHAREDHASH and ENGINE_PROFILEHASHES in the engine) asks only when the
        // update reaches it: the shared engine changed (every game), or its own profile did; changes to other games' profiles ask nothing
        // the built-in engine still unpacking (a new Cartridge's first minute): nothing to compare yet, and not the checkout's commits below, which asked every game
        // for a rebuild meanwhile; HealthStore checks again once it is unpacked
        if Engine.shared.builtIn && Engine.shared.installedDir == nil { return out }
        if Engine.shared.builtIn, let dir = Engine.shared.installedDir {
            func read(_ n: String) -> String? { (try? String(contentsOf: dir.appendingPathComponent(n), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) }
            let c = read("ENGINE_COMMIT") ?? ""
            // two fingerprint schemes: the current one leaves out tests and notes (.md), which never reach a game; .v1 counts them, as for the apps packed before. An app's
            // fingerprint matching either scheme's is up to date (each app was packed with one of them; they never coincide)
            func profileHash(_ table: String?, _ prof: String) -> String? {
                table?.split(separator: "\n").first { $0.split(separator: "\t").first.map { $0.uppercased() == prof.uppercased() } ?? false }?
                    .split(separator: "\t").dropFirst().first.map(String.init)
            }
            if let builtShared = info?["DMEngineSharedHash"] as? String, let nowShared = read("ENGINE_SHAREDHASH") {
                // scheme 3 (current) and 2 share the shared fingerprint and differ in the profile tables (3 leaves out the harness's smoke / bench / validated files);
                // a profile matching any scheme of the same shared fingerprint is up to date
                let schemes: [(shared: String, profiles: String?)] = [(nowShared, read("ENGINE_PROFILEHASHES")), (nowShared, read("ENGINE_PROFILEHASHES.v2"))]
                    + (read("ENGINE_SHAREDHASH.v1").map { [($0, read("ENGINE_PROFILEHASHES.v1"))] } ?? [])
                let matching = schemes.filter { $0.shared == builtShared }
                // its own profile changed: a change meant for this game, whatever else changed (a profile's fingerprint does not depend on the shared one's)
                var profileChanged = false
                if let prof = info?["DMProfile"] as? String, let builtProf = info?["DMProfileHash"] as? String {
                    let nows = (matching.isEmpty ? schemes : matching).compactMap { profileHash($0.profiles, prof) }
                    // an earlier state of the profile that differs only in its recorded-shader list or notes is up to date (ENGINE_PROFILEOK, scripts/build_launcher.py)
                    let ok = profileHash(read("ENGINE_PROFILEOK"), prof)?.split(separator: ",").map(String.init) ?? []
                    profileChanged = !nows.isEmpty && !nows.contains(builtProf) && !ok.contains(builtProf)
                }
                if profileChanged { out.append(HealthFinding(level: .info, text: "An update changed this game's settings (\(c)): Rebuild to get them.")) }
                if matching.isEmpty {
                    let e = engineUpdate(g, built: info?["DMCommit"] as? String, table: read("ENGINE_FIXES"))
                    if e.rebuild || !profileChanged { out.append(e) }   // the quiet note says nothing more beside a Rebuild already asked for
                }
                return out
            }
            if let now = read("ENGINE_GAMEHASH"), let built = info?["DMEngineHash"] as? String, built != now {   // an app packed before the split
                out.append(engineUpdate(g, built: info?["DMCommit"] as? String, table: read("ENGINE_FIXES")))
            }
            return out
        }
        let repo = UserDefaults.standard.string(forKey: "build.repo") ?? (Bundle.main.infoDictionary?["DMRepo"] as? String ?? "")
        guard !repo.isEmpty, fm.fileExists(atPath: repo + "/.git") else { return out }
        if let chain = info?["DMChain"] as? String, let h = try? String(contentsOfFile: repo + "/dm/gfx/nvn/dmsh_chain.h", encoding: .utf8),
           let now = h.split(separator: "\n").first(where: { $0.hasPrefix("#define DMSH_CHAIN ") })?.split(separator: "\"").dropFirst().first, String(now) != chain {
            out.append(HealthFinding(level: .warn, text: "nxnative's shader translator has changed since this build: Rebuild to get its fixes (the shaders are made again)."))
        }
        if let commit = info?["DMCommit"] as? String, !commit.isEmpty {
            // what a rebuild would take in: the host, graphics, the Mac app's own parts, the tools that rewrite and pack, the settings list and this game's profile
            var paths = ["dm/host", "dm/gfx", "dm/mac", "dm/tools", "dm/games/settings.tsv", "dm/games/settings.py"]
            if fm.fileExists(atPath: "\(repo)/dm/games/\(g.titleID)") { paths.append("dm/games/\(g.titleID)") }
            let (code, text) = shell("/usr/bin/git", ["-C", repo, "rev-list", "--count", "\(commit)..HEAD", "--"] + paths)
            if code == 0, let n = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)), n > 0 {
                out.append(HealthFinding(level: .info, text: "nxnative has \(n) newer change\(n == 1 ? "" : "s") that may reach this game: Rebuild to get \(n == 1 ? "it" : "them")."))
            }
        }
        return out
    }
}

/// The check's line on a game's page, run when the page opens and again after the game ends or the library changes
struct HealthLine: View {
    let game: Game
    @EnvironmentObject var library: Library
    @EnvironmentObject var builder: Builder
    @State private var findings: [HealthFinding]?
    private var trigger: String { "\(game.id)|\(library.running.contains(game.id))|\(game.buildStamp)|\(builder.jobs.count)" }
    var body: some View {
        // a VStack, not a Group: modifiers on a Group go to its children, and before the first check it has none, so its task would never start
        VStack(alignment: .leading, spacing: 0) {
            if let f = findings {
                if f.isEmpty {
                    Label("Ready to play", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                } else {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(f) { x in
                            Label(x.text, systemImage: x.level == .stop ? "xmark.octagon.fill" : x.level == .warn ? "exclamationmark.triangle.fill" : "info.circle")
                                .foregroundStyle(x.level == .stop ? Color.red : x.level == .warn ? Color.orange : Color.secondary)
                        }
                    }
                }
            }
        }
        .font(.callout).frame(maxWidth: 640, alignment: .leading).padding(.horizontal).padding(.top, 6)
        .task(id: trigger) {
            let g = game
            findings = await Task.detached(priority: .utility) { Health.check(g) }.value
        }
    }
}


/// Whether a rebuild of a game compiles every one of its shaders again: the shader translator (its chain version, dm/gfx/nvn/dmsh_chain.h) is not the one the app
/// was built with (DMChain). The compile cache reuses a shader only when its Metal code comes out byte for byte the same, and a translator update rewrites
/// nearly all of it (Pokopia after SPIRV-Cross 41c2648c: 26 of 2,086 shaders the same), so such a rebuild takes as long as the game's first build.
/// A Vulkan or OpenGL game's app records no chain: not judged
enum ShaderRebuild {
    static func currentChain() -> String? {
        let root = Engine.shared.builtIn ? Engine.shared.installedDir?.path : (UserDefaults.standard.string(forKey: "build.repo") ?? (Bundle.main.infoDictionary?["DMRepo"] as? String))
        guard let root, let h = try? String(contentsOfFile: root + "/dm/gfx/nvn/dmsh_chain.h", encoding: .utf8) else { return nil }
        return h.split(separator: "\n").first { $0.hasPrefix("#define DMSH_CHAIN ") }?.split(separator: "\"").dropFirst().first.map(String.init)
    }
    static func full(_ g: Game) -> Bool {
        guard let built = NSDictionary(contentsOf: g.contents.appendingPathComponent("Info.plist"))?["DMChain"] as? String, let now = currentChain() else { return false }
        return built != now
    }
    /// Asks before rebuilds that compile every shader again; true to go on
    static func confirm(_ games: [Game]) -> Bool {
        let full = games.filter(full)
        guard !full.isEmpty else { return true }
        let a = NSAlert()
        a.messageText = full.count == 1 ? "This rebuild may take as long as the first build" : "\(full.count) of these rebuilds may take as long as their first builds"
        a.informativeText = "nxnative's shader translator has changed since \(full.count == 1 ? "this game was" : "they were") built. A shader is compiled again when its Metal code comes out "
            + "different, and an update to the translator can change most of them (hours for a large game). "
            + (full.count == 1 ? "" : full.map(\.name).joined(separator: ", ") + ". ")
            + "The game keeps working as it is without a rebuild."
        a.addButton(withTitle: "Rebuild"); a.addButton(withTitle: "Cancel")
        return a.runModal() == .alertFirstButtonReturn
    }
}
