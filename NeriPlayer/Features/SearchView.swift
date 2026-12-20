import SwiftUI

struct SearchView: View {
    @EnvironmentObject var app: AppCoordinator
    @State private var keyword = ""
    @State private var songs: [NeteaseSong] = []
    @State private var collections: [Playlist] = []
    @State private var category: SearchCategory = .song
    @State private var searchTask: Task<Void, Never>?
    @State private var selectedPlaylist: Playlist?
    @State private var isSearching = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("搜索类型", selection: $category) {
                    ForEach(SearchCategory.allCases) { c in
                        Text(c.label).tag(c)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.top, 6)

                List {
                    if category == .song {
                        ForEach(songs) { song in songRow(song) }
                    } else {
                        ForEach(collections) { pl in collectionRow(pl) }
                    }
                }
                .listStyle(.plain)
            }
            .overlay {
                if isSearching { ProgressView().scaleEffect(1.2) }
                else if keyword.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "magnifyingglass").font(.system(size: 48)).foregroundStyle(.tertiary)
                        Text("搜索歌曲、歌手、歌单").foregroundStyle(.secondary)
                        Text("当前音源：\(app.currentSourceName)")
                            .font(.caption).foregroundStyle(.tertiary)
                    }
                }
                else if songs.isEmpty && collections.isEmpty {
                    Text("没有找到结果").foregroundStyle(.secondary)
                }
            }
            .navigationTitle("搜索")
            .searchable(text: $keyword, prompt: "搜索歌曲、歌手、歌单")
            .onChange(of: keyword) { newValue in
                searchTask?.cancel()
                guard !newValue.isEmpty else { songs = []; collections = []; return }
                searchTask = Task {
                    try? await Task.sleep(nanoseconds: 350_000_000)
                    guard !Task.isCancelled else { return }
                    await MainActor.run { isSearching = true }
                    do {
                        if category == .song {
                            let found = try await app.netease.search(keyword: newValue, type: .song)
                            if !Task.isCancelled { songs = found; collections = [] }
                        } else {
                            let found = try await app.netease.searchCollections(keyword: newValue, type: category)
                            if !Task.isCancelled { collections = found; songs = [] }
                        }
                    } catch {
                        await MainActor.run { app.statusMessage = "搜索失败：\(error.localizedDescription)" }
                    }
                    await MainActor.run { isSearching = false }
                }
            }
            .sheet(item: $selectedPlaylist) { pl in
                PlaylistDetailView(playlist: pl).environmentObject(app)
            }
        }
    }

    private func songRow(_ song: NeteaseSong) -> some View {
        HStack(spacing: 12) {
            AsyncImage(url: URL(string: song.coverUrl ?? "")) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                ZStack { Color.gray.opacity(0.2); Image(systemName: "music.note") }
            }
            .frame(width: 48, height: 48).cornerRadius(6).clipped()

            VStack(alignment: .leading, spacing: 3) {
                Text(song.name).lineLimit(1)
                Text(song.artistText).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Button {
                Task { await app.play(songs: songs, startAt: songs.firstIndex(where: { $0.id == song.id }) ?? 0) }
            } label: {
                Image(systemName: "play.circle").font(.title3)
            }
            .buttonStyle(.borderless)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            Task { await app.play(songs: songs, startAt: songs.firstIndex(where: { $0.id == song.id }) ?? 0) }
        }
    }

    private func collectionRow(_ pl: Playlist) -> some View {
        HStack(spacing: 12) {
            AsyncImage(url: URL(string: pl.coverUrl ?? "")) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                ZStack { Color.gray.opacity(0.2); Image(systemName: "square.grid.2x2") }
            }
            .frame(width: 50, height: 50).cornerRadius(6).clipped()
            VStack(alignment: .leading, spacing: 3) {
                Text(pl.name).lineLimit(1)
                if let creator = pl.creatorName {
                    Text(creator).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                if let count = pl.trackCount {
                    Text("\(count) 首").font(.caption2).foregroundStyle(.tertiary)
                }
            }
            Spacer()
            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            // 歌手/专辑点击后以其热门歌曲作为队列，歌单进详情页
            if category == .playlist {
                selectedPlaylist = pl
            } else {
                Task {
                    let result = try? await app.netease.search(keyword: pl.name, type: .song)
                    if let songs = result { await app.play(songs: songs) }
                }
            }
        }
    }
}
