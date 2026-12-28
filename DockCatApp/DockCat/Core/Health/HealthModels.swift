import Foundation

enum HealthReminderKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case water
    case movement
    case eyeRest
    case neckStretch
    case postureBreath
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .water: return "喝水补水"
        case .movement: return "起身活动"
        case .eyeRest: return "护眼远眺"
        case .neckStretch: return "肩颈放松"
        case .postureBreath: return "坐姿深呼吸"
        case .custom: return "乔巴的小提醒"
        }
    }

    var displayName: String { title }

    /// All symbols are available on macOS 12 and render well as filled glyphs.
    var symbolName: String {
        switch self {
        case .water: return "drop.fill"
        case .movement: return "figure.walk"
        case .eyeRest: return "eye.fill"
        case .neckStretch: return "heart.fill"
        case .postureBreath: return "lungs.fill"
        case .custom: return "star.fill"
        }
    }

    var iconName: String { symbolName }

    var defaultIntervalSeconds: Int {
        switch self {
        case .water: return 30 * 60
        case .movement: return 60 * 60
        case .eyeRest: return 20 * 60
        case .neckStretch: return 45 * 60
        case .postureBreath: return 50 * 60
        case .custom: return 40 * 60
        }
    }

    var defaultIntervalMinutes: Int { defaultIntervalSeconds / 60 }

    /// `{salutation}`、`{catName}` and `{minutes}` are filled in by HealthCenterManager.
    var defaultMessage: String {
        switch self {
        case .water:
            return "喵~ {salutation}，该喝一口水啦！{catName} 的胡须都替你干得翘起来了，快补水吧 💧"
        case .movement:
            return "喵呜~ {salutation} 已经坐了好久啦，起来伸个懒腰走两步吧，{catName} 陪你一起巡逻！"
        case .eyeRest:
            return "喵~ {salutation}已经看屏幕 {minutes} 分钟啦，跟{catName}一起望望远处放松眼睛吧！"
        case .neckStretch:
            return "喵~ 肩膀是不是又悄悄耸起来啦？{salutation} 快跟着{catName}转转脖子、松松肩颈吧！"
        case .postureBreath:
            return "喵呜~ 坐直一点点，吸一口长长的气，再慢慢呼出来。{catName} 陪 {salutation} 把呼吸放慢～"
        case .custom:
            return "叮咚～ {catName} 来提醒 {salutation} 啦：照顾好自己的小身体，今天也要元气满满喵！"
        }
    }

    var defaultReminderMessage: String { defaultMessage }
    var themeColorName: String { colorName }
    var accentColorName: String { colorName }

    var colorName: String {
        switch self {
        case .water: return "blue"
        case .movement: return "orange"
        case .eyeRest: return "teal"
        case .neckStretch: return "pink"
        case .postureBreath: return "purple"
        case .custom: return "yellow"
        }
    }
}

struct HealthReminderRule: Codable, Equatable, Identifiable, Sendable {
    let kind: HealthReminderKind
    var enabled: Bool
    var intervalMinutes: Int
    var customMessage: String

    var id: HealthReminderKind { kind }

    init(
        kind: HealthReminderKind,
        enabled: Bool = true,
        intervalMinutes: Int? = nil,
        customMessage: String = ""
    ) {
        self.kind = kind
        self.enabled = enabled
        self.intervalMinutes = intervalMinutes ?? kind.defaultIntervalMinutes
        self.customMessage = customMessage
    }

    static let defaultRules: [HealthReminderRule] = HealthReminderKind.allCases.map {
        HealthReminderRule(kind: $0)
    }
}

struct QuietHoursConfig: Codable, Equatable, Sendable {
    var enabled: Bool
    var startHour: Int
    var endHour: Int

    init(enabled: Bool = true, startHour: Int = 23, endHour: Int = 8) {
        self.enabled = enabled
        self.startHour = startHour
        self.endHour = endHour
    }

    static let `default` = QuietHoursConfig()
}

struct DailyHealthRecord: Codable, Equatable, Sendable {
    var dateKey: String
    var counts: [String: Int]
    var pomodoroCompleted: Int

    init(
        dateKey: String = "",
        counts: [String: Int] = [:],
        pomodoroCompleted: Int = 0
    ) {
        self.dateKey = dateKey
        self.counts = counts
        self.pomodoroCompleted = pomodoroCompleted
    }

    func count(for kind: HealthReminderKind) -> Int {
        max(0, counts[kind.rawValue] ?? 0)
    }

    var totalCheckIns: Int {
        counts.values.reduce(0) { $0 + max(0, $1) }
    }
}

struct HealthCenterConfig: Codable, Equatable, Sendable {
    var masterEnabled: Bool
    var rules: [HealthReminderRule]
    var quietHours: QuietHoursConfig
    var pomodoroFocusMinutes: Int
    var pomodoroBreakMinutes: Int

    init(
        masterEnabled: Bool = true,
        rules: [HealthReminderRule] = HealthReminderRule.defaultRules,
        quietHours: QuietHoursConfig = .default,
        pomodoroFocusMinutes: Int = 25,
        pomodoroBreakMinutes: Int = 5
    ) {
        self.masterEnabled = masterEnabled
        self.rules = rules
        self.quietHours = quietHours
        self.pomodoroFocusMinutes = pomodoroFocusMinutes
        self.pomodoroBreakMinutes = pomodoroBreakMinutes
    }

    static let defaults = HealthCenterConfig()
    static let defaultConfig = HealthCenterConfig()
}

enum HealthSuspensionReason: String, CaseIterable, Hashable, Sendable {
    case displaySleep
    case systemSleep
    case sessionInactive
    case screenSaver

    var statusText: String {
        switch self {
        case .displaySleep: return "屏幕已熄灭"
        case .systemSleep: return "电脑休眠中"
        case .sessionInactive: return "锁屏离开中"
        case .screenSaver: return "屏保运行中"
        }
    }
}

enum PomodoroPhase: String, Codable, CaseIterable, Equatable, Sendable {
    case idle
    case focusing
    case breaking

    var title: String {
        switch self {
        case .idle: return "准备就绪"
        case .focusing: return "正在专注"
        case .breaking: return "安心休息"
        }
    }
}
