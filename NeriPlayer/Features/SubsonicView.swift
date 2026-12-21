import SwiftUI

/// 自建音乐服务器（Navidrome / Airsonic / gonic），对齐安卓 MusicServerScreen。
struct SubsonicView: View {
    @EnvironmentObject var app: AppCoordinator
    @ObservedObject private var api = SubsonicAPI.shared

    @State private var query = ""
    @State private var songs: [SubsonicSong] = []
    @State private var errorText: String?
    @State private var busy = false
    @State private var showConfig = false

    var body: some View {
        List {
            Section {
                HStack {
                    Image(systemName: api.isConfigured ? "checkmark.circle.fill" : "server.rack")
                        .foregroundStyle(api.isConfigured ? .green : .secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(api.isConfigured ? "已连接 \(api.baseURL)" : "尚未設定 Subsonic 伺服器")
                            .font(.subheadline)
                        Text("支援 Navidrome / Airsonic / Gonic 等相容伺服器")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("设置") { showConfig = true }
                }
            }

            if api.isConfigured {
                Section {
                    HStack {
                        TextField("搜尋歌曲或專輯", text: $query)
                            .autocapitalization(.none)
                            .disableAutocorrection(true)
                        Button {
                            Task { await search() }
                        } label: {
                            Image(systemName: "magnifyingglass")
                        }
                        .disabled(query.trimmingCharacters(in: .whitespaces).isEmpty || busy)
                    }
                    Button("測試連線") {
                        Task {
                            busy = true
                            do {
                                try await api.ping()
                                app.statusMessage = "已連接到 Subsonic 伺服器"
                                errorText = nil
                            } catch {
                                errorText = error.localizedDescription
                            }
                            busy = false
                        }
                    }
                }

                if let errorText {
                    Section {
                        Text(errorText).font(.caption).foregroundStyle(.red)
                    }
                }

                Section("搜尋結果（\(songs.count)）") {
                    if busy {
                        ProgressView("搜尋中…")
                    } else if songs.isEmpty {
                        Text("輸入關鍵字搜尋歌曲或專輯").font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(songs) { song in
                        Button {
                            Task { await app.play(tracks: [song.track], startAt: 0) }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "music.note").foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(song.title).font(.subheadline).lineLimit(1)
                                    Text("\(song.artist) · \(song.album ?? "自建伺服器")")
                                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else {
                Section {
                    Text("填 URL / 帳號 / 密碼後即可瀏覽與播放自己的音樂伺服器。Subsonic 歌曲只能在本機播放，一起聽房間內無法加入。")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("前往设置") { showConfig = true }
                }
            }
        }
        .listStyle(.insetGrouped)
        .sheet(isPresented: $showConfig) { configSheet }
    }

    private func search() async {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return }
        busy = true
        do {
            songs = try await api.search(query: keyword)
            errorText = nil
        } catch {
            errorText = error.localizedDescription
        }
        busy = false
    }

    private var configSheet: some View {
        NavigationStack {
            Form {
                Section("服务器") {
                    TextField("https://music.example.com 或 http://192.168.x.x:4533", text: $api.baseURL)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                        .textInputAutocapitalization(.never)
                    TextField("账号", text: $api.user)
                        .autocapitalization(.none)
                        .textInputAutocapitalization(.never)
                    SecureField("密码", text: $api.password)
                    Toggle("强制转码 MP3（兼容性）", isOn: $api.forceTranscode)
                }
                Section {
                    Button("储存并测试连线") {
                        Task {
                            do {
                                try await api.ping()
                                app.statusMessage = "Subsonic 连线成功"
                                showConfig = false
                            } catch {
                                app.statusMessage = "连线失败：\(error.localizedDescription)"
                            }
                        }
                    }
                }
                Section {
                    Text("带凭证的串流/封面 URL 只在播放当下产生，不会存进歌单。原格式为 OGG/Opus 等 iOS 不支援的格式时，请开启上方转码或在伺服器端设定转码。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("自建音乐服务器")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { showConfig = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
