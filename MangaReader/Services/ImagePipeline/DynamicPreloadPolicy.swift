import Foundation
import Network
#if os(iOS)
import os
#endif

/// 阅读器实时网络环境分类
public enum PreloadNetworkKind: String, Equatable, Sendable {
    /// 本地离线文件（CBZ / ZIP / PDF / CBR）
    case local
    /// Wi-Fi / 有线局域网（NAS / 宽带）
    case wifi
    /// 蜂窝移动网络（5G / 4G）
    case cellular
    /// 系统「低数据模式」受限网络
    case constrained
}

/// 设备发热状态（跨平台可测映射）
public enum PreloadThermalLevel: String, Equatable, Sendable {
    case nominal
    case fair
    case serious
    case critical

    public static func current() -> PreloadThermalLevel {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return .nominal
        case .fair: return .fair
        case .serious: return .serious
        case .critical: return .critical
        @unknown default: return .nominal
        }
    }
}

/// 动态预加载决策输入快照
public struct PreloadEnvironment: Equatable, Sendable {
    /// 系统当前剩余可用物理内存（字节，iOS 来自 os_proc_available_memory()）
    public let availableMemoryBytes: UInt64
    /// 当前卷实测平均单页解码后像素字节数（bytesPerRow * height）
    public let averageDecodedPageBytes: Int
    /// 当前卷实测平均单页 AI 超分后像素字节数
    public let averageEnhancedPageBytes: Int
    /// 网络与来源类型
    public let networkKind: PreloadNetworkKind
    /// 机身发热等级
    public let thermalLevel: PreloadThermalLevel
    /// 是否开启低电量模式
    public let isLowPowerMode: Bool
    /// 是否处于双页跨页排版模式
    public let isDoublePageMode: Bool
    /// 是否处于连续快速翻页（翻页间隔 < 1.8s）
    public let isFastTurning: Bool
    /// 近期远程单页拉流平均耗时（毫秒，本地传 0）
    public let recentFetchLatencyMs: Int
    /// 是否处于系统内存警告后的 30 秒保护期
    public let isUnderMemoryPressure: Bool

    public init(
        availableMemoryBytes: UInt64,
        averageDecodedPageBytes: Int = 16 * 1024 * 1024,
        averageEnhancedPageBytes: Int = 18 * 1024 * 1024,
        networkKind: PreloadNetworkKind,
        thermalLevel: PreloadThermalLevel = .nominal,
        isLowPowerMode: Bool = false,
        isDoublePageMode: Bool = false,
        isFastTurning: Bool = false,
        recentFetchLatencyMs: Int = 0,
        isUnderMemoryPressure: Bool = false
    ) {
        self.availableMemoryBytes = availableMemoryBytes
        self.averageDecodedPageBytes = max(1 * 1024 * 1024, averageDecodedPageBytes)
        self.averageEnhancedPageBytes = max(2 * 1024 * 1024, averageEnhancedPageBytes)
        self.networkKind = networkKind
        self.thermalLevel = thermalLevel
        self.isLowPowerMode = isLowPowerMode
        self.isDoublePageMode = isDoublePageMode
        self.isFastTurning = isFastTurning
        self.recentFetchLatencyMs = max(0, recentFetchLatencyMs)
        self.isUnderMemoryPressure = isUnderMemoryPressure
    }
}

/// 动态计算出的预加载与缓存淘汰预算
public struct PreloadBudget: Equatable, Sendable {
    public let ahead: Int
    public let behind: Int
    public let keepDecodedBehind: Int
    public let keepDecodedAhead: Int
    public let aiLookahead: Int
    public let keepEnhancedBehind: Int
    public let keepEnhancedAhead: Int
    public let memoryDecodeCeiling: Int
    public let memoryAICeiling: Int
    public let reason: String

    public init(
        ahead: Int,
        behind: Int,
        keepDecodedBehind: Int,
        keepDecodedAhead: Int,
        aiLookahead: Int,
        keepEnhancedBehind: Int,
        keepEnhancedAhead: Int,
        memoryDecodeCeiling: Int,
        memoryAICeiling: Int,
        reason: String
    ) {
        self.ahead = ahead
        self.behind = behind
        self.keepDecodedBehind = keepDecodedBehind
        self.keepDecodedAhead = keepDecodedAhead
        self.aiLookahead = aiLookahead
        self.keepEnhancedBehind = keepEnhancedBehind
        self.keepEnhancedAhead = keepEnhancedAhead
        self.memoryDecodeCeiling = memoryDecodeCeiling
        self.memoryAICeiling = memoryAICeiling
        self.reason = reason
    }
}

/// 基于实时可用内存（os_proc_available_memory）、单页真实体积、网络形态、发热与翻页节奏的动态预加载策略引擎
public enum DynamicPreloadPolicy {
    /// 获取当前进程剩余可用内存（字节）
    public static func currentAvailableMemoryBytes() -> UInt64 {
        #if os(iOS)
        let bytes = UInt64(os_proc_available_memory())
        if bytes > 0 { return bytes }
        #endif
        // macOS 单测环境或异常兜底：按物理内存 25% 估算
        return ProcessInfo.processInfo.physicalMemory / 4
    }

    public static func evaluate(_ env: PreloadEnvironment) -> PreloadBudget {
        // 1. 系统内存警告 30s 保护期：强制最小窗口并暂停后台 AI 预推理
        if env.isUnderMemoryPressure {
            return PreloadBudget(
                ahead: 1,
                behind: 1,
                keepDecodedBehind: 1,
                keepDecodedAhead: 2,
                aiLookahead: 0,
                keepEnhancedBehind: 0,
                keepEnhancedAhead: 1,
                memoryDecodeCeiling: 1,
                memoryAICeiling: 0,
                reason: "memory_warning_guard"
            )
        }

        // 2. 根据实时剩余可用内存 × 25% 与单页真实字节体积动态计算内存上限
        let safeImageBudgetBytes = Double(env.availableMemoryBytes) * 0.25
        let rawDecodeCap = Int((safeImageBudgetBytes / Double(env.averageDecodedPageBytes)).rounded(.down))
        let memoryDecodeCeiling = min(max(rawDecodeCap, 1), 8)

        let safeAIBudgetBytes = safeImageBudgetBytes * 0.45
        let rawAICap = Int((safeAIBudgetBytes / Double(env.averageEnhancedPageBytes)).rounded(.down))
        let memoryAICeiling = min(max(rawAICap, 0), 4)

        var reasons: [String] = []

        // 3. 按来源与网络形态确定基础向前预加载量
        var ahead: Int
        var behind: Int
        switch env.networkKind {
        case .local:
            ahead = min(memoryDecodeCeiling, 6)
            behind = memoryDecodeCeiling >= 4 ? 2 : 1
        case .wifi:
            ahead = min(memoryDecodeCeiling, 5)
            behind = 1
        case .cellular:
            // 蜂窝下平衡流量与流畅度：拉流较慢 (>400ms) 给 3 页掩盖延迟，流畅时 2 页省流量
            let cellCap = env.recentFetchLatencyMs > 400 ? 3 : 2
            ahead = min(memoryDecodeCeiling, cellCap)
            behind = 1
        case .constrained:
            ahead = 1
            behind = 1
            reasons.append("low_data_mode")
        }

        // 4. 双页模式与快翻节奏加成（受内存上限与网络上限约束）
        if env.isDoublePageMode && env.networkKind != .constrained {
            ahead = min(ahead + 1, min(memoryDecodeCeiling, env.networkKind == .cellular ? 3 : 8))
            reasons.append("double_page")
        }
        if env.isFastTurning && (env.networkKind == .local || env.networkKind == .wifi) && env.thermalLevel == .nominal {
            ahead = min(ahead + 1, min(memoryDecodeCeiling, 8))
            reasons.append("fast_turn")
        }

        // 5. 计算 AI 预推理窗口
        var aiLookahead = min(memoryAICeiling, env.isDoublePageMode ? 3 : 2)
        if env.networkKind == .constrained {
            aiLookahead = min(aiLookahead, 1)
        }

        // 6. 机身发热与低电量降级
        if env.isLowPowerMode || env.thermalLevel == .serious || env.thermalLevel == .critical {
            ahead = min(ahead, 2)
            behind = 1
            aiLookahead = 0
            reasons.append(env.isLowPowerMode ? "low_power" : "thermal_\(env.thermalLevel.rawValue)")
        } else if env.thermalLevel == .fair {
            ahead = min(ahead, 3)
            aiLookahead = min(aiLookahead, 1)
            reasons.append("thermal_fair")
        }

        ahead = max(1, ahead)
        let keepDecodedBehind = max(behind + 1, min(memoryDecodeCeiling, 4))
        let keepDecodedAhead = max(ahead + 2, min(memoryDecodeCeiling + 2, 10))
        let keepEnhancedBehind = aiLookahead > 0 ? 2 : 1
        let keepEnhancedAhead = max(aiLookahead + 1, 1)

        return PreloadBudget(
            ahead: ahead,
            behind: behind,
            keepDecodedBehind: keepDecodedBehind,
            keepDecodedAhead: keepDecodedAhead,
            aiLookahead: aiLookahead,
            keepEnhancedBehind: keepEnhancedBehind,
            keepEnhancedAhead: keepEnhancedAhead,
            memoryDecodeCeiling: memoryDecodeCeiling,
            memoryAICeiling: memoryAICeiling,
            reason: reasons.isEmpty ? "normal" : reasons.joined(separator: ",")
        )
    }
}

/// 轻量 NWPathMonitor 包装器：实时追踪 Wi-Fi / 蜂窝 / 低数据模式状态
public final class NetworkPathTracker: @unchecked Sendable {
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "com.mangareader.networkpath", qos: .utility)
    private let lock = NSLock()
    private var _networkKind: PreloadNetworkKind = .wifi
    private var isStarted = false

    public init() {}

    public func start() {
        lock.lock()
        guard !isStarted else {
            lock.unlock()
            return
        }
        isStarted = true
        lock.unlock()

        monitor.pathUpdateHandler = { [weak self] path in
            let kind: PreloadNetworkKind
            if path.isConstrained {
                kind = .constrained
            } else if path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet) {
                kind = .wifi
            } else if path.usesInterfaceType(.cellular) {
                kind = .cellular
            } else {
                kind = .wifi
            }
            self?.setNetworkKind(kind)
        }
        monitor.start(queue: queue)
    }

    public func stop() {
        lock.lock()
        guard isStarted else {
            lock.unlock()
            return
        }
        isStarted = false
        lock.unlock()
        monitor.cancel()
    }

    public func currentKind(isLocalSource: Bool) -> PreloadNetworkKind {
        if isLocalSource { return .local }
        lock.lock()
        defer { lock.unlock() }
        return _networkKind
    }

    private func setNetworkKind(_ kind: PreloadNetworkKind) {
        lock.lock()
        _networkKind = kind
        lock.unlock()
    }
}
