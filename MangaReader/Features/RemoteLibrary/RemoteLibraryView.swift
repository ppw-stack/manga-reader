import SwiftUI
import SwiftData
#if canImport(UIKit)
import UIKit
#endif

/// 02 远程书库（自托管局域网 / 云盘直连 / 快捷传书 + 真实测速与添加源表单）
struct RemoteLibraryView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Query(sort: \RemoteSource.name) private var sources: [RemoteSource]

    let onOpenVolume: (ComicVolume) -> Void
    var popToRootTrigger: Int = 0

    @State private var wifiTransferEnabled = false
    @State private var wifiServer = WiFiTransferServer()
    @State private var activeTransferURL = ""
    @State private var lastUploadedFile: String?
    @State private var copiedAddress = false
    @State private var showAddSourceSheet = false
    @State private var isRefreshing = false
    @State private var scanner = RemoteLibraryScanner.shared
    @State private var sourcePendingDelete: RemoteSource?
    @State private var sourceForFolderManagement: RemoteSource?

    private var selfHostedSources: [RemoteSource] { sources.filter { $0.isSelfHosted } }
    private var cloudDriveSources: [RemoteSource] { sources.filter { $0.isCloudDrive } }
    private var onlineCount: Int { sources.filter { $0.isOnline }.count }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Color.clear.frame(height: 0).id("remote_top")

                    HStack(spacing: 8) {
                    PillBadge(
                        text: "\(onlineCount) 个在线",
                        foreground: ThemeTokens.accentPrimary,
                        background: ThemeTokens.accentPrimary.opacity(0.12),
                        icon: "circle.fill"
                    )
                    Spacer()
                }

                // 分组 1：自托管与局域网
                if !selfHostedSources.isEmpty {
                    sectionHeader("自托管与局域网")
                    VStack(spacing: 10) {
                        ForEach(selfHostedSources) { source in
                            NavigationLink {
                                RemoteDirectoryBrowserView(source: source, onOpenVolume: onOpenVolume)
                            } label: {
                                selfHostedRow(source)
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                sourceContextMenu(source)
                            }
                        }
                    }
                } else {
                    emptyRemoteCard
                }

                // 分组 2：云盘直连（精简卡片，不内嵌缓存进度条，SPEC §5.2）
                if !cloudDriveSources.isEmpty {
                    sectionHeader("云盘直连")
                    VStack(spacing: 10) {
                        ForEach(cloudDriveSources) { source in
                            NavigationLink {
                                RemoteDirectoryBrowserView(source: source, onOpenVolume: onOpenVolume)
                            } label: {
                                cloudDriveRow(source)
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                sourceContextMenu(source)
                            }
                        }
                    }
                }

                // 分组 3：快捷传书
                sectionHeader("快捷传书")
                quickTransferSection
            }
            .padding(.horizontal, ThemeTokens.screenHorizontalPadding)
            .padding(.bottom, 28)
            }
            .onChange(of: popToRootTrigger) { _, _ in
                withAnimation(reduceMotion ? .none : .snappy(duration: 0.3)) {
                    proxy.scrollTo("remote_top", anchor: .top)
                }
            }
        }
        .background(ThemeTokens.canvasBase.ignoresSafeArea())
        .sensoryFeedback(.impact(flexibility: .soft), trigger: copiedAddress)
        .navigationTitle("远程书库")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    refreshAllSources()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .rotationEffect(.degrees(isRefreshing ? 360 : 0))
                        .animation(isRefreshing ? .linear(duration: 0.7).repeatForever(autoreverses: false) : .default, value: isRefreshing)
                        .foregroundStyle(ThemeTokens.textPrimary)
                }
                .disabled(isRefreshing)

                Button {
                    showAddSourceSheet = true
                } label: {
                    Label("添加源", systemImage: "plus")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(ThemeTokens.accentPrimary, in: Capsule())
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
        }
        .sheet(isPresented: $showAddSourceSheet) {
            AddRemoteSourceSheet()
        }
        .sheet(item: $sourceForFolderManagement) { source in
            ManageLibraryFoldersSheet(source: source)
        }
        .alert("删除远程源", isPresented: Binding(
            get: { sourcePendingDelete != nil },
            set: { if !$0 { sourcePendingDelete = nil } }
        )) {
            Button("同时移除该源扫描入书架的作品", role: .destructive) {
                if let src = sourcePendingDelete {
                    deleteRemoteSource(src, removeScannedSeries: true)
                }
                sourcePendingDelete = nil
            }
            Button("仅删除远程源（保留书架记录）") {
                if let src = sourcePendingDelete {
                    deleteRemoteSource(src, removeScannedSeries: false)
                }
                sourcePendingDelete = nil
            }
            Button("取消", role: .cancel) { sourcePendingDelete = nil }
        } message: {
            Text("是否同时从书架移除由「\(sourcePendingDelete?.name ?? "")」扫描入库的远端作品？")
        }
    }

    private func deleteRemoteSource(_ source: RemoteSource, removeScannedSeries: Bool) {
        let targetID = source.id
        if removeScannedSeries {
            let desc = FetchDescriptor<ComicSeries>(predicate: #Predicate { $0.remoteSourceID == targetID })
            if let linked = try? modelContext.fetch(desc) {
                for s in linked {
                    ComicImporter.deleteSeries(s, from: modelContext)
                }
            }
        }
        KeychainService.shared.deleteSecret(forAccount: targetID.uuidString)
        modelContext.delete(source)
        try? modelContext.save()
    }

    private var emptyRemoteCard: some View {
        VStack(spacing: 12) {
            Image(systemName: "server.rack")
                .font(.system(size: 32))
                .foregroundStyle(ThemeTokens.accentPrimary)
            Text("尚未添加 NAS / 远程书库")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(ThemeTokens.textPrimary)
            Text("添加 SMB、WebDAV、OPDS 或 Kavita 书库后，进入目录点击「扫描入书架」即可将漫画同步到书架。")
                .font(.system(size: 13))
                .foregroundStyle(ThemeTokens.textSecondary)
                .multilineTextAlignment(.center)
            Button {
                showAddSourceSheet = true
            } label: {
                Label("添加远程源", systemImage: "plus")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 9)
                    .background(ThemeTokens.accentPrimary, in: Capsule())
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity)
        .lightSurfaceCard()
    }

    private func refreshAllSources() {
        isRefreshing = true
        let snapshot = sources
        Task {
            for source in snapshot {
                let password = KeychainService.shared.loadSecret(forAccount: source.id.uuidString)
                let result = await RemoteConnectivityTester.test(
                    protocolType: source.protocolType,
                    hostURLString: source.hostURL,
                    username: source.username,
                    password: password,
                    timeout: 4.0
                )
                await MainActor.run {
                    source.isOnline = result.isOnline
                    source.latencyMs = result.latencyMs
                    source.lastSyncedAt = Date()
                }
            }
            await MainActor.run {
                try? modelContext.save()
                isRefreshing = false
            }
        }
    }

    @ViewBuilder
    private func sourceContextMenu(_ source: RemoteSource) -> some View {
        if !source.libraryFolders.isEmpty {
            Button {
                sourceForFolderManagement = source
            } label: {
                Label("管理已绑定书库目录 (\(source.libraryFolders.count))", systemImage: "folder.badge.gearshape")
            }

            Button {
                Task {
                    for folder in source.libraryFolders {
                        _ = await scanner.scanFolder(source: source, folderURL: folder, context: modelContext)
                    }
                }
            } label: {
                Label("立即扫描所有已绑定目录", systemImage: "arrow.triangle.2.circlepath")
            }
        }

        Button {
            Task {
                let password = KeychainService.shared.loadSecret(forAccount: source.id.uuidString)
                let result = await RemoteConnectivityTester.test(
                    protocolType: source.protocolType,
                    hostURLString: source.hostURL,
                    username: source.username,
                    password: password
                )
                await MainActor.run {
                    source.isOnline = result.isOnline
                    source.latencyMs = result.latencyMs
                    try? modelContext.save()
                }
            }
        } label: {
            Label("测试连通性", systemImage: "antenna.radiowaves.left.and.right")
        }

        Button(role: .destructive) {
            sourcePendingDelete = source
        } label: {
            Label("删除远程源", systemImage: "trash")
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(ThemeTokens.textMuted)
            .padding(.top, 2)
    }

    private func selfHostedRow(_ source: RemoteSource) -> some View {
        HStack(spacing: 12) {
            Image(systemName: source.protocolType.symbolName)
                .font(.system(size: 20))
                .foregroundStyle(ThemeTokens.accentPrimary)
                .frame(width: 42, height: 42)
                .background(ThemeTokens.accentPrimary.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(source.isOnline ? ThemeTokens.statusSuccess : ThemeTokens.statusWarning)
                        .frame(width: 8, height: 8)
                    Text(source.name)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(ThemeTokens.textPrimary)
                        .lineLimit(1)
                    if let ms = source.latencyMs {
                        Text("\(ms)ms")
                            .font(.system(size: 11, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(ThemeTokens.statusSuccess)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }

                Text(source.hostURL)
                    .font(.system(size: 12))
                    .foregroundStyle(ThemeTokens.textSecondary)
                    .lineLimit(1)

                if !source.capabilities.isEmpty || !source.libraryFolders.isEmpty {
                    HStack(spacing: 6) {
                        if !source.libraryFolders.isEmpty {
                            Button {
                                sourceForFolderManagement = source
                            } label: {
                                PillBadge(
                                    text: "管理 \(source.libraryFolders.count) 个书库目录",
                                    foreground: ThemeTokens.statusSuccess,
                                    background: ThemeTokens.statusSuccess.opacity(0.14),
                                    icon: "folder.badge.gearshape"
                                )
                            }
                            .buttonStyle(.plain)
                        }
                        ForEach(source.capabilities, id: \.self) { cap in
                            PillBadge(text: cap)
                        }
                    }
                }
            }

            Spacer(minLength: 4)
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(ThemeTokens.textMuted)
        }
        .padding(14)
        .lightSurfaceCard()
    }

    private func cloudDriveRow(_ source: RemoteSource) -> some View {
        HStack(spacing: 12) {
            Image(systemName: source.protocolType.symbolName)
                .font(.system(size: 20))
                .foregroundStyle(ThemeTokens.accentPrimary)
                .frame(width: 40, height: 40)
                .background(ThemeTokens.canvasBase, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                Text(source.name)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(ThemeTokens.textPrimary)
                Text(source.rootFolderPath ?? source.hostURL)
                    .font(.system(size: 12))
                    .foregroundStyle(ThemeTokens.textSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if !source.libraryFolders.isEmpty {
                PillBadge(
                    text: "\(source.libraryFolders.count) 目录",
                    foreground: ThemeTokens.statusSuccess,
                    background: ThemeTokens.statusSuccess.opacity(0.14)
                )
            } else if let firstCap = source.capabilities.first {
                PillBadge(text: firstCap)
            }

            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(ThemeTokens.textMuted)
        }
        .padding(14)
        .lightSurfaceCard()
    }

    private var quickTransferSection: some View {
        VStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 10) {
                Toggle(isOn: $wifiTransferEnabled) {
                    HStack(spacing: 12) {
                        Image(systemName: "wifi")
                            .font(.system(size: 18))
                            .foregroundStyle(ThemeTokens.accentPrimary)
                            .frame(width: 36, height: 36)
                            .background(ThemeTokens.accentPrimary.opacity(0.1), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Wi-Fi 网页端传书")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(ThemeTokens.textPrimary)
                            Text("局域网浏览器拖拽上传 CBZ / CBR / PDF")
                                .font(.system(size: 12))
                                .foregroundStyle(ThemeTokens.textSecondary)
                        }
                    }
                }
                .tint(ThemeTokens.accentPrimary)
                .onChange(of: wifiTransferEnabled) { _, enabled in
                    if enabled {
                        wifiServer.onFileUploaded = { url in
                            Task { @MainActor in
                                lastUploadedFile = url.lastPathComponent
                                _ = try? ComicImporter.importLocalArchive(from: url, into: modelContext)
                            }
                        }
                        try? wifiServer.start(port: 8888) { _ in
                            Task { @MainActor in
                                activeTransferURL = wifiServer.serverURLString
                            }
                        }
                        activeTransferURL = wifiServer.serverURLString
                    } else {
                        wifiServer.stop()
                        activeTransferURL = ""
                    }
                }
                .onDisappear {
                    if wifiTransferEnabled {
                        wifiServer.stop()
                        wifiTransferEnabled = false
                    }
                }

                if wifiTransferEnabled {
                    let displayURL = activeTransferURL.isEmpty ? wifiServer.serverURLString : activeTransferURL
                    HStack {
                        Text(displayURL)
                            .font(.system(size: 13, weight: .semibold, design: .monospaced))
                            .foregroundStyle(ThemeTokens.accentPrimary)
                            .lineLimit(1)
                        Spacer()
                        Button(copiedAddress ? "已复制" : "复制地址") {
                            #if canImport(UIKit)
                            UIPasteboard.general.string = displayURL
                            #endif
                            copiedAddress = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                                copiedAddress = false
                            }
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(ThemeTokens.accentPrimary, in: Capsule())
                        .fixedSize(horizontal: true, vertical: false)
                    }
                    .padding(10)
                    .background(ThemeTokens.canvasBase, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                    if let uploaded = lastUploadedFile {
                        Label("已自动导入：\(uploaded)", systemImage: "checkmark.circle.fill")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(ThemeTokens.statusSuccess)
                    }
                }
            }
            .padding(14)
            .lightSurfaceCard()
        }
    }
}

/// 添加远程源表单（真实连通性测速 + 凭证写入 Keychain，SPEC §2.1 & Sprint 2）
struct AddRemoteSourceSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    @State private var name = ""
    @State private var protocolType: SourceProtocol = .smb
    @State private var hostURL = ""
    @State private var username = ""
    @State private var password = ""
    @State private var rootPath = "/"
    @State private var isTesting = false
    @State private var testResult: ConnectivityResult?
    @State private var showGuangYaLoginSheet = false
    @State private var guangYaCredential: GuangYaPanCredential?
    @State private var kavitaAuthMode: KavitaAuthMode = .apiKey
    @State private var kavitaAPIKey = ""
    @State private var kavitaCredential: KavitaCredential?
    @State private var isSaving = false

    private enum KavitaAuthMode: String, CaseIterable {
        case apiKey = "API Key（推荐）"
        case password = "账号密码"
    }

    private var canSave: Bool {
        if protocolType == .guangyapan {
            return guangYaCredential != nil
        }
        if protocolType == .kavita {
            let hasHost = !hostURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            switch kavitaAuthMode {
            case .apiKey:
                return hasHost && !kavitaAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            case .password:
                return hasHost && !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !password.isEmpty
            }
        }
        return !hostURL.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("协议与名称") {
                    Picker("协议类型", selection: $protocolType) {
                        Text("SMB").tag(SourceProtocol.smb)
                        Text("WebDAV").tag(SourceProtocol.webdav)
                        Text("OPDS").tag(SourceProtocol.opds)
                        Text("Kavita").tag(SourceProtocol.kavita)
                        Text("光鸭网盘").tag(SourceProtocol.guangyapan)
                    }
                    TextField("显示名称（如 家庭 NAS / 光鸭网盘）", text: $name)
                }

                if protocolType == .guangyapan {
                    Section("光鸭网盘授权") {
                        Button {
                            showGuangYaLoginSheet = true
                        } label: {
                            HStack {
                                Label(
                                    guangYaCredential == nil ? "扫码或短信验证码登录" : "已获取光鸭登录凭证（点击重新登录）",
                                    systemImage: guangYaCredential == nil ? "qrcode.viewfinder" : "checkmark.shield.fill"
                                )
                                .foregroundStyle(guangYaCredential == nil ? ThemeTokens.accentPrimary : ThemeTokens.statusSuccess)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(ThemeTokens.textMuted)
                            }
                        }

                        if let cred = guangYaCredential {
                            LabeledContent("身份模式", value: cred.isClientMode ? "客户端身份（支持大文件直链）" : "Web 身份")
                            LabeledContent("自动续期", value: cred.refreshToken.isEmpty ? "无 Refresh Token" : "已启用")
                        }
                    }
                } else if protocolType == .kavita {
                    Section("Kavita 服务器地址") {
                        TextField("http://192.168.1.10:5000（支持纯 IP:端口）", text: $hostURL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }

                    Section("认证方式（凭证加密存入 Keychain）") {
                        Picker("登录方式", selection: $kavitaAuthMode) {
                            ForEach(KavitaAuthMode.allCases, id: \.self) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)

                        if kavitaAuthMode == .apiKey {
                            SecureField("Kavita API Key", text: $kavitaAPIKey)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            Text("在 Kavita 网页端「设置 → 3rd Party Clients」中复制 API Key。")
                                .font(.caption)
                                .foregroundStyle(ThemeTokens.textSecondary)
                        } else {
                            TextField("Kavita 用户名", text: $username)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            SecureField("Kavita 密码", text: $password)
                        }
                    }
                } else {
                    Section("服务器地址") {
                        TextField(protocolType == .smb ? "smb://192.168.1.10" : "https://nas.local:5006/Comics", text: $hostURL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        TextField("默认根目录", text: $rootPath)
                            .textInputAutocapitalization(.never)
                    }

                    Section("认证信息（安全存入 Keychain）") {
                        TextField("用户名（可选）", text: $username)
                            .textInputAutocapitalization(.never)
                        SecureField("密码 / API Key", text: $password)
                    }
                }

                Section {
                    Button {
                        runConnectivityTest()
                    } label: {
                        HStack {
                            Text("测试真实连通性")
                            Spacer()
                            if isTesting { ProgressView() }
                        }
                    }
                    .disabled(isTesting || !canSave)

                    if let testResult {
                        Text(testResult.statusDescription)
                            .font(.footnote)
                            .foregroundStyle(testResult.isOnline ? ThemeTokens.statusSuccess : ThemeTokens.statusWarning)
                    }
                }
            }
            .navigationTitle("添加远程源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "保存中..." : "保存") {
                        saveRemoteSource()
                    }
                    .disabled(!canSave || isSaving)
                }
            }
            .sheet(isPresented: $showGuangYaLoginSheet) {
                GuangYaPanLoginSheet { cred in
                    guangYaCredential = cred
                    if name.isEmpty { name = "光鸭网盘" }
                    runConnectivityTest()
                }
            }
        }
    }

    private func saveRemoteSource() {
        if protocolType == .kavita {
            isSaving = true
            let mode = kavitaAuthMode
            let server = hostURL
            let apiKey = kavitaAPIKey
            let user = username
            let pass = password
            let existingCred = kavitaCredential

            Task {
                do {
                    let cred: KavitaCredential
                    if let existingCred, existingCred.serverURL == KavitaAddressNormalizer.normalize(server) {
                        cred = existingCred
                    } else if mode == .apiKey {
                        cred = try await KavitaClient.shared.authenticateWithAPIKey(serverURL: server, apiKey: apiKey)
                    } else {
                        cred = try await KavitaClient.shared.loginWithPassword(serverURL: server, username: user, password: pass)
                    }

                    await MainActor.run {
                        let sourceID = UUID()
                        let source = RemoteSource(
                            id: sourceID,
                            name: name.isEmpty ? "Kavita" : name,
                            protocolType: .kavita,
                            hostURL: KavitaURLCodec.makeURL(.libraries(sourceID: sourceID)),
                            username: cred.username ?? (user.isEmpty ? nil : user),
                            rootFolderPath: "/",
                            lastSyncedAt: Date(),
                            isOnline: true,
                            latencyMs: testResult?.latencyMs,
                            capabilities: ["按页流式直读", "进度双向同步"]
                        )
                        try? KavitaClient.shared.saveCredential(cred, forSourceID: sourceID)
                        modelContext.insert(source)
                        try? modelContext.save()
                        isSaving = false
                        dismiss()
                    }
                } catch {
                    await MainActor.run {
                        testResult = .offline(reason: error.localizedDescription)
                        isSaving = false
                    }
                }
            }
            return
        }

        let sourceID = UUID()
        let capabilities: [String] = switch protocolType {
        case .webdav: ["HTTP Range", "流式直读"]
        case .opds: ["OPDS-PSE", "流式直读"]
        case .smb: ["SMB 3.0", "局域网"]
        case .guangyapan: ["免下载直读 CBZ", "扫码/短信"]
        default: ["流式直读"]
        }
        let finalHostURL: String
        if protocolType == .guangyapan {
            finalHostURL = GuangYaPanURLCodec.makeURL(sourceID: sourceID, fileID: "root")
        } else if protocolType == .smb {
            let raw = hostURL.trimmingCharacters(in: .whitespacesAndNewlines)
            finalHostURL = raw.lowercased().hasPrefix("smb://") ? raw : "smb://\(raw)"
        } else {
            finalHostURL = hostURL.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let source = RemoteSource(
            id: sourceID,
            name: name.isEmpty ? protocolType.displayName : name,
            protocolType: protocolType,
            hostURL: finalHostURL,
            username: username.isEmpty ? nil : username,
            rootFolderPath: rootPath,
            lastSyncedAt: Date(),
            isOnline: testResult?.isOnline ?? true,
            latencyMs: testResult?.latencyMs,
            capabilities: capabilities
        )
        if protocolType == .guangyapan, let cred = guangYaCredential {
            try? GuangYaPanClient.shared.saveCredential(cred, forSourceID: sourceID)
        } else if !password.isEmpty {
            try? KeychainService.shared.saveSecret(password, forAccount: sourceID.uuidString)
        }
        modelContext.insert(source)
        try? modelContext.save()
        dismiss()
    }

    private func runConnectivityTest() {
        isTesting = true
        testResult = nil
        let targetURL = hostURL
        let proto = protocolType
        let user = username.isEmpty ? nil : username
        let pass: String? = (proto == .guangyapan)
            ? (try? guangYaCredential?.toJSONString())
            : (password.isEmpty ? nil : password)

        if proto == .kavita {
            let mode = kavitaAuthMode
            let apiKey = kavitaAPIKey
            let rawPass = password
            let rawUser = username
            Task {
                do {
                    let cred: KavitaCredential
                    if mode == .apiKey {
                        cred = try await KavitaClient.shared.authenticateWithAPIKey(serverURL: targetURL, apiKey: apiKey)
                    } else {
                        cred = try await KavitaClient.shared.loginWithPassword(serverURL: targetURL, username: rawUser, password: rawPass)
                    }
                    let result = await KavitaClient.shared.testConnection(credential: cred)
                    await MainActor.run {
                        kavitaCredential = cred
                        testResult = result
                        isTesting = false
                    }
                } catch {
                    await MainActor.run {
                        kavitaCredential = nil
                        testResult = .offline(reason: error.localizedDescription)
                        isTesting = false
                    }
                }
            }
            return
        }

        Task {
            let result = await RemoteConnectivityTester.test(
                protocolType: proto,
                hostURLString: proto == .guangyapan ? "https://api.guangyapan.com" : targetURL,
                username: user,
                password: pass
            )
            await MainActor.run {
                testResult = result
                isTesting = false
            }
        }
    }
}

/// 03 远程目录树浏览器（真实接入 WebDAV PROPFIND / OPDS Atom / HTTP Range 流式直读 / 真实下载队列，Sprint 2）
struct RemoteDirectoryBrowserView: View {
    @Environment(\.modelContext) private var modelContext
    @Query private var allVolumes: [ComicVolume]
    let source: RemoteSource
    let onOpenVolume: (ComicVolume) -> Void

    struct BreadcrumbLevel: Identifiable {
        let id = UUID()
        let title: String
        let url: URL
    }

    @State private var levels: [BreadcrumbLevel] = []
    @State private var items: [RemoteDirectoryItem] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var cachedOnlyFilter = false
    @State private var isOfflineDegraded = false
    @State private var downloadManager = DownloadManager.shared
    @State private var smbDownloadProgress: [String: Double] = [:]
    @State private var activeDownloadTasks: [String: Task<Void, Never>] = [:]
    @State private var downloadQueuedHapticToken = 0
    @State private var scanner = RemoteLibraryScanner.shared
    @State private var scanBannerMessage: String?
    @State private var folderPendingUnbind: String?

    /// 本远程源在本地已离线缓存的卷（供断网优雅降级直接阅读，SPEC v1.3 §4.3）
    private var offlineCachedVolumes: [ComicVolume] {
        allVolumes.filter { vol in
            vol.remoteSourceID == source.id && vol.resolvedLocalCacheURL != nil
        }
    }

    private var authHeader: String? {
        guard let user = source.username, !user.isEmpty,
              let pass = KeychainService.shared.loadSecret(forAccount: source.id.uuidString) else {
            return nil
        }
        return WebDAVClient.makeBasicAuthHeader(username: user, password: pass)
    }

    private var currentURL: URL? {
        levels.last?.url ?? URL(string: source.hostURL)
    }

    private var displayedItems: [RemoteDirectoryItem] {
        guard cachedOnlyFilter else { return items }
        return items.filter { $0.isDirectory || localCachedURL(for: $0) != nil }
    }

    var body: some View {
        VStack(spacing: 0) {
            // 面包屑导航栏
            HStack(spacing: 10) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(levels.enumerated()), id: \.element.id) { idx, level in
                            if idx > 0 {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(ThemeTokens.textMuted)
                            }
                            Button(level.title) {
                                levels = Array(levels.prefix(idx + 1))
                                loadCurrentDirectory()
                            }
                            .font(.system(size: 13, weight: idx == levels.count - 1 ? .semibold : .medium))
                            .foregroundStyle(idx == levels.count - 1 ? ThemeTokens.textPrimary : ThemeTokens.textSecondary)
                        }
                    }
                }

                if let cur = currentURL {
                    let isBound = source.hasLibraryFolder(cur.absoluteString)
                    if isBound {
                        Menu {
                            Button {
                                bindAndScanCurrentFolder(cur)
                            } label: {
                                Label("重新扫描此目录", systemImage: "arrow.triangle.2.circlepath")
                            }
                            Button(role: .destructive) {
                                folderPendingUnbind = cur.absoluteString
                            } label: {
                                Label("取消绑定此目录", systemImage: "folder.badge.minus")
                            }
                        } label: {
                            Label("已入书库", systemImage: "checkmark.circle.fill")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(ThemeTokens.statusSuccess, in: Capsule())
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .disabled(scanner.isScanning)
                    } else {
                        Button {
                            bindAndScanCurrentFolder(cur)
                        } label: {
                            Label("扫描入书架", systemImage: "plus.rectangle.on.folder")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(ThemeTokens.accentPrimary, in: Capsule())
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .disabled(scanner.isScanning)
                    }
                }
            }
            .padding(.horizontal, ThemeTokens.screenHorizontalPadding)
            .padding(.vertical, 10)
            .background(ThemeTokens.surfaceCard)

            if scanner.isScanning {
                HStack(spacing: 8) {
                    ProgressView().scaleEffect(0.8)
                    Text(scanner.statusText.isEmpty ? "正在扫描目录入书架..." : scanner.statusText)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(ThemeTokens.accentPrimary)
                    Spacer()
                }
                .padding(.horizontal, ThemeTokens.screenHorizontalPadding)
                .padding(.vertical, 8)
                .background(ThemeTokens.accentPrimary.opacity(0.08))
            } else if let banner = scanBannerMessage {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(ThemeTokens.statusSuccess)
                    Text(banner)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(ThemeTokens.textPrimary)
                    Spacer()
                    Button {
                        scanBannerMessage = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(ThemeTokens.textMuted)
                    }
                }
                .padding(.horizontal, ThemeTokens.screenHorizontalPadding)
                .padding(.vertical, 8)
                .background(ThemeTokens.statusSuccess.opacity(0.1))
            }

            Divider()

            if isOfflineDegraded {
                HStack(spacing: 8) {
                    Image(systemName: "wifi.slash")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(ThemeTokens.statusWarning)
                    Text("远程源当前离线 · 已自动切换至「仅显示已离线缓存」")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(ThemeTokens.textPrimary)
                        .lineLimit(1)
                    Spacer()
                    Button("重试") {
                        isOfflineDegraded = false
                        cachedOnlyFilter = false
                        loadCurrentDirectory()
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(ThemeTokens.accentPrimary)
                }
                .padding(.horizontal, ThemeTokens.screenHorizontalPadding)
                .padding(.vertical, 8)
                .background(ThemeTokens.statusWarning.opacity(0.12))
            }

            if isLoading && items.isEmpty {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("正在连接 \(source.name)...")
                        .font(.subheadline)
                        .foregroundStyle(ThemeTokens.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if isOfflineDegraded && items.isEmpty {
                if offlineCachedVolumes.isEmpty {
                    VStack(spacing: 14) {
                        Image(systemName: "wifi.slash")
                            .font(.system(size: 36))
                            .foregroundStyle(ThemeTokens.statusWarning)
                        Text("远程源离线 · 暂无已离线缓存卷")
                            .font(.headline)
                            .foregroundStyle(ThemeTokens.textPrimary)
                        if let errorMessage {
                            Text(errorMessage)
                                .font(.footnote)
                                .foregroundStyle(ThemeTokens.textSecondary)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 24)
                        }
                        Button("重试连接") {
                            isOfflineDegraded = false
                            cachedOnlyFilter = false
                            loadCurrentDirectory()
                        }
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 9)
                        .background(ThemeTokens.accentPrimary, in: Capsule())
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ForEach(offlineCachedVolumes) { vol in
                                Button {
                                    onOpenVolume(vol)
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: "arrow.down.circle.fill")
                                            .font(.system(size: 20))
                                            .foregroundStyle(ThemeTokens.statusSuccess)
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(vol.series?.title ?? vol.title)
                                                .font(.system(size: 15, weight: .semibold))
                                                .foregroundStyle(ThemeTokens.textPrimary)
                                                .lineLimit(1)
                                            Text("\(vol.title) · 已离线缓存 · \(vol.progressPercent)%")
                                                .font(.system(size: 12))
                                                .monospacedDigit()
                                                .foregroundStyle(ThemeTokens.textSecondary)
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(ThemeTokens.textMuted)
                                    }
                                    .padding(12)
                                    .lightSurfaceCard()
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(ThemeTokens.screenHorizontalPadding)
                    }
                }
            } else if let errorMessage, items.isEmpty {
                VStack(spacing: 14) {
                    Image(systemName: "wifi.exclamationmark")
                        .font(.system(size: 36))
                        .foregroundStyle(ThemeTokens.statusWarning)
                    Text("无法加载远程目录")
                        .font(.headline)
                        .foregroundStyle(ThemeTokens.textPrimary)
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(ThemeTokens.textSecondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                    Button("重试连接") {
                        loadCurrentDirectory()
                    }
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 9)
                    .background(ThemeTokens.accentPrimary, in: Capsule())
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if displayedItems.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "folder")
                        .font(.system(size: 36))
                        .foregroundStyle(ThemeTokens.textMuted)
                    Text("当前目录为空")
                        .font(.headline)
                        .foregroundStyle(ThemeTokens.textPrimary)
                    Button("重新加载") {
                        loadCurrentDirectory()
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(ThemeTokens.accentPrimary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(displayedItems) { item in
                            itemRow(item)
                        }
                    }
                    .padding(ThemeTokens.screenHorizontalPadding)
                }
            }
        }
        .background(ThemeTokens.canvasBase.ignoresSafeArea())
        .navigationTitle(source.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    cachedOnlyFilter.toggle()
                } label: {
                    Image(systemName: cachedOnlyFilter ? "arrow.down.circle.fill" : "line.3.horizontal.decrease.circle")
                        .foregroundStyle(cachedOnlyFilter ? ThemeTokens.accentPrimary : ThemeTokens.textPrimary)
                }
                .accessibilityLabel("仅显示已离线缓存")
            }
        }
        .onAppear {
            if levels.isEmpty {
                let raw = source.hostURL.trimmingCharacters(in: .whitespacesAndNewlines)
                let normalized = (source.protocolType == .smb && !raw.lowercased().hasPrefix("smb://"))
                    ? "smb://\(raw)"
                    : raw
                if let rootURL = URL(string: normalized) {
                    levels = [BreadcrumbLevel(title: "根目录", url: rootURL)]
                    if !source.isOnline {
                        // SPEC v1.3 §4.3：离线远程源点击仍可进入并自动切换至「仅显示已离线缓存」
                        cachedOnlyFilter = true
                        isOfflineDegraded = true
                    } else {
                        loadCurrentDirectory()
                    }
                }
            }
        }
        .sensoryFeedback(.impact(flexibility: .soft), trigger: downloadQueuedHapticToken)
        .alert("取消绑定书库目录", isPresented: Binding(
            get: { folderPendingUnbind != nil },
            set: { if !$0 { folderPendingUnbind = nil } }
        )) {
            Button("取消绑定并移除书架中的对应作品", role: .destructive) {
                if let folder = folderPendingUnbind {
                    unbindLibraryFolder(folder, removeScannedSeries: true)
                }
                folderPendingUnbind = nil
            }
            Button("仅取消绑定（保留书架现有作品）") {
                if let folder = folderPendingUnbind {
                    unbindLibraryFolder(folder, removeScannedSeries: false)
                }
                folderPendingUnbind = nil
            }
            Button("取消", role: .cancel) { folderPendingUnbind = nil }
        } message: {
            Text("是否同时从书架移除此前由该目录扫描入库的作品？")
        }
    }

    private func unbindLibraryFolder(_ folderURL: String, removeScannedSeries: Bool) {
        source.removeLibraryFolder(folderURL)
        if removeScannedSeries {
            let normalized = folderURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let srcID = source.id
            let desc = FetchDescriptor<ComicSeries>(predicate: #Predicate { $0.remoteSourceID == srcID })
            if let linked = try? modelContext.fetch(desc) {
                for s in linked {
                    if let f = s.remoteFolderURL?.trimmingCharacters(in: CharacterSet(charactersIn: "/")), f == normalized {
                        ComicImporter.deleteSeries(s, from: modelContext)
                    }
                }
            }
        }
        try? modelContext.save()
        scanBannerMessage = "已取消绑定当前书库目录"
    }

    private func itemRow(_ item: RemoteDirectoryItem) -> some View {
        let resolvedURL = resolveItemURL(item)
        let cachedURL = localCachedURL(for: item)
        let downloadKey = resolvedURL?.absoluteString ?? ""
        let progress = downloadManager.activeProgress[downloadKey] ?? smbDownloadProgress[downloadKey]

        return Button {
            handleItemTap(item, resolvedURL: resolvedURL, cachedURL: cachedURL)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    Image(systemName: item.isDirectory ? "folder.fill" : "doc.zipper")
                        .font(.system(size: 20))
                        .foregroundStyle(item.isDirectory ? ThemeTokens.accentPrimary : ThemeTokens.textSecondary)
                        .frame(width: 36, height: 36)
                        .background(ThemeTokens.canvasBase, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.name)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(ThemeTokens.textPrimary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)

                        if !item.isDirectory {
                            HStack(spacing: 6) {
                                if item.contentLength > 0 {
                                    Text(StorageBreakdown.format(item.contentLength))
                                        .font(.system(size: 12))
                                        .monospacedDigit()
                                        .foregroundStyle(ThemeTokens.textSecondary)
                                }

                                if item.isStreamable {
                                    PillBadge(text: "\(item.fileFormat) 流式秒开")
                                } else {
                                    PillBadge(
                                        text: "需下载后解压",
                                        foreground: ThemeTokens.statusWarning,
                                        background: ThemeTokens.statusWarning.opacity(0.14)
                                    )
                                }
                            }
                        }
                    }

                    Spacer(minLength: 4)

                    if item.isDirectory {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(ThemeTokens.textMuted)
                    } else if let progress {
                        // SPEC v1.3 §4.2：行内圆形进度环（点击取消下载）
                        Button {
                            cancelDownload(key: resolvedURL?.absoluteString ?? item.href, url: resolvedURL)
                        } label: {
                            ZStack {
                                Circle()
                                    .stroke(ThemeTokens.borderSubtle, lineWidth: 2.5)
                                Circle()
                                    .trim(from: 0, to: min(max(progress, 0.05), 1))
                                    .stroke(ThemeTokens.accentPrimary, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                                    .rotationEffect(.degrees(-90))
                                Image(systemName: "stop.fill")
                                    .font(.system(size: 8, weight: .bold))
                                    .foregroundStyle(ThemeTokens.accentPrimary)
                            }
                            .frame(width: 28, height: 28)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("取消下载")
                    } else {
                        VolumeCacheStatusIcon(
                            state: cachedURL != nil ? .cachedLocally : (item.isStreamable ? .streamingCloud : .downloadRequired)
                        )
                    }
                }
            }
            .padding(12)
            .lightSurfaceCard()
        }
        .buttonStyle(.plain)
        .contextMenu {
            if !item.isDirectory, let url = resolvedURL {
                Button {
                    downloadAndImport(url: url, item: item, openAfterDownload: false)
                } label: {
                    Label("离线缓存到本地", systemImage: "arrow.down.circle")
                }
            }
        }
    }

    private func handleItemTap(_ item: RemoteDirectoryItem, resolvedURL: URL?, cachedURL: URL?) {
        if item.isDirectory {
            if let target = resolvedURL {
                levels.append(BreadcrumbLevel(title: item.name, url: target))
                loadCurrentDirectory()
            }
            return
        }

        if let cachedURL {
            let vol = ComicVolume(
                title: item.name,
                volumeNumber: 1,
                fileFormat: item.fileFormat,
                fileSizeBytes: item.contentLength,
                remotePath: resolvedURL?.absoluteString,
                remoteSourceID: source.id,
                localCachePath: cachedURL.path,
                totalPages: 1,
                currentPage: 1
            )
            onOpenVolume(vol)
            return
        }

        guard let resolvedURL else { return }

        // Kavita 原生按页流式直读
        if source.protocolType == .kavita {
            let parsedPages: Int
            if case .chapter(_, _, _, _, _, let pages)? = KavitaURLCodec.parse(resolvedURL.absoluteString), pages > 0 {
                parsedPages = pages
            } else {
                parsedPages = max(1, Int(item.contentLength))
            }
            let vol = ComicVolume(
                title: item.name,
                volumeNumber: 1,
                fileFormat: "KAVITA",
                fileSizeBytes: 0,
                remotePath: resolvedURL.absoluteString,
                remoteSourceID: source.id,
                localCachePath: nil,
                totalPages: parsedPages,
                currentPage: 1
            )
            onOpenVolume(vol)
            return
        }

        // WebDAV / SMB / 光鸭网盘 的 CBZ / ZIP 均支持局部字节流真·流式直读，无需下载整包
        if (source.protocolType == .webdav || source.protocolType == .smb || source.protocolType == .guangyapan)
            && (item.fileFormat == "CBZ" || item.fileFormat == "ZIP") {
            let vol = ComicVolume(
                title: item.name,
                volumeNumber: 1,
                fileFormat: item.fileFormat,
                fileSizeBytes: item.contentLength,
                remotePath: resolvedURL.absoluteString,
                remoteSourceID: source.id,
                localCachePath: nil,
                totalPages: 1,
                currentPage: 1
            )
            onOpenVolume(vol)
        } else {
            // 非流式文件（CBR / PDF / OPDS acquisition）走真实下载队列后自动打开
            downloadAndImport(url: resolvedURL, item: item, openAfterDownload: true)
        }
    }

    private func cancelDownload(key: String, url: URL?) {
        activeDownloadTasks[key]?.cancel()
        activeDownloadTasks.removeValue(forKey: key)
        smbDownloadProgress.removeValue(forKey: key)
        if let url {
            downloadManager.cancel(url: url)
        }
    }

    private func downloadAndImport(url: URL, item: RemoteDirectoryItem, openAfterDownload: Bool) {
        let proto = source.protocolType
        let username = source.username
        let password = KeychainService.shared.loadSecret(forAccount: source.id.uuidString)
        let key = url.absoluteString
        downloadQueuedHapticToken += 1

        let task = Task {
            do {
                let localURL: URL
                if proto == .kavita,
                   case .chapter(let srcID, _, _, _, let chapterId, _)? = KavitaURLCodec.parse(url.absoluteString) {
                    StorageManager.shared.ensureDirectoriesExist()
                    let cleanName = item.name.replacingOccurrences(of: "/", with: "_")
                    let dest = StorageManager.shared.localComicsDirectory.appendingPathComponent("\(cleanName)_ch\(chapterId).cbz")
                    await MainActor.run { smbDownloadProgress[key] = 0.2 }
                    try await KavitaClient.shared.downloadChapter(sourceID: srcID, chapterId: chapterId, to: dest)
                    await MainActor.run { smbDownloadProgress.removeValue(forKey: key) }
                    localURL = dest
                } else if proto == .guangyapan, let parsed = GuangYaPanURLCodec.parse(url.absoluteString) {
                    let signedURL = try await GuangYaPanClient.shared.fetchDownloadURL(
                        sourceID: parsed.sourceID,
                        fileID: parsed.fileID
                    )
                    localURL = try await downloadManager.download(
                        from: signedURL,
                        suggestedFilename: item.name,
                        authHeader: nil,
                        toTemporaryCache: false
                    )
                } else if proto == .smb {
                    StorageManager.shared.ensureDirectoriesExist()
                    let safeName = (item.name as NSString).lastPathComponent
                    let dest = StorageManager.shared.localComicsDirectory.appendingPathComponent(safeName)
                    await MainActor.run { smbDownloadProgress[key] = 0.01 }
                    try await SMBClient().downloadFile(
                        urlString: url.absoluteString,
                        username: username,
                        password: password,
                        to: dest,
                        onProgress: { ratio in
                            Task { @MainActor in smbDownloadProgress[key] = ratio }
                        }
                    )
                    await MainActor.run { smbDownloadProgress.removeValue(forKey: key) }
                    localURL = dest
                } else {
                    localURL = try await downloadManager.download(
                        from: url,
                        suggestedFilename: item.name,
                        authHeader: authHeader,
                        toTemporaryCache: false
                    )
                }
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    activeDownloadTasks.removeValue(forKey: key)
                    let readyVolume: ComicVolume
                    if let series = try? ComicImporter.importLocalArchive(from: localURL, into: modelContext),
                       let vol = series.activeVolume {
                        readyVolume = vol
                    } else {
                        readyVolume = ComicVolume(
                            title: item.name,
                            volumeNumber: 1,
                            fileFormat: item.fileFormat,
                            fileSizeBytes: item.contentLength,
                            remotePath: url.absoluteString,
                            remoteSourceID: source.id,
                            localCachePath: localURL.path,
                            totalPages: 1,
                            currentPage: 1
                        )
                    }
                    // SPEC v1.3 §4.2：下载完成后弹出 4s 可点击悬浮 Toast，不强行打断用户当前浏览
                    GlobalToastCenter.shared.show(
                        icon: "arrow.down.circle.fill",
                        title: "《\(item.name)》已就绪",
                        actionLabel: "点击阅读",
                        duration: 4.0
                    ) {
                        onOpenVolume(readyVolume)
                    }
                }
            } catch is CancellationError {
                await MainActor.run {
                    activeDownloadTasks.removeValue(forKey: key)
                    smbDownloadProgress.removeValue(forKey: key)
                }
            } catch {
                await MainActor.run {
                    activeDownloadTasks.removeValue(forKey: key)
                    smbDownloadProgress.removeValue(forKey: key)
                    errorMessage = error.localizedDescription
                }
            }
        }
        activeDownloadTasks[key] = task
    }

    private func bindAndScanCurrentFolder(_ url: URL) {
        source.addLibraryFolder(url.absoluteString)
        try? modelContext.save()
        scanBannerMessage = nil
        Task {
            let result = await scanner.scanFolder(source: source, folderURL: url.absoluteString, context: modelContext)
            await MainActor.run {
                if let err = scanner.lastError {
                    scanBannerMessage = "扫描失败：\(err)"
                } else {
                    scanBannerMessage = "已入书架：发现 \(result.discoveredFiles) 卷（新增 \(result.addedSeries) 部 · \(result.addedVolumes) 卷），封面后台提取中"
                }
            }
        }
    }

    private func loadCurrentDirectory() {
        guard let url = currentURL else { return }
        isLoading = true
        errorMessage = nil

        let proto = source.protocolType
        let username = source.username
        let password = KeychainService.shared.loadSecret(forAccount: source.id.uuidString)

        Task {
            do {
                switch proto {
                case .webdav:
                    let client = WebDAVClient()
                    let list = try await client.listDirectory(url: url, username: username, password: password)
                    await MainActor.run {
                        items = list
                        isLoading = false
                    }
                case .opds:
                    let client = OPDSClient()
                    let feed = try await client.fetchFeed(url: url, username: username, password: password)
                    let mapped: [RemoteDirectoryItem] = feed.entries.compactMap { entry in
                        if let sub = entry.subsectionURL {
                            return RemoteDirectoryItem(href: sub, name: entry.title, isDirectory: true, contentLength: 0)
                        }
                        if let acq = entry.acquisitionURL ?? entry.pageStreamTemplateURL {
                            return RemoteDirectoryItem(href: acq, name: entry.title, isDirectory: false, contentLength: 0)
                        }
                        return nil
                    }
                    await MainActor.run {
                        items = mapped
                        isLoading = false
                    }
                case .smb:
                    let client = SMBClient()
                    let list = try await client.listDirectory(
                        urlString: url.absoluteString,
                        username: username,
                        password: password
                    )
                    await MainActor.run {
                        items = list
                        isLoading = false
                    }
                case .guangyapan:
                    let parsed = GuangYaPanURLCodec.parse(url.absoluteString)
                    let folderID = parsed?.fileID ?? ""
                    let list = try await GuangYaPanClient.shared.listDirectory(
                        sourceID: source.id,
                        folderID: folderID
                    )
                    await MainActor.run {
                        items = list
                        isLoading = false
                    }
                case .kavita:
                    let list = try await KavitaClient.shared.listDirectory(urlString: url.absoluteString)
                    await MainActor.run {
                        items = list
                        isLoading = false
                    }
                default:
                    await MainActor.run {
                        items = []
                        errorMessage = "该云盘源需先完成官方 OAuth 授权后浏览。"
                        isLoading = false
                    }
                }
            } catch {
                await MainActor.run {
                    items = []
                    errorMessage = error.localizedDescription
                    isLoading = false
                    // SPEC v1.3 §4.3：网络不可达时优雅降级至「仅显示已离线缓存」
                    if !offlineCachedVolumes.isEmpty {
                        isOfflineDegraded = true
                        cachedOnlyFilter = true
                    }
                }
            }
        }
    }

    private func resolveItemURL(_ item: RemoteDirectoryItem) -> URL? {
        guard let base = currentURL else { return URL(string: item.href) }
        return URL(string: item.href, relativeTo: base)?.absoluteURL
    }

    private func localCachedURL(for item: RemoteDirectoryItem) -> URL? {
        let candidate = StorageManager.shared.localComicsDirectory.appendingPathComponent(item.name)
        return FileManager.default.fileExists(atPath: candidate.path) ? candidate : nil
    }
}

/// 已绑定书库目录管理弹窗（清晰展示路径、单目录重扫、一键移除与同步清理书架）
struct ManageLibraryFoldersSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Bindable var source: RemoteSource

    @State private var scanner = RemoteLibraryScanner.shared
    @State private var folderPendingDelete: String?

    var body: some View {
        NavigationStack {
            List {
                if source.libraryFolders.isEmpty {
                    Text("尚未绑定任何书库目录。点击该远程源进入文件夹后，点右上角「扫描入书架」即可添加。")
                        .font(.footnote)
                        .foregroundStyle(ThemeTokens.textSecondary)
                } else {
                    Section("已绑定目录（左滑或点击右侧按钮可移除）") {
                        ForEach(source.libraryFolders, id: \.self) { folder in
                            HStack(spacing: 10) {
                                Image(systemName: "folder.fill")
                                    .foregroundStyle(ThemeTokens.accentPrimary)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(displayFolderPath(folder))
                                        .font(.system(size: 14, weight: .medium))
                                        .foregroundStyle(ThemeTokens.textPrimary)
                                        .lineLimit(2)
                                    Text(folder.removingPercentEncoding ?? folder)
                                        .font(.system(size: 11))
                                        .foregroundStyle(ThemeTokens.textMuted)
                                        .lineLimit(1)
                                }

                                Spacer(minLength: 4)

                                Button {
                                    Task {
                                        _ = await scanner.scanFolder(source: source, folderURL: folder, context: modelContext)
                                    }
                                } label: {
                                    Image(systemName: "arrow.triangle.2.circlepath")
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(ThemeTokens.accentPrimary)
                                }
                                .buttonStyle(.plain)
                                .disabled(scanner.isScanning)

                                Button(role: .destructive) {
                                    folderPendingDelete = folder
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 15))
                                        .foregroundStyle(.red)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.vertical, 4)
                        }
                        .onDelete { offsets in
                            if let first = offsets.first, first < source.libraryFolders.count {
                                folderPendingDelete = source.libraryFolders[first]
                            }
                        }
                    }
                }
            }
            .navigationTitle("已绑定书库目录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .alert("移除书库目录", isPresented: Binding(
                get: { folderPendingDelete != nil },
                set: { if !$0 { folderPendingDelete = nil } }
            )) {
                Button("移除目录并清理书架中的对应作品", role: .destructive) {
                    if let folder = folderPendingDelete {
                        removeFolder(folder, removeScannedSeries: true)
                    }
                    folderPendingDelete = nil
                }
                Button("仅移除目录绑定（保留书架作品）") {
                    if let folder = folderPendingDelete {
                        removeFolder(folder, removeScannedSeries: false)
                    }
                    folderPendingDelete = nil
                }
                Button("取消", role: .cancel) { folderPendingDelete = nil }
            } message: {
                Text("确认移除「\(displayFolderPath(folderPendingDelete ?? ""))」？")
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func displayFolderPath(_ rawURL: String) -> String {
        let decoded = rawURL.removingPercentEncoding ?? rawURL
        if let url = URL(string: rawURL), !url.path.isEmpty {
            return url.path.removingPercentEncoding ?? url.path
        }
        return decoded
    }

    private func removeFolder(_ folderURL: String, removeScannedSeries: Bool) {
        source.removeLibraryFolder(folderURL)
        if removeScannedSeries {
            let normalized = folderURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let srcID = source.id
            let desc = FetchDescriptor<ComicSeries>(predicate: #Predicate { $0.remoteSourceID == srcID })
            if let linked = try? modelContext.fetch(desc) {
                for s in linked {
                    if let f = s.remoteFolderURL?.trimmingCharacters(in: CharacterSet(charactersIn: "/")), f == normalized {
                        ComicImporter.deleteSeries(s, from: modelContext)
                    }
                }
            }
        }
        try? modelContext.save()
    }
}
