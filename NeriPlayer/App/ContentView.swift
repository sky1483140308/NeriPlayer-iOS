import SwiftUI

struct ContentView: View {
    @EnvironmentObject var app: AppCoordinator
    @State private var selectedTab = 0
    @State private var showPlayer = false

    var body: some View {
        TabView(selection: $selectedTab) {
            SearchView()
                .tabItem { Label("发现", systemImage: "magnifyingglass") }
                .tag(0)
            LibraryView()
                .tabItem { Label("音乐库", systemImage: "music.note.list") }
                .tag(1)
            RoomView()
                .tabItem { Label("一起听", systemImage: "waveform.and.person.filled") }
                .tag(2)
            SettingsView()
                .tabItem { Label("设置", systemImage: "gearshape") }
                .tag(3)
        }
        .safeAreaInset(edge: .bottom) {
            MiniPlayer(onExpand: { showPlayer = true })
                .padding(.horizontal, 8)
                .padding(.bottom, 4)
        }
        .sheet(isPresented: $showPlayer) {
            PlayerView()
                .environmentObject(app)
        }
    }
}
