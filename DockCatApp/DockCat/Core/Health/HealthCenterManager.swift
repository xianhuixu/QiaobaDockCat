import Combine
import Foundation

@MainActor
final class HealthCenterManager: ObservableObject {
    @Published var config: HealthCenterConfig {
        didSet {
            guard config != oldValue else { return }
            persistConfig()
            applyConfigChange(from: oldValue)
        }
    }

    @Published private(set) var todayRecord: DailyHealthRecord
    @Published private(set) var nextDueDates: [HealthReminderKind: Date] = [:]
    @Published private(set) var activeAlert: HealthReminderKind?
    @Published private(set) var pomodoroPhase: PomodoroPhase = .idle
    @Published private(set) var pomodoroRemainingSeconds: Int = 0
    @Published private(set) var suspensionReasons: Set<HealthSuspensionReason> = []

    /// Called with the reminder kind and the fully personalized bubble text.
    var onReminderTriggered: ((HealthReminderKind, String) -> Void)?
    /// Phase changes also carry the bubble text that the cat should say, when there is one.
    var onPomodoroStateChanged: ((PomodoroPhase, String?) -> Void)?
    var onSuspensionChanged: ((Bool) -> Void)?

    var isSuspended: Bool { !suspensionReasons.isEmpty }

    var suspensionStatusText: String {
        let priority: [HealthSuspensionReason] = [.systemSleep, .displaySleep, .sessionInactive, .screenSaver]
        for reason in priority where suspensionReasons.contains(reason) {
            return reason.statusText
        }
        return "已暂停"
    }

    /// Personalization used for timer-triggered reminders. The UI can keep these in sync with DockCat's settings.
    var salutation: String = "铲屎官"
    var catName: String = "乔巴"

    private let storageDirectory: URL
    private let configURL: URL
    private let dailyURL: URL
    private let calendar: Calendar
    private let now: () -> Date

    private var timer: Timer?
    private var tickCount = 0
    private var pomodoroEndDate: Date?
    private var isStarted = false
    private var suspensionStartDate: Date?
    private let postResumeGraceInterval: TimeInterval = 60

    init(
        storageDirectory: URL? = nil,
        now: @escaping () -> Date = Date.init
    ) {
        let fileManager = FileManager.default
        let resolvedDirectory: URL
        if let storageDirectory {
            resolvedDirectory = storageDirectory
        } else {
            let applicationSupport = fileManager.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask
            ).first ?? fileManager.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support", isDirectory: true)
            resolvedDirectory = applicationSupport
                .appendingPathComponent("DockCat", isDirectory: true)
        }

        let resolvedConfigURL = resolvedDirectory.appendingPathComponent("health_center.json")
        let resolvedDailyURL = resolvedDirectory.appendingPathComponent("health_daily.json")
        let resolvedCalendar = Calendar.current
        let currentDate = now()
        let key = Self.dateKey(for: currentDate, calendar: resolvedCalendar)

        self.storageDirectory = resolvedDirectory
        self.configURL = resolvedConfigURL
        self.dailyURL = resolvedDailyURL
        self.calendar = resolvedCalendar
        self.now = now
        self.config = Self.load(HealthCenterConfig.self, from: resolvedConfigURL) ?? .defaults

        if let savedRecord = Self.load(DailyHealthRecord.self, from: resolvedDailyURL),
           savedRecord.dateKey == key {
            self.todayRecord = savedRecord
        } else {
            self.todayRecord = DailyHealthRecord(dateKey: key)
        }

        // Materialize both files on first launch and immediately reset a stale day on disk.
        persistConfig()
        persistTodayRecord()
    }

    // MARK: - Lifecycle

    func start() {
        isStarted = true
        refreshDayIfNeeded()
        seedMissingDueDates()
        guard !isSuspended else { return }
        ensureTimer()
        timerDidFire()
    }

    func stop() {
        isStarted = false
        invalidateTimer()
    }

    func setSuspensionReasons(_ reasons: Set<HealthSuspensionReason>) {
        guard reasons != suspensionReasons else { return }
        let wasSuspended = isSuspended
        suspensionReasons = reasons

        if !wasSuspended && isSuspended {
            suspensionStartDate = now()
            if let activeAlert {
                snoozeReminder(activeAlert, minutes: 5)
            }
            invalidateTimer()
            DockCatLog.app.info("Health timers paused by system activity state")
            onSuspensionChanged?(true)
        } else if wasSuspended && !isSuspended {
            resumeFromSuspension()
        }
    }

    // MARK: - Reminder actions

    func triggerNow(_ kind: HealthReminderKind) {
        guard !isSuspended else { return }
        activeAlert = kind
        onReminderTriggered?(
            kind,
            message(for: kind, salutation: salutation, catName: catName)
        )
    }

    func completeReminder(_ kind: HealthReminderKind) {
        refreshDayIfNeeded()

        var updatedRecord = todayRecord
        updatedRecord.counts[kind.rawValue] = max(0, updatedRecord.counts[kind.rawValue] ?? 0) + 1
        todayRecord = updatedRecord
        persistTodayRecord()

        if config.masterEnabled,
           let rule = rule(for: kind),
           rule.enabled {
            setNextDueDate(
                schedulingBaseDate.addingTimeInterval(TimeInterval(max(1, rule.intervalMinutes) * 60)),
                for: kind
            )
        } else {
            setNextDueDate(nil, for: kind)
        }

        if activeAlert == kind {
            activeAlert = nil
        }
    }

    func snoozeReminder(_ kind: HealthReminderKind, minutes: Int = 5) {
        let safeMinutes = max(1, minutes)
        setNextDueDate(
            schedulingBaseDate.addingTimeInterval(TimeInterval(safeMinutes * 60)),
            for: kind
        )
        if activeAlert == kind {
            activeAlert = nil
        }
    }

    // MARK: - Pomodoro

    func startPomodoroFocus() {
        refreshDayIfNeeded()
        let minutes = max(1, config.pomodoroFocusMinutes)
        let text = personalized(
            "喵～ {catName} 已经压好书啦，{salutation} 也来一起安静专注 \(minutes) 分钟吧！"
        )
        beginPomodoro(phase: .focusing, minutes: minutes, message: text)
    }

    func startPomodoroBreak() {
        refreshDayIfNeeded()
        let minutes = max(1, config.pomodoroBreakMinutes)
        let text = personalized(
            "叮咚～ 把眼睛从屏幕上挪开，和 {catName} 一起伸个懒腰，安心休息 \(minutes) 分钟吧！"
        )
        beginPomodoro(phase: .breaking, minutes: minutes, message: text)
    }

    func stopPomodoro() {
        guard pomodoroPhase != .idle || pomodoroRemainingSeconds > 0 else { return }
        pomodoroPhase = .idle
        pomodoroRemainingSeconds = 0
        pomodoroEndDate = nil
        reconfigureTimerIfRunning()
        onPomodoroStateChanged?(.idle, nil)
    }

    /// Convenience for the quick hub and status bar's single "toggle" action.
    func togglePomodoro() {
        switch pomodoroPhase {
        case .idle:
            startPomodoroFocus()
        case .focusing, .breaking:
            stopPomodoro()
        }
    }

    // MARK: - Formatting / reading

    func formattedRemainingTime(for kind: HealthReminderKind) -> String {
        guard config.masterEnabled else { return "已暂停" }
        guard !isSuspended else { return "已暂停" }
        guard let rule = rule(for: kind), rule.enabled else { return "已关闭" }
        if activeAlert == kind { return "待打卡" }

        if let due = nextDueDates[kind] {
            let remaining = max(0, Int(ceil(due.timeIntervalSince(now()))))
            return Self.clockText(remaining)
        }

        return Self.clockText(max(1, rule.intervalMinutes) * 60)
    }

    func formattedPomodoroRemaining() -> String {
        Self.clockText(pomodoroRemainingSeconds)
    }

    func totalCheckInsToday() -> Int {
        guard todayRecord.dateKey == currentDateKey() else { return 0 }
        return todayRecord.totalCheckIns
    }

    func message(for kind: HealthReminderKind, salutation: String, catName: String) -> String {
        let configuredMessage = rule(for: kind)?.customMessage
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let template = configuredMessage.isEmpty ? kind.defaultMessage : configuredMessage
        let safeSalutation = salutation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "铲屎官"
            : salutation
        let safeCatName = catName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "乔巴"
            : catName
        let minutes = max(1, rule(for: kind)?.intervalMinutes ?? kind.defaultIntervalMinutes)
        return template
            .replacingOccurrences(of: "{salutation}", with: safeSalutation)
            .replacingOccurrences(of: "{catName}", with: safeCatName)
            .replacingOccurrences(of: "{minutes}", with: "\(minutes)")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Convenience accessors for the dashboard and quick hub

    func rule(for kind: HealthReminderKind) -> HealthReminderRule? {
        config.rules.first { $0.kind == kind }
    }

    func checkInCount(for kind: HealthReminderKind) -> Int {
        todayRecord.count(for: kind)
    }

    var pomodoroTotalSeconds: Int {
        switch pomodoroPhase {
        case .focusing: return max(1, config.pomodoroFocusMinutes) * 60
        case .breaking: return max(1, config.pomodoroBreakMinutes) * 60
        case .idle: return max(1, config.pomodoroFocusMinutes) * 60
        }
    }

    func isQuietHoursActive(at date: Date? = nil) -> Bool {
        isQuietTime(at: date ?? now())
    }

    // MARK: - Config editing used by SwiftUI bindings

    func setMasterEnabled(_ enabled: Bool) {
        guard config.masterEnabled != enabled else { return }
        var updated = config
        updated.masterEnabled = enabled
        config = updated
    }

    func setRuleEnabled(_ kind: HealthReminderKind, enabled: Bool) {
        guard let index = config.rules.firstIndex(where: { $0.kind == kind }),
              config.rules[index].enabled != enabled else { return }
        var updated = config
        updated.rules[index].enabled = enabled
        config = updated
    }

    func setRuleIntervalMinutes(_ kind: HealthReminderKind, minutes: Int) {
        guard let index = config.rules.firstIndex(where: { $0.kind == kind }) else { return }
        let clamped = min(1440, max(1, minutes))
        guard config.rules[index].intervalMinutes != clamped else { return }
        var updated = config
        updated.rules[index].intervalMinutes = clamped
        config = updated
    }

    func setRuleCustomMessage(_ kind: HealthReminderKind, message: String) {
        guard let index = config.rules.firstIndex(where: { $0.kind == kind }),
              config.rules[index].customMessage != message else { return }
        var updated = config
        updated.rules[index].customMessage = message
        config = updated
    }

    func setQuietHoursEnabled(_ enabled: Bool) {
        guard config.quietHours.enabled != enabled else { return }
        var updated = config
        updated.quietHours.enabled = enabled
        config = updated
    }

    func setQuietHoursStartHour(_ hour: Int) {
        let clamped = min(23, max(0, hour))
        guard config.quietHours.startHour != clamped else { return }
        var updated = config
        updated.quietHours.startHour = clamped
        config = updated
    }

    func setQuietHoursEndHour(_ hour: Int) {
        let clamped = min(23, max(0, hour))
        guard config.quietHours.endHour != clamped else { return }
        var updated = config
        updated.quietHours.endHour = clamped
        config = updated
    }

    func setPomodoroFocusMinutes(_ minutes: Int) {
        let clamped = min(600, max(1, minutes))
        guard config.pomodoroFocusMinutes != clamped else { return }
        var updated = config
        updated.pomodoroFocusMinutes = clamped
        config = updated
    }

    func setPomodoroBreakMinutes(_ minutes: Int) {
        let clamped = min(600, max(1, minutes))
        guard config.pomodoroBreakMinutes != clamped else { return }
        var updated = config
        updated.pomodoroBreakMinutes = clamped
        config = updated
    }

    // MARK: - Timer loop

    private var timerInterval: TimeInterval = 0

    /// Adaptive dual-gear timer:
    /// - Pomodoro active (.focusing / .breaking): 1s cadence (tolerance 0.25s)
    /// - Pomodoro idle (normal day-to-day): 15s cadence (tolerance 4.0s) — cuts idle wakeups by ~93%.
    private func ensureTimer() {
        let desiredInterval: TimeInterval = (pomodoroPhase == .idle) ? 15.0 : 1.0
        if timer != nil && timerInterval == desiredInterval {
            return
        }
        timer?.invalidate()
        let newTimer = Timer(timeInterval: desiredInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.timerDidFire()
            }
        }
        newTimer.tolerance = (pomodoroPhase == .idle) ? 4.0 : 0.25
        RunLoop.main.add(newTimer, forMode: .common)
        timer = newTimer
        timerInterval = desiredInterval
        tickCount = 0
    }

    private func reconfigureTimerIfRunning() {
        guard timer != nil, !isSuspended else { return }
        ensureTimer()
    }

    private func invalidateTimer() {
        timer?.invalidate()
        timer = nil
        timerInterval = 0
        tickCount = 0
    }

    private func timerDidFire() {
        guard !isSuspended else { return }
        refreshDayIfNeeded()
        tickCount += 1
        updatePomodoroCountdown()
        if pomodoroPhase == .idle || tickCount == 1 || tickCount % 10 == 0 {
            checkDueReminders()
        }
    }

    private func updatePomodoroCountdown() {
        guard !isSuspended, pomodoroPhase != .idle, let endDate = pomodoroEndDate else { return }
        let remaining = max(0, Int(ceil(endDate.timeIntervalSince(now()))))
        if remaining != pomodoroRemainingSeconds {
            pomodoroRemainingSeconds = remaining
        }
        guard remaining == 0 else { return }

        switch pomodoroPhase {
        case .focusing:
            var updatedRecord = todayRecord
            updatedRecord.pomodoroCompleted = max(0, updatedRecord.pomodoroCompleted) + 1
            todayRecord = updatedRecord
            persistTodayRecord()
            // A completed focus rolls straight into the configured break and notifies the cat.
            startPomodoroBreak()
        case .breaking:
            pomodoroPhase = .idle
            pomodoroRemainingSeconds = 0
            pomodoroEndDate = nil
            reconfigureTimerIfRunning()
            onPomodoroStateChanged?(
                .idle,
                personalized("休息结束啦～ {catName} 已经充好电，随时可以再陪 {salutation} 出发喵！")
            )
        case .idle:
            pomodoroEndDate = nil
        }
    }

    private func beginPomodoro(phase: PomodoroPhase, minutes: Int, message: String) {
        let seconds = max(1, minutes) * 60
        pomodoroPhase = phase
        pomodoroRemainingSeconds = seconds
        pomodoroEndDate = schedulingBaseDate.addingTimeInterval(TimeInterval(seconds))
        reconfigureTimerIfRunning()
        onPomodoroStateChanged?(phase, message)
    }

    // MARK: - System suspension

    private var schedulingBaseDate: Date {
        if isSuspended, let suspensionStartDate {
            return suspensionStartDate
        }
        return now()
    }

    private func resumeFromSuspension() {
        let current = now()
        let pausedDuration = suspensionStartDate.map { max(0, current.timeIntervalSince($0)) } ?? 0
        suspensionStartDate = nil

        var updatedDue = nextDueDates
        for (kind, due) in updatedDue {
            updatedDue[kind] = due.addingTimeInterval(pausedDuration)
        }
        for (kind, due) in updatedDue where due <= current {
            updatedDue[kind] = current.addingTimeInterval(postResumeGraceInterval)
        }
        if updatedDue != nextDueDates {
            nextDueDates = updatedDue
        }

        if pomodoroPhase != .idle, let endDate = pomodoroEndDate {
            pomodoroEndDate = endDate.addingTimeInterval(pausedDuration)
        }

        refreshDayIfNeeded()
        updatePomodoroCountdown()
        DockCatLog.app.info("Health timers resumed after system suspension (\(Int(pausedDuration))s)")
        onSuspensionChanged?(false)

        if isStarted {
            ensureTimer()
            timerDidFire()
        }
    }

    // MARK: - Due reminder selection

    private func seedMissingDueDates() {
        guard config.masterEnabled else {
            if !nextDueDates.isEmpty { nextDueDates = [:] }
            return
        }

        let current = schedulingBaseDate
        var updated = nextDueDates
        for kind in HealthReminderKind.allCases {
            guard let rule = rule(for: kind), rule.enabled else {
                updated.removeValue(forKey: kind)
                continue
            }
            if updated[kind] == nil {
                updated[kind] = current.addingTimeInterval(
                    TimeInterval(max(1, rule.intervalMinutes) * 60)
                )
            }
        }
        if updated != nextDueDates {
            nextDueDates = updated
        }
    }

    private func checkDueReminders() {
        guard config.masterEnabled, !isSuspended, activeAlert == nil else { return }
        let current = now()
        guard !isQuietTime(at: current) else { return }

        let dueKinds = HealthReminderKind.allCases.compactMap { kind -> (HealthReminderKind, Date)? in
            guard let rule = rule(for: kind), rule.enabled,
                  let due = nextDueDates[kind], due <= current else { return nil }
            return (kind, due)
        }
        guard let selected = dueKinds.min(by: { lhs, rhs in
            if lhs.1 == rhs.1 {
                let leftIndex = HealthReminderKind.allCases.firstIndex(of: lhs.0) ?? 0
                let rightIndex = HealthReminderKind.allCases.firstIndex(of: rhs.0) ?? 0
                return leftIndex < rightIndex
            }
            return lhs.1 < rhs.1
        })?.0 else { return }

        // Only one alert is allowed at a time; other overdue kinds stay queued for later checks.
        activeAlert = selected
        onReminderTriggered?(
            selected,
            message(for: selected, salutation: salutation, catName: catName)
        )
    }

    private func applyConfigChange(from previous: HealthCenterConfig) {
        let current = schedulingBaseDate
        guard config.masterEnabled else {
            if !nextDueDates.isEmpty { nextDueDates = [:] }
            if activeAlert != nil { activeAlert = nil }
            return
        }

        var updated = nextDueDates
        for kind in HealthReminderKind.allCases {
            guard let rule = rule(for: kind), rule.enabled else {
                updated.removeValue(forKey: kind)
                if activeAlert == kind { activeAlert = nil }
                continue
            }

            let oldRule = previous.rules.first { $0.kind == kind }
            let needsReset = previous.masterEnabled == false
                || oldRule == nil
                || oldRule?.enabled == false
                || oldRule?.intervalMinutes != rule.intervalMinutes
                || updated[kind] == nil
            if needsReset {
                updated[kind] = current.addingTimeInterval(
                    TimeInterval(max(1, rule.intervalMinutes) * 60)
                )
            }
        }
        if updated != nextDueDates {
            nextDueDates = updated
        }
    }

    // MARK: - Quiet hours / day rollover

    private func isQuietTime(at date: Date) -> Bool {
        let quiet = config.quietHours
        guard quiet.enabled else { return false }
        let start = ((quiet.startHour % 24) + 24) % 24
        let end = ((quiet.endHour % 24) + 24) % 24
        guard start != end else { return false }
        let hour = calendar.component(.hour, from: date)
        if start < end {
            return hour >= start && hour < end
        }
        return hour >= start || hour < end
    }

    private func currentDateKey() -> String {
        Self.dateKey(for: now(), calendar: calendar)
    }

    private func refreshDayIfNeeded() {
        let key = currentDateKey()
        guard todayRecord.dateKey != key else { return }
        todayRecord = DailyHealthRecord(dateKey: key)
        persistTodayRecord()
    }

    private static func dateKey(for date: Date, calendar: Calendar) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return String(
            format: "%04d-%02d-%02d",
            components.year ?? 0,
            components.month ?? 0,
            components.day ?? 0
        )
    }

    // MARK: - Formatting helpers

    private func personalized(_ template: String) -> String {
        let safeSalutation = salutation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "铲屎官"
            : salutation
        let safeCatName = catName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "乔巴"
            : catName
        return template
            .replacingOccurrences(of: "{salutation}", with: safeSalutation)
            .replacingOccurrences(of: "{catName}", with: safeCatName)
    }

    private static func clockText(_ rawSeconds: Int) -> String {
        let total = max(0, rawSeconds)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%02d:%02d", minutes, seconds)
    }

    private func setNextDueDate(_ date: Date?, for kind: HealthReminderKind) {
        var updated = nextDueDates
        if let date {
            updated[kind] = date
        } else {
            updated.removeValue(forKey: kind)
        }
        if updated != nextDueDates {
            nextDueDates = updated
        }
    }

    // MARK: - Persistence

    private func persistConfig() {
        Self.save(config, to: configURL)
    }

    private func persistTodayRecord() {
        Self.save(todayRecord, to: dailyURL)
    }

    private static func load<Value: Decodable>(_ type: Value.Type, from url: URL) -> Value? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do {
            let data = try Data(contentsOf: url)
            return try JSONDecoder().decode(type, from: data)
        } catch {
            DockCatLog.app.error("HealthCenter failed to load \(url.lastPathComponent): \(error.localizedDescription)")
            return nil
        }
    }

    private static func save<Value: Encodable>(_ value: Value, to url: URL) {
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(value)
            try data.write(to: url, options: .atomic)
        } catch {
            DockCatLog.app.error("HealthCenter failed to save \(url.lastPathComponent): \(error.localizedDescription)")
        }
    }
}
