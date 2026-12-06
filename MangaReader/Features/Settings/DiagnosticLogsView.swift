import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// 实机诊断日志查看、离线导出与一键上报页面
struct DiagnosticLogsView: View {
    @State private var entries: [DiagnosticLogEntry] = []
    @State private var totalBytes: Int64 = 0
    @State private var hasCrashLog = false

    @State private var minimumLevel: LogLevel = .debug
    @State private var selectedCategory: LogCategory? = nil

    @State private var userNote = ""
    @State private var endpointURL = DiagnosticLogService.shared.uploadEndpointURLString
    @State private var uploadToken = DiagnosticLogService.shared.loadUploadToken()
    @State private var isConfigExpanded = false
    @State private var configSavedMessage: String?

    @State private var isUploading = false
    @State private var lastUploadResult: DiagnosticUploadResult?
    @State private var statusBanner: (isError: Bool, text: String)?

    @State private var exportedZipURL: URL?
    @State private var showShareSheet = false
    @State private var showClearConfirm = false

    var body: some View {
        List {
            // 1. 一键上报区
            Section {
                TextField("问题描述（可选，例如：SMB 扫描失败）", text: $userNote)
                    .font(.subheadline)

                Button {
                    performOneTapUpload()
                } label: {
                    HStack {
                        Label("一键上报诊断日志", systemImage: "icloud.and.arrow.up.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                        Spacer()
                        if isUploading {
                            ProgressView()
                                .tint(.white)
                                .scaleEffect(0.85)
                        }
                    }
                    .padding(.vertical, 6)
                }
                .listRowBackground(ThemeTokens.accentPrimary)
                .disabled(isUploading)

                if let statusBanner {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: statusBanner.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .foregroundStyle(statusBanner.isError ? Color.red : ThemeTokens.statusSuccess)
                        Text(statusBanner.text)
                            .font(.caption)
                            .foregroundStyle(statusBanner.isError ? Color.red : ThemeTokens.textPrimary)
                        Spacer()
                        if let result = lastUploadResult, !statusBanner.isError {
                            Button("复制编号") {
                                copyToClipboard(result.id)
                                self.statusBanner = (false, "已复制上报编号：\(result.id)")
                            }
                            .font(.caption.bold())
                        }
                    }
                }

                DisclosureGroup(isExpanded: $isConfigExpanded) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("上报接口地址")
                            .font(.caption)
                            .foregroundStyle(ThemeTokens.textSecondary)
                        TextField("https://your-server.example.com/api/logs/upload", text: $endpointURL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .font(.system(size: 13, design: .monospaced))
                            .textFieldStyle(.roundedBorder)

                        Text("上传 Token（安全存入本机 Keychain）")
                            .font(.caption)
                            .foregroundStyle(ThemeTokens.textSecondary)
                        SecureField("粘贴服务器 LOG_UPLOAD_TOKEN", text: $uploadToken)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.system(size: 13, design: .monospaced))
                            .textFieldStyle(.roundedBorder)

                        HStack {
                            Button("保存配置") {
                                saveUploadConfig()
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(ThemeTokens.accentPrimary)

                            if let configSavedMessage {
                                Text(configSavedMessage)
                                    .font(.caption)
                                    .foregroundStyle(ThemeTokens.statusSuccess)
                            }
                        }
                    }
                    .padding(.vertical, 6)
                } label: {
                    HStack {
                        Label("上报服务器配置", systemImage: "key.fill")
                        Spacer()
                        let hasToken = !uploadToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || !DiagnosticLogService.shared.loadUploadToken().isEmpty
                        Text(hasToken ? "已配置" : "未配置 Token")
                            .font(.caption)
                            .foregroundStyle(hasToken ? ThemeTokens.statusSuccess : ThemeTokens.statusWarning)
                    }
                }
            } header: {
                Text("云端一键上报")
            } footer: {
                Text("日志在写入前已自动脱敏（隐藏密码、Token 与 Cookie）。打包内容含设备快照、滚动应用日志、当前进程系统日志及上次崩溃堆栈。")
            }

            // 2. 离线导出与维护
            Section("离线导出与维护") {
                Button {
                    exportZipLocally()
                } label: {
                    Label("导出诊断包（ZIP 分享 / AirDrop）", systemImage: "square.and.arrow.up")
                }

                Button {
                    copyRecentLogs()
                } label: {
                    Label("复制当前筛选日志文本", systemImage: "doc.on.doc")
                }

                HStack {
                    Label("日志占用空间", systemImage: "internaldrive")
                    Spacer()
                    if hasCrashLog {
                        PillBadge(
                            text: "含崩溃记录",
                            foreground: Color.red,
                            background: Color.red.opacity(0.12)
                        )
                    }
                    Text(StorageBreakdown.format(totalBytes))
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(ThemeTokens.textSecondary)
                }

                Button(role: .destructive) {
                    showClearConfirm = true
                } label: {
                    Label("清空所有日志", systemImage: "trash")
                }
            }

            // 3. 实时日志预览
            Section {
                Picker("最低级别", selection: $minimumLevel) {
                    Text("全部").tag(LogLevel.debug)
                    Text("信息+").tag(LogLevel.info)
                    Text("警告+").tag(LogLevel.warning)
                    Text("仅错误").tag(LogLevel.error)
                }
                .pickerStyle(.segmented)
                .onChange(of: minimumLevel) { _, _ in reloadLogs() }

                Picker("模块筛选", selection: $selectedCategory) {
                    Text("全部模块").tag(LogCategory?.none)
                    ForEach(LogCategory.allCases, id: \.self) { category in
                        Text(category.rawValue).tag(LogCategory?.some(category))
                    }
                }
                .onChange(of: selectedCategory) { _, _ in reloadLogs() }

                if entries.isEmpty {
                    Text("暂无匹配的日志记录")
                        .font(.subheadline)
                        .foregroundStyle(ThemeTokens.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 12)
                } else {
                    ForEach(entries) { entry in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(entry.level.rawValue)
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(levelColor(entry.level).opacity(0.15))
                                    .foregroundStyle(levelColor(entry.level))
                                    .clipShape(RoundedRectangle(cornerRadius: 4))

                                Text(entry.category.rawValue)
                                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(ThemeTokens.textSecondary)

                                Spacer()

                                Text(shortTimestamp(entry.timestamp))
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(ThemeTokens.textSecondary)
                            }
                            Text(entry.message)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(ThemeTokens.textPrimary)
                                .textSelection(.enabled)
                        }
                        .padding(.vertical, 2)
                    }
                }
            } header: {
                HStack {
                    Text("最近日志（\(entries.count) 条）")
                    Spacer()
                    Button("刷新") { reloadLogs() }
                        .font(.caption)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(ThemeTokens.canvasBase.ignoresSafeArea())
        .navigationTitle("诊断日志")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            reloadLogs()
            if DiagnosticLogService.shared.loadUploadToken().isEmpty {
                isConfigExpanded = true
            }
        }
        .alert("确认清空所有诊断日志？", isPresented: $showClearConfirm) {
            Button("取消", role: .cancel) {}
            Button("清空", role: .destructive) {
                DiagnosticLogService.shared.clearAllLogs()
                lastUploadResult = nil
                statusBanner = (false, "已清空本地诊断日志")
                reloadLogs()
            }
        }
        #if canImport(UIKit)
        .sheet(isPresented: $showShareSheet) {
            if let exportedZipURL {
                DiagnosticActivityShareSheet(items: [exportedZipURL])
            }
        }
        #endif
    }

    private func reloadLogs() {
        entries = AppLogger.shared.readRecentEntries(
            limit: 200,
            minimumLevel: minimumLevel,
            category: selectedCategory
        )
        totalBytes = DiagnosticLogService.shared.totalLogSizeBytes()
        hasCrashLog = DiagnosticLogService.shared.hasCrashLog
    }

    private func saveUploadConfig() {
        DiagnosticLogService.shared.uploadEndpointURLString = endpointURL
        do {
            try DiagnosticLogService.shared.saveUploadToken(uploadToken)
            configSavedMessage = "已保存"
            statusBanner = nil
        } catch {
            statusBanner = (true, "保存 Token 失败：\(error.localizedDescription)")
        }
    }

    private func performOneTapUpload() {
        // 始终以输入框当前的地址 / Token 为准：否则用户修正过 Token 后，上报仍会使用 Keychain 里的旧值并导致 401
        saveUploadConfig()
        guard !DiagnosticLogService.shared.loadUploadToken().isEmpty else {
            statusBanner = (true, DiagnosticLogError.missingUploadToken.localizedDescription)
            isConfigExpanded = true
            return
        }
        if statusBanner?.isError == true { return }   // Token 写入 Keychain 失败时不再发起上报
        configSavedMessage = nil
        isUploading = true
        statusBanner = nil
        let note = userNote
        Task { @MainActor in
            defer { isUploading = false }
            do {
                let result = try await DiagnosticLogService.shared.uploadDiagnosticBundle(userNote: note)
                lastUploadResult = result
                statusBanner = (false, "上报成功！编号：\(result.id)（\(StorageBreakdown.format(Int64(result.size)))）")
                AppLogger.info(.app, "Diagnostic bundle uploaded id=\(result.id) size=\(result.size)")
                reloadLogs()
            } catch {
                statusBanner = (true, error.localizedDescription)
                if case DiagnosticLogError.missingUploadToken = error {
                    isConfigExpanded = true
                }
            }
        }
    }

    private func exportZipLocally() {
        do {
            let zipURL = try DiagnosticLogService.shared.exportDiagnosticZip(userNote: userNote)
            exportedZipURL = zipURL
            showShareSheet = true
        } catch {
            statusBanner = (true, "打包失败：\(error.localizedDescription)")
        }
    }

    private func copyRecentLogs() {
        let header = DiagnosticLogService.shared.buildDeviceInfoSnapshot(userNote: userNote)
        let body = entries.map(\.rawLine).joined(separator: "\n")
        copyToClipboard("\(header)\n\(body)")
        statusBanner = (false, "已复制 \(entries.count) 条日志到剪贴板")
    }

    private func copyToClipboard(_ text: String) {
        #if canImport(UIKit)
        UIPasteboard.general.string = text
        #endif
    }

    private func levelColor(_ level: LogLevel) -> Color {
        switch level {
        case .debug: return ThemeTokens.textSecondary
        case .info: return ThemeTokens.accentPrimary
        case .warning: return ThemeTokens.statusWarning
        case .error: return Color.red
        }
    }

    private func shortTimestamp(_ iso: String) -> String {
        if let tIndex = iso.firstIndex(of: "T") {
            let afterT = iso[iso.index(after: tIndex)...]
            return String(afterT.prefix(12))
        }
        return iso
    }
}

#if canImport(UIKit)
private struct DiagnosticActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
#endif
