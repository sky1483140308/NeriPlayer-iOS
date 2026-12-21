import SwiftUI
import AuthenticationServices

/// Spotify 页面（对齐 IPA5 的 SpotifyBrowseView / SpotifyConnectPanel / SpotifyPlaylistView）。
/// 完整歌曲由 Spotify App 播放（需 Premium）；换源播放由 AppCoordinator 的 B 站兜底完成。
struct SpotifyView: View {
    @EnvironmentObject var app: AppCoordinator
    @ObservedObject private var api = SpotifyAPI.shared
    @State private var clientIDInput = SpotifyAPI.shared.clientID
    @State private var keyword = ""
    @State private var tracks: [SpotifyTrack] = []
    @State private var playlists: [SpotifyPlaylist] = []
    @State private var devices: [SpotifyDevice] = []
    @State private var selectedDevice: String?
    @State private var tab = 0
    @State private var busy = false
    @State private var authPresenter: SpotifyAuthPresenter?

    var body: some View {
        List {
            if !api.isLinked {
                Section {
                    TextField("Spotify Client ID", text: $clientIDInput)
                        .autocapitalization(.none).disableAutocorrection(true)
                    Text("到 developer.spotify.com/dashboard 建立 App，Redirect URI 填 \(api.redirectURI)，再把 Client ID 贴到上方。")
                        .font(.caption2).foregroundStyle(.secondary)
                    Button {
                        api.clientID = clientIDInput
                        authPresenter = SpotifyAuthPresenter()
                        authPresenter?.start()
                    } label: {
                        Label("连结 Spotify", systemImage: "link")
                    }
                    .disabled(clientIDInput.isEmpty || api.isLinked)
                }
            } else {
                Section("账号") {
                    HStack {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        VStack(alignment: .leading) {
                            Text(api.displayName ?? "已连结 Spotify")
                            Text(api.isPremium ? "Premium · 可控制播放" : "免费账号 · 可用换源播放")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    Button("登出 Spotify", role: .destructive) { api.logout() }
                }
                if api.isPremium {
                    Section("播放设备") {
                        if devices.isEmpty {
                            Button("重新读取设备") { Task { await loadDevices() } }
                            Text("请先在手机或电脑打开 Spotify App 并随意播一首歌。")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                        ForEach(devices) { d in
                            Button {
                                selectedDevice = d.id
                            } label: {
                                HStack {
                                    Text(d.name)
                                    Spacer()
                                    if selectedDevice == d.id {
                                        Image(systemName: "checkmark").foregroundStyle(.pink)
                                    }
                                }
                            }
                        }
                    }
                }
                Section {
                    Picker("内容", selection: $tab) {
                        Text("搜索").tag(0)
                        Text("我的歌单").tag(1)
                        Text("收藏歌曲").tag(2)
                    }
                    .pickerStyle(.segmented)
                    if tab == 0 {
                        HStack {
                            TextField("搜索 Spotify 歌曲", text: $keyword)
                            Button("搜索") { Task { await search() } }
                        }
                    }
                    if tab == 0 { spotifyTrackRows }
                    if tab == 1 {
                        ForEach(playlists) { p in
                            NavigationLink {
                                SpotifyPlaylistView(playlist: p).environmentObject(app)
                            } label: {
                                Text(p.name)
                            }
                        }
                    }
                    if tab == 2 { likedRows }
                }
            }
        }
        .navigationTitle("Spotify")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if api.isLinked {
                async let p: () = loadPlaylists()
                async let d: () = loadDevices()
                _ = await (p, d)
            }
        }
        .onChange(of: api.isLinked) { linked in
            if linked {
                Task {
                    await loadPlaylists()
                    await loadDevices()
                }
            }
        }
    }

    private var spotifyTrackRows: some View {
        Group {
            ForEach(tracks) { t in
                HStack(spacing: 10) {
                    Button {
                        Task { await playRemote(t) }
                    } label: {
                        Image(systemName: "play.circle").font(.title3)
                    }
                    .buttonStyle(.borderless)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t.name).font(.subheadline).lineLimit(1)
                        Text(t.artist).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Button {
                        Task { await like(t) }
                    } label: {
                        Image(systemName: "heart").foregroundStyle(.pink)
                    }
                    .buttonStyle(.borderless)
                }
            }
        }
    }

    private var likedRows: some View {
        Group {
            ForEach(tracks) { t in
                HStack {
                    Text(t.name).font(.subheadline)
                    Spacer()
                    Button { Task { await playRemote(t) } } label: {
                        Image(systemName: "play.circle")
                    }
                    .buttonStyle(.borderless)
                }
            }
        }
    }

    private func search() async {
        guard !keyword.isEmpty else { return }
        busy = true
        do { tracks = try await api.search(keyword: keyword) }
        catch { app.statusMessage = "搜索 Spotify 失败：\(error.localizedDescription)" }
        busy = false
    }

    private func loadPlaylists() async {
        do { playlists = try await api.myPlaylists() }
        catch { app.statusMessage = "读取 Spotify 歌单失败：\(error.localizedDescription)" }
    }

    private func loadDevices() async {
        do {
            devices = try await api.devices()
            if selectedDevice == nil { selectedDevice = devices.first?.id }
        } catch { /* 免费账号无需设备 */ }
    }

    private func like(_ t: SpotifyTrack) async {
        do {
            try await api.setLiked(trackID: t.id, liked: true)
            app.statusMessage = "已同步到 Spotify 已按赞的歌曲"
        } catch { app.statusMessage = "同步到 Spotify 失败：\(error.localizedDescription)" }
    }

    private func playRemote(_ t: SpotifyTrack) async {
        do {
            try await api.play(trackURI: t.uri, deviceID: selectedDevice)
            app.statusMessage = "正在 Spotify 播放：\(t.name)"
        } catch let e as SpotifyError {
            if case .requiresPremium = e {
                app.statusMessage = "\(e.localizedDescription)，或改用换源播放（在本 App 内听）"
            } else {
                app.statusMessage = e.localizedDescription
            }
        } catch {
            app.statusMessage = "播放失败：\(error.localizedDescription)"
        }
    }
}

/// ASWebAuthenticationSession 封装（对齐 IPA5 的 SpotifyAuthPresenter）
final class SpotifyAuthPresenter: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?

    func start() {
        guard let url = SpotifyAPI.shared.makeAuthorizationURL() else { return }
        let s = ASWebAuthenticationSession(
            url: url,
            callbackURLScheme: SpotifyAPI.shared.callbackURLScheme
        ) { url, error in
            guard let url, error == nil else {
                Task { @MainActor in AppCoordinator.shared?.statusMessage = "已取消 Spotify 登入" }
                return
            }
            guard let code = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first(where: { $0.name == "code" })?.value else {
                Task { @MainActor in AppCoordinator.shared?.statusMessage = "授权回呼没有 code" }
                return
            }
            Task { @MainActor in
                do {
                    try await SpotifyAPI.shared.exchange(code: code)
                    AppCoordinator.shared?.statusMessage = "已连结 Spotify"
                } catch {
                    AppCoordinator.shared?.statusMessage = "Spotify 登入失败：\(error.localizedDescription)"
                }
            }
        }
        s.presentationContextProvider = self
        s.prefersEphemeralWebBrowserSession = false
        session = s
        s.start()
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow) ?? ASPresentationAnchor()
    }
}

struct SpotifyPlaylistView: View {
    @EnvironmentObject var app: AppCoordinator
    let playlist: SpotifyPlaylist
    @State private var tracks: [SpotifyTrack] = []

    var body: some View {
        List {
            ForEach(tracks) { t in
                HStack {
                    Text(t.name).font(.subheadline)
                    Spacer()
                    Button {
                        Task {
                            do {
                                try await SpotifyAPI.shared.play(trackURI: t.uri, deviceID: nil)
                            } catch {
                                app.statusMessage = error.localizedDescription
                            }
                        }
                    } label: {
                        Image(systemName: "play.circle")
                    }
                    .buttonStyle(.borderless)
                }
            }
        }
        .navigationTitle(playlist.name)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            do { tracks = try await SpotifyAPI.shared.playlistTracks(playlist.id) }
            catch { app.statusMessage = "歌单加载失败：\(error.localizedDescription)" }
        }
    }
}
