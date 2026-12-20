import SwiftUI
import CoreImage

struct LoginView: View {
    @EnvironmentObject var app: AppCoordinator
    @Environment(\.dismiss) private var dismiss
    @State private var tab = 0 // 0 扫码 / 1 网页 / 2 Cookie
    @State private var message = ""

    // 扫码
    @State private var qrKey = ""
    @State private var qrImage: UIImage?
    @State private var qrStatus = "准备中…"
    @State private var qrTask: Task<Void, Never>?

    // 网页登录
    @State private var webReload = 0
    @State private var webLoading = true
    @State private var webError: String?
    @State private var webVerifying = false
    @State private var webVerifiedCookie: String?

    // Cookie
    @State private var cookieInput = ""
    @State private var cookieBusy = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("登录方式", selection: $tab) {
                    Text("扫码登录").tag(0)
                    Text("网页登录").tag(1)
                    Text("Cookie").tag(2)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.top, 10)
                .padding(.bottom, 6)

                Group {
                    switch tab {
                    case 0: qrTab
                    case 1: webTab
                    default: cookieTab
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if !message.isEmpty {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(message.contains("失败") ? Color.red : Color.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                        .padding(.vertical, 8)
                }
            }
            .navigationTitle("登录网易云")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                }
            }
            .onDisappear { qrTask?.cancel() }
            .task {
                if tab == 0 { await prepareQR() }
            }
            .onChange(of: tab) { newTab in
                message = ""
                if newTab == 0 {
                    Task { await prepareQR() }
                } else {
                    qrTask?.cancel()
                }
            }
        }
        .swipeBackToDismiss()
    }

    // MARK: - 扫码登录
    private var qrTab: some View {
        VStack(spacing: 14) {
            Text("用手机网易云音乐 App 扫码登录")
                .font(.headline)
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color(.systemBackground))
                    .frame(width: 224, height: 224)
                    .shadow(color: Color.black.opacity(0.08), radius: 8, y: 2)
                if let img = qrImage {
                    Image(uiImage: img)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 196, height: 196)
                } else {
                    ProgressView()
                }
            }
            Text(qrStatus)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            Button("刷新二维码") {
                Task { await prepareQR() }
            }
            .buttonStyle(.bordered)
            Text("二维码登录由网易云官方接口提供；若提示风控受限，请改用「网页登录」。")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)
        }
        .padding(.top, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    // MARK: - 网页登录
    private var webTab: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "lock.shield")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("在下方网易云网页里用手机号验证码登录，成功后自动完成")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer(minLength: 4)
                Button("重新加载") { webReload += 1 }
                    .font(.caption)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            .padding(.horizontal)
            .padding(.vertical, 6)

            ZStack {
                NeteaseWebLoginView(
                    reloadToken: webReload,
                    onCookie: { cookie in
                        Task { await verifyWebCookie(cookie) }
                    },
                    isLoading: $webLoading,
                    loadError: $webError
                )
                .opacity(webError == nil ? 1 : 0)

                if webVerifying {
                    VStack(spacing: 8) {
                        ProgressView()
                        Text("检测到登录信息，正在校验账号…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(18)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                } else if webLoading {
                    VStack(spacing: 8) {
                        ProgressView()
                        Text("正在打开网易云登录页…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(18)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .allowsHitTesting(false)
                }

                if let err = webError {
                    VStack(spacing: 10) {
                        Image(systemName: "wifi.exclamationmark")
                            .font(.title2)
                            .foregroundStyle(.orange)
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button("重新加载") {
                            webError = nil
                            webReload += 1
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding(20)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                Button {
                    Task { await manualCheckWebCookie() }
                } label: {
                    Label("已登录？点此检测", systemImage: "checkmark.circle")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.regularMaterial, in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(12)
            }
        }
    }

    // MARK: - Cookie 粘贴
    private var cookieTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("粘贴网易云 Cookie")
                .font(.headline)
            Text("可粘贴完整 Cookie（如 `MUSIC_U=xxx; __csrf=xxx`），也可以只粘贴 MUSIC_U 的值。")
                .font(.caption)
                .foregroundStyle(.secondary)
            ZStack(alignment: .topLeading) {
                TextEditor(text: $cookieInput)
                    .font(.system(.footnote, design: .monospaced))
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                    .frame(minHeight: 120)
                    .padding(6)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                if cookieInput.isEmpty {
                    Text("MUSIC_U=...")
                        .font(.system(.footnote, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 14)
                        .allowsHitTesting(false)
                }
            }
            Button {
                Task { await submitCookie() }
            } label: {
                HStack {
                    if cookieBusy { ProgressView().tint(.white) }
                    Text(cookieBusy ? "正在验证账号…" : "保存并登录")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(cookieBusy || cookieInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            Text("获取方式：电脑浏览器打开 music.163.com 登录，在开发者工具 Network 中复制请求头里的 Cookie；或在「网页登录」中用手机验证码登录。")
                .font(.caption2)
                .foregroundStyle(.tertiary)
            Spacer()
        }
        .padding()
    }

    // MARK: - Actions
    private func prepareQR() async {
        qrTask?.cancel()
        qrStatus = "获取二维码…"
        qrImage = nil
        do {
            let key = try await app.netease.requestQRCodeKey()
            qrKey = key
            qrImage = generateQR(from: "https://music.163.com/login?codekey=\(key)")
            qrStatus = "请用网易云音乐 App 扫描二维码"
            startQRPolling(key: key)
        } catch {
            qrStatus = "获取二维码失败：\(error.localizedDescription)"
        }
    }

    private func startQRPolling(key: String) {
        qrTask = Task {
            for _ in 0..<90 { // 最多约 3 分钟
                if Task.isCancelled { return }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if Task.isCancelled { return }
                do {
                    let result = try await app.netease.checkQRCode(key: key)
                    if Task.isCancelled { return }
                    switch result {
                    case .waiting:
                        if qrStatus != "已扫码，请在手机上确认登录" {
                            qrStatus = "等待扫码 / 在手机上确认…"
                        }
                    case .success(let cookie, _, _):
                        qrStatus = "扫码成功，正在校验账号…"
                        let ok = await app.netease.loginWithCookie(cookie)
                        if ok {
                            qrStatus = "登录成功"
                            message = "已登录网易云：\(app.netease.nickname ?? "账号")"
                            try? await Task.sleep(nanoseconds: 500_000_000)
                            dismiss()
                        } else {
                            qrStatus = "账号校验失败，请刷新二维码重试"
                            message = "登录失败：Cookie 校验未通过"
                        }
                        return
                    case .expired:
                        qrStatus = "二维码已过期，请点击「刷新二维码」"
                        return
                    case .failed(let msg):
                        qrStatus = msg
                        message = "登录失败：\(msg)"
                        return
                    }
                } catch {
                    qrStatus = "轮询失败：\(error.localizedDescription)"
                }
            }
        }
    }

    private func verifyWebCookie(_ cookie: String) async {
        guard !webVerifying else { return }
        if webVerifiedCookie == cookie { return }
        webVerifying = true
        message = "检测到登录信息，正在验证账号…"
        let ok = await app.netease.loginWithCookie(cookie)
        webVerifying = false
        if ok {
            webVerifiedCookie = cookie
            message = "登录成功：\(app.netease.nickname ?? "网易云账号")"
            try? await Task.sleep(nanoseconds: 500_000_000)
            dismiss()
        } else {
            message = "登录失败：网页中的 Cookie 未能通过校验，请重新登录"
        }
    }

    private func manualCheckWebCookie() async {
        if let cookie = await NeteaseWebCookieReader.readLoginCookie() {
            await verifyWebCookie(cookie)
        } else {
            message = "还没有检测到网易云登录 Cookie，请先在下方网页完成登录"
        }
    }

    private func submitCookie() async {
        let text = cookieInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        cookieBusy = true
        message = "正在验证账号…"
        let ok = await app.netease.loginWithCookie(text)
        cookieBusy = false
        if ok {
            message = "登录成功：\(app.netease.nickname ?? "网易云账号")"
            try? await Task.sleep(nanoseconds: 500_000_000)
            dismiss()
        } else {
            message = "登录失败：Cookie 无效或已过期（需要包含有效的 MUSIC_U）"
        }
    }

    /// 用 Core Image 生成二维码（零第三方依赖）
    private func generateQR(from string: String) -> UIImage? {
        guard let data = string.data(using: .utf8),
              let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let ciImage = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)) else { return nil }
        let context = CIContext()
        guard let cg = context.createCGImage(ciImage, from: ciImage.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}
