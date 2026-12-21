import SwiftUI
import UniformTypeIdentifiers

/// 媒体库（对齐安卓 LibraryScreen 一级标签与内容）：
/// - 本地（LibraryTab.LOCAL）：我喜欢的音乐（系统歌单）+ 自建歌单 + 本地导入音乐
/// - 收藏（LibraryTab.FAVORITE）：收藏的歌单（网易云歌单详情页收藏，并同步网易云订阅）
/// - 网易云（LibraryTab.NETEASE）：网易云账号「我的收藏」——歌单 / 专辑、搜索、云盘入口
/// - 下载 / 统计 / 自建（iOS 侧保留的离线下载、播放统计与 Subsonic 自建服务器）
struct LibraryView: View {
    @EnvironmentObject var app: AppCoordinator
    @State private var tab = 0
    @State private var showImporter = false
    @State private var showNewPlaylist = false
    @State private var newPlaylistName = ""

    private let tabs = ["本地", "收藏", "网易云", "下载", "统计", "自建"]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                primaryTabBar
                TabView(selection: $tab) {
                    localPage.tag(0)
                    favoritePlaylistsPage.tag(1)
                    NeteaseLibraryPage().tag(2)
                    downloadPage.tag(3)
                    statsPage.tag(4)
                    SubsonicView().tag(5)
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
            }
            .navigationTitle("媒体库")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    if tab == 0 {
                        Button { showNewPlaylist = true } label: {
                            Image(systemName: "plus")
                        }
                        .accessibilityLabel("新建歌单")
                    }
                }
            }
            .fileImporter(isPresented: $showImporter,
                          allowedContentTypes: [.audio], allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls):
                    for url in urls {
                        if url.startAccessingSecurityScopedResource() {
                            app.local.add(url: url)
                            url.stopAccessingSecurityScopedResource()
                        }
                    }
                    app.statusMessage = "已导入 \(urls.count) 首本地音乐"
                case .failure(let error):
                    app.statusMessage = "导入失败：\(error.localizedDescription)"
                }
            }
            .alert("新建歌单", isPresented: $showNewPlaylist) {
                TextField("歌单名称", text: $newPlaylistName)
                Button("取消", role: .cancel) { newPlaylistName = "" }
                Button("创建") {
                    let name = newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !name.isEmpty {
                        app.userLibrary.createPlaylist(name: name)
                        app.statusMessage = "已新建歌单「\(name)」"
                    }
                    newPlaylistName = ""
                }
            }
            .task(id: tab) {
                // 进入「网易云」标签页时刷新账号的歌单 / 专辑 / 我喜欢的音乐。
                if tab == 2 && app.netease.isLoggedIn {
                    await app.refreshNeteaseLibrary()
                }
            }
            .onChange(of: app.netease.isLoggedIn) { loggedIn in
                if loggedIn && tab == 2 {
                    Task { await app.refreshNeteaseLibrary() }
                }
            }
        }
    }

    /// 顶部一级标签栏（对齐安卓 LibraryMainTabs 的可横向滚动标签，选中项深色胶囊）。
    private var primaryTabBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(tabs.enumerated()), id: \.offset) { index, title in
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { tab = index }
                    } label: {
                        Text(title)
                            .font(.subheadline.weight(tab == index ? .semibold : .regular))
                            .foregroundStyle(tab == index ? Color(.systemBackground) : Color.primary)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .background(
                                tab == index ? Color.primary : Color(.secondarySystemBackground),
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }

    // MARK: - 本地（对齐安卓 LocalPlaylistList：歌单列表含系统「我喜欢的音乐」）

    private var localPage: some View {
        List {
            Section("歌单") {
                NavigationLink {
                    LocalPlaylistDetailView(tracks: app.userLibrary.favorites,
                                            title: "我喜欢的音乐")
                        .environmentObject(app)
                } label: {
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color(.secondarySystemFill))
                                .frame(width: 56, height: 56)
                            Image(systemName: "heart.fill")
                                .font(.system(size: 22))
                                .foregroundStyle(.pink)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text("我喜欢的音乐").font(.body)
                            Text("\(app.userLibrary.favorites.count)首")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                ForEach(app.userLibrary.playlists) { list in
                    NavigationLink {
                        LocalPlaylistDetailView(tracks: list.tracks,
                                                title: list.name,
                                                playlistID: list.id)
                            .environmentObject(app)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(list.name).font(.body).lineLimit(1)
                            Text("\(list.tracks.count)首")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            app.userLibrary.deletePlaylist(id: list.id)
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                    }
                }
                Button {
                    showNewPlaylist = true
                } label: {
                    Label("新建歌单", systemImage: "plus.circle")
                }
            }
            Section("本地音乐（\(app.local.tracks.count)）") {
                if app.local.tracks.isEmpty {
                    Text("还没有本地音乐，点下面从「文件」导入")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(app.local.tracks) { track in
                    trackRow(track, playing: false) {
                        Task { await app.playTrack(track) }
                    }
                }
                Button {
                    showImporter = true
                } label: {
                    Label("从「文件」导入音乐", systemImage: "folder.badge.plus")
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    // MARK: - 收藏（对齐安卓 LibraryTab.FAVORITE：收藏的歌单）

    private var favoritePlaylistsPage: some View {
        List {
            if app.userLibrary.savedPlaylists.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "music.note.list")
                        .font(.system(size: 34))
                        .foregroundStyle(.secondary.opacity(0.6))
                    Text("暂无收藏的歌单").font(.subheadline)
                    Text("在歌单详情页点「收藏歌单」就会出现在这里")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
            }
            ForEach(app.userLibrary.savedPlaylists) { item in
                NavigationLink {
                    RemotePlaylistDetailView(playlistID: item.id,
                                             title: item.name,
                                             coverURL: item.coverUrl)
                        .environmentObject(app)
                } label: {
                    HStack(spacing: 12) {
                        playlistCover(item.coverUrl)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name).font(.body).lineLimit(1)
                            Text("\(item.creatorName ?? "网易云") · \(item.trackCount ?? 0)首")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) {
                        Task {
                            do {
                                try await app.netease.setPlaylistFavorite(id: item.id, follow: false)
                                app.userLibrary.toggleSavedPlaylist(item)
                                app.statusMessage = "已取消收藏歌单"
                            } catch {
                                app.statusMessage = "同步到网易云失败：\(error.localizedDescription)"
                            }
                        }
                    } label: {
                        Label("取消收藏", systemImage: "heart.slash")
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    // MARK: - 下载

    private var downloadPage: some View {
        List {
            Section("离线下载（\(app.userLibrary.downloads.count)）") {
                ForEach(app.userLibrary.downloads) { entry in
                    trackRow(entry.track, playing: false) {
                        app.playDownloaded(entry)
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            app.userLibrary.removeDownload(track: entry.track)
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                    }
                }
                if app.userLibrary.downloads.isEmpty {
                    Text("还没有下载的歌曲。在播放页点「下载」后，没网络也能播。仅能下载你本来就有权播放的完整串流。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if !app.userLibrary.downloads.isEmpty {
                Section {
                    Button("删除全部下载", role: .destructive) {
                        app.userLibrary.removeAllDownloads()
                        app.statusMessage = "已删除全部下载文件"
                    }
                } footer: {
                    Text("只删除本机下载文件，不影响收藏与歌单。")
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    // MARK: - 统计

    private var statsPage: some View {
        let summary = app.userLibrary.summary()
        return List {
            Section("听歌统计") {
                statRow("今日", "\(summary.todayCount) 首 · \(summary.todayMinutes) 分钟")
                statRow("本周", "\(summary.weekCount) 首 · \(summary.weekMinutes) 分钟")
                statRow("总计", "\(summary.totalCount) 首 · \(summary.totalMinutes) 分钟")
            }
            Section("最常听的歌手") {
                if summary.topArtists.isEmpty {
                    Text("播放歌曲后，这里会统计今日、本周与总计的播放次数与时长。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(Array(summary.topArtists.enumerated()), id: \.offset) { _, item in
                    HStack { Text(item.0); Spacer(); Text("\(item.1) 次").foregroundStyle(.secondary).font(.caption) }
                }
            }
            Section("最常听的歌曲") {
                ForEach(Array(summary.topSongs.enumerated()), id: \.offset) { _, item in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.0).font(.subheadline)
                        Text("\(item.1) · \(item.2) 次").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            Section {
                Button("清除播放统计", role: .destructive) {
                    app.userLibrary.clearStats()
                    app.statusMessage = "已清除播放统计"
                }
            } footer: {
                Text("记录只保存在这台装置，不影响收藏、歌单与下载。")
            }
        }
        .listStyle(.insetGrouped)
    }

    // MARK: - Helpers

    private func trackRow(_ track: Track, playing: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: playing ? "waveform" : "music.note")
                    .foregroundStyle(playing ? Color.accentColor : Color.secondary)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.name).lineLimit(1)
                    Text(track.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if track.channelId == "local" {
                    Text("本地").font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func statRow(_ title: String, _ value: String) -> some View {
        HStack { Text(title); Spacer(); Text(value).foregroundStyle(.secondary).font(.subheadline) }
    }

    @ViewBuilder
    private func playlistCover(_ urlString: String?) -> some View {
        if let urlString, let url = URL(string: urlString) {
            AsyncImage(url: url) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Color.gray.opacity(0.18)
            }
            .frame(width: 44, height: 44)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        } else {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.gray.opacity(0.18))
                .frame(width: 44, height: 44)
                .overlay(Image(systemName: "music.note").foregroundStyle(.secondary))
        }
    }
}

/// 本地歌单 / 我喜欢详情：播放全部、逐首播放。
struct LocalPlaylistDetailView: View {
    @EnvironmentObject var app: AppCoordinator
    let tracks: [Track]
    let title: String
    var playlistID: String? = nil

    var body: some View {
        List {
            Section {
                Button {
                    if tracks.isEmpty {
                        app.statusMessage = "歌单是空的，先加入歌曲吧"
                        return
                    }
                    Task { await app.play(tracks: tracks, startAt: 0) }
                } label: {
                    Label("播放全部（\(tracks.count)）", systemImage: "play.circle.fill")
                }
            }
            ForEach(tracks) { track in
                HStack(spacing: 10) {
                    Button {
                        Task { await app.playTrack(track) }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(track.name).font(.subheadline).lineLimit(1)
                            Text(track.artist).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                    Spacer()
                    if let pid = playlistID {
                        Button {
                            app.userLibrary.remove(track: track, from: pid)
                        } label: {
                            Image(systemName: "minus.circle").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 网易云远端歌单详情（对齐安卓 NeteaseCollectionDetailScreen）：从 trackIds 批量取详情后播放。
struct RemotePlaylistDetailView: View {
    @EnvironmentObject var app: AppCoordinator
    let playlistID: Int64
    let title: String
    let coverURL: String?
    @State private var tracks: [Track] = []
    @State private var loading = true
    @State private var errorMessage: String?

    var body: some View {
        Group {
            if loading {
                ProgressView("加载歌单…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !tracks.isEmpty {
                List {
                    Section {
                        Button {
                            Task { await app.play(tracks: tracks, startAt: 0) }
                        } label: {
                            Label("播放全部（\(tracks.count)）", systemImage: "play.circle.fill")
                        }
                    }
                    ForEach(tracks) { track in
                        Button {
                            Task { await app.playTrack(track) }
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.name).font(.subheadline).lineLimit(1)
                                Text(track.artist).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .listStyle(.plain)
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "music.note.list").font(.system(size: 36)).foregroundStyle(.tertiary)
                    Text(errorMessage ?? "歌单为空或加载失败").font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            do {
                let detail = try await app.netease.remotePlaylistDetail(id: playlistID)
                if !detail.tracks.isEmpty {
                    tracks = detail.tracks.map(\.track)
                } else {
                    // detail 只返回 trackIds 时，按 300 一批取详情
                    let ids = detail.trackIds.map(String.init)
                    var all: [Track] = []
                    for chunk in stride(from: 0, to: ids.count, by: 300) {
                        let batch = Array(ids[chunk..<min(chunk + 300, ids.count)])
                        if let songs = try? await app.netease.songs(byIDs: batch) {
                            all.append(contentsOf: songs.map(\.track))
                        }
                    }
                    tracks = all
                }
            } catch {
                errorMessage = error.localizedDescription
            }
            loading = false
        }
    }
}
