// Amiibo (Settings › Amiibo): the player's amiibo collection, raw dumps of their own figures in <Application Support>/nxnative/amiibo, the folder the game
// window's Amiibo menu lists (dm/host/amiibo_dir.h; docs/development.md, Amiibo). Adding a dump checks it as the reader does (size, NTAG215 header, model block)
// and names the file after the figure: its model ID (bytes 0x54-0x5B, head and tail) looked up in AmiiboAPI (amiiboapi.org) when details may be fetched online
// (details.online), else the dump's own file name. The figure's picture comes from the same lookup, kept in the folder's .pictures (hidden from the menu).
// Rename and Move to Trash act on the file. Nothing is bundled or shared: the lookup sends the model ID only.
import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct Amiibo: Identifiable, Equatable {
    let url: URL
    let model: String   // 16 hex digits: head then tail, as AmiiboAPI writes them
    var id: String { url.lastPathComponent }
    var name: String { url.deletingPathExtension().lastPathComponent }
}

@MainActor
final class AmiiboCollection: ObservableObject {
    static let shared = AmiiboCollection()
    @Published private(set) var items: [Amiibo] = []
    @Published private(set) var series: [String: String] = [:]   // model → its amiibo series, from the lookup
    @Published var message: String?

    static var folder: URL { Game.supportRoot.appendingPathComponent("amiibo", isDirectory: true) }
    static var pictures: URL { folder.appendingPathComponent(".pictures", isDirectory: true) }
    private static let api = "https://www.amiiboapi.org/api/amiibo/"

    func reload() {
        let fm = FileManager.default
        let urls = (try? fm.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        items = urls.filter { $0.pathExtension.lowercased() == "bin" }
            .compactMap { u in (try? Data(contentsOf: u)).flatMap(AmiiboDump.model).map { Amiibo(url: u, model: $0) } }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        if let d = try? Data(contentsOf: Self.pictures.appendingPathComponent("series.json")), let s = try? JSONDecoder().decode([String: String].self, from: d) { series = s }
    }

    func picture(_ a: Amiibo) -> NSImage? { NSImage(contentsOf: Self.pictures.appendingPathComponent("\(a.model).png")) }

    /// Copies the dumps among urls into the collection, each named after its figure; says what was skipped
    func add(_ urls: [URL]) {
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        var bad: [String] = [], dup: [String] = []
        Task {
            for u in urls {
                guard let data = try? Data(contentsOf: u), let model = AmiiboDump.model(of: data) else { bad.append(u.lastPathComponent); continue }
                if items.contains(where: { $0.model == model && (try? Data(contentsOf: $0.url)) == data }) { dup.append(u.deletingPathExtension().lastPathComponent); continue }
                let looked = await lookUp(model)
                let base = AmiiboDump.fileName(looked?.name ?? u.deletingPathExtension().lastPathComponent)
                var dest = Self.folder.appendingPathComponent(base + ".bin"), n = 2
                while FileManager.default.fileExists(atPath: dest.path) { dest = Self.folder.appendingPathComponent("\(base) \(n).bin"); n += 1 }
                do { try data.write(to: dest) } catch { bad.append(u.lastPathComponent); continue }
                reload()
            }
            var notes: [String] = []
            if !bad.isEmpty { notes.append("Not an amiibo dump (a raw .bin of 520 to 4096 bytes): \(bad.joined(separator: ", "))") }
            if !dup.isEmpty { notes.append("Already in the collection: \(dup.joined(separator: ", "))") }
            message = notes.isEmpty ? nil : notes.joined(separator: "\n")
            reload()
        }
    }

    func rename(_ a: Amiibo, to name: String) {
        let base = AmiiboDump.fileName(name)
        guard base != a.name else { return }
        let dest = Self.folder.appendingPathComponent(base + ".bin")
        if FileManager.default.fileExists(atPath: dest.path) { message = "An amiibo named \(base) is already in the collection"; return }
        do { try FileManager.default.moveItem(at: a.url, to: dest); message = nil } catch { message = "Could not rename \(a.name): \(error.localizedDescription)" }
        reload()
    }

    func trash(_ a: Amiibo) {
        do { try FileManager.default.trashItem(at: a.url, resultingItemURL: nil) } catch { message = "Could not move \(a.name) to the Trash: \(error.localizedDescription)" }
        reload()
    }

    /// The figure's name from AmiiboAPI, and its picture and series kept for the page; nil offline, with details.online off, or for an unknown model
    private func lookUp(_ model: String) async -> (name: String, series: String)? {
        guard UserDefaults.standard.object(forKey: "details.online") as? Bool ?? true else { return nil }
        let head = model.prefix(8), tail = model.suffix(8)
        guard let url = URL(string: "\(Self.api)?head=\(head)&tail=\(tail)"),
              let (d, r) = try? await URLSession.shared.data(from: url), (r as? HTTPURLResponse)?.statusCode == 200,
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let first = (j["amiibo"] as? [[String: Any]])?.first,
              let name = first["name"] as? String, !name.isEmpty else { return nil }
        let s = first["amiiboSeries"] as? String ?? ""
        try? FileManager.default.createDirectory(at: Self.pictures, withIntermediateDirectories: true)
        if let img = first["image"] as? String, let iu = URL(string: img), iu.scheme == "https",
           let (pd, pr) = try? await URLSession.shared.data(from: iu), (pr as? HTTPURLResponse)?.statusCode == 200, NSImage(data: pd) != nil {
            try? pd.write(to: Self.pictures.appendingPathComponent("\(model).png"))
        }
        series[model] = s
        if let sd = try? JSONEncoder().encode(series) { try? sd.write(to: Self.pictures.appendingPathComponent("series.json")) }
        return (name, s)
    }
}

struct AmiiboSettings: View {
    @ObservedObject private var c = AmiiboCollection.shared
    @State private var renaming: Amiibo?
    @State private var newName = ""
    @State private var dropping = false
    private let columns = [GridItem(.adaptive(minimum: 132, maximum: 160), spacing: 14)]

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            SettingsBox(title: "In games") {
                SettingsRow(title: "Tap an amiibo", note: "In a game that reads amiibo, its window's Amiibo menu lists this collection: choose one to put it on the reader, as you would tap the figure. Amiibo › Remove takes it off.", icon: "wave.3.right") { EmptyView() }
            }
            SettingsBox(title: "Collection") {
                SettingsRow(title: c.items.isEmpty ? "No amiibo yet" : "\(c.items.count) amiibo",
                            note: "Add dumps of your own figures (.bin files): each is named after its figure. Drop files here too.", icon: "square.grid.2x2.fill") {
                    HStack {
                        Button("Add Amiibo…") { pick() }
                        Button("Show in Finder") {
                            try? FileManager.default.createDirectory(at: AmiiboCollection.folder, withIntermediateDirectories: true)
                            NSWorkspace.shared.open(AmiiboCollection.folder)
                        }
                    }
                }
                if let m = c.message {
                    Text(m).font(.system(size: 12)).foregroundStyle(.orange).padding(.horizontal, 14).padding(.vertical, 8)
                }
                if !c.items.isEmpty {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
                        ForEach(c.items) { a in card(a) }
                    }
                    .padding(14)
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Brand.cyan, lineWidth: dropping ? 2 : 0).padding(.top, 22))
            .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
                Task {
                    var urls: [URL] = []
                    for p in providers { if let u = try? await p.loadItem(forTypeIdentifier: UTType.fileURL.identifier) as? Data, let url = URL(dataRepresentation: u, relativeTo: nil) { urls.append(url) } }
                    await MainActor.run { c.add(urls) }
                }
                return true
            }
        }
        .onAppear { c.reload() }
        .sheet(item: $renaming) { a in
            VStack(alignment: .leading, spacing: 12) {
                Text("Rename \(a.name)").font(.headline)
                TextField("Name", text: $newName).textFieldStyle(.roundedBorder).frame(width: 280).onSubmit { c.rename(a, to: newName); renaming = nil }
                HStack { Spacer(); Button("Cancel") { renaming = nil }.keyboardShortcut(.cancelAction); Button("Rename") { c.rename(a, to: newName); renaming = nil }.keyboardShortcut(.defaultAction) }
            }.padding(20)
        }
    }

    private func card(_ a: Amiibo) -> some View {
        VStack(spacing: 8) {
            Group {
                if let img = c.picture(a) { Image(nsImage: img).resizable().scaledToFit() }
                else { Image(systemName: "figure.stand").font(.system(size: 38)).foregroundStyle(.secondary) }
            }.frame(height: 96)
            Text(a.name).font(.system(size: 13, weight: .semibold)).lineLimit(2).multilineTextAlignment(.center)
            if let s = c.series[a.model], !s.isEmpty { Text(s).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1) }
        }
        .frame(maxWidth: .infinity).padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.06)))
        .contextMenu {
            Button("Rename…") { newName = a.name; renaming = a }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([a.url]) }
            Divider()
            Button("Move to Trash", role: .destructive) { c.trash(a) }
        }
        .help("\(a.name) · model \(a.model)")
    }

    private func pick() {
        let p = NSOpenPanel()
        p.message = "Choose amiibo dumps (.bin) of your own figures"
        p.allowsMultipleSelection = true; p.canChooseDirectories = false
        p.allowedContentTypes = [UTType(filenameExtension: "bin") ?? .data]
        if p.runModal() == .OK { c.add(p.urls) }
    }
}
