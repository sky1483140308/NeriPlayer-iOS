import SwiftUI

struct MiniPlayer: View {
    @EnvironmentObject var app: AppCoordinator
    var onExpand: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            AsyncImage(url: URL(string: app.currentTrack?.coverUrl ?? "")) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Color.gray.opacity(0.25)
            }
            .frame(width: 40, height: 40)
            .cornerRadius(5)

            VStack(alignment: .leading) {
                Text(app.currentTrack?.name ?? "未播放").font(.subheadline).lineLimit(1)
                Text(app.currentTrack?.artist ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if app.ltw.isConnected {
                Image(systemName: "waveform.and.person.filled").foregroundStyle(.blue)
            }
            Button { app.togglePlay() } label: {
                Image(systemName: app.isPlaying ? "pause.fill" : "play.fill")
            }
            .buttonStyle(.borderless)
            .font(.title3)
        }
        .padding(8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .onTapGesture(perform: onExpand)
        .opacity(app.currentTrack == nil ? 0.5 : 1)
    }
}
