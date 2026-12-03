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
    @State private var isSubmitting = false
    @State private var errorMessage: String?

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
                             : "粘贴 AniList Personal Access Token 后点击验证登录。")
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
                        Text("回调地址请配置为：\(TrackingAuthService.redirectURI)")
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
                    Button(isSubmitting ? "验证中..." : (mode == .personalToken ? "验证登录" : "打开授权页")) {
                        submit()
                    }
                    .disabled(isSubmitting || !canSubmit)
                }
            }
        }
    }

    private var canSubmit: Bool {
        if mode == .personalToken {
            return !accessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let hasID = !clientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if provider == .bangumi {
            return hasID && !clientSecret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return hasID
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
