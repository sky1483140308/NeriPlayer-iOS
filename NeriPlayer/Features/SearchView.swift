import SwiftUI

struct SearchView: View {
    @EnvironmentObject var app: AppCoordinator
    @State private var keyword = ""
    @State private var results: [NeteaseSong] = []
    @State private var searchTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            List {
                ForEach(results) { song in
                    HStack(spacing: 12) {
                        AsyncImage(url: URL(string: song.coverUrl ?? "")) { image in
                            image.resizable().scaledToFill()
                        } placeholder: {
                            Color.gray.opacity(0.25)
                        }
                        .frame(width: 48, height: 48)
                        .cornerRadius(6)

                        VStack(alignment: .leading, spacing: 3) {
                            Text(song.name).font(.body).lineLimit(1)
                            Text(song.artistText).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Button {
                            Task { await play(song) }
                        } label: {
                            Image(systemName: "play.circle").font(.title3)
                        }
                        .buttonStyle(.borderless)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { Task { await play(song) } }
                }
            }
            .navigationTitle("搜索")
            .searchable(text: $keyword, prompt: "搜索歌曲、歌手")
            .onChange(of: keyword) { _, newValue in
                searchTask?.cancel()
                guard !newValue.isEmpty else { results = []; return }
                searchTask = Task {
                    try? await Task.sleep(nanoseconds: 350_000_000)
                    guard !Task.isCancelled else { return }
                    do {
                        let found = try await app.netease.search(keyword: newValue)
                        if !Task.isCancelled { results = found }
                    } catch {
                        await MainActor.run { app.statusMessage = "搜索失败：\(error.localizedDescription)" }
                    }
                }
            }
            .overlay {
                if app.netease.isLoggedIn == false {
                    VStack {
                        Spacer()
                        Text("在「设置」填入网易云 Cookie 可解锁完整搜索与播放")
                            .font(.caption).foregroundStyle(.secondary)
                            .padding().background(.regularMaterial, in: Capsule())
                            .padding(.bottom, 20)
                    }
                }
            }
        }
    }

    private func play(_ song: NeteaseSong) async {
        app.queue = results.map { $0.track }
        app.currentIndex = results.firstIndex(where: { $0.id == song.id }) ?? 0
        await app.playTrack(song.track)
    }
}
