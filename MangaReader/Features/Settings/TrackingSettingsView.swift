import SwiftUI

/// 第三方进度追踪账号授权与离线队列管理页（Bangumi / AniList，SPEC v1.2 §3.1）
struct TrackingSettingsView: View {
    @State private var bangumiCred: TrackingCredential? = TrackingAuthService.shared.loadCredential(for: .bangumi)
    @State private var anilistCred: TrackingCredential? = TrackingAuthService.shared.loadCredential(for: .anilist)
    @State private var pendingCount: Int = TrackingSyncService.shared.retryQueue.loadAll().count

    @State private var activeAuthProvider: TrackingProvider?
    @State private var isFlushingQueue = false
    @State private var statusBanner: String?

    var body: some View {
        Form {
            Section {
                providerRow(provider: .bangumi, credential: bangumiCred)
                providerRow(provider: .anilist, credential: anilistCred)
            } header: {
                Text("已授权账号（令牌加密存于 Keychain）")
            } footer: {
                Text("支持个人 Access Token（免配置）或标准 OAuth 2.0 网页授权。无痕模式与隐私书架严禁上报任何进度。")
            }

            Section("离线待同步队列") {
                LabeledContent("待重试条目", value: "\(pendingCount) 项")
                Button {
                    flushQueue()
                } label: {
                    HStack {
                        Label("立即重试待同步进度", systemImage: "arrow.triangle.2.circlepath")
                        Spacer()
                        if isFlushingQueue {
                            ProgressView().scaleEffect(0.8)
                        }
                    }
                }
                .disabled(isFlushingQueue || pendingCount == 0)

                if let statusBanner {
                    Text(statusBanner)
                        .font(.footnote)
                        .foregroundStyle(ThemeTokens.textSecondary)
                }
            }
        }
        .navigationTitle("第三方进度追踪")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            reloadState()
        }
        // 无进行中授权时（例如用户在 Safari 完成 AniList 授权）系统回调直接完成登录，这里刷新账号状态
        .onReceive(NotificationCenter.default.publisher(for: TrackingAuthService.didSaveCredentialFromIncomingCallback)) { _ in
            reloadState()
            statusBanner = "AniList 授权成功。"
        }
        .sheet(item: $activeAuthProvider) { provider in
            TrackingLoginSheet(provider: provider) { _ in
                reloadState()
                statusBanner = "\(provider.displayName) 授权成功。"
            }
        }
    }

    private func providerRow(provider: TrackingProvider, credential: TrackingCredential?) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(provider.displayName)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(ThemeTokens.textPrimary)
                if let cred = credential {
                    Text("已登录：\(cred.displayAccountName)")
                        .font(.caption)
                        .foregroundStyle(ThemeTokens.statusSuccess)
                } else {
                    Text("未授权")
                        .font(.caption)
                        .foregroundStyle(ThemeTokens.textSecondary)
                }
            }
            Spacer()
            if credential != nil {
                Button("退出", role: .destructive) {
                    TrackingAuthService.shared.logout(provider: provider)
                    reloadState()
                    statusBanner = "已退出 \(provider.displayName) 并清除 Keychain 令牌。"
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            } else {
                Button("登录授权") {
                    activeAuthProvider = provider
                }
                .buttonStyle(.borderedProminent)
                .tint(ThemeTokens.accentPrimary)
                .controlSize(.small)
            }
        }
        .padding(.vertical, 2)
    }

    private func reloadState() {
        bangumiCred = TrackingAuthService.shared.loadCredential(for: .bangumi)
        anilistCred = TrackingAuthService.shared.loadCredential(for: .anilist)
        pendingCount = TrackingSyncService.shared.retryQueue.loadAll().count
    }

    private func flushQueue() {
        isFlushingQueue = true
        statusBanner = nil
        Task {
            let count = await TrackingSyncService.shared.flushPendingQueue()
            await MainActor.run {
                reloadState()
                isFlushingQueue = false
                statusBanner = count > 0 ? "已成功同步 \(count) 条待重试进度。" : "暂无可同步的条目（请检查网络或授权状态）。"
            }
        }
    }
}

/// 单个平台的双模式登录弹窗（个人 Token / ASWebAuthenticationSession OAuth 2.0）
struct TrackingLoginSheet: View {
    @Environment(\.dismiss) private var dismiss
    let provider: TrackingProvider
    let onAuthorized: (TrackingCredential) -> Void

    private enum LoginMode: String, CaseIterable {
        case personalToken = "个人 Token"
        case oauth = "OAuth 2.0"
    }

    @State private var mode: LoginMode = .personalToken
    @State private var accessToken = ""
    @State private var clientID = ""
    @State private var clientSecret = ""
    @State private var manualToken = ""
    @State private var isSubmitting = false
    @State private var errorMessage: String?
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("授权方式", selection: $mode) {
                        ForEach(LoginMode.allCases, id: \.self) { m in
                            Text(m.rawValue).tag(m)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                if mode == .personalToken {
                    Section {
                        SecureField("粘贴 \(provider.displayName) Access Token", text: $accessToken)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    } header: {
                        Text("个人访问令牌")
                    } footer: {
                        Text(provider == .bangumi
                             ? "在网页端访问 next.bgm.tv/demo/access-token 生成个人令牌并粘贴即可。"
                             : "粘贴 access_token 即可，也可直接粘贴完整回调链接，会自动提取令牌。")
                    }
                } else {
                    Section {
                        TextField("Client ID", text: $clientID)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        if provider == .bangumi {
                            SecureField("Client Secret", text: $clientSecret)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                    } header: {
                        Text("OAuth 2.0 应用配置")
                    } footer: {
                        if provider == .anilist {
                            VStack(alignment: .leading, spacing: 6) {
                                Link("在 AniList 开发者设置创建应用 →", destination: TrackingAuthService.anilistAppSettingsURL)
                                Text("创建应用后把 Redirect URL 填为：\(TrackingAuthService.redirectURI)（无需 Client Secret）。授权通过后会自动返回本应用。")
                                Button("改用 Safari 打开授权页") { startSystemBrowserAuth() }
                                    .disabled(isSubmitting || !hasClientID)
                            }
                        } else {
                            Text("回调地址请配置为：\(TrackingAuthService.redirectURI)")
                        }
                    }
                    if provider == .anilist {
                        Section {
                            SecureField("粘贴 access_token 或完整回调链接", text: $manualToken)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        } header: {
                            Text("已拿到 access_token？直接粘贴")
                        } footer: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("若授权页没有自动返回，可改用 AniList 的 Auth Pin 方式：在应用设置里把 Redirect URL 改为")
                                Text(TrackingAuthService.anilistAuthPinRedirectURI)
                                    .font(.system(.caption, design: .monospaced))
                                Text("授权完成后页面会直接显示 access_token，复制到这里即可。")
                            }
                        }
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("登录 \(provider.displayName)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(submitTitle) {
                        submit()
                    }
                    .disabled(isSubmitting || !canSubmit)
                }
            }
        }
        .onAppear {
            // Client ID 非机密，自动回填上次使用过的值
            if clientID.isEmpty, let saved = TrackingAuthService.shared.loadLastUsedClientID(for: provider) {
                clientID = saved
            }
        }
    }

    private var hasClientID: Bool {
        !clientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var usesManualToken: Bool {
        if mode == .personalToken { return false }
        return provider == .anilist && TrackingAuthService.extractAccessToken(fromPastedInput: manualToken) != nil
    }

    private var submitTitle: String {
        if isSubmitting { return "验证中..." }
        if mode == .personalToken { return "验证登录" }
        return usesManualToken ? "验证并保存令牌" : "打开授权页"
    }

    private var canSubmit: Bool {
        if mode == .personalToken {
            return TrackingAuthService.extractAccessToken(fromPastedInput: accessToken) != nil
        }
        if provider == .anilist, usesManualToken {
            return true
        }
        let hasID = hasClientID
        if provider == .bangumi {
            return hasID && !clientSecret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return hasID
    }

    /// 在 Safari 中授权：回调经 URL Scheme 唤起 App，由 TrackingAuthService.handleIncomingCallback 交回此处等待的续体
    private func startSystemBrowserAuth() {
        guard TrackingAuthService.buildOAuthAuthorizeURL(provider: provider, clientID: clientID) != nil else { return }
        isSubmitting = true
        errorMessage = nil
        Task {
            do {
                let cred = try await TrackingAuthService.shared.authorizeWithSystemBrowser(
                    provider: provider,
                    clientID: clientID
                ) { url in openURL(url) }
                await MainActor.run {
                    isSubmitting = false
                    onAuthorized(cred)
                    dismiss()
                }
            } catch {
                await MainActor.run {
                    isSubmitting = false
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func submit() {
        isSubmitting = true
        errorMessage = nil
        Task {
            do {
                let cred: TrackingCredential
                if mode == .personalToken {
                    cred = try await TrackingAuthService.shared.verifyAndSaveToken(
                        provider: provider,
                        accessToken: accessToken
                    )
                } else if usesManualToken {
                    let token = TrackingAuthService.extractAccessToken(fromPastedInput: manualToken) ?? ""
                    cred = try await TrackingAuthService.shared.verifyAndSaveToken(
                        provider: provider,
                        accessToken: token,
                        clientID: hasClientID ? clientID : nil
                    )
                } else {
                    #if canImport(UIKit)
                    cred = try await TrackingAuthService.shared.authorizeWithWebSession(
                        provider: provider,
                        clientID: clientID,
                        clientSecret: clientSecret.isEmpty ? nil : clientSecret
                    )
                    #else
                    throw TrackingAuthError.invalidResponse("当前平台不支持网页 OAuth")
                    #endif
                }
                await MainActor.run {
                    isSubmitting = false
                    onAuthorized(cred)
                    dismiss()
                }
            } catch {
                await MainActor.run {
                    isSubmitting = false
                    errorMessage = error.localizedDescription
                }
            }
        }
    }
}
