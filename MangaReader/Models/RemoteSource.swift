import Foundation
import SwiftData

@Model
public final class RemoteSource {
    @Attribute(.unique) public var id: UUID
    public var name: String
    public var protocolType: SourceProtocol
    public var hostURL: String
    public var username: String?           // 密码/Token 存 Keychain，严禁明文存入 SwiftData
    public var rootFolderPath: String?
    public var lastSyncedAt: Date?
    public var isOnline: Bool
    public var latencyMs: Int?
    public var capabilities: [String]

    public init(
        id: UUID = UUID(),
        name: String,
        protocolType: SourceProtocol,
        hostURL: String,
        username: String? = nil,
        rootFolderPath: String? = nil,
        lastSyncedAt: Date? = nil,
        isOnline: Bool = true,
        latencyMs: Int? = nil,
        capabilities: [String] = []
    ) {
        self.id = id
        self.name = name
        self.protocolType = protocolType
        self.hostURL = hostURL
        self.username = username
        self.rootFolderPath = rootFolderPath
        self.lastSyncedAt = lastSyncedAt
        self.isOnline = isOnline
        self.latencyMs = latencyMs
        self.capabilities = capabilities
    }

    public var isSelfHosted: Bool {
        switch protocolType {
        case .smb, .webdav, .opds: return true
        default: return false
        }
    }

    public var isCloudDrive: Bool {
        switch protocolType {
        case .icloud, .aliyun, .baidu: return true
        default: return false
        }
    }
}
