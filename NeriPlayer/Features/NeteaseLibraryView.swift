import SwiftUI

// MARK: - 网易云我的收藏（媒体库「网易云」标签页）
//
// 逐项对齐安卓源码：
// - app/src/main/java/moe/ouom/neriplayer/ui/screen/tab/library/LibraryScreenNeteaseContent.kt
// - app/src/main/java/moe/ouom/neriplayer/ui/screen/tab/library/NeteaseLibrarySearch.kt
// - app/src/main/java/moe/ouom/neriplayer/ui/screen/tab/library/LibraryPinnedEntryRow.kt
// - app/src/main/java/moe/ouom/neriplayer/ui/viewmodel/tab/LibraryViewModel.kt

/// 对齐安卓 `formatPlayCount`（中文环境）：≥1亿 → "%.1f亿"，≥1万 → "%.1f万"，否则原数字。
func formatPlayCount(_ count: Int64) -> String {
    if count >= 100_000_000 {
        return String(format: "%.1f亿", Double(count) / 100_000_000)
    }
    if count >= 10_000 {
        return String(format: "%.1f万", Double(count) / 10_000)
    }
    return "\(count)"
}

/// 对齐安卓 `filterNeteasePlaylists` / `PlaylistSummary.matchesNeteasePlaylistQuery`。
func filterNeteasePlaylists(_ playlists: [RemotePlaylist], query: String) -> [RemotePlaylist] {
    let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !q.isEmpty else { return playlists }
    return playlists.filter { playlist in
        playlist.name.localizedCaseInsensitiveContains(q)
            || String(playlist.id).contains(q)
            || String(playlist.playCount).contains(q)
            || String(playlist.trackCount).contains(q)
            || (playlist.coverUrl ?? "").localizedCaseInsensitiveContains(q)
    }
}

/// 对齐安卓 `filterNeteaseAlbums` / `AlbumSummary.matchesNeteaseAlbumQuery`。
func filterNeteaseAlbums(_ albums: [RemoteAlbum], query: String) -> [RemoteAlbum] {
    let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !q.isEmpty else { return albums }
    return albums.filter { album in
        album.name.localizedCaseInsensitiveContains(q)
            || String(album.id).contains(q)
            || String(album.size).contains(q)
            || (album.coverUrl ?? "").localizedCaseInsensitiveContains(q)
    }
}

/// 媒体库「网易云」标签页（对齐安卓 `NeteaseLibraryList`）：
/// - 二级分类：歌单 / 专辑
/// - 搜索框：搜索歌单 / 专辑（本地过滤）
/// - 登录后歌单分类顶部「云盘」入口行（`NeteaseCloudEntryRow`）
/// - 歌单：`/weapi/user/playlist` 返回的「我喜欢的音乐」+ 创建的歌单 + 收藏的歌单
/// - 专辑：EAPI `/eapi/mine/rn/resource/list` 返回的收藏专辑
struct NeteaseLibraryPage: View {
    @EnvironmentObject var app: AppCoordinator
    @State private var category = 0 // 0 歌单 / 1 专辑
    @State private var query = ""
    @State private var showLogin = false

    private var loggedIn: Bool { app.netease.isLoggedIn }

    var body: some View {
        VStack(spacing: 0) {
            Picker("网易云分类", selection: $category) {
                Text("歌单").tag(0)
                Text("专辑").tag(1)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.top, 8)

            searchField
                .padding(.horizontal, 16)
                .padding(.vertical, 8)

            List {
                if category == 0 {
                    playlistContent
                } else {
                    albumContent
                }
            }
            .listStyle(.plain)
            .refreshable {
                guard loggedIn else { return }
                await app.refreshNeteaseLibrary()
            }
        }
        .sheet(isPresented: $showLogin) {
            LoginView().environmentObject(app)
        }
        .onChange(of: app.netease.isLoggedIn) { isLoggedIn in
            // 登录成功后自动收起登录页并刷新「我的收藏」。
            if isLoggedIn {
                showLogin = false
                Task { await app.refreshNeteaseLibrary() }
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("搜索歌单 / 专辑", text: $query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color(.secondarySystemBackground), in: Capsule())
    }

    // MARK: - 歌单

    @ViewBuilder
    private var playlistContent: some View {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if loggedIn && q.isEmpty {
            // 云盘入口（NeteaseCloudEntryRow：title 云盘 / hint 收听上传到网易云的音乐）
            NavigationLink {
                NeteaseCloudView().environmentObject(app)
            } label: {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color(.secondarySystemFill))
                            .frame(width: 56, height: 56)
                        Image(systemName: "cloud.fill")
                            .font(.system(size: 22))
                            .foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("云盘").font(.body)
                        Text("收听上传到网易云的音乐")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
            }
        }

        if !loggedIn {
            emptyRow(icon: "music.note.list",
                     title: "还没有加载到网易云歌单",
                     hint: "搜索歌单 / 专辑")
            loginRow
        } else if app.remotePlaylists.isEmpty {
            emptyRow(icon: "music.note.list",
                     title: "还没有加载到网易云歌单",
                     hint: "搜索歌单 / 专辑")
        } else {
            let filtered = filterNeteasePlaylists(app.remotePlaylists, query: query)
            if filtered.isEmpty {
                emptyRow(icon: "music.note.list",
                         title: "没有找到匹配的歌单或专辑",
                         hint: "试试输入名称、ID、播放数或曲目数")
            } else {
                ForEach(filtered) { playlist in
                    NavigationLink {
                        RemotePlaylistDetailView(playlistID: playlist.id,
                                                 title: playlist.name,
                                                 coverURL: playlist.coverUrl)
                            .environmentObject(app)
                    } label: {
                        NeteaseLibraryRow(coverUrl: playlist.coverUrl,
                                          title: playlist.name,
                                          subtitle: "\(formatPlayCount(playlist.playCount)) · \(playlist.trackCount)首")
                    }
                }
            }
        }
    }

    // MARK: - 专辑

    @ViewBuilder
    private var albumContent: some View {
        if !loggedIn {
            emptyRow(icon: "square.stack",
                     title: "还没有加载到网易云专辑",
                     hint: "搜索歌单 / 专辑")
            loginRow
        } else if app.remoteAlbums.isEmpty {
            emptyRow(icon: "square.stack",
                     title: "还没有加载到网易云专辑",
                     hint: "搜索歌单 / 专辑")
        } else {
            let filtered = filterNeteaseAlbums(app.remoteAlbums, query: query)
            if filtered.isEmpty {
                emptyRow(icon: "square.stack",
                         title: "没有找到匹配的歌单或专辑",
                         hint: "试试输入名称、ID、播放数或曲目数")
            } else {
                ForEach(filtered) { album in
                    NavigationLink {
                        RemoteAlbumDetailView(albumID: album.id, title: album.name)
                            .environmentObject(app)
                    } label: {
                        NeteaseLibraryRow(coverUrl: album.coverUrl,
                                          title: album.name,
                                          subtitle: "\(album.size)首")
                    }
                }
            }
        }
    }

    private var loginRow: some View {
        Button {
            showLogin = true
        } label: {
            Label("登录网易云账号，同步我的收藏", systemImage: "person.circle")
        }
    }

    /// 对齐安卓 `NeteaseLibraryEmptyCard`：图标 + 标题 + 提示。
    private func emptyRow(icon: String, title: String, hint: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 24))
                .foregroundStyle(.secondary)
                .frame(width: 56, height: 56)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body)
                Text(hint).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

/// 网易云歌单 / 专辑列表行（对齐安卓 `NeteasePlaylistRow` / `NeteaseAlbumRow`：56dp 封面 + 标题 + 副标题）。
private struct NeteaseLibraryRow: View {
    let coverUrl: String?
    let title: String
    let subtitle: String

    var body: some View {
        HStack(spacing: 12) {
            NeteaseCoverThumb(urlString: coverUrl)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body).lineLimit(1)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
    }
}

private struct NeteaseCoverThumb: View {
    let urlString: String?

    var body: some View {
        Group {
            if let urlString, let url = URL(string: urlString) {
                AsyncImage(url: url) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Color.gray.opacity(0.18)
                }
            } else {
                Color.gray.opacity(0.18)
                    .overlay(Image(systemName: "music.note").foregroundStyle(.secondary))
            }
        }
        .frame(width: 56, height: 56)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

// MARK: - 云盘（对齐安卓 NeteaseCloudEntryRow → NeteaseCloudScreen）

struct NeteaseCloudView: View {
    @EnvironmentObject var app: AppCoordinator
    @State private var songs: [NeteaseCloudSong] = []
    @State private var errorMessage: String?
    @State private var loaded = false
    @State private var loading = false

    var body: some View {
        Group {
            if !app.netease.isLoggedIn {
                VStack(spacing: 8) {
                    Image(systemName: "icloud")
                        .font(.system(size: 34))
                        .foregroundStyle(.blue.opacity(0.6))
                    Text("云盘是你上传到网易云账号的歌曲，登录后即可在这里浏览与播放。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let err = errorMessage, songs.isEmpty {
                VStack(spacing: 10) {
                    Text("云盘载入失败：\(err)").font(.caption).foregroundStyle(.red)
                    Button("重试") { Task { await load(force: true) } }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if loading && songs.isEmpty {
                ProgressView("加载云盘…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if songs.isEmpty && loaded {
                VStack(spacing: 8) {
                    Image(systemName: "icloud")
                        .font(.system(size: 34))
                        .foregroundStyle(.tertiary)
                    Text("云盘里还没有歌曲").font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(songs) { song in
                        Button {
                            Task { await app.playTrack(song.track) }
                        } label: {
                            HStack(spacing: 12) {
                                NeteaseCoverThumb(urlString: song.coverUrl)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(song.name).font(.subheadline).lineLimit(1)
                                    Text(song.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "play.circle").foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .listStyle(.plain)
                .refreshable { await load(force: true) }
            }
        }
        .navigationTitle("云盘")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if app.netease.isLoggedIn && !loaded {
                await load()
            }
        }
        .onChange(of: app.netease.isLoggedIn) { loggedIn in
            if loggedIn && !loaded {
                Task { await load() }
            }
        }
    }

    private func load(force: Bool = false) async {
        guard app.netease.isLoggedIn else { return }
        if loaded && !force { return }
        loading = true
        do {
            songs = try await app.netease.cloudSongs()
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
        loading = false
        loaded = true
    }
}

// MARK: - 收藏专辑详情（对齐安卓 AlbumDetailScreen：weapi /v1/album/<id>）

struct RemoteAlbumDetailView: View {
    @EnvironmentObject var app: AppCoordinator
    let albumID: Int64
    let title: String
    @State private var tracks: [Track] = []
    @State private var loading = true
    @State private var errorMessage: String?

    var body: some View {
        Group {
            if loading {
                ProgressView("加载专辑…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                    Image(systemName: "square.stack")
                        .font(.system(size: 36))
                        .foregroundStyle(.tertiary)
                    Text(errorMessage ?? "专辑为空或加载失败")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            do {
                tracks = try await app.netease.albumSongs(id: albumID).map(\.track)
            } catch {
                errorMessage = error.localizedDescription
            }
            loading = false
        }
    }
}
