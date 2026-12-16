// Cartridge's home: every game as a cartridge on a shelf, the chosen one's world behind it (its art or a scene from it, slowly moving), its label at the right with
// Play, and its music. Scrolling down (or down on a controller) raises the game's page over the art: its screenshots, what it is, how it runs here and, for a Switch
// game, its mods, cheats and Cartridge's pages for it. The rail at the left picks where the games come from. A controller, the keyboard and the mouse all drive it:
//   left / right  the shelf          up / down    the page            A / Return   play          B / Escape  back (the page down, console mode out)
//   Y / O          options           X / F        favourite           L / R / Tab  the rail      Menu / ⌘,   settings
import AppKit
import GameController
import SwiftUI

struct ShellView: View {
    @EnvironmentObject var library: Library
    @EnvironmentObject var pad: GamepadNav
    @EnvironmentObject var builder: Builder
    @ObservedObject private var titles = Titles.shared
    @ObservedObject private var details = DetailsStore.shared
    @ObservedObject private var music = MusicPlayer.shared
    @ObservedObject private var sessions = Sessions.shared
    @ObservedObject private var covers = Covers.shared
    @ObservedObject private var router = Router.shared   // console mode: the window full screen
    @ObservedObject private var health = HealthStore.shared   // which games a Rebuild is due for
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("shell.filter") private var filter = "All"
    @AppStorage("shell.selected") private var selected = ""
    @AppStorage("look.moving") private var moving = true
    @State private var scrollY: CGFloat = 0
    @State private var options: Title?
    @State private var cartridgePages: Title?
    @State private var keys: Any?
    @State private var window: NSWindow?
    /// Cartridge is the app in front: the wallpaper moves only then (60 steps a second cost the window server about a fifth of a core on an M-series Mac)
    @State private var active = true   // its window can be seen
    /// This shelf, and the one whose keys and controller count: the one that appeared last. A shelf SwiftUI replaced could keep its key monitor with its own
    /// shelf as it was then (before a store's games arrived, say), so O, Return and the arrows acted on another game than the one chosen (intermittent:
    /// it depended on how the window had come back and how fast the stores were read)
    @State private var me = UUID()
    private static var owner: UUID?

    // MARK: what is on the shelf

    /// The rail's choices: All, each source that has games here, Favorites, Not played yet
    private var filters: [(String, String)] {
        var out = [("All", "square.grid.2x2.fill")]
        // a store's tab for its games, and a bottle's tab (CrossOver, Whisky) for every game in one, whichever launcher installed it
        let kinds = Set(titles.all.map(kind)).union(titles.all.compactMap { t in t.external?.runtime.flatMap { $0 == .crossover || $0 == .whisky ? $0.rawValue : nil } })
        for (k, sym) in [("Switch", "gamecontroller.fill"), ("Steam", "cloud.fill"), ("Battle.net", "bolt.fill"), ("Epic Games", "e.square.fill"), ("GOG", "g.square.fill"),
                         ("itch.io", "i.square.fill"), ("Ubisoft Connect", "u.square.fill"), ("Amazon Games", "a.square.fill"), ("Heroic", "h.square.fill"),
                         ("CrossOver", "wineglass.fill"), ("Whisky", "wineglass"), ("App Store", "bag.fill"), ("Mac", "macwindow")] where kinds.contains(k) { out.append((k, sym)) }
        out.append(("Favorites", "heart.fill")); out.append(("Not played yet", "sparkles"))
        return out
    }
    private func kind(_ t: Title) -> String {
        if t.game != nil { return "Switch" }
        guard let e = t.external else { return "" }
        if e.store == .crossover || e.store == .whisky { return e.store.rawValue }
        return e.store.rawValue
    }
    /// The shelf: the games the rail picks, in the player's own order once they have arranged it (arranged()), else the played ones first (most recent first),
    /// then the rest by name
    @State private var shelf: [Title] = []
    private func makeShelf() -> [Title] {
        let filter = UserDefaults.standard.string(forKey: "shell.filter") ?? filter   // live, as liveCurrent's choice: the keys' closure holds an old copy of this view
        let list = titles.all.filter { !titles.hidden.contains($0.id) }.filter { t in
            switch filter {
            case "All": return true
            case "Favorites": return titles.favorites.contains(t.id)
            case "Not played yet": return t.stats.last == nil
            default: return kind(t) == filter || (filter == "CrossOver" && t.external?.runtime == .crossover) || (filter == "Whisky" && t.external?.runtime == .whisky)
            }
        }
        return arranged(list)
    }
    /// The player's own order of the cartridges (dragged, the cartridge's menu, or ⌥← ⌥→), every game's id in it: the arranged games in that order, then the
    /// ones it does not hold yet (a game added since) as before. None arranged (the key unset, or reset from the menu): the played ones first, most recent first
    private static let orderKey = "shell.order"
    private func arranged(_ list: [Title]) -> [Title] {
        let recent = list.sorted { a, b in
            let la = a.stats.last ?? .distantPast, lb = b.stats.last ?? .distantPast
            return la != lb ? la > lb : a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        let order = UserDefaults.standard.stringArray(forKey: ShellView.orderKey) ?? []
        guard !order.isEmpty else { return recent }
        var pos: [String: Int] = [:]
        for (i, id) in order.enumerated() where pos[id] == nil { pos[id] = i }
        return recent.filter { pos[$0.id] != nil }.sorted { pos[$0.id]! < pos[$1.id]! } + recent.filter { pos[$0.id] == nil }
    }
    /// Moves a cartridge before or after another, in the order of every game (a move on a filtered shelf, Favorites say, keeps the others where they were)
    private func rearrange(_ id: String, to target: String, after: Bool) {
        guard id != target else { return }
        var ids = arranged(titles.all).map(\.id)
        guard let from = ids.firstIndex(of: id), ids.contains(target) else { return }
        ids.remove(at: from)
        let to = ids.firstIndex(of: target)! + (after ? 1 : 0)
        ids.insert(id, at: to)
        UserDefaults.standard.set(ids, forKey: ShellView.orderKey)
        InputLog.write("Shelf arranged: \(id) \(after ? "after" : "before") \(target)")
        withAnimation(.spring(duration: 0.35, bounce: 0.2)) { shelf = makeShelf() }
        UISound.move.play()
    }
    /// A cartridge's own moves: by d places on the shelf as it is shown, or to its start (Int.min) or end (Int.max)
    private func shift(_ t: Title, _ d: Int) {
        let s = makeShelf()
        guard let i = s.firstIndex(where: { $0.id == t.id }), s.count > 1 else { return }
        let j = d == Int.min ? 0 : d == Int.max ? s.count - 1 : max(0, min(s.count - 1, i + d))
        guard j != i else { return }
        rearrange(t.id, to: s[j].id, after: j > i)
    }
    private func resetOrder() {
        UserDefaults.standard.removeObject(forKey: ShellView.orderKey)
        InputLog.write("Shelf order reset: recently played first")
        withAnimation(.spring(duration: 0.35, bounce: 0.2)) { shelf = makeShelf() }
    }
    private var current: Title? { shelf.first { $0.id == selected } ?? shelf.first }
    private var index: Int { current.flatMap { c in shelf.firstIndex { $0.id == c.id } } ?? 0 }
    private var sheet: Double { min(1, max(0, Double(scrollY) / 500)) }

    // MARK: the screen

    var body: some View {
        let _ = details.version, _ = covers.version
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                Wallpaper(title: current, moving: moving && active && !reduceMotion && library.running.isEmpty && titles.runningExternal.isEmpty, dim: sheet)
                    .frame(width: geo.size.width, height: geo.size.height)
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        LazyVStack(spacing: 0) {
                            home(geo.size).frame(width: geo.size.width, height: geo.size.height).id("home")
                            if let t = current { GamePage(title: t, play: { play(t) }, options: { showOptions(t) }, pages: { InputLog.write("Game settings asked for from the game page: \(t.name)"); cartridgePages = t }).id("page") }
                        }
                        .frame(width: geo.size.width)
                    }
                    .scrollIndicators(.hidden)
                    .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { _, y in scrollY = y }
                    .onChange(of: pageRequest) { if let r = pageRequest { withAnimation(.easeInOut(duration: 0.45)) { proxy.scrollTo(r, anchor: .top) }; pageRequest = nil } }
                }
                rail.opacity(1 - sheet).padding(.leading, 28).frame(maxHeight: .infinity)
                topLine.opacity(1 - sheet)
                cards.frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                if current != nil { hints.frame(width: geo.size.width, height: geo.size.height, alignment: .bottomTrailing) }   // no game, nothing to act on
            }
            .frame(width: geo.size.width, height: geo.size.height).clipped()
        }
        .background(Color.black)
        .background(WindowFinder { w in
            guard window !== w else { return }
            window = w
            if let w { active = w.occlusionState.contains(.visible); Router.shared.homeAppeared(w); pad.setBase(padRoute(), window: w) }   // the controller's route, with its window
        })
        .ignoresSafeArea()
        .sheet(item: $options) { t in OptionsPanel(title: t, close: { options = nil }, pages: { InputLog.write("Game settings asked for from Options: \(t.name)"); options = nil; cartridgePages = t },
                                                       rebuild: { all in
                                                           options = nil
                                                           // after the sheet is gone: a rebuild with no source asks for one in an open panel
                                                           DispatchQueue.main.async {
                                                               // every game an update has fixes for, or every one when none is due (a rebuild by choice)
                                                               let due = library.games.filter { !health.due($0).isEmpty }
                                                               if all { rebuildAll(due.isEmpty ? library.games : due, library: library, builder: builder) { openWindow(id: "build") } }
                                                               else if let g = t.game { rebuildGame(g, builder: builder) { openWindow(id: "build") } }
                                                           }
                                                       }) }
        .sheet(item: $cartridgePages) { t in
            if let g = t.game {
                let _ = InputLog.write("Game settings shown: \(g.name) (asked for \(t.name), on screen \(current?.name ?? "none"))")
                // .id: a new page for each game. The settings page keeps its state object (the game's settings) for as long as SwiftUI keeps the view, and a sheet
                // shown again for another game could keep the first one's: Options for Pokémon Z-A opened Xenoblade Chronicles 3's settings
                CartridgePages(game: g, close: { cartridgePages = nil }).id(g.id).environmentObject(library).environmentObject(builder).frame(minWidth: 900, minHeight: 680)
            }
        }
        .onAppear { ShellView.owner = me; shelf = makeShelf(); attach(); choose(current, sound: false); for t in titles.all { details.ensure(t) }; MusicFinder.fill(titles.all); health.refresh(library.games) }
        .onChange(of: library.games.map(\.buildStamp)) { health.refresh(library.games); MusicFinder.fill(titles.all) }   // a rebuild replaced an app, or the library changed
        .onReceive(Engine.shared.$installedDir) { _ in DispatchQueue.main.async { health.refresh(library.games) } }   // the engine unpacked, or the previous one chosen
        .onDisappear { if ShellView.owner == me { ShellView.owner = nil }; detach() }
        .onReceive(Timer.publish(every: 180, on: .main, in: .common).autoconnect()) { _ in if active, sheet < 0.5, let t = current { details.nextWall(t) } }
        // the wallpaper moves while its window can be seen, in front or not (Cartridge on one screen while another app is used): only a covered or minimised
        // window stops it, which is when its drawing would be wasted
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { n in if let w = n.object as? NSWindow, w === window { Router.shared.consoleOpen = true } }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { n in if let w = n.object as? NSWindow, w === window { Router.shared.consoleOpen = false } }
        .onReceive(Router.shared.$focus) { tid in   // a link's game (a tap of Home in it): chosen on the shelf, the page down
            guard let tid, let t = shelf.first(where: { $0.game?.titleID == tid }) else { return }
            Router.shared.focus = nil; pageRequest = "home"; choose(t, sound: false)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { n in
            if let w = n.object as? NSWindow, w === window { active = w.occlusionState.contains(.visible) }
        }
        .onChange(of: filter) { shelf = makeShelf(); if !shelf.contains(where: { $0.id == selected }) { choose(shelf.first) } }
        .onChange(of: titles.all.map(\.id)) { shelf = makeShelf(); if current?.id != selected { choose(current, sound: false) }; for t in titles.all { details.ensure(t) }; MusicFinder.fill(titles.all) }
        .onChange(of: titles.favorites) { if filter == "Favorites" { shelf = makeShelf() } }
        .onChange(of: titles.hidden) { shelf = makeShelf() }
        .onChange(of: library.running) { shelf = makeShelf() }
    }
    @State private var pageRequest: String?

    private func home(_ size: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            Shelf(titles: shelf, selected: current?.id, choose: { choose($0) }, play: { play($0) }, add: { openWindow(id: "build") },
                  arrange: Shelf.Arrange(drop: { rearrange($0, to: $1, after: $2) }, shift: { shift($0, $1) }, reset: resetOrder,
                                         arranged: UserDefaults.standard.stringArray(forKey: ShellView.orderKey)?.isEmpty == false))
                .padding(.bottom, 70).frame(width: size.width, height: size.height, alignment: .bottom)
                .opacity(1 - sheet)
            // after the shelf, so above it: the shelf's scroll area is taller than its cartridges, and in a window under about 1,000 points high it reached over the
            // panel's lower buttons (Options, Favorite, Game page, Show, the music's mute) and took their clicks
            if let t = current { LabelPanel(title: t, track: music.now, play: { play(t) }, options: { showOptions(t) }, more: { pageRequest = "page" })
                    .padding(.top, 130).frame(width: size.width - 56, height: size.height, alignment: .topTrailing).frame(width: size.width, alignment: .leading)
                    .opacity(1 - sheet).id(t.id).transition(.opacity) }
            if shelf.isEmpty {
                VStack(spacing: 12) {
                    Text(titles.all.isEmpty ? "No games yet" : "Nothing here").font(.custom("Avenir Next", size: 40).weight(.heavy))
                    Text(titles.all.isEmpty ? "Build a Switch game, or install one with Steam, Battle.net, Epic, GOG or CrossOver."
                         : filter == "Favorites" ? "Press F on a game, or its heart, to add it here."
                         : filter == "Not played yet" ? "You have played every game on the shelf."
                         : "Choose another one on the left.").font(.title3)
                        .foregroundStyle(.white.opacity(0.7))
                }.foregroundStyle(.white).frame(width: size.width, height: size.height)
            }
        }
    }

    private var topLine: some View {
        HStack(alignment: .center) {
            TimelineView(.periodic(from: .now, by: 15)) { tl in
                HStack(spacing: 12) {
                    Text(tl.date, format: .dateTime.hour().minute()).font(.system(size: 17, weight: .semibold, design: .rounded)).monospacedDigit()
                    Rectangle().fill(.white.opacity(0.25)).frame(width: 1, height: 14)
                    Text(tl.date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))).font(.system(size: 14, weight: .medium)).foregroundStyle(.white.opacity(0.7))
                    if let c = GCController.current {
                        Rectangle().fill(.white.opacity(0.25)).frame(width: 1, height: 14)
                        Image(systemName: "gamecontroller.fill").font(.system(size: 13))
                        if let b = c.battery { Text("\(Int(b.batteryLevel * 100))%").font(.system(size: 13, weight: .medium)).monospacedDigit().foregroundStyle(.white.opacity(0.7)) }
                    }
                }
                .foregroundStyle(.white).padding(.horizontal, 16).padding(.vertical, 9)
                .background(Capsule().fill(Color.black.opacity(0.45)))
                .overlay(Capsule().strokeBorder(.white.opacity(0.12)))
            }
            Spacer()
            HStack(spacing: 16) {
                if router.consoleOpen { Button { router.leaveConsole() } label: { Image(systemName: "arrow.down.right.and.arrow.up.left") }.buttonStyle(.plain).help("Leave console mode (Esc, B or ⇧⌘K)") }
                Button { openSettings() } label: { Image(systemName: "gearshape.fill") }.buttonStyle(.plain).help("Settings (⌘,)")
                Wordmark(size: 13)
            }.font(.system(size: 16, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
        }
        .padding(.leading, 110).padding(.trailing, 48).padding(.top, router.consoleOpen ? 28 : 40)
    }

    private var rail: some View {
        VStack(spacing: 10) {
            ForEach(filters, id: \.0) { f in
                let on = f.0 == filter
                Button { filter = f.0; UISound.move.play() } label: {
                    Image(systemName: f.1).font(.system(size: 17, weight: .semibold)).foregroundStyle(.white.opacity(on ? 1 : 0.7)).frame(width: 46, height: 46)
                        .background(Circle().fill(on ? AnyShapeStyle(LinearGradient(colors: [Brand.cyan, Brand.red], startPoint: .topLeading, endPoint: .bottomTrailing)) : AnyShapeStyle(.white.opacity(0.06))))
                }
                .buttonStyle(.plain).help(f.0)
                .overlay(alignment: .leading) {
                    if on { Text(f.0.uppercased()).font(.system(size: 11, weight: .heavy)).tracking(2).foregroundStyle(.white).fixedSize().offset(x: 58).allowsHitTesting(false) }
                }
            }
        }
        .padding(.vertical, 14).padding(.horizontal, 8)
        .background(Capsule().fill(.black.opacity(0.35))).overlay(Capsule().strokeBorder(.white.opacity(0.1)))
    }

    /// A session that just ended, and the build that runs, at the top left under the clock
    private var cards: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let s = sessions.last {
                Card {
                    HStack(spacing: 14) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(s.quick == nil ? "SESSION ENDED" : "CLOSED RIGHT AFTER STARTING").font(.system(size: 11, weight: .heavy)).tracking(2)
                                .foregroundStyle(s.quick == nil ? .white.opacity(0.55) : Color.orange)
                            Text(s.title).font(.system(size: 18, weight: .bold))
                            if let r = s.quick {
                                Text("It most likely doesn't run in \(r).").font(.system(size: 13)).foregroundStyle(.white.opacity(0.7))
                            } else {
                                Text("\(Stats.duration(s.seconds)) this session · \(Stats.duration(s.total)) in total").font(.system(size: 13)).foregroundStyle(.white.opacity(0.7))
                            }
                        }
                    }
                }
                .task(id: s.id) { try? await Task.sleep(for: .seconds(s.quick == nil ? 6 : 10)); withAnimation { if sessions.last?.id == s.id { sessions.last = nil } } }
                .transition(.move(edge: .leading).combined(with: .opacity))
            }
            if let n = library.notReadyNote { Card { Text(n).font(.system(size: 14, weight: .semibold)).frame(width: 380, alignment: .leading) } }
            if let j = builder.jobs.first(where: { $0.state == .running }) { BuildCard(job: j).onTapGesture { openWindow(id: "build") } }
        }
        .padding(.top, 96).padding(.leading, 110)
        .opacity(1 - sheet)
    }

    private var hints: some View {
        let pad = GCController.current?.extendedGamepad
        // over the page, the hints sit on a dark band so the page's content does not run under them
        func sym(_ b: GCControllerButtonInput?, _ fallback: String) -> String { b?.sfSymbolsName ?? fallback }
        return HStack(spacing: 26) {
            Hint(sym: sym(pad?.buttonY, "y.circle.fill"), key: "O", text: "Options")
            Hint(sym: sym(pad?.buttonX, "x.circle.fill"), key: "F", text: current.map { titles.favorites.contains($0.id) } == true ? "Unfavorite" : "Favorite")
            Hint(sym: "arrow.down.circle.fill", key: "↓", text: sheet > 0.5 ? "More" : "Game page")
            Hint(sym: sym(pad?.buttonA, "a.circle.fill"), key: "↩", text: current.map { titles.isRunning($0) } == true ? "Resume" : "Play")
        }
        .opacity(0.9)   // the hints only: the band under them stays solid, so the page's text does not show through
        .padding(.trailing, 56).padding(.bottom, 26)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.top, 56)
        .background(LinearGradient(colors: [.clear, Brand.ink.opacity(sheet)], startPoint: .top, endPoint: .init(x: 0.5, y: 0.45)))
    }

    // MARK: acting

    private func choose(_ t: Title?, sound: Bool = true) {
        guard let t else { MusicPlayer.shared.stop(); return }
        if t.id != selected, sound { UISound.move.play() }
        selected = t.id
        UserDefaults.standard.set(t.id, forKey: "shell.selected")   // where the keys' and the controller's closures read it (liveCurrent)
        InputLog.write("Chosen: \(t.name)")
        details.ensure(t)
        let id = t.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { if selected == id, scrollY < 200 || true { MusicPlayer.shared.play(t) } }
        for n in shelf.drop(while: { $0.id != id }).prefix(3) { details.ensure(n) }   // the next ones ready before they are chosen
    }
    private func move(_ d: Int) {
        let s = makeShelf()   // as it is now (liveCurrent)
        if s.map(\.id) != shelf.map(\.id) { shelf = s }
        guard !s.isEmpty else { return }
        let live = UserDefaults.standard.string(forKey: "shell.selected") ?? selected   // as liveCurrent: not this closure's copy
        let i = s.firstIndex { $0.id == live } ?? 0
        choose(s[max(0, min(s.count - 1, i + d))])
    }
    private func play(_ t: Title, _ source: String = "click") { UISound.select.play(); MusicPlayer.shared.pause(); titles.play(t, from: source) }
    private func showOptions(_ t: Title) { UISound.select.play(); InputLog.write("Options opened: \(t.name) (on screen \(current?.name ?? "none"))"); options = t }
    private func favorite() { if let t = liveCurrent() { titles.toggleFavorite(t); UISound.select.play() } }
    private func nextFilter(_ d: Int) {
        let f = filters.map(\.0), i = f.firstIndex(of: filter) ?? 0
        filter = f[(i + d + f.count) % f.count]; UISound.move.play()
    }
    private func back() {
        if sheet > 0.05 { pageRequest = "home"; UISound.back.play() }
        else if window?.styleMask.contains(.fullScreen) == true { UISound.back.play(); Router.shared.leaveConsole() }   // console mode leaves, as its B did
    }

    /// The chosen game as the shelf is now (its list made again, not the one kept): for the keys and the controller. When the chosen game is not in the new list
    /// (a library rescan mid-build drops it for a moment), the game on screen, never the shelf's first: that fallback opened the first game's Options (Pokopia,
    /// the most recently played, during its rebuild) when another one was highlighted
    private func liveCurrent(_ why: String = "") -> Title? {
        // The key monitor and the controller's route are closures made once, when the shelf appeared: the chosen game is read from where a click on the shelf
        // writes it (the defaults), not from the copy of this view they hold. Theirs stayed at the game chosen when Cartridge started (Ocarina of Time's
        // Options for every game, 2026-12-12), or the first one chosen after a build
        let live = UserDefaults.standard.string(forKey: "shell.selected") ?? selected
        let s = makeShelf()
        let shown = s.first { $0.id == live }
        let t = shown ?? current ?? s.first
        if !why.isEmpty {
            InputLog.write("\(why): \(t?.name ?? "none") (chosen \(live.split(separator: "/").last ?? "-"), the view's copy \(selected.split(separator: "/").last ?? "-"), in the new list: \(shown != nil), shelf \(s.count) games, first \(s.first?.name ?? "-"))")
        }
        if s.map(\.id) != shelf.map(\.id) { shelf = s }
        return t
    }
    private func padRoute() -> GamepadNav.Route {
        GamepadNav.Route(
            move: { d in d > 0 ? (pageRequest = "page") : back() },
            moveX: { d in if sheet < 0.5 { move(d) } },
            page: nextFilter,
            play: { if ShellView.owner == me, let t = liveCurrent("controller A") { play(t, "controller A") } },
            back: back,
            menu: { openSettings() },
            home: { if let t = shelf.first(where: { titles.isRunning($0) }) { titles.play(t) } },
            option: { if ShellView.owner == me, let t = liveCurrent("controller Options") { showOptions(t) } },
            fav: favorite)
    }
    private func attach() {
        detach()   // a second appearance of this shelf: its first monitor goes, not left beside the new one
        pad.setBase(padRoute(), window: window)
        Router.shared.attach(openWindow)
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            guard ShellView.owner == me, e.window === window, e.window?.attachedSheet == nil, !(e.window?.firstResponder is NSTextView) else { return e }
            switch e.keyCode {
            case 123 where e.modifierFlags.contains(.option): if sheet < 0.5, let t = liveCurrent() { shift(t, -1); return nil }   // ⌥←: the chosen cartridge one place left
            case 124 where e.modifierFlags.contains(.option): if sheet < 0.5, let t = liveCurrent() { shift(t, 1); return nil }
            case 123: if sheet < 0.5 { move(-1); return nil }
            case 124: if sheet < 0.5 { move(1); return nil }
            case 125: if sheet < 0.05 { pageRequest = "page"; return nil }
            case 126: if sheet > 0.05 && scrollY < 900 { back(); return nil }
            case 36, 76: if !e.isARepeat, let t = liveCurrent("Return key") { play(t, "Return key"); return nil }
            case 53: back(); return nil
            case 48: nextFilter(e.modifierFlags.contains(.shift) ? -1 : 1); return nil
            default:
                switch e.charactersIgnoringModifiers?.lowercased() {
                case "f" where e.modifierFlags.intersection([.command, .option, .control]).isEmpty: favorite(); return nil
                case "o" where e.modifierFlags.intersection([.command, .option, .control]).isEmpty: if let t = liveCurrent("O key") { showOptions(t) }; return nil
                default: break
                }
            }
            return e
        }
    }
    private func detach() {
        if let keys { NSEvent.removeMonitor(keys) }
        keys = nil
    }
}

// MARK: pieces

/// The chosen game's art across the window, drifting slowly, darker as the page rises. Core Animation draws and moves it (WallLayer): SwiftUI does nothing per
/// frame, so the drift runs at the screen's rate and costs next to nothing
struct Wallpaper: View {
    let title: Title?
    let moving: Bool
    let dim: Double
    @ObservedObject private var details = DetailsStore.shared
    var body: some View {
        let _ = details.version
        ZStack {
            Color.black
            WallLayer(image: title.flatMap { details.wallCG($0) }, game: title?.id ?? "", key: title.flatMap { details.wallName($0) } ?? "", moving: moving)
            if let t = title, details.wallCG(t) == nil { NoArtBackdrop(title: t) }
            LinearGradient(stops: [.init(color: .black.opacity(0.45), location: 0), .init(color: .clear, location: 0.16), .init(color: .clear, location: 0.55),
                                   .init(color: .black.opacity(0.8), location: 1)], startPoint: .top, endPoint: .bottom)
            Color.black.opacity(0.6 * dim)
        }
        .clipped()
        .allowsHitTesting(false)
    }
}

/// A layer showing the art, filling the view, drifting slowly (a pan back and forth over 50 s, its swing a share of the view's size so a full screen moves as
/// visibly as a small window, under a slower breathing zoom); a new picture cross-fades in. The drift is stepped by a display
/// link at 60 frames a second (20 showed its steps), only while its window can be seen, not left to an endless Core Animation animation: macOS composites the window at the screen's full rate for as long as such an
/// animation runs (120 Hz here: a third of the window server's time for a picture that moves a point a second)
struct WallLayer: NSViewRepresentable {
    let image: CGImage?
    let game: String
    let key: String
    let moving: Bool
    final class View: NSView {
        let art = CALayer()
        var key = ""
        var game = ""
        private var link: CADisplayLink?
        private var t0 = CACurrentMediaTime()
        private var swing = CGSize(width: 24, height: 8)   // the pan's reach each way, set from the view's size
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.backgroundColor = NSColor.black.cgColor
            art.contentsGravity = .resizeAspectFill
            art.minificationFilter = .trilinear
            art.actions = ["transform": NSNull(), "position": NSNull(), "bounds": NSNull()]
            layer?.addSublayer(art)
        }
        required init?(coder: NSCoder) { fatalError() }
        override func layout() {
            super.layout()
            CATransaction.begin(); CATransaction.setDisableActions(true)
            // the pan reaches 3.5% of the width and 2% of the height each way (a fixed 24 points was under 1% of a full screen, too little to see)
            swing = CGSize(width: max(24, bounds.width * 0.035), height: max(8, bounds.height * 0.02))
            art.frame = bounds.insetBy(dx: -(swing.width + 4), dy: -(swing.height + 4))   // room for the drift
            CATransaction.commit()
        }
        func drift(_ on: Bool) {
            if on, link == nil {
                let l = displayLink(target: self, selector: #selector(step))
                l.preferredFrameRateRange = CAFrameRateRange(minimum: 48, maximum: 60, preferred: 60)
                l.add(to: .main, forMode: .common)
                link = l
            } else if !on, let l = link { l.invalidate(); link = nil }
        }
        @objc private func step(_ l: CADisplayLink) {
            let t = CACurrentMediaTime() - t0
            let p = sin(t * .pi / 25)                      // -1 … 1, a full swing in 50 s
            let z = 1.03 + 0.03 * sin(t * .pi / 37)       // 1.0 … 1.06, out of step with the pan so the path does not repeat each swing
            CATransaction.begin(); CATransaction.setDisableActions(true)
            art.transform = CATransform3DTranslate(CATransform3DMakeScale(CGFloat(z), CGFloat(z), 1), swing.width * CGFloat(p), -swing.height * CGFloat(p), 0)
            CATransaction.commit()
        }
        override func viewDidMoveToWindow() { if window == nil { drift(false) } }
    }
    func makeNSView(context: Context) -> View { View() }
    func updateNSView(_ v: View, context: Context) {
        if v.key != key || v.game != game {
            let fade = CATransition(); fade.type = .fade; fade.duration = v.game == game ? 2.5 : 0.6   // the game's next wallpaper slowly, another game's quickly
            v.art.add(fade, forKey: "fade")
            v.art.contents = image
            v.key = image == nil ? "" : key; v.game = game
        } else if v.art.contents == nil, let image { v.art.contents = image }
        v.drift(moving)
    }
}

/// A game's cover: a Switch game's (Covers.swift), else the details' cover or the app's icon
struct CoverImage: View {
    let title: Title
    @ObservedObject private var details = DetailsStore.shared
    var body: some View {
        let _ = details.version
        if let g = title.game { CoverArt(game: g) }
        else if let i = details.image(title, details.details(title)?.cover) {
            let aspect = i.size.width / max(i.size.height, 1)
            if abs(aspect - 1) < 0.12 { Image(nsImage: i).resizable().interpolation(.high).aspectRatio(contentMode: .fill) }
            else {
                // a tall box or a wide banner: all of it, over a soft copy of itself filling the square, so its name is not cut off
                // (the soft copy is an overlay of a clear square, so a tall picture filling it does not make the square tall)
                Color.clear
                    .overlay(Image(nsImage: i).resizable().aspectRatio(contentMode: .fill).blur(radius: 18).saturation(1.2).opacity(0.8))
                    .overlay(Image(nsImage: i).resizable().interpolation(.high).aspectRatio(contentMode: .fit).shadow(color: .black.opacity(0.5), radius: 6))
                    .clipped()
            }
        }
        else if let app = title.app { Image(nsImage: NSWorkspace.shared.icon(forFile: app.path)).resizable().aspectRatio(contentMode: .fit).padding(12) }
        else { ZStack { Brand.lift; Image(systemName: "gamecontroller.fill").font(.largeTitle).foregroundStyle(.white.opacity(0.6)) } }
    }
}

/// A game as a cartridge: a dark shell with a stepped, ribbed top and its cover as the label
struct CartridgeShape: View {
    let title: Title?
    var width: CGFloat = 118
    var lit = 0.0
    var body: some View {
        let w = width, h = w * 1.18
        let shell = UnevenRoundedRectangle(topLeadingRadius: w * 0.07, bottomLeadingRadius: w * 0.1, bottomTrailingRadius: w * 0.1, topTrailingRadius: w * 0.07, style: .continuous)
        ZStack(alignment: .top) {
            shell.fill(LinearGradient(colors: [Color(white: 0.22), Color(white: 0.1)], startPoint: .top, endPoint: .bottom))
            RoundedRectangle(cornerRadius: w * 0.04, style: .continuous).fill(Color(white: 0.28)).frame(width: w * 0.84, height: h * 0.16).offset(y: -h * 0.035)
            VStack(spacing: h * 0.022) { ForEach(0..<4, id: \.self) { _ in Capsule().fill(.black.opacity(0.35)).frame(width: w * 0.7, height: h * 0.012) } }.offset(y: h * 0.012)
            Group {
                if let title { CoverImage(title: title) }
                else { ZStack { Color(white: 0.16); Image(systemName: "plus").font(.system(size: w * 0.3, weight: .light)).foregroundStyle(.white.opacity(0.8)) } }
            }
            .frame(width: w * 0.84, height: w * 0.84).clipShape(RoundedRectangle(cornerRadius: w * 0.05, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: w * 0.05, style: .continuous).strokeBorder(.white.opacity(0.12)))
            .offset(y: h * 0.2)
        }
        .frame(width: w, height: h)
        .overlay(shell.strokeBorder(LinearGradient(colors: [Brand.cyan, Brand.red], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 3).opacity(lit))
        // a blurred shadow costs the window server a pass every frame the wallpaper moves under it: only the chosen cartridge glows, the others sit on a solid edge
        .background(alignment: .bottom) { shell.fill(.black.opacity(0.55)).frame(width: w, height: h).offset(y: 5) }
        .shadow(color: Brand.cyan.opacity(0.5 * lit), radius: lit > 0 ? 26 : 0, y: 6)
    }
}

struct Shelf: View {
    let titles: [Title]
    let selected: String?
    let choose: (Title) -> Void
    let play: (Title) -> Void
    let add: () -> Void
    /// Rearranging: a cartridge dropped on another (dragged id, target id, after it), a menu's move (by places, Int.min / Int.max for the start / end), and back
    /// to recently played first
    struct Arrange { let drop: (String, String, Bool) -> Void; let shift: (Title, Int) -> Void; let reset: () -> Void; let arranged: Bool }
    let arrange: Arrange
    @State private var target: String?   // the cartridge a drag is over
    @ObservedObject private var all = Titles.shared
    @ObservedObject private var health = HealthStore.shared
    var body: some View {
        GeometryReader { geo in ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(alignment: .bottom, spacing: 24) {
                    item(nil)
                    ForEach(titles) { t in arrangeable(t).id(t.id) }
                }
                // room after the last cartridge to bring it to the middle too, so its name never sits under the label's music line at the right
                .padding(.leading, 140).padding(.trailing, max(140, geo.size.width / 2 - 72)).padding(.top, 60).padding(.bottom, 12)
                .background(alignment: .bottom) {
                    // the ledge the cartridges stand on, lit in the brand's two colours
                    Capsule().fill(LinearGradient(colors: [Brand.cyan.opacity(0), Brand.cyan.opacity(0.7), Brand.red.opacity(0.7), Brand.red.opacity(0)], startPoint: .leading, endPoint: .trailing))
                        .frame(height: 2).shadow(color: Brand.cyan.opacity(0.6), radius: 14).padding(.horizontal, 60)
                }
            }
            .scrollIndicators(.hidden)
            .onChange(of: selected) { if let s = selected { withAnimation(.easeOut(duration: 0.3)) { proxy.scrollTo(s, anchor: .center) } } }
            .onAppear { if let s = selected { proxy.scrollTo(s, anchor: .center) } }
        } }
        .frame(height: 260)
    }
    /// A cartridge that can be dragged to another place on the shelf, or moved from its menu; a click, a double-click and the keys act as before
    private func arrangeable(_ t: Title) -> some View {
        let i = titles.firstIndex { $0.id == t.id } ?? 0
        return item(t)
            .overlay {   // the cartridge a dragged one takes the place of
                if target == t.id { RoundedRectangle(cornerRadius: 14).strokeBorder(Brand.cyan, lineWidth: 3).shadow(color: Brand.cyan, radius: 10).padding(-6).allowsHitTesting(false) }
            }
            .draggable(t.id) { CartridgeShape(title: t, width: 118, lit: 1).opacity(0.85) }
            .dropDestination(for: String.self) { ids, _ in
                target = nil
                guard let id = ids.first, id != t.id, let from = titles.firstIndex(where: { $0.id == id }) else { return false }   // only a cartridge of this shelf
                arrange.drop(id, t.id, from < i)
                return true
            } isTargeted: { on in if on { target = t.id } else if target == t.id { target = nil } }
            .contextMenu {
                Button("Move Left") { arrange.shift(t, -1) }.disabled(i == 0)
                Button("Move Right") { arrange.shift(t, 1) }.disabled(i == titles.count - 1)
                Button("Move to Start") { arrange.shift(t, Int.min) }.disabled(i == 0)
                Button("Move to End") { arrange.shift(t, Int.max) }.disabled(i == titles.count - 1)
                Divider()
                Button("Sort by Recently Played") { arrange.reset() }.disabled(!arrange.arranged)
            }
    }
    private func item(_ t: Title?) -> some View {
        let on = t?.id == selected && t != nil
        return CartridgeShape(title: t, width: on ? 144 : 118, lit: on ? 1 : 0)
            .overlay(alignment: .top) {   // the name above the chosen one, taking no room on the shelf
                if on { Text(t?.name ?? "").font(.system(size: 15, weight: .bold)).foregroundStyle(.white).lineLimit(1).fixedSize().offset(y: -28).shadow(color: .black.opacity(0.6), radius: 6) }
            }
                .overlay(alignment: .topTrailing) {
                    if let t, all.isRunning(t) { Image(systemName: "play.circle.fill").font(.title2).foregroundStyle(.white, .green).offset(x: 6, y: -6) }
                    else if t?.game?.isSwitch2 == true { Text("2").font(.system(size: 12, weight: .black)).foregroundStyle(.white).frame(width: 20, height: 20).background(Circle().fill(Brand.red)).offset(x: 6, y: -6) }
                }
                .overlay(alignment: .topLeading) {   // a Rebuild is due (an update has a fix for this game): its reason is in the Options panel
                    if let g = t?.game, let f = health.due(g).first {
                        Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 11, weight: .black)).foregroundStyle(.white)
                            .frame(width: 22, height: 22).background(Circle().fill(f.level == .stop ? Color.red : Color.orange)).offset(x: -6, y: -6)
                            .help("Rebuild due: see Options")
                    }
                }
        .offset(y: on ? -30 : 0)
        .animation(.spring(duration: 0.35, bounce: 0.25), value: on)
        .contentShape(Rectangle())
        .onTapGesture { if let t { choose(t) } else { add() } }
        .simultaneousGesture(TapGesture(count: 2).onEnded { if let t { play(t) } })   // Shelf's own play: a double-click
        .help(t?.name ?? "Build a Switch game")
        .accessibilityElement(children: .ignore).accessibilityLabel(t?.name ?? "Add a game").accessibilityAddTraits(.isButton)
    }
}

/// The chosen game's label: its logo or name, where it comes from, a line about it, its numbers, Play, and its music
struct LabelPanel: View {
    let title: Title
    let track: Track?
    let play: () -> Void
    let options: () -> Void
    let more: () -> Void
    @ObservedObject private var details = DetailsStore.shared
    @ObservedObject private var titles = Titles.shared
    @ObservedObject private var music = MusicPlayer.shared
    @EnvironmentObject private var builder: Builder
    @State private var listing = false   // the list of the game's songs
    /// a build of this game in the queue or running (Builder.notReady's jobs, observed one by one through BuildWatch)
    private var buildJob: BuildJob? {
        guard let tid = title.game?.titleID.uppercased() else { return nil }
        return builder.jobs.first { ($0.state == .running || $0.state == .waiting) && $0.titleID?.uppercased() == tid }
    }
    /// building: what the button says under "Building…" while the game cannot start yet; nil, the game can be played
    @ViewBuilder private func playButton(building: String?) -> some View {
        Button(action: play) {
            HStack(spacing: 14) {
                Image(systemName: building == nil ? "play.fill" : "hammer.fill").font(.system(size: 18))
                VStack(alignment: .leading, spacing: 1) {
                    Text(building != nil ? "Building…" : titles.isRunning(title) ? "Resume" : "Play").font(.system(size: 20, weight: .bold))
                    Text(building ?? next).font(.system(size: 12, weight: .medium)).opacity(0.6)
                }
                Spacer()
            }
            .foregroundStyle(.black).padding(.horizontal, 22).frame(width: 400, height: 60)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(.white))
        }
        .buttonStyle(.plain).keyboardShortcut(.return, modifiers: [.command])
        .disabled(building != nil).opacity(building != nil ? 0.55 : 1)
    }
    var body: some View {
        let d = details.details(title), s = title.stats
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                Circle().fill(title.game != nil ? Brand.red : Brand.cyan).frame(width: 8, height: 8)
                HStack(spacing: 8) {
                    Text(title.platform.uppercased()).font(.system(size: 11, weight: .heavy)).tracking(2).foregroundStyle(.white.opacity(0.8))
                    // a bottle game's Wine rating (ProtonDB), so a game that will not run there says so before Play
                    if let c = DetailsStore.shared.details(title)?.compat {
                        Text(c == "borked" ? "WON'T RUN IN WINE" : c.uppercased()).font(.system(size: 10, weight: .heavy)).tracking(1.5)
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(Capsule().fill(["platinum": Color(white: 0.75), "gold": .yellow, "silver": .gray, "bronze": .orange][c] ?? .red).opacity(0.85))
                            .foregroundStyle(.black)
                    }
                }
            }
            if let logo = details.logo(title) {
                Image(nsImage: logo).resizable().interpolation(.high).aspectRatio(contentMode: .fit).frame(maxWidth: 400, maxHeight: 160).frame(width: 400, alignment: .leading)
                    .shadow(color: .black.opacity(0.5), radius: 14)
            } else {
                Text(title.name).font(.custom("Avenir Next", size: 34).weight(.heavy)).foregroundStyle(.white).lineLimit(2).minimumScaleFactor(0.6).frame(width: 400, alignment: .leading)
            }
            if let about = d?.about { Text(Self.firstSentence(about)).font(.system(size: 16, weight: .medium)).foregroundStyle(.white.opacity(0.8)).lineLimit(3).frame(width: 400, alignment: .leading) }
            Grid(alignment: .leading, horizontalSpacing: 30, verticalSpacing: 12) {
                GridRow { stat("PLAYED", s.seconds > 0 ? Stats.duration(s.seconds) : "Not yet"); stat("LAST", s.last.map { $0.formatted(.relative(presentation: .named)) } ?? "—") }
                GridRow { stat(title.game != nil ? "VERSION" : "FROM", title.game?.version ?? title.external?.store.rawValue ?? ""); stat("RELEASED", d?.released.map(Self.year) ?? "—") }
            }
            // a game being built again: its Play waits, greyed, until the build says Ready to play (Library.play refuses it meanwhile)
            if let job = buildJob { BuildWatch(job: job) { playButton(building: $0) } } else { playButton(building: nil) }
            HStack(spacing: 10) {
                if titles.isRunning(title) { round("stop.fill", "Stop") { UISound.back.play(); titles.stop(title) } }
                round("slider.horizontal.3", "Options", options)
                round(titles.favorites.contains(title.id) ? "heart.fill" : "heart", "Favorite") { titles.toggleFavorite(title) }
                round("arrow.down", "Game page", more)
                if let f = title.folder { round("folder", "Show", { NSWorkspace.shared.activateFileViewerSelecting([title.app ?? f]) }) }
            }
            if let track { player(track) }
        }
        .padding(28)
        .background(RoundedRectangle(cornerRadius: 28, style: .continuous).fill(.black.opacity(0.5)))
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(.white.opacity(0.14)))
        .environment(\.colorScheme, .dark)
    }
    /// What Play does
    private var next: String {
        guard let e = title.external else { return title.game.map { Library.shared.isFirstStart($0) ? "First start since its build" : "Plays here" } ?? "" }
        if let r = e.runtime, r == .crossover || r == .whisky { return "Opens in \(r.rawValue)\(e.bottle.map { " · \($0)" } ?? "")" }
        switch e.launch { case .app: return "Opens the app"; default: return "Opens through \(e.store == .heroic ? "Heroic" : e.runtime == .heroic ? "Heroic" : e.store.rawValue)" }
    }
    private func stat(_ k: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(k).font(.system(size: 10, weight: .heavy)).tracking(2).foregroundStyle(.white.opacity(0.5))
            Text(v).font(.system(size: 18, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
        }
    }
    private func round(_ sym: String, _ name: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: sym).font(.system(size: 17, weight: .semibold)).foregroundStyle(.white).frame(width: 46, height: 46).background(Circle().fill(.white.opacity(0.12)))
                Text(name).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.6))
            }.frame(width: 92)
        }.buttonStyle(.plain)
    }
    private func trackButton(_ sym: String, _ name: String, _ d: Int) -> some View {
        Button { music.change(title, by: d) } label: {
            Image(systemName: sym).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(music.changing ? 0.35 : 0.85)).frame(width: 26, height: 30).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(music.changing).help(name).accessibilityLabel(name)
    }
    private func player(_ t: Track) -> some View {
        HStack(spacing: 12) {
            EqualizerBars().frame(width: 76, height: 24).opacity(music.muted ? 0.25 : 1)
            if title.game != nil {
                Button { listing = true } label: {
                    HStack(spacing: 5) {
                        Text(t.name).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .bold)).opacity(0.6)
                    }.foregroundStyle(.white.opacity(music.muted ? 0.55 : 1)).frame(height: 30).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Choose a song").accessibilityLabel("Choose a song, now \(t.name)")
                .popover(isPresented: $listing, arrowEdge: .leading) { SongList(title: title) }
            } else { Text(t.name).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white.opacity(music.muted ? 0.55 : 1)).lineLimit(1) }
            Spacer()
            if title.game != nil {   // a Switch game's own files hold more tracks; a store's trailer is the only one
                trackButton("backward.fill", "Previous track", -1); trackButton("forward.fill", "Next track", 1)
            }
            Button { music.toggleMute() } label: {
                Image(systemName: music.muted ? "speaker.slash.fill" : "speaker.wave.2.fill").font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85)).frame(width: 30, height: 30).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(music.muted ? "Unmute the music" : "Mute the music")
        }
        .padding(.horizontal, 14).frame(width: 400, height: 50)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.white.opacity(0.07)))
    }
    static func firstSentence(_ s: String) -> String {
        guard let r = s.range(of: #"[.!?](\s|$)"#, options: .regularExpression), s.distance(from: s.startIndex, to: r.lowerBound) > 30 else { return s }
        return String(s[...r.lowerBound])
    }
    static func year(_ s: String) -> String { s.range(of: #"\d{4}"#, options: .regularExpression).map { String(s[$0]) } ?? s }
}

struct Card<C: View>: View {
    @ViewBuilder var content: C
    var body: some View {
        content.foregroundStyle(.white).padding(16)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(.black.opacity(0.55)))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.white.opacity(0.14)))
    }
}

struct BuildCard: View {
    @ObservedObject var job: BuildJob
    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(job.ready ? job.title : "Building \(job.title)").font(.system(size: 16, weight: .bold)).lineLimit(1)
                    Spacer()
                    if let o = job.overall { Text("\(Int(o * 100))%").font(.system(size: 13, weight: .semibold)).monospacedDigit().foregroundStyle(.white.opacity(0.7)) }
                }
                ProgressView(value: job.overall ?? 0).tint(Brand.cyan)
                Text(job.ready ? "Ready to play" : job.scanning ? "Getting ready to play" : "Not ready to play yet").font(.system(size: 13, weight: .semibold)).foregroundStyle(job.ready ? Color.green : .orange)
                Text((job.ready ? "Optimizing graphics in the background · " : "") + (job.eta.map { "About \(Stats.duration($0)) left · \(job.stage)" } ?? job.stage)).font(.system(size: 12)).foregroundStyle(.white.opacity(0.6))
            }.frame(width: 380)
        }
    }
}

struct Hint: View {
    let sym: String
    var key: String = ""
    let text: String
    var body: some View {
        HStack(spacing: 7) {
            if GCController.current != nil { Image(systemName: sym).font(.system(size: 18, weight: .semibold)) }
            else if !key.isEmpty { Text(key).font(.system(size: 12, weight: .bold, design: .rounded)).padding(.horizontal, 6).padding(.vertical, 2).background(RoundedRectangle(cornerRadius: 5).strokeBorder(.white.opacity(0.6))) }
            Text(text).font(.system(size: 14, weight: .medium))
        }.foregroundStyle(.white.opacity(0.85))
    }
}

/// The window a view is in
struct WindowFinder: NSViewRepresentable {
    let found: (NSWindow?) -> Void
    func makeNSView(context: Context) -> NSView { let v = NSView(); DispatchQueue.main.async { found(v.window) }; return v }
    func updateNSView(_ v: NSView, context: Context) { DispatchQueue.main.async { found(v.window) } }
}

extension Stats {
    static func duration(_ s: Double) -> String {
        let h = Int(s / 3600), m = Int(s / 60) % 60
        return h > 0 ? "\(h) h \(m) m" : m > 0 ? "\(m) m" : "under a minute"
    }
}

// MARK: options

/// A game's options: what Cartridge can do for it, by controller or pointer
struct OptionsPanel: View {
    let title: Title
    let close: () -> Void
    let pages: () -> Void
    let rebuild: (_ all: Bool) -> Void   // this Switch game, or every one (after a Cartridge update whose engine is newer)
    @State private var choosing = false
    @ObservedObject private var titles = Titles.shared
    @ObservedObject private var details = DetailsStore.shared
    @ObservedObject private var health = HealthStore.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title.name).font(.custom("Avenir Next", size: 26).weight(.heavy))
            Text(title.platform).foregroundStyle(.secondary).padding(.bottom, 8)
            if title.hasCartridgePages { row("slider.horizontal.3", "Game settings: graphics, frame rate, LAN play, users, mods, cheats, controls, saves", pages) }
            if let g = title.game, !Library.shared.running.contains(g.id) {
                let due = health.due(g), dueCount = Library.shared.games.filter { !health.due($0).isEmpty }.count
                row("hammer", due.isEmpty ? "Rebuild" : "Rebuild (an update has fixes for this game)", lit: !due.isEmpty) { rebuild(false) }
                ForEach(due + health.notes(g)) { f in   // why, in the panel only; the notes (a newer engine with nothing for this game, low space) carry no badge
                    Label(f.text, systemImage: f.level == .stop ? "xmark.octagon.fill" : f.level == .warn ? "exclamationmark.triangle.fill" : "info.circle").font(.callout).foregroundStyle(.secondary).padding(.horizontal, 14)
                }
                row("hammer.circle", dueCount == 0 ? "Rebuild All Switch Games" : "Rebuild the \(dueCount) Game\(dueCount == 1 ? "" : "s") an Update Has Fixes For") { rebuild(true) }
            }
            row(titles.favorites.contains(title.id) ? "heart.slash" : "heart", titles.favorites.contains(title.id) ? "Remove from Favorites" : "Add to Favorites") { titles.toggleFavorite(title); close() }
            if let f = title.app ?? title.folder { row("folder", "Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([f]); close() } }
            if let s = details.details(title)?.storePage, let u = URL(string: s) { row("bag", "Store page") { NSWorkspace.shared.open(u); close() } }
            row("photo.on.rectangle", "Choose Wallpaper…") { choosing = true }
            row("eye.slash", "Hide from the shelf") { titles.toggleHidden(title); close() }
            HStack { Spacer(); Button("Close", action: close).keyboardShortcut(.cancelAction) }.padding(.top, 8)
        }
        .padding(26).frame(width: 460)
        .sheet(isPresented: $choosing) { WallpaperPicker(title: title, close: { choosing = false; close() }) }
    }
    private func row(_ sym: String, _ text: String, lit: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: { UISound.select.play(); action() }) {
            Label(text, systemImage: sym).font(.system(size: 15, weight: .semibold)).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 10).padding(.horizontal, 14)
                .background(RoundedRectangle(cornerRadius: 12).fill(lit ? AnyShapeStyle(Color.orange.opacity(0.3)) : AnyShapeStyle(.primary.opacity(0.06))))
        }.buttonStyle(.plain)
    }
}

/// A Switch game's own pages (GameView's: settings, mods, cheats, controls, saves, screenshots), over the home
struct CartridgePages: View {
    let game: Game
    let close: () -> Void
    @State private var page: Page = .settings
    var body: some View {
        VStack(spacing: 0) {
            GameView(game: game, page: $page).id(game.id)
            Divider()
            HStack { Spacer(); Button("Done", action: close).keyboardShortcut(.cancelAction).controlSize(.large) }.padding(12)
        }
    }
}

enum ConsoleWindow {
    /// The shelf's window full screen (console mode), brought forward; should macOS refuse (another app full screen on this display), it covers the screen instead
    static func fullScreen(_ w: NSWindow) {
        w.backgroundColor = .black; w.titlebarAppearsTransparent = true; w.titleVisibility = .hidden
        w.collectionBehavior.insert(.fullScreenPrimary); w.styleMask.insert(.resizable)
        guard !w.styleMask.contains(.fullScreen) else { return }
        w.makeKeyAndOrderFront(nil); w.toggleFullScreen(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { if !w.styleMask.contains(.fullScreen), let s = w.screen ?? NSScreen.main { w.setFrame(s.frame, display: true, animate: true) } }
    }
}

/// For checking the interface without screen recording: with CARTRIDGE_SNAPSHOT=<folder> in its environment, Cartridge writes its key window to
/// <folder>/window-<n>.png every two seconds (and nothing otherwise)
enum DevSnapshot {
    private static var n = 0
    static func note(_ s: String) { if ProcessInfo.processInfo.environment["CARTRIDGE_SNAPSHOT"] != nil { NSLog("Cartridge layout: %@", s) } }
    static func start() {
        guard let dir = ProcessInfo.processInfo.environment["CARTRIDGE_SNAPSHOT"], !dir.isEmpty else { return }
        // CARTRIDGE_FRAME="x y w h" (Cocoa screen coordinates): where the window goes, for a test run on a chosen screen
        if let f = ProcessInfo.processInfo.environment["CARTRIDGE_FRAME"]?.split(separator: " ").compactMap({ Double($0) }), f.count == 4 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { NSApp.windows.first(where: \.isVisible)?.setFrame(NSRect(x: f[0], y: f[1], width: f[2], height: f[3]), display: true) }
        }
        // one picture per request: `xcrun swift -e` posting org.nxnative.cartridge.snapshot, or any tool that posts it
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("org.nxnative.cartridge.snapshot"), object: nil, queue: .main) { _ in
            n += 1
            for (i, w) in NSApp.windows.filter({ $0.isVisible && $0.contentView != nil }).enumerated() {
                guard let v = w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }
                v.cacheDisplay(in: v.bounds, to: rep)
                let name = w.title.isEmpty ? "window\(i)" : w.title.replacingOccurrences(of: "/", with: "-")
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent(String(format: "%03d-%@.png", n, name)))
            }
        }
    }
}

/// The music player's bars: twelve layers whose heights a display link steps at 20 frames a second (see WallLayer for why not an endless animation)
struct EqualizerBars: NSViewRepresentable {
    final class View: NSView {
        private var bars: [CALayer] = []
        private var link: CADisplayLink?
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            for i in 0..<12 {
                let bar = CALayer()
                bar.backgroundColor = NSColor(Brand.cyan).blended(withFraction: Double(i) / 11, of: NSColor(Brand.red))?.cgColor
                bar.cornerRadius = 1.5
                bar.actions = ["bounds": NSNull(), "position": NSNull()]
                layer?.addSublayer(bar); bars.append(bar)
            }
        }
        required init?(coder: NSCoder) { fatalError() }
        override func viewDidMoveToWindow() {
            link?.invalidate(); link = nil
            guard window != nil else { return }
            let l = displayLink(target: self, selector: #selector(step))
            l.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 20, preferred: 20)
            l.add(to: .main, forMode: .common); link = l
        }
        @objc private func step(_ l: CADisplayLink) {
            let t = CACurrentMediaTime(), h = bounds.height
            CATransaction.begin(); CATransaction.setDisableActions(true)
            for (i, b) in bars.enumerated() {
                let v = 4 + (h - 4) * abs(sin(t * (2.6 + Double(i % 5) * 0.7) + Double(i) * 0.8))
                b.frame = CGRect(x: CGFloat(i) * 6.5, y: (h - v) / 2, width: 3, height: v)
            }
            CATransaction.commit()
        }
    }
    func makeNSView(context: Context) -> View { View() }
    func updateNSView(_ v: View, context: Context) {}
}

/// Choose Wallpaper…: every picture the game has (the store's, and for a Switch game the screenshots you took), or one from a file; Automatic goes back to Cartridge's pick
struct WallpaperPicker: View {
    let title: Title
    let close: () -> Void
    @ObservedObject private var details = DetailsStore.shared
    var body: some View {
        let options = details.wallCandidates(title) + (title.game?.screenshots().prefix(12) ?? [])
        let current = details.wallName(title)
        VStack(alignment: .leading, spacing: 14) {
            Text("Wallpaper for \(title.name)").font(.title2.bold())
            ScrollView {
                if options.isEmpty {
                    Text("No pictures of this game here yet: choose a file, or take screenshots while you play (Capture, or ⌘⇧S).").foregroundStyle(.secondary).padding(.top, 40)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 12)], spacing: 12) {
                    ForEach(options, id: \.self) { u in
                        AsyncThumb(url: u).frame(height: 135).clipShape(RoundedRectangle(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(u.lastPathComponent == current ? Brand.cyan : .clear, lineWidth: 3))
                            .contentShape(Rectangle())
                            .onTapGesture { details.choose(title, wallpaper: u); UISound.select.play() }
                    }
                }
            }
            HStack {
                Button("Choose File…") {
                    let p = NSOpenPanel(); p.allowedContentTypes = [.image]; p.message = "Choose a picture for \(title.name)'s wallpaper (wide and large looks best)"
                    if p.runModal() == .OK, let u = p.url { details.choose(title, wallpaper: u) }
                }
                Button("Automatic") { details.choose(title, wallpaper: nil) }.disabled(details.details(title)?.chosenWall == nil)
                Spacer()
                Button("Done", action: close).keyboardShortcut(.defaultAction)
            }
        }
        .padding(22).frame(width: 820, height: 560)
    }
}

/// A game with no art of its own (none found, or details off): a dark backdrop lit in its cover's colours, never the cover blown up
struct NoArtBackdrop: View {
    let title: Title
    var body: some View {
        let accent = title.game.flatMap { Covers.shared.accent($0) } ?? coverAccent ?? Brand.cyan
        ZStack {
            Brand.ink
            RadialGradient(colors: [accent.opacity(0.55), .clear], center: UnitPoint(x: 0.3, y: 0.35), startRadius: 20, endRadius: 900)
            RadialGradient(colors: [Brand.red.opacity(0.25), .clear], center: UnitPoint(x: 0.85, y: 0.9), startRadius: 20, endRadius: 800)
        }
    }
    private var coverAccent: Color? {
        let d = DetailsStore.shared
        guard let img = d.image(title, d.details(title)?.cover) ?? title.app.map({ NSWorkspace.shared.icon(forFile: $0.path) }) else { return nil }
        return Covers.accent(of: img).map { Color(nsColor: $0) }
    }
}


/// Redraws its content as a build moves on (a job's own changes do not reach the views that hold the Builder): nil while the game can be played, else what the
/// build is doing (Builder.notReady: waiting, running before its app is ready, or macOS's first-launch scan after it)
struct BuildWatch<Content: View>: View {
    @ObservedObject var job: BuildJob
    let content: (String?) -> Content
    var body: some View {
        let busy = (job.state == .running || job.state == .waiting) && !job.ready   // macOS's scan after Ready to play does not hold Play (Builder.notReady)
        content(!busy ? nil : job.state == .waiting ? "Waiting to build" : job.eta.map { "About \(Stats.duration($0)) left" } ?? job.stage)
    }
}


/// Which game each Options and Play press went to, and what the shelf held then (~/Library/Application Support/nxnative/cartridge/input.log, kept under 200 KB):
/// the evidence for a press that reaches another game than the one on screen, which has not been seen happening here
enum InputLog {
    private static let url = Game.supportRoot.appendingPathComponent("cartridge/input.log")
    private static let queue = DispatchQueue(label: "cartridge.inputlog")
    static func write(_ line: String) {
        let text = "\(ISO8601DateFormatter().string(from: Date())) \(line)\n"
        queue.async {
            let fm = FileManager.default
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let n = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, n > 200_000 { try? fm.removeItem(at: url) }
            if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(text.utf8)); try? h.close() }
            else { try? Data(text.utf8).write(to: url) }
        }
    }
}
