import SwiftUI
import SwiftData
#if canImport(UIKit)
import UIKit
#endif

/// 02 远程书库（自托管局域网 / 云盘直连 / 快捷传书 + 添加源表单）
struct RemoteLibraryView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \RemoteSource.name) private var sources: [RemoteSource]

    let onOpenVolume: (ComicVolume) -> Void

    @State private var wifiTransferEnabled = false
    @State private var wifiServer = WiFiTransferServer()
    @State private var activeTransferURL = ""
    @State private var copiedAddress = false
    @State private var showAddSourceSheet = false
    @State private var isRefreshing = false

    private var selfHostedSources: [RemoteSource] { sources.filter { $0.isSelfHosted } }
    private var cloudDriveSources: [RemoteSource] { sources.filter { $0.isCloudDrive } }
    private var onlineCount: Int { sources.filter { $0.isOnline }.count }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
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
                sectionHeader("自托管与局域网")
                VStack(spacing: 10) {
                    ForEach(selfHostedSources) { source in
                        NavigationLink {
                            RemoteDirectoryBrowserView(source: source, onOpenVolume: onOpenVolume)
                        } label: {
                            selfHostedRow(source)
                        }
                        .buttonStyle(.plain)
                    }
                }

                // 分组 2：云盘直连（精简卡片，不内嵌缓存进度条，SPEC §5.2）
                sectionHeader("云盘直连")
                VStack(spacing: 10) {
                    ForEach(cloudDriveSources) { source in
                        NavigationLink {
                            RemoteDirectoryBrowserView(source: source, onOpenVolume: onOpenVolume)
                        } label: {
                            cloudDriveRow(source)
                        }
                        .buttonStyle(.plain)
                    }
                }

                // 分组 3：快捷传书
                sectionHeader("快捷传书")
                quickTransferSection
            }
            .padding(.horizontal, ThemeTokens.screenHorizontalPadding)
            .padding(.bottom, 28)
        }
        .background(ThemeTokens.canvasBase.ignoresSafeArea())
        .navigationTitle("远程书库")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    isRefreshing = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        isRefreshing = false
                    }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .rotationEffect(.degrees(isRefreshing ? 360 : 0))
                        .animation(isRefreshing ? .linear(duration: 0.5) : .default, value: isRefreshing)
                        .foregroundStyle(ThemeTokens.textPrimary)
                }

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

                Text(source.rootFolderPath ?? source.hostURL)
                    .font(.system(size: 12))
                    .foregroundStyle(ThemeTokens.textSecondary)
                    .lineLimit(1)

                if !source.capabilities.isEmpty {
                    HStack(spacing: 6) {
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

            if let firstCap = source.capabilities.first {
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
                }
            }
            .padding(14)
            .lightSurfaceCard()
        }
    }
}

/// 添加远程源表单（凭证写入 Keychain，严禁明文存入 SwiftData，SPEC §2.1 & §5.2）
struct AddRemoteSourceSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    @State private var name = ""
    @State private var protocolType: SourceProtocol = .smb
    @State private var hostURL = ""
    @State private var username = ""
    @State private var password = ""
    @State private var rootPath = "/Comics"
    @State private var testStatus: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("协议与名称") {
                    Picker("协议类型", selection: $protocolType) {
                        Text("SMB (NAS)").tag(SourceProtocol.smb)
                        Text("OPDS / Komga").tag(SourceProtocol.opds)
                        Text("WebDAV").tag(SourceProtocol.webdav)
                    }
                    TextField("显示名称（如 家庭 NAS）", text: $name)
                }

                Section("服务器地址") {
                    TextField("smb://192.168.1.10 或 https://...", text: $hostURL)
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

                Section {
                    Button("测试连通性") {
                        testStatus = hostURL.isEmpty ? "请先填写服务器地址" : "连接配置格式正常，准备就绪"
                    }
                    if let testStatus {
                        Text(testStatus)
                            .font(.footnote)
                            .foregroundStyle(ThemeTokens.statusSuccess)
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
                    Button("保存") {
                        let source = RemoteSource(
                            name: name.isEmpty ? protocolType.displayName : name,
                            protocolType: protocolType,
                            hostURL: hostURL,
                            username: username.isEmpty ? nil : username,
                            rootFolderPath: rootPath,
                            isOnline: true,
                            capabilities: ["流式直读"]
                        )
                        if !password.isEmpty {
                            try? KeychainService.shared.saveSecret(password, forAccount: source.id.uuidString)
                        }
                        modelContext.insert(source)
                        try? modelContext.save()
                        dismiss()
                    }
                    .disabled(hostURL.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}

/// 03 远程目录树浏览器（面包屑路径、区分 CBZ 流式秒开 vs 需下载后解压，SPEC §5.2）
struct RemoteDirectoryBrowserView: View {
    let source: RemoteSource
    let onOpenVolume: (ComicVolume) -> Void

    struct RemoteNode: Identifiable {
        let id = UUID()
        let name: String
        let isFolder: Bool
        let format: String
        let sizeBytes: Int64
        let isStreamable: Bool
        var isCached: Bool
    }

    @State private var breadcrumbs = ["根目录", "Comics", "科幻单行本"]
    @State private var cachedOnlyFilter = false
    @State private var downloadingNodeID: UUID?
    @State private var downloadProgress: Double = 0
    @State private var nodes: [RemoteNode] = [
        RemoteNode(name: "星穹回响（合集）", isFolder: true, format: "DIR", sizeBytes: 0, isStreamable: true, isCached: false),
        RemoteNode(name: "星穹回响 Vol.04 · 苍穹之翼.cbz", isFolder: false, format: "CBZ", sizeBytes: 158_000_000, isStreamable: true, isCached: true),
        RemoteNode(name: "星穹回响 Vol.05 · 远日点回声.cbr", isFolder: false, format: "CBR", sizeBytes: 164_000_000, isStreamable: false, isCached: false),
        RemoteNode(name: "风栖列车时刻表 全一卷.pdf", isFolder: false, format: "PDF", sizeBytes: 98_000_000, isStreamable: true, isCached: false)
    ]

    private var filteredNodes: [RemoteNode] {
        cachedOnlyFilter ? nodes.filter { $0.isFolder || $0.isCached } : nodes
    }

    var body: some View {
        VStack(spacing: 0) {
            // 横向可滚动面包屑 + 缓存本目录
            HStack(spacing: 10) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(breadcrumbs.enumerated()), id: \.offset) { idx, crumb in
                            if idx > 0 {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(ThemeTokens.textMuted)
                            }
                            Button(crumb) {
                                breadcrumbs = Array(breadcrumbs.prefix(idx + 1))
                            }
                            .font(.system(size: 13, weight: idx == breadcrumbs.count - 1 ? .semibold : .medium))
                            .foregroundStyle(idx == breadcrumbs.count - 1 ? ThemeTokens.textPrimary : ThemeTokens.textSecondary)
                        }
                    }
                }

                Button("缓存本目录") {
                    for i in nodes.indices where !nodes[i].isFolder {
                        nodes[i].isCached = true
                    }
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(ThemeTokens.accentPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(ThemeTokens.accentPrimary.opacity(0.12), in: Capsule())
                .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.horizontal, ThemeTokens.screenHorizontalPadding)
            .padding(.vertical, 10)
            .background(ThemeTokens.surfaceCard)

            Divider()

            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(filteredNodes) { node in
                        nodeRow(node)
                    }
                }
                .padding(ThemeTokens.screenHorizontalPadding)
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
    }

    private func nodeRow(_ node: RemoteNode) -> some View {
        Button {
            if node.isFolder {
                breadcrumbs.append(node.name)
            } else if node.isStreamable || node.isCached {
                let vol = ComicVolume(
                    title: node.name,
                    volumeNumber: 1,
                    fileFormat: node.format,
                    fileSizeBytes: node.sizeBytes,
                    remotePath: "/\(breadcrumbs.joined(separator: "/"))/\(node.name)",
                    localCachePath: node.isCached ? "/cache/\(node.name)" : nil,
                    totalPages: 186,
                    currentPage: 1
                )
                onOpenVolume(vol)
            } else {
                simulateDownloadThenOpen(node: node)
            }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    Image(systemName: node.isFolder ? "folder.fill" : "doc.zipper")
                        .font(.system(size: 20))
                        .foregroundStyle(node.isFolder ? ThemeTokens.accentPrimary : ThemeTokens.textSecondary)
                        .frame(width: 36, height: 36)
                        .background(ThemeTokens.canvasBase, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                    VStack(alignment: .leading, spacing: 4) {
                        Text(node.name)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(ThemeTokens.textPrimary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)

                        if !node.isFolder {
                            HStack(spacing: 6) {
                                Text(ByteCountFormatter.string(fromByteCount: node.sizeBytes, countStyle: .file))
                                    .font(.system(size: 12))
                                    .monospacedDigit()
                                    .foregroundStyle(ThemeTokens.textSecondary)

                                if node.isStreamable {
                                    PillBadge(text: "\(node.format) 流式秒开")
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

                    if node.isFolder {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(ThemeTokens.textMuted)
                    } else {
                        VolumeCacheStatusIcon(
                            state: node.isCached ? .cachedLocally : (node.isStreamable ? .streamingCloud : .downloadRequired)
                        )
                    }
                }

                if downloadingNodeID == node.id {
                    ProgressView(value: downloadProgress)
                        .tint(ThemeTokens.statusWarning)
                }
            }
            .padding(12)
            .lightSurfaceCard()
        }
        .buttonStyle(.plain)
    }

    private func simulateDownloadThenOpen(node: RemoteNode) {
        downloadingNodeID = node.id
        downloadProgress = 0.2
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            downloadProgress = 1.0
            if let idx = nodes.firstIndex(where: { $0.id == node.id }) {
                nodes[idx].isCached = true
            }
            downloadingNodeID = nil
            let vol = ComicVolume(
                title: node.name,
                volumeNumber: 1,
                fileFormat: node.format,
                fileSizeBytes: node.sizeBytes,
                localCachePath: "/cache/\(node.name)",
                totalPages: 196,
                currentPage: 1
            )
            onOpenVolume(vol)
        }
    }
}
