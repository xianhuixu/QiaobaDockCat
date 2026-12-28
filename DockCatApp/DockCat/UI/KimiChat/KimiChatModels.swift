import Foundation

enum KimiPermissionMode: String, Codable, CaseIterable, Sendable {
    case standard
    case yolo

    var displayName: String {
        switch self {
        case .standard:
            return "安全问答"
        case .yolo:
            return "自动执行"
        }
    }

    var title: String {
        displayName
    }

    var symbolName: String {
        switch self {
        case .standard:
            return "checkmark.shield"
        case .yolo:
            return "bolt.fill"
        }
    }

    var iconName: String {
        symbolName
    }

    var explanation: String {
        switch self {
        case .standard:
            return "只向 Kimi Code 提问，不附加自动执行参数。"
        case .yolo:
            return "使用 --yolo，让 Kimi Code 可以直接调用工具并执行命令。请确认当前工作目录与任务可信。"
        }
    }

    var commandLineArguments: [String] {
        switch self {
        case .standard:
            return []
        case .yolo:
            return ["--yolo"]
        }
    }
}

struct KimiChatMessage: Identifiable, Codable, Equatable, Sendable {
    enum Role: String, Codable, CaseIterable, Sendable {
        case user
        case assistant
        case system
        case error
    }

    var id: UUID
    var role: Role
    var text: String
    var timestamp: Date
    var isStreaming: Bool
    var executedBadges: [String]

    init(
        id: UUID = UUID(),
        role: Role,
        text: String,
        timestamp: Date = Date(),
        isStreaming: Bool = false,
        executedBadges: [String] = []
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.timestamp = timestamp
        self.isStreaming = isStreaming
        self.executedBadges = executedBadges
    }
}

struct KimiSessionMeta: Identifiable, Codable, Equatable, Sendable {
    var id: String
    var title: String
    var workingDirectory: String
    var updatedAt: Date

    init(
        id: String,
        title: String,
        workingDirectory: String,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.workingDirectory = workingDirectory
        self.updatedAt = updatedAt
    }
}
