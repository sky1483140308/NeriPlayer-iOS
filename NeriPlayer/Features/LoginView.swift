import SwiftUI
import CoreImage

struct LoginView: View {
    @EnvironmentObject var app: AppCoordinator
    @Environment(\.dismiss) var dismiss
    @State private var tab = 0
    @State private var phone = ""
    @State private var captcha = ""
    @State private var captchaSent = false
    @State private var countdown = 0
    @State private var busy = false
    @State private var message = ""

    // 二维码
    @State private var qrKey = ""
    @State private var qrImage: UIImage?
    @State private var qrStatus = "准备中…"
    @State private var qrTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("登录方式", selection: $tab) {
                    Text("手机号").tag(0)
                    Text("二维码").tag(1)
                }
                .pickerStyle(.segmented)
                .padding()

                if tab == 0 {
                    phoneLogin
                } else {
                    qrLogin
                }

                Spacer()

                if !message.isEmpty {
                    Text(message).font(.caption).foregroundStyle(.secondary).padding()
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
            .task { if tab == 1 { await prepareQR() } }
            .onChange(of: tab) { newTab in
                if newTab == 1 { Task { await prepareQR() } }
                else { qrTask?.cancel() }
            }
        }
    }

    // MARK: - 手机号登录
    private var phoneLogin: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("手机号").font(.caption).foregroundStyle(.secondary)
                TextField("请输入手机号", text: $phone)
                    .keyboardType(.phonePad)
                    .textFieldStyle(.roundedBorder)
                    .autocapitalization(.none)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("验证码").font(.caption).foregroundStyle(.secondary)
                HStack {
                    TextField("验证码", text: $captcha)
                        .keyboardType(.numberPad)
                        .textFieldStyle(.roundedBorder)
                    Button {
                        Task { await sendCaptcha() }
                    } label: {
                        if countdown > 0 {
                            Text("\(countdown)s").font(.caption)
                        } else {
                            Text("获取验证码").font(.caption)
                        }
                    }
                    .disabled(phone.count < 11 || countdown > 0 || busy)
                }
            }
            Button {
                Task { await doPhoneLogin() }
            } label: {
                if busy { ProgressView() } else { Text("登录").frame(maxWidth: .infinity) }
            }
            .buttonStyle(.borderedProminent)
            .disabled(phone.count < 11 || captcha.isEmpty || busy)

            Text("验证码会发送到你的手机号。登录后可搜索、播放、查看歌单。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding()
    }

    // MARK: - 二维码登录
    private var qrLogin: some View {
        VStack(spacing: 16) {
            Text("用手机网易云 App 扫码登录").font(.headline)
            if let img = qrImage {
                Image(uiImage: img)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 220, height: 220)
                    .padding()
                    .background(.white)
                    .cornerRadius(12)
            } else {
                ZStack {
                    Color.gray.opacity(0.15)
                    ProgressView()
                }
                .frame(width: 220, height: 220).cornerRadius(12)
            }
            Text(qrStatus).font(.subheadline).foregroundStyle(.secondary)
            Button("刷新二维码") { Task { await prepareQR() } }
                .buttonStyle(.bordered)
        }
        .padding()
    }

    // MARK: - Actions
    private func sendCaptcha() async {
        busy = true
        defer { busy = false }
        do {
            try await app.netease.sendCaptcha(phone: phone)
            message = "验证码已发送"
            captchaSent = true
            countdown = 60
            startCountdown()
        } catch {
            message = "发送失败：\(error.localizedDescription)"
        }
    }

    private func startCountdown() {
        Task {
            while countdown > 0 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { break }
                countdown -= 1
            }
        }
    }

    private func doPhoneLogin() async {
        busy = true
        defer { busy = false }
        do {
            try await app.netease.loginByCaptcha(phone: phone, captcha: captcha)
            message = "登录成功"
            try? await Task.sleep(nanoseconds: 600_000_000)
            dismiss()
        } catch {
            message = "登录失败：\(error.localizedDescription)"
        }
    }

    private func prepareQR() async {
        qrTask?.cancel()
        qrStatus = "获取二维码…"
        do {
            let key = try await app.netease.requestQRCodeKey()
            qrKey = key
            qrImage = generateQR(from: "https://music.163.com/login?codekey=\(key)")
            qrStatus = "请用网易云 App 扫码"
            startQRPolling(key: key)
        } catch {
            qrStatus = "获取失败：\(error.localizedDescription)"
        }
    }

    private func startQRPolling(key: String) {
        qrTask = Task {
            for _ in 0..<120 { // 最多 2 分钟
                if Task.isCancelled { return }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if Task.isCancelled { return }
                do {
                    let result = try await app.netease.checkQRCode(key: key)
                    switch result {
                    case .waiting:
                        qrStatus = "等待扫码 / 确认…"
                    case .success(let cookie, _, _):
                        qrStatus = "登录成功"
                        app.netease.completeQRLogin(cookie: cookie)
                        try? await Task.sleep(nanoseconds: 600_000_000)
                        dismiss()
                        return
                    case .expired:
                        qrStatus = "二维码已过期，请刷新"
                        return
                    case .failed(let msg):
                        qrStatus = "错误：\(msg)"
                        return
                    }
                } catch {
                    qrStatus = "轮询失败：\(error.localizedDescription)"
                }
            }
        }
    }

    /// 用 Core Image 生成二维码（零第三方依赖）
    private func generateQR(from string: String) -> UIImage? {
        guard let data = string.data(using: .utf8),
              let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let ciImage = filter.outputImage else { return nil }
        let scaled = ciImage.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        return UIImage(ciImage: scaled)
    }
}
