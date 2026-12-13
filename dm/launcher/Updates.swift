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
    /// The update's own session: a fresh connection each try, nothing cached; a request that waits 30 s for bytes fails (the shared session's 60 s did not
    /// end a stalled one: the watchdog in DownloadProgress does), and the whole download has 30 minutes
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 30; c.timeoutIntervalForResource = 1800; c.requestCachePolicy = .reloadIgnoringLocalCacheData; c.waitsForConnectivity = false
        return URLSession(configuration: c)
    }()
    private static let attempts = 4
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
                // A connection that stops sending (open, no bytes) left the download at a few percent until Cartridge restarted: it never ended, and while it
                // ran no other check or install could start (one at a time). Now one that brings nothing for DownloadProgress.stall seconds is dropped and the
                // download starts again on a new connection, a few times, then fails (the next check tries again)
                var got: URL?
                for attempt in 1...Self.attempts {
                    let watch = DownloadProgress { f in DispatchQueue.main.async { if self.state.isDownloading { self.state = .downloading(min(f, 0.99)) } } }
                    do {
                        let (tmp, resp) = try await Self.session.download(from: rel.asset, delegate: watch)
                        watch.done()
                        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw NSError(domain: "Cartridge", code: 1, userInfo: [NSLocalizedDescriptionKey: "The download failed."]) }
                        got = tmp; break
                    } catch {
                        watch.done()
                        InputLog.write("Update \(rel.tag): download attempt \(attempt) of \(Self.attempts) ended at \(Int(watch.fraction * 100))%\(watch.stalled ? " (no data for \(Int(DownloadProgress.stall)) s)" : ""): \(error.localizedDescription)")
                        if attempt == Self.attempts { throw watch.stalled ? NSError(domain: "Cartridge", code: 3, userInfo: [NSLocalizedDescriptionKey: "The download stopped (GitHub sent nothing for a while). Cartridge tries again at its next check, or press Check Now."]) : error }
                        await MainActor.run { if self.state.isDownloading { self.state = .downloading(0) } }
                        try? await Task.sleep(for: .seconds(3))
                    }
                }
                guard let tmp = got else { throw NSError(domain: "Cartridge", code: 1, userInfo: [NSLocalizedDescriptionKey: "The download failed."]) }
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

/// Reports a download's fraction done from its task's progress (the async download API calls no per-chunk delegate method), and cancels the task when no
/// bytes arrive for `stall` seconds (stalled: the download is tried again)
private final class DownloadProgress: NSObject, URLSessionTaskDelegate {
    static let stall: TimeInterval = 30
    let report: (Double) -> Void
    private var watch: NSKeyValueObservation?
    private var dog: Timer?
    private let lock = NSLock()
    private var last = Date(), bytes: Int64 = -1, frac = 0.0, didStall = false, finished = false
    var fraction: Double { lock.lock(); defer { lock.unlock() }; return frac }
    var stalled: Bool { lock.lock(); defer { lock.unlock() }; return didStall }
    init(_ report: @escaping (Double) -> Void) { self.report = report }
    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        watch = task.progress.observe(\.fractionCompleted) { [weak self, report] p, _ in
            if let self { self.lock.lock(); self.frac = p.fractionCompleted; self.lock.unlock() }
            report(p.fractionCompleted)
        }
        let t = Timer(timeInterval: 5, repeats: true) { [weak self, weak task] timer in
            guard let self, let task else { timer.invalidate(); return }
            self.lock.lock()
            if self.finished { self.lock.unlock(); timer.invalidate(); return }   // ended before its watch started
            let n = task.countOfBytesReceived
            if n != self.bytes { self.bytes = n; self.last = Date() }
            let dead = Date().timeIntervalSince(self.last) > Self.stall
            if dead { self.didStall = true }
            self.lock.unlock()
            if dead { task.cancel() }
        }
        DispatchQueue.main.async { RunLoop.main.add(t, forMode: .common); self.dog = t }
    }
    func done() { lock.lock(); finished = true; lock.unlock(); DispatchQueue.main.async { self.dog?.invalidate(); self.dog = nil }; watch = nil }
}

struct UpdatesSettingsView: View {
    @ObservedObject var u = Updates.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SettingsBox(title: "Cartridge") {
                SettingsRow(title: "This version", note: Engine.shared.version.map { "Engine \($0)" } ?? "") { Text(verbatim: "1.\(u.build)").monospacedDigit() }
                if u.repo == nil {
                    SettingsRow(title: "No update source", note: "This Cartridge was built without one (no fork remote).") { EmptyView() }
                } else {
                    SettingsRow(title: "Update automatically", note: "When Cartridge opens, and every few hours while it is open; a game being played goes on, a build is waited for") {
                        Toggle("", isOn: Binding(get: { u.automatic }, set: { u.automatic = $0 })).labelsHidden().toggleStyle(.switch)
                    }
                    SettingsRow(title: "Get every update", note: "Several a day, as upstream changes; off: one a day") {
                        Toggle("", isOn: Binding(get: { u.everyUpdate }, set: { u.everyUpdate = $0; u.check() })).labelsHidden().toggleStyle(.switch)
                    }
                    SettingsRow(title: "Check for updates", note: status) {
                        switch u.state {
                        case .checking: ProgressView().controlSize(.small)
                        case .downloading(let f) where f < 1: ProgressView(value: f).frame(width: 120)
                        case .downloading: ProgressView().controlSize(.small)
                        default: EmptyView()
                        }
                        Button("Check Now") { u.check() }.disabled(u.state == .checking || u.state.isDownloading)
                    }
                    if case .available(let r) = u.state {
                        SettingsRow(title: "Cartridge 1.\(r.build)", note: "Your games keep working as they are. A game asks to be rebuilt only when the update has a fix for it; your saves and settings stay.") {
                            Button("Update and Restart") { u.install(r) }.buttonStyle(.borderedProminent)
                        }
                        if !r.notes.isEmpty { Text(r.notes).font(.callout).lineLimit(8).foregroundStyle(.secondary).padding(14) }
                    }
                }
            }
            if let repo = u.repo { Text("Updates come from github.com/\(repo)'s releases.").font(.system(size: 12)).foregroundStyle(.secondary).padding(.leading, 4) }
        }
    }
    private var status: String {
        switch u.state {
        case .idle: return ""
        case .checking: return "Checking…"
        case .upToDate: return "Cartridge is up to date."
        case .available(let r): return "Cartridge 1.\(r.build) is available."
        case .downloading(let f) where f >= 1: return "Installing…"
        case .downloading(let f): return "Downloading… \(Int(f * 100))%"
        case .failed(let m): return m
        }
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
