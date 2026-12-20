import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var app: AppCoordinator
    @State private var cookieInput = ""
    @State private var nickname = UserDefaults.standard.string(forKey: "ltw_nickname") ?? ""
    @State private var eqEnabled = false

    var body: some View {
        NavigationStack {
            Form {
                Section("网易云账号") {
                    SecureField("粘贴 MUSIC_U Cookie", text: $cookieInput)
                        .autocapitalization(.none)
                    Button("保存 Cookie") {
                        app.netease.setCookie(cookieInput)
                        app.statusMessage = "Cookie 已保存"
                    }
                    if app.netease.isLoggedIn {
                        Button("清除 Cookie", role: .destructive) {
                            app.netease.clearCookie()
                            cookieInput = ""
                        }
                    }
                    Text("在浏览器登录 music.163.com，从开发者工具 Cookie 中找到 MUSIC_U 的值。")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section("一起听身份") {
                    TextField("昵称（1-24 字，中文/字母/数字）", text: $nickname)
                        .onChange(of: nickname) { v in
                            UserDefaults.standard.set(v, forKey: "ltw_nickname")
                        }
                    Text("昵称和身份在首次创建/加入房间时生效。")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section("音效 / 10 段均衡器") {
                    Toggle("启用均衡器", isOn: $eqEnabled)
                        .onChange(of: eqEnabled) { v in app.engine.setEQEnabled(v) }
                    if eqEnabled {
                        EQView(bands: Binding(
                            get: { app.engine.eqBands },
                            set: { app.engine.eqBands = $0 }
                        ))
                        Button("重置") { app.engine.resetEQ() }
                    }
                }

                Section("关于") {
                    Text("音理 iOS · 精简版 0.1.0").foregroundStyle(.secondary)
                    Text("已移除：USB 独占 / DLNA、悬浮窗歌词 / 状态栏歌词 / CarPlay、卡拉 OK 人声分离。")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("一起听对接 NeriPlayer-LTW 官方协议，可与安卓端、桌面端互通。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("设置")
        }
    }
}

struct EQView: View {
    @Binding var bands: [Float]
    private let labels = ["31", "62", "125", "250", "500", "1k", "2k", "4k", "8k", "16k"]

    // Binding to an individual array element
    private func bandBinding(_ index: Int) -> Binding<Float> {
        Binding(
            get: { bands[index] },
            set: { bands[index] = $0 }
        )
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .bottom, spacing: 8) {
                ForEach(0..<10, id: \.self) { i in
                    VStack {
                        Text(labels[i]).font(.caption2)
                        Slider(value: bandBinding(i), in: -12...12)
                            .frame(width: 90)
                    }
                }
            }
        }
    }
}
