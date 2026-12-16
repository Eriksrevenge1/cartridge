// Every song of a Switch game, from its name on the page: search them, click one to hear it and keep it as the game's track, and name the ones the game only numbers.
import SwiftUI

struct SongList: View {
    let title: Title
    @ObservedObject private var music = MusicPlayer.shared
    @State private var songs: [MusicFinder.Entry]?
    @State private var search = ""
    @State private var naming: String?   // the song being named
    @State private var name = ""
    @FocusState private var typing: Bool
    private var shown: [MusicFinder.Entry] { (songs ?? []).filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) } }
    private func playing(_ s: MusicFinder.Entry) -> Bool { music.now?.key.map { $0 == s.key } ?? false || music.now?.name == s.name }

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search songs", text: $search).textFieldStyle(.plain)
                if songs != nil { Text("\(shown.count)").monospacedDigit().foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 10).padding(.vertical, 8).background(RoundedRectangle(cornerRadius: 9).fill(.primary.opacity(0.07)))
            if songs == nil { ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity) }
            else if shown.isEmpty { Text("No songs found").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity) }
            else {
                ScrollViewReader { proxy in
                    ScrollView { LazyVStack(spacing: 2) { ForEach(shown) { row($0) } } }
                        .onAppear { if let s = songs?.first(where: playing) { proxy.scrollTo(s.id, anchor: .center) } }
                }
            }
        }
        .padding(12).frame(width: 360, height: 460)
        .task { songs = await MusicFinder.list(title) }
    }
    @ViewBuilder private func row(_ s: MusicFinder.Entry) -> some View {
        if naming == s.key {
            HStack {
                TextField("Name this song", text: $name).textFieldStyle(.roundedBorder).focused($typing).onSubmit { save(s) }.onExitCommand { naming = nil }
                Button("Save") { save(s) }
            }.padding(.horizontal, 8).padding(.vertical, 4)
        } else {
            let on = playing(s)
            HStack(spacing: 8) {
                Button { music.choose(title, s.key) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: on ? "speaker.wave.2.fill" : "play.fill").font(.system(size: 11)).foregroundStyle(on ? AnyShapeStyle(Brand.cyan) : AnyShapeStyle(.secondary)).frame(width: 18)
                        Text(s.name).fontWeight(on ? .semibold : .regular).lineLimit(1)
                        Spacer()
                        if let n = s.seconds { Text(String(format: "%d:%02d", Int(n) / 60, Int(n) % 60)).monospacedDigit().foregroundStyle(.secondary) }
                    }.frame(height: 30).contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(music.changing)
                Button { naming = s.key; name = s.numbered ? "" : s.name; typing = true } label: {
                    Image(systemName: "pencil").font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 24, height: 30).contentShape(Rectangle())
                }.buttonStyle(.plain).help("Name this song").accessibilityLabel("Name \(s.name)")
            }
            .padding(.horizontal, 8).background(RoundedRectangle(cornerRadius: 7).fill(on ? AnyShapeStyle(Brand.cyan.opacity(0.15)) : AnyShapeStyle(.clear)))
        }
    }
    private func save(_ s: MusicFinder.Entry) {
        naming = nil
        Task { await music.rename(title, s.key, name); songs = await MusicFinder.list(title) }
    }
}
