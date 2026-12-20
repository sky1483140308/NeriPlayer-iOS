import SwiftUI

struct PlayerView: View {
    @EnvironmentObject var app: AppCoordinator
    @Environment(\.dismiss) var dismiss

    var body: some View {
        ZStack {
            // Cover-derived background
            if let cover = app.currentTrack?.coverUrl, let url = URL(string: cover) {
                AsyncImage(url: url) { image in
                    image.resizable().scaledToFill()
                } placeholder: { Color(.systemBackground) }
                .blur(radius: 40).opacity(0.35).ignoresSafeArea()
            }

            VStack(spacing: 24) {
                Capsule().fill(Color.secondary.opacity(0.4)).frame(width: 40, height: 5)
                    .padding(.top, 8)

                HStack {
                    Button { dismiss() } label: {
                        Image(systemName: "chevron.down").font(.title2)
                    }
                    Spacer()
                    Text(app.ltw.isConnected ? "一起听中" : "本地播放")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal)

                // Cover
                AsyncImage(url: URL(string: app.currentTrack?.coverUrl ?? "")) { image in
                    image.resizable().scaledToFit()
                } placeholder: {
                    Image(systemName: "music.note").font(.system(size: 60)).foregroundStyle(.secondary)
                }
                .frame(width: 240, height: 240)
                .cornerRadius(16)
                .shadow(radius: 20)

                VStack(spacing: 4) {
                    Text(app.currentTrack?.name ?? "未播放").font(.title3.bold())
                    Text(app.currentTrack?.artist ?? "").font(.subheadline).foregroundStyle(.secondary)
                }

                // Progress
                VStack(spacing: 4) {
                    Slider(value: Binding(
                        get: { Double(app.positionMs) },
                        set: { app.seek(to: Int64($0)) }
                    ), in: 0...max(1, Double(app.currentTrack?.durationMs ?? 100000)))
                    HStack {
                        Text(formatTime(app.positionMs)).font(.caption2)
                        Spacer()
                        Text(formatTime(Int64(app.currentTrack?.durationMs ?? 0))).font(.caption2)
                    }
                    .foregroundStyle(.secondary)
                }
                .padding(.horizontal)

                // Controls
                HStack(spacing: 40) {
                    Button { app.skipPrevious() } label: {
                        Image(systemName: "backward.fill").font(.title)
                    }
                    Button { app.togglePlay() } label: {
                        Image(systemName: app.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: 64))
                    }
                    Button { app.skipNext() } label: {
                        Image(systemName: "forward.fill").font(.title)
                    }
                }
                .buttonStyle(.plain)

                // Lyrics
                if !app.lyrics.isEmpty {
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(spacing: 12) {
                                ForEach(Array(app.lyrics.enumerated()), id: \.element.id) { idx, line in
                                    VStack(spacing: 2) {
                                        Text(line.text)
                                            .font(.body)
                                            .foregroundStyle(idx == app.activeLyricIndex ? .primary : .secondary)
                                            .bold(idx == app.activeLyricIndex)
                                        if let tr = line.translation {
                                            Text(tr).font(.caption).foregroundStyle(.tertiary)
                                        }
                                    }
                                    .id(idx)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                            .padding()
                        }
                        .frame(height: 140)
                        .onChange(of: app.activeLyricIndex) { _, idx in
                            if let idx { withAnimation { proxy.scrollTo(idx, anchor: .center) } }
                        }
                    }
                }

                Spacer()
            }
        }
    }

    private func formatTime(_ ms: Int64) -> String {
        let total = Int(ms / 1000)
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}
