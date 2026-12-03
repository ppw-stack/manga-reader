import Foundation
import SwiftData

/// 纯本地阅读流水记录（用于阅读统计与 90 天热力图，无痕模式与私密书架严禁写入，SPEC v1.2 §4.2 & §5）
@Model
public final class ReadingSessionLog {
    @Attribute(.unique) public var id: UUID
    public var seriesID: UUID
    public var volumeID: UUID
    public var startedAt: Date
    public var durationSeconds: Int
    public var pagesRead: Int

    public init(
        id: UUID = UUID(),
        seriesID: UUID,
        volumeID: UUID,
        startedAt: Date = Date(),
        durationSeconds: Int,
        pagesRead: Int
    ) {
        self.id = id
        self.seriesID = seriesID
        self.volumeID = volumeID
        self.startedAt = startedAt
        self.durationSeconds = max(0, durationSeconds)
        self.pagesRead = max(0, pagesRead)
    }
}
