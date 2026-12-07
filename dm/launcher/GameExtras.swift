// The choices a game's own settings window (dm/mac/Launcher.swift) offers beside its settings rows, for Cartridge, which starts games without that window
// (DM_LAUNCHER=0): the user (account.user and the <save>.users registry, dm/host/hle_account_users.c), the LAN peers (launcher.DM_LAN_PEERS) and the
// microphone's input device (launcher.DM_MIC_DEVICE). Each is kept where the window keeps it, in the game's own preferences, so the app's launcher
// (dm/mac/launcher.c) applies it however the game starts. frontend_gaps.py lists what the window offers that Cartridge does not.
import SwiftUI
import CoreAudio

/// The game's local users: <save>.users ("nxnative-users-2 <mask>" then "name <1..8> <nickname>" lines), read and written as the host does
enum GameUsers {
    static let count = 8, nickMax = 32
    struct Entry: Identifiable, Hashable { let slot: Int; let name: String; var id: Int { slot } }

    static func file(_ g: Game) -> URL { URL(fileURLWithPath: g.saveFolder.path + ".users") }

    /// The registered users (user 1 always), nil when the registry is unreadable (left as it is, as the host does)
    static func read(_ g: Game) -> (mask: Int, names: [Int: String])? {
        guard let data = try? Data(contentsOf: file(g)) else { return (1, [:]) }   // none yet: user 1 only
        guard let text = String(data: data, encoding: .utf8), !text.contains("\0") else { return nil }
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\r")) }
        if lines.last == "" { lines.removeLast() }
        guard let head = lines.first?.split(separator: " "), head.count == 2, head[0] == "nxnative-users-1" || head[0] == "nxnative-users-2",
              let mask = Int(head[1], radix: 16), mask & 1 == 1, mask < 1 << count else { return nil }
        var names: [Int: String] = [:]
        for l in lines.dropFirst() {
            let p = l.split(separator: " ", maxSplits: 2)
            guard head[0] == "nxnative-users-2", p.count == 3, p[0] == "name", let n = Int(p[1]), (1...count).contains(n), mask & (1 << (n - 1)) != 0, valid(String(p[2])) else { return nil }
            names[n - 1] = String(p[2])
        }
        return (mask, names)
    }

    static func valid(_ nick: String) -> Bool {
        !nick.isEmpty && nick.utf8.count <= nickMax && nick.first != " " && nick.last != " " && !nick.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7f }
    }

    static func entries(_ g: Game) -> [Entry]? {
        guard let r = read(g) else { return nil }
        return (0..<count).filter { r.mask & (1 << $0) != 0 }.map { Entry(slot: $0, name: r.names[$0] ?? ($0 == 0 ? "Player" : "Player \($0 + 1)")) }
    }

    /// Written whole beside it and renamed into place, as the host writes it
    static func write(_ g: Game, mask: Int, names: [Int: String]) -> Bool {
        var text = "nxnative-users-\(names.isEmpty ? 1 : 2) \(String(format: "%02x", mask))\n"
        for s in 0..<count where names[s] != nil { text += "name \(s + 1) \(names[s]!)\n" }
        let f = file(g)
        try? FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
        return (try? Data(text.utf8).write(to: f, options: .atomic)) != nil
    }

    /// The next free slot, registered (with a nickname when one is given); nil when all 8 are taken or the registry cannot be written
    static func add(_ g: Game, name: String) -> Int? {
        guard let r = read(g), let slot = (1..<count).first(where: { r.mask & (1 << $0) == 0 }) else { return nil }
        var names = r.names; if valid(name) { names[slot] = name }
        return write(g, mask: r.mask | (1 << slot), names: names) ? slot : nil
    }

    static func rename(_ g: Game, slot: Int, name: String) -> Bool {
        guard let r = read(g), r.mask & (1 << slot) != 0 else { return false }
        var names = r.names; names[slot] = valid(name) ? name : nil
        return write(g, mask: r.mask, names: names)
    }

    /// The chosen user: account.user ("2".."8"; none for user 1) in the game's preferences, which launcher.c turns into DM_USER
    static func selected(_ prefs: UserDefaults?, among users: [Entry]) -> Int {
        guard let s = prefs?.string(forKey: "account.user"), let n = Int(s), users.contains(where: { $0.slot == n - 1 }) else { return 0 }
        return n - 1
    }
    static func select(_ slot: Int, _ prefs: UserDefaults?) {
        if slot <= 0 { prefs?.removeObject(forKey: "account.user") } else { prefs?.set("\(slot + 1)", forKey: "account.user") }
    }
}

struct GameUserRow: View {
    let game: Game
    @State private var users: [GameUsers.Entry] = []
    @State private var corrupt = false
    @State private var slot = 0
    @State private var naming: Int?   // -1: a new user
    @State private var name = ""
    private var prefs: UserDefaults? { UserDefaults(suiteName: game.bundleID) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if corrupt {
                LabeledContent("User", value: "The user list could not be read")
            } else {
                Picker("User", selection: Binding(get: { slot }, set: { slot = $0; GameUsers.select($0, prefs) })) {
                    ForEach(users) { Text($0.name).tag($0.slot) }
                }
                HStack {
                    Button("Add User…") { name = ""; naming = -1 }.disabled(users.count >= GameUsers.count)
                    Button("Rename…") { name = users.first { $0.slot == slot }?.name ?? ""; naming = slot }
                }
                Text("Each user has a save of their own. The game starts as the user chosen here, from Cartridge or from Finder.").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .onAppear(perform: load)
        .alert(naming == -1 ? "Add User" : "Rename User", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Name (up to 32 characters)", text: $name)
            Button("Cancel", role: .cancel) { naming = nil }
            Button(naming == -1 ? "Add" : "Rename") {
                if naming == -1 { if let s = GameUsers.add(game, name: name) { GameUsers.select(s, prefs) } }
                else if let s = naming { _ = GameUsers.rename(game, slot: s, name: name) }
                naming = nil; load()
            }
        }
    }
    private func load() {
        guard let u = GameUsers.entries(game) else { corrupt = true; return }
        users = u; slot = GameUsers.selected(prefs, among: u)
    }
}

/// The other players' addresses while LAN play is on, for when they do not appear by themselves (launcher.DM_LAN_PEERS, which launcher.c passes on)
struct LanPeersField: View {
    let game: Game
    @State private var text = ""
    private var prefs: UserDefaults? { UserDefaults(suiteName: game.bundleID) }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField("Players on this network", text: $text, prompt: Text("192.168.0.101, 192.168.0.102"))
                .onChange(of: text) { prefs?.set(text, forKey: "launcher.DM_LAN_PEERS") }
            Text("Addresses of the other players, separated by commas, when they do not appear on their own. Each must be on this Wi-Fi or Ethernet.").font(.footnote).foregroundStyle(.secondary)
        }
        .onAppear { text = prefs?.string(forKey: "launcher.DM_LAN_PEERS") ?? "" }
    }
}

/// The microphone's input device while Microphone is on (launcher.DM_MIC_DEVICE: a Core Audio device UID, or "default")
struct MicDevicePicker: View {
    let game: Game
    @State private var choice = "default"
    @State private var devices: [(uid: String, name: String)] = []
    private var prefs: UserDefaults? { UserDefaults(suiteName: game.bundleID) }
    var body: some View {
        Picker("Microphone input", selection: Binding(get: { choice }, set: { choice = $0; prefs?.set($0, forKey: "launcher.DM_MIC_DEVICE") })) {
            Text("System Default").tag("default")
            if choice != "default" && !devices.contains(where: { $0.uid == choice }) { Text("Selected device unavailable").tag(choice) }
            ForEach(devices, id: \.uid) { Text($0.name).tag($0.uid) }
        }
        .onAppear { choice = prefs?.string(forKey: "launcher.DM_MIC_DEVICE") ?? "default"; devices = Self.inputs() }
    }

    static func inputs() -> [(uid: String, name: String)] {
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.stride)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { d -> (uid: String, name: String)? in
            guard hasInput(d), let uid = string(d, kAudioDevicePropertyDeviceUID), let name = string(d, kAudioObjectPropertyName), !uid.isEmpty else { return nil }
            return (uid, name)
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
    private static func hasInput(_ d: AudioDeviceID) -> Bool {
        var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration, mScope: kAudioDevicePropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(d, &a, 0, nil, &size) == noErr, size >= UInt32(MemoryLayout<AudioBufferList>.size) else { return false }
        let data = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { data.deallocate() }
        guard AudioObjectGetPropertyData(d, &a, 0, nil, &size, data) == noErr else { return false }
        return UnsafeMutableAudioBufferListPointer(data.assumingMemoryBound(to: AudioBufferList.self)).contains { $0.mNumberChannels > 0 }
    }
    private static func string(_ d: AudioDeviceID, _ sel: AudioObjectPropertySelector) -> String? {
        var a = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var v: CFString?; var size = UInt32(MemoryLayout<CFString?>.size)
        let st = withUnsafeMutablePointer(to: &v) { AudioObjectGetPropertyData(d, &a, 0, nil, &size, UnsafeMutableRawPointer($0)) }
        guard st == noErr, let v else { return nil }
        return v as String
    }
}
