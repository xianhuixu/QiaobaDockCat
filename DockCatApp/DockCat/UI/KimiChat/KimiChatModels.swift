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
            return "安全问答模式：约束 Kimi 仅回答问题与只读分析，不修改文件或执行写操作命令（指挥乔巴动作照常生效）。"
        case .yolo:
            return "自动执行模式：允许 Kimi Code 直接调用工具、编辑文件并执行命令；在终端中接力时自动附带 --yolo。请确认当前工作目录可信。"
        }
    }

    /// Arguments for interactive Terminal handoff (`openInTerminal`).
    /// Note: Kimi Code CLI 2.11+ forbids combining `--yolo` with non-interactive `-p`/`--prompt`.
    var terminalArguments: [String] {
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
