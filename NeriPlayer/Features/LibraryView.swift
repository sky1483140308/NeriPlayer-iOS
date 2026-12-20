import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @EnvironmentObject var app: AppCoordinator
    @State private var showImporter = false

    var body: some View {
        NavigationStack {
            List {
                Section("当前队列") {
                    ForEach(app.queue.indices, id: \.self) { idx in
                        let track = app.queue[idx]
                        HStack {
                            Image(systemName: idx == app.currentIndex ? "waveform" : "music.note")
                                .foregroundStyle(idx == app.currentIndex ? .blue : .secondary)
                            VStack(alignment: .leading) {
                                Text(track.name).lineLimit(1)
                                Text(track.artist).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if track.channelId == "local" {
                                Text("本地").font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture {
                            app.currentIndex = idx
                            Task { await app.playTrack(track) }
                        }
                    }
                    .onDelete { indexSet in
                        app.queue.remove(atOffsets: indexSet)
                    }
                }

                Section("本地音乐") {
                    ForEach(app.local.tracks) { track in
                        HStack {
                            Image(systemName: "music.note")
                            VStack(alignment: .leading) {
                                Text(track.name).lineLimit(1)
                                Text(track.artist).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button {
                                app.queue.append(track)
                            } label: {
                                Image(systemName: "plus.circle")
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    Button {
                        showImporter = true
                    } label: {
                        Label("从「文件」导入音乐", systemImage: "folder.badge.plus")
                    }
                }
            }
            .navigationTitle("音乐库")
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
                case .failure(let error):
                    app.statusMessage = "导入失败：\(error.localizedDescription)"
                }
            }
        }
    }
}
