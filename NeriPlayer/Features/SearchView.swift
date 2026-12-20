import SwiftUI

struct SearchView: View {
    @EnvironmentObject var app: AppCoordinator
    @State private var keyword = ""
    @State private var songs: [NeteaseSong] = []
    @State private var collections: [Playlist] = []
    @State private var biliVideos: [BiliVideo] = []
    @State private var category: SearchCategory = .song
    @State private var source: String = SourceRegistry.neteaseId
    @State private var searchTask: Task<Void, Never>?
    @State private var selectedPlaylist: Playlist?
    @State private var isSearching = false
    @State private var showBiliLogin = false

    private var isBili: Bool { source == SourceRegistry.bilibiliId }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // 音源切换
                Picker("音源", selection: $source) {
                    Text("网易云").tag(SourceRegistry.neteaseId)
                    Text("哔哩哔哩").tag(SourceRegistry.bilibiliId)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.top, 6)
                .onChange(of: source) { _ in
                    songs = []; collections = []; biliVideos = []
                    if !keyword.isEmpty { triggerSearch(keyword) }
                }

                if !isBili {
                    Picker("搜索类型", selection: $category) {
                        ForEach(SearchCategory.allCases) { c in
                            Text(c.label).tag(c)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal)
                    .padding(.top, 8)
                } else {
                    biliAccountBar
                }

                List {
                    if isBili {
                        ForEach(biliVideos) { video in biliRow(video) }
                    } else if category == .song {
                        ForEach(songs) { song in songRow(song) }
                    } else {
                        ForEach(collections) { pl in collectionRow(pl) }
                    }
                }
                .listStyle(.plain)
            }
            .overlay {
                if isSearching {
                    ProgressView().scaleEffect(1.2)
                } else if keyword.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 48)).foregroundStyle(.tertiary)
                        Text(isBili ? "搜索 B站视频，播放音频" : "搜索歌曲、歌手、歌单")
                            .foregroundStyle(.secondary)
                        Text("当前音源：\(SourceRegistry.displayName(source))")
                            .font(.caption).foregroundStyle(.tertiary)
                    }
                } else if songs.isEmpty && collections.isEmpty && biliVideos.isEmpty {
                    Text("没有找到结果").foregroundStyle(.secondary)
                }
            }
            .navigationTitle("搜索")
            .searchable(text: $keyword, prompt: isBili ? "搜索 B站视频" : "搜索歌曲、歌手、歌单")
            .onChange(of: keyword) { newValue in triggerSearch(newValue) }
            .sheet(item: $selectedPlaylist) { pl in
                PlaylistDetailView(playlist: pl).environmentObject(app)
            }
        }
    }

    private var biliAccountBar: some View {
        HStack(spacing: 8) {
            Image(systemName: app.bilibili.auth.isLoggedIn ? "checkmark.circle.fill" : "person.crop.circle")
                .font(.caption)
                .foregroundStyle(app.bilibili.auth.isLoggedIn ? Color.green : Color.secondary)
            if app.bilibili.auth.isLoggedIn {
                Text("已登录 B站：\(app.bilibili.auth.uname ?? "B站账号")")
                    .font(.caption)
                    .lineLimit(1)
            } else {
                Text("未登录 B站（登录后音质更好、解析更稳）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Button(app.bilibili.auth.isLoggedIn ? "切换账号" : "登录 B站") {
                showBiliLogin = true
            }
            .font(.caption.weight(.semibold))
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal)
        .padding(.top, 8)
        .sheet(isPresented: $showBiliLogin) {
            BiliLoginView().environmentObject(app)
        }
    }

    private func triggerSearch(_ newValue: String) {
        searchTask?.cancel()
        guard !newValue.isEmpty else {
            songs = []; collections = []; biliVideos = []
            return
        }
        searchTask = Task {
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run { isSearching = true }
            do {
                if isBili {
                    let found = try await app.bilibili.search(keyword: newValue)
                    if !Task.isCancelled {
                        biliVideos = found
                        songs = []
                        collections = []
                    }
                } else if category == .song {
                    let found = try await app.netease.search(keyword: newValue, type: .song)
                    if !Task.isCancelled {
                        songs = found
                        collections = []
                        biliVideos = []
                    }
                } else {
                    let found = try await app.netease.searchCollections(keyword: newValue, type: category)
                    if !Task.isCancelled {
                        collections = found
                        songs = []
                        biliVideos = []
                    }
                }
            } catch {
                await MainActor.run { app.statusMessage = "搜索失败：\(error.localizedDescription)" }
            }
            await MainActor.run { isSearching = false }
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
                Text(song.artistText)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Button {
                Task { await playSong(at: songs.firstIndex(where: { $0.id == song.id }) ?? 0) }
            } label: {
                Image(systemName: "play.circle").font(.title3)
            }
            .buttonStyle(.borderless)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            Task { await playSong(at: songs.firstIndex(where: { $0.id == song.id }) ?? 0) }
        }
    }

    private func playSong(at index: Int) async {
        await app.play(songs: songs, startAt: index)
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
            if category == .playlist {
                selectedPlaylist = pl
            } else {
                Task {
                    let result = try? await app.netease.search(keyword: pl.name, type: .song)
                    if let found = result { await app.play(songs: found) }
                }
            }
        }
    }

    private func biliRow(_ video: BiliVideo) -> some View {
        HStack(spacing: 12) {
            AsyncImage(url: URL(string: video.coverUrl ?? "")) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                ZStack { Color.gray.opacity(0.2); Image(systemName: "play.rectangle") }
            }
            .frame(width: 72, height: 48).cornerRadius(6).clipped()

            VStack(alignment: .leading, spacing: 3) {
                Text(video.name).font(.subheadline).lineLimit(2)
                Text("UP: \(video.author)")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if let sec = video.durationSeconds {
                    Text(formatDuration(sec))
                        .font(.caption2).foregroundStyle(.tertiary)
                }
            }
            Spacer()
            Button {
                Task { await playBili(at: biliVideos.firstIndex(where: { $0.id == video.id }) ?? 0) }
            } label: {
                Image(systemName: "play.circle").font(.title3)
            }
            .buttonStyle(.borderless)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            Task { await playBili(at: biliVideos.firstIndex(where: { $0.id == video.id }) ?? 0) }
        }
    }

    private func playBili(at index: Int) async {
        await app.play(bilibili: biliVideos, startAt: index)
    }

    private func formatDuration(_ sec: Int) -> String {
        let m = sec / 60
        let s = sec % 60
        return String(format: "%d:%02d", m, s)
    }
}
