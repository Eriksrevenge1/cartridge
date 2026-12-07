// Updates (Settings › Updates; Cartridge › Check for Updates…): Cartridge's new versions from the GitHub releases of the fork it was built from (Info.plist DMUpdateRepo,
// scripts/build_launcher.py; scripts/release_cartridge.py publishes them). A release is tagged cartridge-<build> (the commit count, Info.plist CFBundleVersion) with the app as
// Cartridge.zip; two channels: the daily full releases, and with Get every update also the pre-releases published between them (one per upstream merge). The repository is public, so nothing signs in. Checked at start and every few hours while open, and on Check Now.
// Automatic (the default): a new version installs by itself. Found at start, it installs with the update screen over the shelf (UpdateScreen); found while
// Cartridge is open, it installs when no build runs (a build is Cartridge's child: the restart would stop it). A game being played goes on through the
// restart: it is an app of its own. Off: Cartridge asks, as before.
// An update downloads to the games folder's drive (the home drive is kept free), replaces Cartridge (the old one goes to the Trash) and starts the new one, which unpacks its
// engine beside the previous (Engine.swift keeps one to go back to). A game keeps working with the engine it was built with; one an update has fixes for gets the Rebuild
// badge, the others a note in their Options panel (Health.swift, ENGINE_FIXES).
// With automatic updates off, while Cartridge stays open it checks again every few hours, and asks only about a version it has not asked about yet. Releases come from the fork's follow-upstream
// workflow: every upstream change that merges and passes its tests becomes a pre-release, and the first of each day a full release. Upstream publishes no stable versions (only main), so there is no Stable channel
import AppKit
import SwiftUI

struct CartridgeRelease: Equatable {
    let tag: String, build: Int, prerelease: Bool, notes: String, asset: URL, size: Int64
}

final class Updates: ObservableObject {
    static let shared = Updates()
    enum State: Equatable {
        case idle, checking, upToDate, available(CartridgeRelease), downloading(Double), failed(String)
        var isDownloading: Bool { if case .downloading = self { return true }; return false }
    }
    @Published var state: State = .idle
    /// The update screen over the shelf: an update found when Cartridge opens installs at once, with nothing else to do meanwhile
    @Published var screen = false
    /// The version being installed (the update screen names it)
    @Published var installing: CartridgeRelease?
    private let store = UserDefaults.standard
    let repo: String? = Bundle.main.infoDictionary?["DMUpdateRepo"] as? String
    let build: Int = Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0") ?? 0

    /// Automatic: a new version installs by itself (at start, with the update screen; while open, when no build runs). Off: Cartridge asks, as before
    var automatic: Bool { get { store.object(forKey: "updates.auto") as? Bool ?? true } set { store.set(newValue, forKey: "updates.auto"); objectWillChange.send() } }
    /// Pre-releases too: every upstream merge (several a day), not only the daily full release (.github/workflows/follow-upstream.yml)
    var everyUpdate: Bool { get { store.bool(forKey: "updates.every") } set { store.set(newValue, forKey: "updates.every"); objectWillChange.send() } }

    private var timer: Timer?, waiting: Timer?
    static let every: TimeInterval = 3 * 3600
    /// At start: a check every time, when automatic; then every few hours while Cartridge is open
    func startCheck() {
        guard repo != nil else { return }
        if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: Self.every, repeats: true) { [weak self] _ in
                guard let self, self.state != .checking, !(self.state.isDownloading) else { return }
                if self.automatic { self.check(auto: true) } else { self.check(ask: true, onlyNew: true) }
            }
        }
        if automatic { check(auto: true, atStart: true); return }
        if let last = store.object(forKey: "updates.last") as? Date, Date().timeIntervalSince(last) < 86_400 { return }
        check(ask: true)
    }
    /// A build running or waiting: Cartridge's restart would stop it (its tools are Cartridge's children), so an update waits for the builds to end.
    /// A game being played is not one: it goes on through Cartridge's restart
    private var building: Bool { Library.shared.builder?.jobs.contains { $0.state == .running || $0.state == .waiting } ?? false }
    /// Install now, or once no build runs (checked every minute)
    private func installWhenFree(_ rel: CartridgeRelease, screen: Bool) {
        waiting?.invalidate(); waiting = nil
        if !building { self.screen = screen; install(rel); return }
        waiting = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] t in
            guard let self, !self.building else { return }
            t.invalidate(); self.waiting = nil; self.install(rel)
        }
    }
    /// ask: a check of its own (at start, or the periodic one) asks whether to update when it finds one; onlyNew: not about a version it asked about already
    func check(ask: Bool = false, onlyNew: Bool = false, auto: Bool = false, atStart: Bool = false) {
        // a check during a download would replace .downloading with .available and offer Update and Restart again: a second download of the same release
        if state.isDownloading { return }
        guard let repo, let url = URL(string: "https://api.github.com/repos/\(repo)/releases?per_page=30") else { state = .failed("This Cartridge was built without an update source."); return }
        state = .checking
        Task { @MainActor in
            var r = URLRequest(url: url, timeoutInterval: 20); r.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            guard let (d, resp) = try? await URLSession.shared.data(for: r), (resp as? HTTPURLResponse)?.statusCode == 200,
                  let list = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] else { state = .failed("Could not reach GitHub."); return }
            store.set(Date(), forKey: "updates.last")
            let found: [CartridgeRelease] = list.compactMap { o in
                guard let tag = o["tag_name"] as? String, tag.hasPrefix("cartridge-"), let b = Int(tag.dropFirst("cartridge-".count)),
                      (o["draft"] as? Bool) != true, let assets = o["assets"] as? [[String: Any]],
                      let a = assets.first(where: { ($0["name"] as? String) == "Cartridge.zip" }), let u = (a["browser_download_url"] as? String).flatMap(URL.init(string:)) else { return nil }
                return CartridgeRelease(tag: tag, build: b, prerelease: o["prerelease"] as? Bool ?? false, notes: o["body"] as? String ?? "", asset: u, size: (a["size"] as? NSNumber)?.int64Value ?? 0)
            }
            let best = found.filter { $0.build > build && (everyUpdate || !$0.prerelease) }.max { $0.build < $1.build }
            state = best.map { .available($0) } ?? .upToDate
            if auto, let best { installWhenFree(best, screen: atStart); return }
            if ask, let best, !(onlyNew && store.integer(forKey: "updates.asked") >= best.build) {
                store.set(best.build, forKey: "updates.asked")
                let a = NSAlert(); a.messageText = "Cartridge 1.\(best.build) is available"
                a.informativeText = String(best.notes.prefix(600))
                a.addButton(withTitle: "Update and Restart"); a.addButton(withTitle: "Later")
                if a.runModal() == .alertFirstButtonReturn { install(best) }
            }
        }
    }
    /// Download, replace, restart
    func install(_ rel: CartridgeRelease) {
        if state.isDownloading { return }   // one download at a time
        guard let root = GamesFolder.root else { state = .failed("Choose a games folder first (Setup Assistant): updates download to its drive."); return }
        installing = rel
        let dir = root.appendingPathComponent(".cartridge-update"), zip = dir.appendingPathComponent("Cartridge.zip"), unz = dir.appendingPathComponent("new")
        state = .downloading(0)
        let me = Bundle.main.bundleURL
        Task.detached {
            let fm = FileManager.default
            try? fm.removeItem(at: dir); try? fm.createDirectory(at: unz, withIntermediateDirectories: true)
            do {
                let watch = DownloadProgress { f in DispatchQueue.main.async { if self.state.isDownloading { self.state = .downloading(min(f, 0.99)) } } }
                let (tmp, resp) = try await URLSession.shared.download(from: rel.asset, delegate: watch)
                guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw NSError(domain: "Cartridge", code: 1, userInfo: [NSLocalizedDescriptionKey: "The download failed."]) }
                try fm.moveItem(at: tmp, to: zip)
                await MainActor.run { self.state = .downloading(1) }   // 100%: unpacking and replacing
                guard shell("/usr/bin/ditto", ["-x", "-k", zip.path, unz.path]).0 == 0, let app = try fm.contentsOfDirectory(at: unz, includingPropertiesForKeys: nil).first(where: { $0.pathExtension == "app" }),
                      (NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?["CFBundleVersion"] as? String).flatMap(Int.init) == rel.build
                else { throw NSError(domain: "Cartridge", code: 2, userInfo: [NSLocalizedDescriptionKey: "The downloaded Cartridge is not the expected version."]) }
                // the running app goes to the Trash (its files stay open until it quits) and the new one takes its place
                try fm.trashItem(at: me, resultingItemURL: nil)
                try fm.moveItem(at: app, to: me)
                try? fm.removeItem(at: dir)
                await MainActor.run {
                    let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.arguments = ["-c", "sleep 1; open \"\(me.path)\""]; try? p.run()
                    NSApp.terminate(nil)
                }
            } catch {
                await MainActor.run { self.state = .failed(error.localizedDescription); self.screen = false }
            }
        }
    }
}

/// Reports a download's fraction done from its task's progress (the async download API calls no per-chunk delegate method)
private final class DownloadProgress: NSObject, URLSessionTaskDelegate {
    let report: (Double) -> Void
    private var watch: NSKeyValueObservation?
    init(_ report: @escaping (Double) -> Void) { self.report = report }
    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        watch = task.progress.observe(\.fractionCompleted) { [report] p, _ in report(p.fractionCompleted) }
    }
}

struct UpdatesSettingsView: View {
    @ObservedObject var u = Updates.shared
    var body: some View {
        Form {
            LabeledContent("This version", value: "1.\(u.build)\(Engine.shared.version.map { " (engine \($0))" } ?? "")")
            if u.repo == nil {
                Text("This Cartridge was built without an update source (no fork remote).").foregroundStyle(.secondary)
            } else {
                Toggle("Update automatically (when Cartridge opens, and every few hours while it is open; a game being played goes on, a build is waited for)", isOn: Binding(get: { u.automatic }, set: { u.automatic = $0 }))
                Toggle("Get every update (several a day, as upstream changes; off: one a day)", isOn: Binding(get: { u.everyUpdate }, set: { u.everyUpdate = $0; u.check() }))
                HStack {
                    Button("Check Now") { u.check() }.disabled(u.state == .checking || u.state.isDownloading)
                    switch u.state {
                    case .idle: EmptyView()
                    case .checking: ProgressView().controlSize(.small)
                    case .upToDate: Text("Cartridge is up to date.").foregroundStyle(.secondary)
                    case .available(let r): Text(verbatim: "Cartridge 1.\(r.build) is available.")   // verbatim: no digit grouping ("1.1,844")
                    case .downloading(let f) where f >= 1: ProgressView().controlSize(.small); Text("Installing…").foregroundStyle(.secondary)
                    case .downloading(let f): ProgressView(value: f).frame(width: 160); Text(verbatim: "Downloading… \(Int(f * 100))%").foregroundStyle(.secondary).monospacedDigit()
                    case .failed(let m): Text(m).foregroundStyle(.red)
                    }
                }
                if case .available(let r) = u.state {
                    if !r.notes.isEmpty { Text(r.notes).font(.callout).lineLimit(8).foregroundStyle(.secondary) }
                    Button("Update and Restart") { u.install(r) }.buttonStyle(.borderedProminent)
                    Text("Your games keep working as they are. A game asks to be rebuilt only when the update has a fix for it; your saves and settings stay.").font(.footnote).foregroundStyle(.secondary)
                }
                Text("Updates come from github.com/\(u.repo ?? "")'s releases.").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

/// Over the shelf while an update found at start installs: the version, the download's progress, then Cartridge restarts by itself
struct UpdateScreen: View {
    @ObservedObject private var u = Updates.shared
    var body: some View {
        if u.screen {
            ZStack {
                Rectangle().fill(.black.opacity(0.85)).ignoresSafeArea()
                VStack(spacing: 14) {
                    Text("Updating Cartridge").font(.system(size: 28, weight: .heavy))
                    switch u.state {
                    case .downloading(let f) where f >= 1: ProgressView().controlSize(.large); Text("Installing… Cartridge restarts by itself.").foregroundStyle(.secondary)
                    case .downloading(let f): ProgressView(value: f).frame(width: 320); Text(verbatim: "Downloading… \(Int(f * 100))%").foregroundStyle(.secondary).monospacedDigit()
                    case .failed(let m): Text(m).foregroundStyle(.red); Button("Continue") { u.screen = false }
                    default: ProgressView().controlSize(.large)
                    }
                    if let r = u.installing { Text(verbatim: "Cartridge 1.\(r.build)").foregroundStyle(.secondary) }
                }
                .foregroundStyle(.white)
            }
        }
    }
}
