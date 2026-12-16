// Each game's music for its page, and the player that plays it. The page shows only the track's name.
//   Switch games   a background-music stream from the game's own files (its RomFS images and add-on content, dm/tools/romfs_image.py's format), decoded here:
//                  a Nintendo BWAV stream (DSP-ADPCM or PCM16), or a Wwise stream (WEM.swift: Opus, Platinum ADPCM) of a music package (.pck) or of Star Fox's
//                  data.zip. Named from its file ("BGM_LonLonRanch" → "Lon Lon Ranch"); a Wwise stream has no name, so a number
//   Other games    the audio of the game's first trailer in Steam's store (its HLS audio, the first segments), named by the game
// A minute and a half at most, kept in the game's details folder (Meta.swift) as music.caf or music.mp4, with music.json naming it. Fetched only while Find art,
// details and music online is on; a Switch game's music is read from its own files and needs no network. Every Switch game on the shelf gets its track as it is
// installed (fill), and one that has none is looked at again after each rebuild and each change of this finder (revision). The buttons beside its name step through the
// game's other tracks (change), its name opens the list of them all (SongList.swift); the one chosen is kept.
import Accelerate
import AppKit
import AVFoundation
import Foundation

struct Track: Codable, Equatable { var name: String; var file: String; var key: String? }   // key: which of the game's own streams it is (Song.key)

enum MusicFinder {
    static let seconds = 90.0

    static func track(_ t: Title) -> Track? {
        guard let d = try? Data(contentsOf: DetailsStore.folder(t).appendingPathComponent("music.json")) else { return nil }
        return try? JSONDecoder().decode(Track.self, from: d)
    }
    /// Raised when the finder learns a format or a place, so the games it found nothing in are looked at again
    static let revision = 2
    private static let queue = MusicQueue()
    /// Finds and keeps the game's track when it has none yet
    static func ensure(_ t: Title) async -> Track? { await queue.ensure(t) }
    /// The game's next track (1) or the one before (-1), kept as its track; nil when it has no other
    static func change(_ t: Title, by d: Int) async -> Track? { await queue.change(t, by: d) }
    /// One of its songs, from the list, kept as its track
    static func choose(_ t: Title, _ key: String) async -> Track? { await queue.choose(t, key) }
    /// Every song the game has, by name, the numbered ones last
    struct Entry: Identifiable { let key: String; var name: String; let seconds: Double?; let numbered: Bool; var id: String { key } }
    static func list(_ t: Title) async -> [Entry] { await queue.list(t) }
    /// The player's own name for a song (empty: the one it had); the track's as it is now when it is the one playing
    static func rename(_ t: Title, _ key: String, _ name: String) async -> Track? { await queue.rename(t, key, name) }
    /// Every Switch game's track, one after the other, as games are installed or rebuilt; none is read while a game runs
    static func fill(_ titles: [Title]) {
        let games = titles.filter { $0.game != nil }
        Task.detached(priority: .utility) {
            for t in games {
                guard await MainActor.run(body: { Library.shared.running.isEmpty }) else { return }
                _ = await ensure(t)
            }
        }
    }
    /// One search at a time: the page and fill may ask for the same game at once
    private actor MusicQueue {
        func ensure(_ t: Title) async -> Track? { await MusicFinder.find(t) }
        func change(_ t: Title, by d: Int) -> Track? { MusicFinder.step(t, by: d) }
        func choose(_ t: Title, _ key: String) -> Track? { MusicFinder.pick(t, key) }
        func list(_ t: Title) -> [Entry] { MusicFinder.entries(t) }
        func rename(_ t: Title, _ key: String, _ name: String) -> Track? { MusicFinder.name(t, key, name) }
    }
    private static func find(_ t: Title) async -> Track? {
        let dir = DetailsStore.folder(t), meta = dir.appendingPathComponent("music.json")
        if let k = track(t), FileManager.default.fileExists(atPath: dir.appendingPathComponent(k.file).path) { return k }
        // "none <what was looked at>": not looked for again until that changes (a Switch game's build, this finder), or for a month (a store's trailer)
        let none = "none \(revision) \(t.game?.buildStamp ?? "")"
        if let a = try? FileManager.default.attributesOfItem(atPath: meta.path), let m = a[.modificationDate] as? Date {
            if t.game != nil { if (try? String(contentsOf: meta, encoding: .utf8)) == none { return nil } }
            else if Date().timeIntervalSince(m) < 30 * 86400 { return nil }
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var found: Track?
        if let g = t.game {
            let roms = images(g)
            if roms.isEmpty { return nil }   // its files cannot be read now (a drive away): nothing to remember
            found = fromImages(roms, dir: dir)
        } else if DetailsStore.online, let e = t.external {
            var id: Int?
            if e.store == .steam { id = Int(e.id.split(separator: ":")[1].split(separator: "@")[0]) } else { id = await DetailsStore.steamSearch(e.name) }
            if let id { found = await trailer(id, name: t.name, dir: dir) }
        }
        try? (found.flatMap { try? JSONEncoder().encode($0) } ?? Data(none.utf8)).write(to: meta)
        return found
    }

    // MARK: from the game's files

    /// The game's RomFS images: its own, each program's of a game made of several (Xenoblade Chronicles: Definitive Edition's data is in one), and its add-on
    /// content's (a Switch 2 Edition can keep all its data there: Xenoblade Chronicles 3)
    static func images(_ g: Game) -> [RomImage] {
        func all(_ name: String) -> [URL] { children(g.data(name)).filter { $0.pathExtension == "img" }.sorted { $0.lastPathComponent < $1.lastPathComponent } }
        return ([g.data("romfs.img")] + all("romfs_programs") + all("aoc")).compactMap(RomImage.init)
    }
    /// A stream of the game's that may be its music
    struct Song { let rom: RomImage; let offset: UInt64; let size: Int; let name: String; let key: String; let bwav: Bool
        var numbered: Bool { !bwav && name.range(of: #"^Track \d+$"#, options: .regularExpression) != nil }
        func named(_ n: String) -> Song { Song(rom: rom, offset: offset, size: size, name: n, key: key, bwav: bwav) }
        var length: Double? {
            guard let h = rom.read(at: offset, count: 64) else { return nil }
            return bwav ? BWAV.length(h) : WEM.length(h, size: size)
        }
        func load() -> AVAudioPCMBuffer? {
            if !bwav { guard let head = rom.read(at: offset, count: 64), WEM.known(head) else { return nil } }
            guard let data = rom.read(at: offset, count: size) else { return nil }
            return bwav ? BWAV.decode(data, seconds: seconds) : WEM.decode(data, seconds: seconds)
        }
    }
    static let sizes = 3 << 19...16 << 20   // 1.5 to 16 MB: whole songs, not stings or an hour's ambience
    /// The game's songs, the best guess first. BWAV streams by name: background music, the long ones, not jingles, bosses or scenes. Wwise's have no name: those of its
    /// largest music package, else of its one package of every stream (Pokémon Legends: Z-A's Stream.pck), else of Star Fox's data.zip, by length, from a third of the
    /// way down the usual songs (3 to 9 MB), numbered by length
    static func songs(_ roms: [RomImage]) -> [Song] {
        let named = roms.flatMap { rom in
            rom.files.filter { $0.path.lowercased().hasSuffix(".bwav") && isMusic($0.path) && $0.size <= 40 << 20 }
                .map { Song(rom: rom, offset: $0.offset, size: Int($0.size), name: prettify($0.path), key: ($0.path as NSString).lastPathComponent, bwav: true) }
        }
        if !named.isEmpty {
            let ranked = named.map { ($0, score($0.key, $0.size)) }.sorted { $0.1 > $1.1 }.map(\.0)
            var seen: [String: Int] = [:]   // parts of one tune share a name: "Emr", "Emr 2"
            return (ranked.prefix(1) + ranked.dropFirst().filter { sizes.contains($0.size) }).map { s in
                seen[s.name, default: 0] += 1
                let n = seen[s.name]!
                return n == 1 ? s : s.named("\(s.name) \(n)")
            }
        }
        let pcks = roms.flatMap { r in r.files.filter { $0.path.lowercased().hasSuffix(".pck") }.map { (r, $0) } }
        func largest(_ words: [String]) -> (RomImage, RomImage.File)? {
            pcks.filter { p in words.contains { (p.1.path as NSString).lastPathComponent.lowercased().contains($0) } }.max { $0.1.size < $1.1.size }
        }
        var found: [(rom: RomImage, offset: UInt64, size: Int, id: String)] = []
        if let (rom, pck) = largest(["bgm", "music"]) ?? largest(["stream"]) { found = AKPK.streams(rom, pck).map { (rom, $0.offset, $0.size, String($0.id)) } }
        else if let rom = roms.first(where: { r in r.files.contains { $0.path == "data.zip" } }), let zip = rom.files.first(where: { $0.path == "data.zip" }) {
            found = ViperZip.streams(rom, zip).map { (rom, $0.offset, $0.size, $0.id) }
        }
        found = found.filter { sizes.contains($0.size) }.sorted { ($0.size, $1.offset) > ($1.size, $0.offset) }
        let all = found.enumerated().map { i, s in
            Song(rom: s.rom, offset: s.offset, size: s.size, name: "Track \(i + 1)", key: "wem:\(s.id)", bwav: false)
        }
        let long = all.prefix { $0.size > 9 << 20 }.count, usual = all.filter { $0.size >= 3 << 20 && $0.size <= 9 << 20 }.count, start = long + usual / 3
        let ring = Array(all[start...] + all[..<start])
        let byKey = Dictionary(ring.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        let known = WEM.names.compactMap { n in byKey["wem:\(n.id)"]?.named(n.name) }, keys = Set(known.map(\.key))
        return known + ring.filter { !keys.contains($0.key) }   // those with a name first
    }
    /// The game's own track: the first of its songs that sounds like one (WEM.song; a BWAV stream's name is enough)
    static func fromImages(_ roms: [RomImage], dir: URL) -> Track? {
        for s in songs(roms).prefix(60) {
            if let pcm = s.load(), s.bwav || WEM.song(pcm), let t = keep(s, pcm, dir) { return t }
        }
        return nil
    }
    private static func keep(_ s: Song, _ pcm: AVAudioPCMBuffer, _ dir: URL) -> Track? {
        level(pcm)
        return write(pcm, to: dir.appendingPathComponent("music.caf")) ? Track(name: s.name, file: "music.caf", key: s.key) : nil
    }
    /// The game's songs under the player's own names for them (song-names.json in its details folder, key → name)
    private static func mine(_ t: Title) -> [Song] {
        guard let g = t.game else { return [] }
        let own = names(t)
        return songs(images(g)).map { s in own[s.key].map(s.named) ?? s }
    }
    private static func namesFile(_ t: Title) -> URL { DetailsStore.folder(t).appendingPathComponent("song-names.json") }
    private static func names(_ t: Title) -> [String: String] {
        (try? Data(contentsOf: namesFile(t))).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
    }
    private static func save(_ k: Track, _ t: Title) -> Track { try? JSONEncoder().encode(k).write(to: DetailsStore.folder(t).appendingPathComponent("music.json")); return k }
    /// Where the kept track is among them; one kept before its key was, or under an older key, by its name
    private static func place(_ now: Track?, _ all: [Song]) -> Int? { all.firstIndex { $0.key == now?.key } ?? all.firstIndex { $0.name == now?.name } }
    private static func step(_ t: Title, by d: Int) -> Track? {
        let all = mine(t)
        guard all.count > 1 else { return nil }
        var i = place(track(t), all) ?? 0
        for _ in 0..<min(all.count - 1, 60) {
            i = (i + d + all.count) % all.count
            if let pcm = all[i].load(), WEM.playable(pcm), let n = keep(all[i], pcm, DetailsStore.folder(t)) { return save(n, t) }
        }
        return nil
    }
    private static func pick(_ t: Title, _ key: String) -> Track? {
        guard let s = mine(t).first(where: { $0.key == key }), let pcm = s.load(), let n = keep(s, pcm, DetailsStore.folder(t)) else { return nil }
        return save(n, t)
    }
    private static func entries(_ t: Title) -> [Entry] {
        mine(t).compactMap { s in s.length.map { Entry(key: s.key, name: s.name, seconds: $0, numbered: s.numbered) } }   // no length: a format not decoded here
            .sorted { $0.numbered != $1.numbered ? $1.numbered : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    private static func name(_ t: Title, _ key: String, _ name: String) -> Track? {
        guard let g = t.game else { return nil }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines), now = track(t), playing = place(now, mine(t)).map { mine(t)[$0].key } == key
        var own = names(t)
        own[key] = name.isEmpty ? nil : name
        try? JSONEncoder().encode(own).write(to: namesFile(t))
        guard playing, let now else { return nil }
        let shown = name.isEmpty ? songs(images(g)).first { $0.key == key }?.name ?? now.name : name
        return save(Track(name: shown, file: now.file, key: key), t)
    }
    /// Brings a track to about the same loudness as the others (some games' streams are 25 dB quieter than others'), never past full scale
    private static func level(_ b: AVAudioPCMBuffer) {
        guard let ch = b.floatChannelData else { return }
        let n = vDSP_Length(b.frameLength)
        var peak: Float = 0, rms: Float = 0
        for c in 0..<Int(b.format.channelCount) { var p: Float = 0, r: Float = 0; vDSP_maxmgv(ch[c], 1, &p, n); vDSP_rmsqv(ch[c], 1, &r, n); peak = max(peak, p); rms = max(rms, r) }
        guard peak > 0, rms > 0 else { return }
        var gain = min(0.08 / rms, 0.95 / peak, 8)   // about -22 dB
        for c in 0..<Int(b.format.channelCount) { vDSP_vsmul(ch[c], 1, &gain, ch[c], 1, n) }
    }
    static func isMusic(_ path: String) -> Bool {
        let n = (path as NSString).lastPathComponent.lowercased()
        return n.contains("bgm") || n.hasPrefix("zn_") || n.hasPrefix("strm_bgm") || n.contains("music")
    }
    static func score(_ file: String, _ size: Int) -> Double {
        let n = file.lowercased()
        var s = n == "bgm_dmf_op_title.bwav" ? 20.0 : 0   // Tears of the Kingdom: its names alone led to a battle
        for w in ["title", "main", "theme", "field", "opening", "menu", "hub", "town", "ranch", "village", "home", "basic"] where n.contains(w) { s += 4 }
        for w in ["boss", "battle", "fanfare", "jingle", "gameover", "result", "short", "intro", "outro", "_dm_", "dm_", "minigame", "shop", "vocal", "noise", "ending", "credit", "staff", "defense", "unsolved"] where n.contains(w) { s -= 5 }
        let mb = Double(size) / 1_048_576
        s += mb >= 2 && mb <= 16 ? 2 : -2
        return s + min(mb, 12) / 12
    }
    /// A stream's file name as a title: prefixes and numbers off, words split ("BGM_LonLonRanch" → "Lon Lon Ranch", "Zn_HillLevel_Basic" → "Hill Level")
    static func prettify(_ path: String) -> String {
        var n = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        for p in ["BGM_", "Bgm_", "bgm_", "Zn_", "STRM_BGM_", "Strm_"] where n.hasPrefix(p) { n = String(n.dropFirst(p.count)) }
        var words: [String] = []
        for raw in n.split(separator: "_") {
            let part = raw.reversed().drop(while: \.isNumber).reversed()   // "Main1" → "Main"
            if part.isEmpty || ["basic", "loop", "a", "b", "c", "main", "strm", "dmf", "op", "fade", "solved"].contains(String(part).lowercased()) { continue }
            var w = ""
            for c in part {
                if c.isUppercase, let last = w.last, last.isLowercase { words.append(w); w = "" }
                w.append(c)
            }
            if !w.isEmpty { words.append(w) }
        }
        return words.isEmpty ? n : words.joined(separator: " ")
    }

    // MARK: a Steam trailer's audio

    static func trailer(_ id: Int, name: String, dir: URL) async -> Track? {
        guard let (data, _) = await DetailsStore.get("https://store.steampowered.com/api/appdetails?appids=\(id)&l=english"),
              let app = (((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["\(id)"] as? [String: Any])?["data"] as? [String: Any],
              let movie = (app["movies"] as? [[String: Any]])?.first, let master = movie["hls_h264"] as? String,
              let (mdata, murl) = await DetailsStore.get(master) else { return nil }
        let mtext = String(decoding: mdata, as: UTF8.self)
        guard let audio = mtext.components(separatedBy: "\n").first(where: { $0.hasPrefix("#EXT-X-MEDIA:TYPE=AUDIO") }),
              let uri = audio.components(separatedBy: "URI=\"").dropFirst().first?.components(separatedBy: "\"").first,
              let plURL = URL(string: uri, relativeTo: murl), let (pdata, purl) = await DetailsStore.get(plURL.absoluteString) else { return nil }
        let lines = String(decoding: pdata, as: UTF8.self).components(separatedBy: "\n")
        var parts: [URL] = []
        if let mapLine = lines.first(where: { $0.hasPrefix("#EXT-X-MAP:") }), let u = mapLine.components(separatedBy: "URI=\"").dropFirst().first?.components(separatedBy: "\"").first {
            URL(string: u, relativeTo: purl).map { parts.append($0) }
        }
        var total = 0.0
        for (i, l) in lines.enumerated() where l.hasPrefix("#EXTINF:") && total < seconds {
            total += Double(l.dropFirst(8).split(separator: ",").first ?? "0") ?? 0
            if i + 1 < lines.count, let u = URL(string: lines[i + 1], relativeTo: purl) { parts.append(u) }
        }
        var out = Data()
        for p in parts { guard let (d, _) = await DetailsStore.get(p.absoluteString) else { return nil }; out.append(d) }
        guard out.count > 10_000, (try? out.write(to: dir.appendingPathComponent("music.mp4"))) != nil else { return nil }
        return Track(name: name, file: "music.mp4")
    }

    // MARK: audio files

    static func read(_ f: AVAudioFile, seconds: Double) -> AVAudioPCMBuffer? {
        let n = AVAudioFrameCount(min(Double(f.length), seconds * f.processingFormat.sampleRate))
        guard let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: n), (try? f.read(into: b, frameCount: n)) != nil else { return nil }
        return b
    }
    /// Written with a short fade at each end, so a loop or a cut never clicks
    static func write(_ b: AVAudioPCMBuffer, to url: URL) -> Bool {
        let n = Int(b.frameLength), fade = min(n / 4, Int(b.format.sampleRate * 1.5))
        if let ch = b.floatChannelData {
            for c in 0..<Int(b.format.channelCount) {
                for i in 0..<fade { let g = Float(i) / Float(fade); ch[c][i] *= g; ch[c][n - 1 - i] *= g }
            }
        }
        try? FileManager.default.removeItem(at: url)
        guard let f = try? AVAudioFile(forWriting: url, settings: b.format.settings) else { return false }
        return (try? f.write(from: b)) != nil
    }
}

/// A packed RomFS image (dm/tools/romfs_image.py): its files' paths, offsets and sizes, read without copying the image
final class RomImage {
    struct File { let path: String; let offset: UInt64; let size: UInt64 }
    let files: [File]
    private let handle: FileHandle
    init?(_ url: URL) {
        guard let h = try? FileHandle(forReadingFrom: url), let head = try? h.read(upToCount: 32), head.count == 32, head.prefix(8) == Data("DMROMFS1".utf8) else { return nil }
        func u64(_ d: Data, _ o: Int) -> UInt64 { d.subdata(in: o..<o + 8).withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) } }
        let at = u64(head, 8), size = u64(head, 16), count = Int(u64(head, 24))
        guard size < 1 << 30, (try? h.seek(toOffset: at)) != nil, let idx = try? h.read(upToCount: Int(size)), idx.count == Int(size), count * 24 <= idx.count else { return nil }
        let pool = idx.subdata(in: count * 24..<idx.count)
        struct E { let a: UInt64, b: UInt64, name: String, dir: Bool }
        let ents: [E] = (0..<count).map { i in
            let o = i * 24
            let nOff = Int(idx.subdata(in: o + 16..<o + 20).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
            let nLen = Int(idx.subdata(in: o + 20..<o + 22).withUnsafeBytes { $0.loadUnaligned(as: UInt16.self) })
            let name = nOff + nLen <= pool.count ? String(decoding: pool.subdata(in: nOff..<nOff + nLen), as: UTF8.self) : ""
            return E(a: u64(idx, o), b: u64(idx, o + 8), name: name, dir: idx[o + 22] == 0)
        }
        var out: [File] = [], queue: [(Int, String)] = [(0, "")]
        while !queue.isEmpty {
            let (i, path) = queue.removeFirst()
            guard ents.indices.contains(i), ents[i].dir else { continue }
            let first = Int(ents[i].a), n = Int(ents[i].b)
            guard first >= 0, n >= 0, first + n <= ents.count else { continue }
            for k in first..<first + n {
                let p = path.isEmpty ? ents[k].name : path + "/" + ents[k].name
                if ents[k].dir { queue.append((k, p)) } else { out.append(File(path: p, offset: ents[k].a, size: ents[k].b)) }
            }
        }
        files = out; handle = h
    }
    func read(_ f: File, max: Int) -> Data? { read(at: f.offset, count: Int(min(f.size, UInt64(max)))) }
    func read(at: UInt64, count: Int) -> Data? { (try? handle.seek(toOffset: at)).flatMap { try? handle.read(upToCount: count) } }
    deinit { try? handle.close() }
}

/// Wwise's AKPK package inside a RomFS image: its stream table
enum AKPK {
    static func streams(_ rom: RomImage, _ pck: RomImage.File) -> [(offset: UInt64, size: Int, id: Int)] {
        guard let head = rom.read(at: pck.offset, count: 28), head.count == 28, head.prefix(4) == Data("AKPK".utf8) else { return [] }
        func u32(_ d: Data, _ o: Int) -> Int { Int(d.subdata(in: o..<o + 4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }) }
        let hsize = u32(head, 4), lang = u32(head, 12), banks = u32(head, 16), sounds = u32(head, 20)
        let base = hsize - 16 - (lang + banks + sounds) >= 8 ? 28 : 24
        guard sounds >= 4, let table = rom.read(at: pck.offset + UInt64(base + lang + banks), count: sounds), table.count == sounds else { return [] }
        return (0..<u32(table, 0)).compactMap { i in
            let o = 4 + i * 20
            guard o + 20 <= table.count else { return nil }
            return (pck.offset + UInt64(u32(table, o + 12)) * UInt64(max(1, u32(table, o + 4))), u32(table, o + 8), u32(table, o))
        }
    }
}

/// Nintendo's BWAV stream: a header, one 0x4C-byte record per channel (codec 0 PCM16, 1 DSP-ADPCM; sample rate; sample count; DSP coefficients; data offset)
enum BWAV {
    static func length(_ d: Data) -> Double? {
        guard d.count >= 0x20, d.prefix(4) == Data("BWAV".utf8) else { return nil }
        let b = [UInt8](d)
        func u32(_ o: Int) -> Int { Int(b[o]) | Int(b[o + 1]) << 8 | Int(b[o + 2]) << 16 | Int(b[o + 3]) << 24 }
        guard b[0x10] < 2, b[0x11] == 0, u32(0x14) > 0 else { return nil }
        return Double(u32(0x18)) / Double(u32(0x14))
    }
    static func decode(_ d: Data, seconds: Double) -> AVAudioPCMBuffer? {
        guard d.count > 0x60, d.prefix(4) == Data("BWAV".utf8) else { return nil }
        return d.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> AVAudioPCMBuffer? in
            let b = raw.bindMemory(to: UInt8.self)
            func u16(_ o: Int) -> Int { Int(b[o]) | Int(b[o + 1]) << 8 }
            func u32(_ o: Int) -> Int { u16(o) | u16(o + 2) << 16 }
            let channels = min(2, u16(0x0E))
            guard channels > 0 else { return nil }
            let rate = u32(0x10 + 4), total = u32(0x10 + 8)
            let count = min(total, Int(seconds * Double(rate)))
            guard rate > 0, count > 0, let fmt = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 2),
                  let out = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(count)), let dst = out.floatChannelData else { return nil }
            out.frameLength = AVAudioFrameCount(count)
            for c in 0..<channels {
                let e = 0x10 + c * 0x4C, codec = u16(e), off = u32(e + 0x30)
                let coef = (0..<16).map { Int(Int16(truncatingIfNeeded: u16(e + 0x10 + $0 * 2))) }
                if codec == 0 {
                    for i in 0..<count where off + i * 2 + 1 < b.count { dst[c][i] = Float(Int16(truncatingIfNeeded: u16(off + i * 2))) / 32768 }
                } else if codec == 1 {
                    var h1 = 0, h2 = 0, s = 0, p = off
                    while s < count && p + 8 <= b.count {
                        let ps = Int(b[p]), scale = 1 << (ps & 15), pr = (ps >> 4) & 7
                        let c1 = coef[pr * 2], c2 = coef[pr * 2 + 1]
                        for i in 0..<14 where s < count {
                            var nib = i & 1 == 1 ? Int(b[p + 1 + i / 2] & 15) : Int(b[p + 1 + i / 2] >> 4)
                            if nib >= 8 { nib -= 16 }
                            let v = max(-32768, min(32767, (((nib * scale) << 11) + 1024 + c1 * h1 + c2 * h2) >> 11))
                            h2 = h1; h1 = v; dst[c][s] = Float(v) / 32768; s += 1
                        }
                        p += 8
                    }
                } else { return nil }   // Opus and others: not decoded here
            }
            if channels == 1 { for i in 0..<count { dst[1][i] = dst[0][i] } }
            return out
        }
    }
}

/// Plays the chosen game's track on its page: fades in, fades to the next game's, quiet while a game runs or Cartridge is in the background
final class MusicPlayer: ObservableObject {
    static let shared = MusicPlayer()
    @Published private(set) var now: Track?
    /// Muted from the song's row on the game page: the track stays chosen and named, silent until unmuted; kept across starts
    @Published private(set) var muted = UserDefaults.standard.bool(forKey: "music.muted")
    private var player: AVAudioPlayer?
    private var want: String?
    static var on: Bool { UserDefaults.standard.object(forKey: "music.on") as? Bool ?? true }
    static var volume: Float { UserDefaults.standard.object(forKey: "music.volume") as? Float ?? 0.6 }
    static var fade: TimeInterval { [0.4, 1.2, 2.5][UserDefaults.standard.object(forKey: "music.fade") as? Int ?? 1] }

    init() {
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.pause() }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.resume() }
    }

    /// The game whose page is in front (nil: none)
    func play(_ t: Title?) {
        guard let t, MusicPlayer.on else { stop(); return }
        want = t.id
        Task { @MainActor in
            let track = await MusicFinder.ensure(t)
            guard self.want == t.id else { return }
            self.start(track, of: t)
        }
    }
    private func start(_ track: Track?, of t: Title) {
        guard let track, let p = try? AVAudioPlayer(contentsOf: DetailsStore.folder(t).appendingPathComponent(track.file)) else { stop(); return }
        let old = player
        old?.setVolume(0, fadeDuration: MusicPlayer.fade)
        DispatchQueue.main.asyncAfter(deadline: .now() + MusicPlayer.fade) { old?.stop() }
        p.numberOfLoops = -1; p.volume = 0
        player = p; now = track
        guard !muted, NSApp.isActive, Titles.shared.runningExternal.isEmpty, Library.shared.running.isEmpty else { return }
        p.play(); p.setVolume(MusicPlayer.volume, fadeDuration: MusicPlayer.fade)
    }
    /// Another of the game's own tracks, from the buttons beside its name: the next (1) or the one before (-1)
    func change(_ t: Title, by d: Int) { swap(t) { await MusicFinder.change(t, by: d) } }
    /// One of its songs, from the list
    func choose(_ t: Title, _ key: String) { swap(t) { await MusicFinder.choose(t, key) } }
    private func swap(_ t: Title, _ find: @escaping () async -> Track?) {
        guard !changing else { return }
        changing = true
        Task { @MainActor in
            let track = await find()
            self.changing = false
            if let track, self.want == t.id { self.start(track, of: t) }
        }
    }
    func rename(_ t: Title, _ key: String, _ name: String) async {
        let track = await MusicFinder.rename(t, key, name)
        await MainActor.run { if let track, self.want == t.id { self.now = track } }
    }
    @Published private(set) var changing = false
    func stop() { want = nil; let p = player; p?.setVolume(0, fadeDuration: 0.4); DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { p?.stop() }; player = nil; now = nil }
    func toggleMute() {
        muted.toggle(); UserDefaults.standard.set(muted, forKey: "music.muted")
        if muted { pause() } else if NSApp.isActive { resume() }
    }
    func pause() { player?.setVolume(0, fadeDuration: 0.3); DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.player?.pause() } }
    func resume() {
        guard let p = player, MusicPlayer.on, !muted, Titles.shared.runningExternal.isEmpty, Library.shared.running.isEmpty else { return }
        p.play(); p.setVolume(MusicPlayer.volume, fadeDuration: MusicPlayer.fade)
    }
}
