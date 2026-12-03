import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// 光鸭网盘原生登录弹窗（支持 Device Code 扫码登录 + 4 步短信验证码登录）
struct GuangYaPanLoginSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    let onAuthenticated: (GuangYaPanCredential) -> Void

    enum LoginTab: String, CaseIterable {
        case qr = "扫码登录（推荐）"
        case sms = "短信验证码"
    }

    @State private var selectedTab: LoginTab = .qr

    // QR 状态
    @State private var qrSession: GuangYaPanQRSession?
    @State private var qrCGImage: CGImage?
    @State private var qrStatusText = "正在获取登录二维码..."
    @State private var qrErrorText: String?
    @State private var qrPollingTask: Task<Void, Never>?
    @State private var isLoadingQR = false

    // SMS 状态
    @State private var phoneNumber = ""
    @State private var smsCode = ""
    @State private var smsSession: GuangYaPanSMSSession?
    @State private var smsCountdown = 0
    @State private var smsTimerTask: Task<Void, Never>?
    @State private var smsStatusText: String?
    @State private var smsErrorText: String?
    @State private var captchaURL: URL?
    @State private var isSendingSMS = false
    @State private var isVerifyingSMS = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Picker("登录方式", selection: $selectedTab) {
                    ForEach(LoginTab.allCases, id: \.self) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.top, 8)

                if selectedTab == .qr {
                    qrLoginView
                } else {
                    smsLoginView
                }

                Spacer()
            }
            .background(ThemeTokens.canvasBase.ignoresSafeArea())
            .navigationTitle("登录光鸭网盘")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .onAppear {
                if selectedTab == .qr && qrSession == nil {
                    startQRLogin()
                }
            }
            .onChange(of: selectedTab) { _, tab in
                if tab == .qr && qrSession == nil {
                    startQRLogin()
                } else if tab == .sms {
                    qrPollingTask?.cancel()
                }
            }
            .onDisappear {
                qrPollingTask?.cancel()
                smsTimerTask?.cancel()
            }
        }
    }

    // MARK: - 扫码登录视图

    private var qrLoginView: some View {
        ScrollView {
            VStack(spacing: 16) {
                VStack(spacing: 14) {
                    if isLoadingQR {
                        ProgressView()
                            .frame(width: 210, height: 210)
                    } else if let cg = qrCGImage {
                        #if canImport(UIKit)
                        Image(uiImage: UIImage(cgImage: cg))
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 210, height: 210)
                            .padding(12)
                            .background(.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        #endif
                    } else {
                        Image(systemName: "qrcode")
                            .font(.system(size: 72))
                            .foregroundStyle(ThemeTokens.textMuted)
                            .frame(width: 210, height: 210)
                    }

                    Text(qrStatusText)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(qrErrorText == nil ? ThemeTokens.textPrimary : ThemeTokens.statusWarning)
                        .multilineTextAlignment(.center)

                    if let qrErrorText {
                        Text(qrErrorText)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .multilineTextAlignment(.center)
                    }

                    Text("默认使用客户端身份登录（自动续期，支持大文件直链）")
                        .font(.system(size: 12))
                        .foregroundStyle(ThemeTokens.textSecondary)
                        .multilineTextAlignment(.center)
                }
                .padding(20)
                .frame(maxWidth: .infinity)
                .lightSurfaceCard()

                if let qr = qrSession, let authURL = URL(string: qr.verificationURL) {
                    VStack(spacing: 10) {
                        Button {
                            openURL(authURL)
                        } label: {
                            Label("在本机直接打开授权链接", systemImage: "arrow.up.right.square")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(ThemeTokens.accentPrimary, in: Capsule())
                        }

                        HStack(spacing: 10) {
                            Button {
                                #if canImport(UIKit)
                                UIPasteboard.general.string = qr.verificationURL
                                #endif
                                qrStatusText = "已复制授权链接，可粘贴到光鸭 App 或浏览器打开"
                            } label: {
                                Label("复制链接", systemImage: "doc.on.doc")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(ThemeTokens.accentPrimary)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .background(ThemeTokens.accentPrimary.opacity(0.12), in: Capsule())
                            }

                            Button {
                                startQRLogin()
                            } label: {
                                Label("刷新二维码", systemImage: "arrow.clockwise")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(ThemeTokens.textPrimary)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .lightSurfaceCard(cornerRadius: 20)
                            }
                        }
                    }
                } else if !isLoadingQR {
                    Button("重新获取二维码") {
                        startQRLogin()
                    }
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 10)
                    .background(ThemeTokens.accentPrimary, in: Capsule())
                }
            }
            .padding(.horizontal, 16)
        }
    }

    // MARK: - 短信验证码登录视图

    private var smsLoginView: some View {
        Form {
            Section("手机号与验证码") {
                HStack {
                    TextField("请输入 11 位手机号", text: $phoneNumber)
                        .keyboardType(.phonePad)
                    Button {
                        sendSMS()
                    } label: {
                        if isSendingSMS {
                            ProgressView()
                        } else {
                            Text(smsCountdown > 0 ? "\(smsCountdown)s" : "获取验证码")
                                .font(.system(size: 13, weight: .semibold))
                                .monospacedDigit()
                        }
                    }
                    .disabled(isSendingSMS || smsCountdown > 0 || phoneNumber.trimmingCharacters(in: .whitespaces).count < 7)
                }

                TextField("请输入 6 位短信验证码", text: $smsCode)
                    .keyboardType(.numberPad)
            }

            if let captchaURL {
                Section("安全人机验证") {
                    Button {
                        openURL(captchaURL)
                    } label: {
                        Label("点击前往完成人机验证", systemImage: "safari")
                            .foregroundStyle(ThemeTokens.accentPrimary)
                    }
                }
            }

            if let smsStatusText {
                Section {
                    Text(smsStatusText)
                        .font(.footnote)
                        .foregroundStyle(ThemeTokens.statusSuccess)
                }
            }

            if let smsErrorText {
                Section {
                    Text(smsErrorText)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }

            Section {
                Button {
                    verifySMS()
                } label: {
                    HStack {
                        Spacer()
                        if isVerifyingSMS {
                            ProgressView().tint(.white)
                        } else {
                            Text("验证并登录")
                                .font(.system(size: 15, weight: .semibold))
                        }
                        Spacer()
                    }
                }
                .disabled(isVerifyingSMS || smsSession == nil || smsCode.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .scrollContentBackground(.hidden)
    }

    // MARK: - Actions

    private func startQRLogin() {
        qrPollingTask?.cancel()
        isLoadingQR = true
        qrErrorText = nil
        qrStatusText = "正在向光鸭服务器申请登录二维码..."

        Task {
            do {
                let session = try await GuangYaPanAuthService.shared.startQRSession(clientMode: true)
                let cg = GuangYaPanAuthService.renderQRCodeImage(from: session.verificationURL)
                await MainActor.run {
                    qrSession = session
                    qrCGImage = cg
                    qrStatusText = "请使用光鸭网盘 App 扫码，或点击下方在本机打开"
                    isLoadingQR = false
                }
                beginPolling(session: session)
            } catch {
                await MainActor.run {
                    qrErrorText = error.localizedDescription
                    qrStatusText = "获取二维码失败"
                    isLoadingQR = false
                }
            }
        }
    }

    private func beginPolling(session: GuangYaPanQRSession) {
        qrPollingTask?.cancel()
        qrPollingTask = Task {
            let maxAttempts = 90 // ~180s
            for _ in 0..<maxAttempts {
                try? await Task.sleep(for: .seconds(session.pollInterval))
                guard !Task.isCancelled else { return }

                do {
                    let state = try await GuangYaPanAuthService.shared.pollQRToken(session: session)
                    switch state {
                    case .pending:
                        continue
                    case .confirmed(let cred):
                        await MainActor.run {
                            qrStatusText = "登录成功！"
                            onAuthenticated(cred)
                            dismiss()
                        }
                        return
                    case .expired:
                        await MainActor.run {
                            qrStatusText = "二维码已过期，请点击刷新"
                            qrErrorText = "超时未扫码"
                        }
                        return
                    case .failed(let msg):
                        await MainActor.run {
                            qrStatusText = "登录失败"
                            qrErrorText = msg
                        }
                        return
                    }
                } catch {
                    await MainActor.run {
                        qrErrorText = error.localizedDescription
                    }
                }
            }
            await MainActor.run {
                qrStatusText = "二维码已过期，请点击刷新"
            }
        }
    }

    private func sendSMS() {
        isSendingSMS = true
        smsErrorText = nil
        smsStatusText = nil
        captchaURL = nil

        Task {
            do {
                let session = try await GuangYaPanAuthService.shared.sendSMSCode(phoneNumber: phoneNumber)
                await MainActor.run {
                    smsSession = session
                    smsStatusText = "验证码已发送至 \(session.phoneNumber)，请查收短信"
                    isSendingSMS = false
                    startSMSCountdown()
                }
            } catch let authErr as GuangYaPanAuthError {
                await MainActor.run {
                    if case .captchaRequired(let urlStr) = authErr, let url = URL(string: urlStr) {
                        captchaURL = url
                        smsErrorText = "服务端要求先完成人机验证，请点击上方链接验证后再重新获取。"
                    } else {
                        smsErrorText = authErr.localizedDescription
                    }
                    isSendingSMS = false
                }
            } catch {
                await MainActor.run {
                    smsErrorText = error.localizedDescription
                    isSendingSMS = false
                }
            }
        }
    }

    private func verifySMS() {
        guard let session = smsSession else { return }
        isVerifyingSMS = true
        smsErrorText = nil

        Task {
            do {
                let cred = try await GuangYaPanAuthService.shared.verifySMSCode(session: session, code: smsCode)
                await MainActor.run {
                    isVerifyingSMS = false
                    onAuthenticated(cred)
                    dismiss()
                }
            } catch {
                await MainActor.run {
                    smsErrorText = error.localizedDescription
                    isVerifyingSMS = false
                }
            }
        }
    }

    private func startSMSCountdown() {
        smsTimerTask?.cancel()
        smsCountdown = 60
        smsTimerTask = Task {
            while smsCountdown > 0 && !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                await MainActor.run {
                    if smsCountdown > 0 { smsCountdown -= 1 }
                }
            }
        }
    }
}
