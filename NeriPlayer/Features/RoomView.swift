import SwiftUI

struct RoomView: View {
    @EnvironmentObject var app: AppCoordinator
    @State private var serverURL = "https://your-worker.workers.dev"
    @State private var invite = ""

    init() {
        serverURL = UserDefaults.standard.string(forKey: "ltw_server") ?? serverURL
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    // Status banner
                    HStack {
                        Circle()
                            .fill(app.ltw.isConnected ? Color.green : Color.gray)
                            .frame(width: 10, height: 10)
                        Text(app.ltw.isConnected
                             ? "已连接 · 房间 \(app.ltw.roomId ?? "") · \(app.ltw.myRole == "controller" ? "房主" : "听众")"
                             : "未连接")
                            .font(.subheadline)
                        Spacer()
                    }
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))

                    // Server config
                    VStack(alignment: .leading, spacing: 8) {
                        Text("一起听服务端").font(.headline)
                        TextField("https://xxx.workers.dev", text: $serverURL)
                            .textFieldStyle(.roundedBorder)
                            .autocapitalization(.none)
                            .keyboardType(.URL)
                            .onChange(of: serverURL) { _, v in
                                UserDefaults.standard.set(v, forKey: "ltw_server")
                            }
                        Text("需自行部署 NeriPlayer-LTW 到 Cloudflare Workers")
                            .font(.caption).foregroundStyle(.secondary)
                    }

                    // Create room
                    VStack(alignment: .leading, spacing: 8) {
                        Text("创建房间（你是房主）").font(.headline)
                        Button {
                            Task { await app.createRoom(server: serverURL) }
                        } label: {
                            Label("创建房间", systemImage: "plus.bubble")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(app.ltw.isConnected)
                    }

                    // Join room
                    VStack(alignment: .leading, spacing: 8) {
                        Text("加入房间").font(.headline)
                        TextField("粘贴邀请链接 或 房间号:密钥", text: $invite)
                            .textFieldStyle(.roundedBorder)
                            .autocapitalization(.none)
                        Button {
                            Task { await app.joinRoom(server: serverURL, invite: invite) }
                        } label: {
                            Label("加入", systemImage: "person.badge.plus")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }

                    if app.ltw.isConnected {
                        Button(role: .destructive) {
                            app.leaveRoom()
                        } label: {
                            Label("离开房间", systemImage: "rectangle.portrait.and.arrow.right")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }

                    // Members
                    if let members = app.ltw.roomState?.members, !members.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("房间成员（\(members.count)）").font(.headline)
                            ForEach(members) { member in
                                HStack {
                                    Image(systemName: member.role == "controller" ? "crown" : "person")
                                    Text(member.nickname)
                                    Spacer()
                                    if member.userUuid == app.ltw.userUuid {
                                        Text("我").font(.caption2).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }

                    // Status message
                    if !app.statusMessage.isEmpty {
                        Text(app.statusMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding()
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                    }
                }
                .padding()
            }
            .navigationTitle("一起听")
        }
    }
}
