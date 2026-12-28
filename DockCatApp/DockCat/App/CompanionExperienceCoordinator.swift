import AppKit

/// Owns Qiaoba's companion panels and services (KimiChat, QuickNote, AppLauncher,
/// HealthCenter, QuickHub, StatusBar) plus transient reminder/pomodoro/whisper bubbles.
@MainActor
final class CompanionExperienceCoordinator {
    enum TransientBubbleKind: Equatable {
        case healthReminder
        case pomodoro
        case noteCreated
    }

    struct Context {
        var settings: () -> AppSettings
        var renderer: () -> PoseRenderer
        var catWindow: () -> CatWindowController
        var motionController: () -> CatMotionController
        var stateMachine: () -> CatStateMachine
        var stateScheduler: () -> StateScheduler
        var usageSessionTracker: () -> UsageSessionTracker
        var clampedCatPoint: (CGPoint) -> CGPoint
        var currentCatScreenFrame: () -> NSRect
        var onApplyState: (CatState) -> Void
        var onClearStateEndDate: () -> Void
        var onSyncBehaviorDirectorGate: () -> Void
        var onSaveBackup: () -> Void
        var onPetCat: () -> Void
        var onShowSettings: () -> Void
        var onBringCatToFront: () -> Void
        var onTriggerSpontaneousAction: (SpontaneousAction, TimeInterval) -> Void
        var onSetScreenEdgesEnabled: (Bool) -> Void
        var onAdjustCatScale: (Int?, Int?) -> Int
        var onBeginOuting: () -> Void
        var onRecallOuting: () -> Void
    }

    let kimiService = KimiCodeService()
    let notesService = AppleNotesService()
    let appShortcutStore = AppShortcutStore()
    let healthCenterManager = HealthCenterManager()
    private let systemActivityMonitor = SystemActivityMonitor()

    private let context: Context
    private var kimiWindowController: KimiChatWindowController!
    private var quickNotePanelController: QuickNotePanelController!
    private var appLauncherPanelController: AppLauncherPanelController!
    private var healthDashboardPanelController: HealthDashboardPanelController!
    private var quickHubPanelController: CatQuickHubPanelController!
    private var statusBarController: StatusBarController!

    var isQuietForTyping: (() -> Bool)?

    private(set) var transientBubbleKind: TransientBubbleKind?
    private(set) var isKimiThinking = false
    private var lastPomodoroPhase: PomodoroPhase = .idle
    private var bubbleAutoDismissTask: Task<Void, Never>?
    private var dismissedBubbleForSuspension = false

    var isBusyWithCompanionFocus: Bool {
        isKimiThinking
            || healthCenterManager.pomodoroPhase != .idle
            || transientBubbleKind != nil
    }

    init(context: Context) {
        self.context = context
    }

    func configure() {
        kimiWindowController = KimiChatWindowController(
            service: kimiService,
            catAvatarImage: { [weak self] in
                guard let self else { return nil }
                return self.context.renderer().randomPose(for: .dialogue).image
            }
        )
        quickNotePanelController = QuickNotePanelController(notesService: notesService)
        appLauncherPanelController = AppLauncherPanelController(store: appShortcutStore)
        healthDashboardPanelController = HealthDashboardPanelController(manager: healthCenterManager)
        quickHubPanelController = CatQuickHubPanelController(
            actions: makeQuickHubActions(),
            healthManager: healthCenterManager
        )
        statusBarController = StatusBarController(
            callbacks: makeStatusBarCallbacks(),
            healthManager: healthCenterManager
        )

        kimiService.onThinkingStateChanged = { [weak self] thinking in
            self?.handleKimiThinkingStateChanged(thinking)
        }
        kimiService.onExecuteCommands = { [weak self] commands in
            self?.executeQiaobaCommands(commands) ?? []
        }
        healthCenterManager.onReminderTriggered = { [weak self] kind, message in
            self?.handleHealthReminder(kind: kind, message: message)
        }
        healthCenterManager.onPomodoroStateChanged = { [weak self] phase, message in
            self?.handlePomodoroStateChanged(phase, message: message)
        }
        healthCenterManager.onSuspensionChanged = { [weak self] isSuspended in
            self?.handleHealthSuspensionChanged(isSuspended)
        }
        systemActivityMonitor.onReasonsChanged = { [weak self] reasons in
            self?.healthCenterManager.setSuspensionReasons(reasons)
        }
        quickNotePanelController.onNoteCreated = { [weak self] record in
            self?.handleQuickNoteCreated(record)
        }
        appLauncherPanelController.onAppLaunched = { [weak self] _ in
            self?.quickHubPanelController.hide()
        }

        applySettings(context.settings())
        systemActivityMonitor.start()
        healthCenterManager.start()
    }

    func applySettings(_ settings: AppSettings) {
        healthCenterManager.salutation = settings.userSalutation
        healthCenterManager.catName = settings.catName
        healthCenterManager.setMasterEnabled(settings.remindersEnabled)
    }

    func stop() {
        bubbleAutoDismissTask?.cancel()
        bubbleAutoDismissTask = nil
        systemActivityMonitor.stop()
        kimiService.cancel()
        healthCenterManager.stop()
    }

    // MARK: - Panel Triggers

    func toggleQuickHub() {
        quickHubPanelController.toggle(above: context.currentCatScreenFrame())
    }

    func hideQuickHub() {
        quickHubPanelController?.hide()
    }

    func openKimiChat() {
        quickHubPanelController.hide()
        kimiWindowController.show(relativeTo: context.currentCatScreenFrame())
    }

    func openQuickNote() {
        quickHubPanelController.hide()
        quickNotePanelController.show(relativeTo: context.currentCatScreenFrame())
    }

    func openAppLauncher() {
        quickHubPanelController.hide()
        appLauncherPanelController.show(relativeTo: context.currentCatScreenFrame())
    }

    func openHealthCenter() {
        quickHubPanelController.hide()
        healthDashboardPanelController.show(relativeTo: context.currentCatScreenFrame())
    }

    // MARK: - Transient Bubbles & Companion Poses

    func dismissTransientBubbleForUserAction() {
        if transientBubbleKind == .healthReminder, let kind = healthCenterManager.activeAlert {
            healthCenterManager.snoozeReminder(kind, minutes: 5)
        }
        if transientBubbleKind != nil {
            hideTransientBubble()
        }
    }

    func hideTransientBubble() {
        bubbleAutoDismissTask?.cancel()
        bubbleAutoDismissTask = nil
        transientBubbleKind = nil
        context.catWindow().hideBubble()
    }

    func showActionWhisper(_ line: String, duration: TimeInterval) {
        guard transientBubbleKind == nil, isQuietForTyping?() != true else { return }
        context.catWindow().showBubble(message: line, primaryTitle: "喵~") { [weak self] in
            self?.context.catWindow().hideBubble()
        }
        bubbleAutoDismissTask?.cancel()
        bubbleAutoDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(min(duration, 3.2) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            if self?.transientBubbleKind == nil {
                self?.context.catWindow().hideBubble()
            }
        }
    }

    func applyCompanionPoseIfNeeded() {
        let posePrefix: String
        if healthCenterManager.pomodoroPhase == .focusing || isKimiThinking {
            posePrefix = "book_think"
        } else if healthCenterManager.pomodoroPhase == .breaking {
            posePrefix = "stand"
        } else {
            return
        }
        context.motionController().stopAll()
        let animName = (posePrefix == "book_think") ? "thinking" : "idle"
        context.motionController().playPoseAnimation(animName, mirrored: false, loops: true) {
            context.catWindow().setImage(
                context.renderer().namedImage(for: .dialogue, filenamePrefix: posePrefix),
                mirrored: false
            )
        }
    }

    // MARK: - Private Builders & Event Handlers

    private func makeQuickHubActions() -> QuickHubActions {
        QuickHubActions(
            onOpenKimi: { [weak self] in self?.openKimiChat() },
            onOpenQuickNote: { [weak self] in self?.openQuickNote() },
            onOpenAppLauncher: { [weak self] in self?.openAppLauncher() },
            onOpenHealthCenter: { [weak self] in self?.openHealthCenter() },
            onTogglePomodoro: { [weak self] in self?.healthCenterManager.togglePomodoro() },
            onPetCat: { [weak self] in self?.context.onPetCat() },
            onOpenSettings: { [weak self] in self?.context.onShowSettings() }
        )
    }

    private func makeStatusBarCallbacks() -> StatusBarController.Callbacks {
        StatusBarController.Callbacks(
            onToggleQuickHub: { [weak self] in self?.toggleQuickHub() },
            onOpenKimi: { [weak self] in self?.openKimiChat() },
            onOpenQuickNote: { [weak self] in self?.openQuickNote() },
            onOpenAppLauncher: { [weak self] in self?.openAppLauncher() },
            onOpenHealthCenter: { [weak self] in self?.openHealthCenter() },
            onTogglePomodoro: { [weak self] in self?.healthCenterManager.togglePomodoro() },
            onTriggerReminder: { [weak self] kind in self?.healthCenterManager.triggerNow(kind) },
            onLaunchShortcutID: { [weak self] id in self?.launchShortcut(id: id) },
            shortcutItemsProvider: { [weak self] in self?.statusBarShortcutItems() ?? [] },
            onBringCatToFront: { [weak self] in self?.context.onBringCatToFront() },
            onOpenSettings: { [weak self] in self?.context.onShowSettings() },
            onQuit: { NSApplication.shared.terminate(nil) }
        )
    }

    private func statusBarShortcutItems() -> [StatusBarShortcutItem] {
        appShortcutStore.shortcuts.map { shortcut in
            StatusBarShortcutItem(
                id: shortcut.id,
                name: shortcut.name,
                icon: appShortcutStore.icon(for: shortcut)
            )
        }
    }

    private func launchShortcut(id: UUID) {
        guard let shortcut = appShortcutStore.shortcuts.first(where: { $0.id == id }) else { return }
        _ = appShortcutStore.launch(shortcut)
    }

    private func handleKimiThinkingStateChanged(_ thinking: Bool) {
        isKimiThinking = thinking
        context.onSyncBehaviorDirectorGate()
        let state = context.stateMachine().state

        if thinking {
            guard !state.isOuting, state != .dragged else { return }
            context.motionController().stopAll()
            context.motionController().playPoseAnimation("thinking", mirrored: false, loops: true, allowBurstRest: false) {
                context.catWindow().setImage(
                    context.renderer().namedImage(for: .dialogue, filenamePrefix: "book_think"),
                    mirrored: false
                )
            }
            context.catWindow().show(at: context.clampedCatPoint(context.stateMachine().position))
            return
        }

        switch state {
        case .dialogue, .outing, .dragged:
            return
        default:
            break
        }
        guard healthCenterManager.pomodoroPhase != .focusing, transientBubbleKind == nil else { return }
        context.onApplyState(state)
    }

    private func handleHealthReminder(kind: HealthReminderKind, message: String) {
        guard !healthCenterManager.isSuspended else { return }
        let state = context.stateMachine().state
        guard !state.isOuting, state != .dragged else {
            healthCenterManager.snoozeReminder(kind, minutes: 5)
            return
        }
        guard isQuietForTyping?() != true else {
            healthCenterManager.snoozeReminder(kind, minutes: 1)
            return
        }

        quickHubPanelController.hide()
        hideTransientBubble()
        transientBubbleKind = .healthReminder
        context.motionController().stopAll()
        context.stateScheduler().cancel()
        context.onClearStateEndDate()
        context.motionController().playPoseAnimation("idle", mirrored: false, loops: true) {
            context.catWindow().setImage(
                context.renderer().namedImage(for: .dialogue, filenamePrefix: "stand"),
                mirrored: false
            )
        }
        context.catWindow().show(at: context.clampedCatPoint(context.stateMachine().position))
        context.catWindow().showBubble(
            message: message,
            primaryTitle: "已打卡",
            secondaryTitle: "5 分钟后",
            onPrimary: { [weak self] in
                guard let self else { return }
                self.healthCenterManager.completeReminder(kind)
                if let reminderType = Self.legacyReminderType(for: kind) {
                    self.context.usageSessionTracker().recordCompletedReminder(reminderType)
                }
                self.context.onSaveBackup()
                self.hideTransientBubble()
                self.resumeDailyRoutineAfterTransientBubble()
            },
            onSecondary: { [weak self] in
                guard let self else { return }
                self.healthCenterManager.snoozeReminder(kind, minutes: 5)
                self.hideTransientBubble()
                self.resumeDailyRoutineAfterTransientBubble()
            }
        )
    }

    private static func legacyReminderType(for kind: HealthReminderKind) -> ReminderType? {
        switch kind {
        case .water: return .water
        case .movement: return .movement
        case .custom: return .custom
        case .eyeRest, .neckStretch, .postureBreath: return nil
        }
    }

    private func handleHealthSuspensionChanged(_ isSuspended: Bool) {
        if isSuspended {
            dismissedBubbleForSuspension = transientBubbleKind != nil
            if transientBubbleKind == .healthReminder || transientBubbleKind == .pomodoro {
                hideTransientBubble()
            }
            quickHubPanelController?.hide()
        } else {
            if healthCenterManager.pomodoroPhase == .breaking, transientBubbleKind == nil {
                handlePomodoroStateChanged(.breaking, message: nil)
            } else if dismissedBubbleForSuspension {
                if healthCenterManager.pomodoroPhase == .idle {
                    resumeDailyRoutineAfterTransientBubble()
                } else {
                    applyCompanionPoseIfNeeded()
                }
            }
            dismissedBubbleForSuspension = false
        }
        context.onSyncBehaviorDirectorGate()
    }

    private func handlePomodoroStateChanged(_ phase: PomodoroPhase, message: String?) {
        let previousPhase = lastPomodoroPhase
        lastPomodoroPhase = phase

        guard !healthCenterManager.isSuspended else { return }
        let state = context.stateMachine().state
        guard !state.isOuting, state != .dragged else { return }

        switch phase {
        case .focusing:
            showPomodoroBubble(
                posePrefix: "book_think",
                message: message ?? "喵～ 乔巴已经压好书啦，一起安静专注吧！",
                primaryTitle: "加油喵",
                autoDismissAfter: 4
            )
        case .breaking:
            showPomodoroBubble(
                posePrefix: "stand",
                message: message ?? "叮咚～ 把眼睛从屏幕上挪开，和乔巴一起伸个懒腰吧！",
                primaryTitle: "去歇一会",
                autoDismissAfter: nil
            )
        case .idle:
            guard previousPhase != .idle, transientBubbleKind == nil else { return }
            resumeDailyRoutineAfterTransientBubble()
        }
    }

    private func showPomodoroBubble(
        posePrefix: String,
        message: String,
        primaryTitle: String,
        autoDismissAfter delay: TimeInterval?
    ) {
        quickHubPanelController.hide()
        hideTransientBubble()
        transientBubbleKind = .pomodoro
        context.motionController().stopAll()
        context.stateScheduler().cancel()
        context.onClearStateEndDate()
        let pomodoroAnim = (posePrefix == "book_think") ? "thinking" : "idle"
        context.motionController().playPoseAnimation(pomodoroAnim, mirrored: false, loops: true) {
            context.catWindow().setImage(
                context.renderer().namedImage(for: .dialogue, filenamePrefix: posePrefix),
                mirrored: false
            )
        }
        context.catWindow().show(at: context.clampedCatPoint(context.stateMachine().position))
        context.catWindow().showBubble(message: message, primaryTitle: primaryTitle) { [weak self] in
            guard let self else { return }
            self.hideTransientBubble()
            if self.healthCenterManager.pomodoroPhase == .idle {
                self.resumeDailyRoutineAfterTransientBubble()
            }
        }
        if let delay {
            scheduleTransientBubbleAutoDismiss(after: delay)
        }
    }

    private func handleQuickNoteCreated(_ record: QuickNoteRecord) {
        let state = context.stateMachine().state
        guard !state.isOuting, state != .dragged else { return }

        quickHubPanelController.hide()
        hideTransientBubble()
        transientBubbleKind = .noteCreated
        context.motionController().stopAll()
        context.stateScheduler().cancel()
        context.onClearStateEndDate()
        context.motionController().playPoseAnimation("idle", mirrored: false, loops: true) {
            context.catWindow().setImage(
                context.renderer().namedImage(for: .dialogue, filenamePrefix: "stand"),
                mirrored: false
            )
        }
        context.catWindow().show(at: context.clampedCatPoint(context.stateMachine().position))
        context.catWindow().showBubble(
            message: "备忘录《\(record.title)》已存进系统备忘录啦喵~",
            primaryTitle: "好哒"
        ) { [weak self] in
            guard let self else { return }
            self.hideTransientBubble()
            self.resumeDailyRoutineAfterTransientBubble()
        }
        scheduleTransientBubbleAutoDismiss(after: 4)
    }

    private func scheduleTransientBubbleAutoDismiss(after delay: TimeInterval) {
        bubbleAutoDismissTask?.cancel()
        bubbleAutoDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.autoDismissTransientBubble()
        }
    }

    private func autoDismissTransientBubble() {
        let dismissedKind = transientBubbleKind
        bubbleAutoDismissTask = nil
        guard dismissedKind == .pomodoro || dismissedKind == .noteCreated else { return }
        transientBubbleKind = nil
        context.catWindow().hideBubble()
        if dismissedKind == .noteCreated || healthCenterManager.pomodoroPhase == .idle {
            resumeDailyRoutineAfterTransientBubble()
        }
    }

    private func resumeDailyRoutineAfterTransientBubble() {
        switch context.stateMachine().state {
        case .outing, .dragged:
            return
        default:
            context.stateMachine().enterRandomLongDurationState()
        }
    }

    // MARK: - Kimi Chat -> Qiaoba Command Execution (All 4 Categories)

    func executeQiaobaCommands(_ commands: [QiaobaCommand]) -> [String] {
        var badges: [String] = []
        for command in commands {
            if let badge = executeSingleCommand(command) {
                badges.append(badge)
            }
        }
        return badges
    }

    private func executeSingleCommand(_ command: QiaobaCommand) -> String? {
        let state = context.stateMachine().state
        switch command {
        case .performAction(let kind):
            guard !state.isOuting, state != .dragged else { return "外出中暂不能表演" }
            quickHubPanelController.hide()
            if kind == .pet {
                context.onPetCat()
                return kind.badgeTitle
            }
            if let action = kind.spontaneousAction {
                context.onTriggerSpontaneousAction(action, 5.2)
                return kind.badgeTitle
            }
            return nil

        case .walk:
            guard !state.isOuting, state != .dragged else { return "外出中" }
            hideTransientBubble()
            context.stateMachine().enterWalking()
            return "开始巡逻散步"

        case .rest:
            guard !state.isOuting, state != .dragged else { return "外出中" }
            hideTransientBubble()
            context.stateMachine().enterResting()
            return "原地趴好休息"

        case .setScreenEdges(let enabled):
            context.onSetScreenEdgesEnabled(enabled)
            return enabled ? "开启屏幕边缘爬行" : "回到 Dock 栏"

        case .adjustScale(let delta, let explicitPercent):
            let applied = context.onAdjustCatScale(delta, explicitPercent)
            return "体型调为 \(applied)%"

        case .say(let line):
            guard !state.isOuting else { return "外出中无法喊话" }
            showActionWhisper(line, duration: 5.0)
            return "气泡喊话"

        case .outingStart:
            context.onBeginOuting()
            return "发起外出"

        case .outingRecall:
            context.onRecallOuting()
            return "召回乔巴"

        case .pomodoroStart:
            healthCenterManager.startPomodoroFocus()
            return "开启番茄专注"

        case .pomodoroBreak:
            healthCenterManager.startPomodoroBreak()
            return "进入番茄休息"

        case .pomodoroStop:
            healthCenterManager.stopPomodoro()
            return "停止番茄钟"

        case .healthCheckIn(let kind):
            healthCenterManager.completeReminder(kind)
            if let legacy = Self.legacyReminderType(for: kind) {
                context.usageSessionTracker().recordCompletedReminder(legacy)
            }
            context.onSaveBackup()
            context.catWindow().emitReactionSymbol("✨", color: .systemMint)
            return "\(kind.title)已打卡"

        case .healthRemind(let kind):
            healthCenterManager.triggerNow(kind)
            return "触发\(kind.title)提醒"

        case .createNote(let title, let body):
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    let record = try await self.notesService.createNote(
                        title: title,
                        body: body,
                        folderName: nil,
                        openAfterCreate: false
                    )
                    self.handleQuickNoteCreated(record)
                } catch {
                    self.showActionWhisper("写备忘录失败：\(error.localizedDescription)", duration: 4.5)
                }
            }
            return "写入备忘录《\(title)》"

        case .openPanel(let panel):
            switch panel {
            case .note: openQuickNote()
            case .launcher: openAppLauncher()
            case .health: openHealthCenter()
            case .settings: context.onShowSettings()
            case .quickHub: toggleQuickHub()
            }
            return panel.badgeTitle

        case .launchApp(let query):
            if let launchedName = launchAppMatching(query) {
                return "打开 \(launchedName)"
            }
            openAppLauncher()
            return "未匹配「\(query)」，已打开启动台"
        }
    }

    private func launchAppMatching(_ query: String) -> String? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()

        // 1. Check user's configured AppShortcutStore first.
        if let shortcut = appShortcutStore.shortcuts.first(where: {
            $0.name.lowercased().contains(lower) || lower.contains($0.name.lowercased())
        }) {
            _ = appShortcutStore.launch(shortcut)
            return shortcut.name
        }

        // 2. Fallback to common macOS app aliases / /Applications match.
        let aliasMap: [String: String] = [
            "微信": "WeChat", "wechat": "WeChat",
            "备忘录": "Notes", "notes": "Notes",
            "终端": "Terminal", "terminal": "Terminal",
            "访达": "Finder", "finder": "Finder",
            "safari": "Safari", "浏览器": "Safari",
            "音乐": "Music", "music": "Music",
            "日历": "Calendar", "calendar": "Calendar",
            "邮件": "Mail", "mail": "Mail",
            "计算器": "Calculator", "calculator": "Calculator",
            "提醒事项": "Reminders", "reminders": "Reminders",
            "chrome": "Google Chrome", "vscode": "Visual Studio Code",
            "cursor": "Cursor", "xcode": "Xcode"
        ]
        let candidateName = aliasMap[lower] ?? trimmed
        let searchPaths = [
            "/Applications/\(candidateName).app",
            "/System/Applications/\(candidateName).app",
            "/System/Applications/Utilities/\(candidateName).app",
            NSHomeDirectory() + "/Applications/\(candidateName).app"
        ]
        for path in searchPaths where FileManager.default.fileExists(atPath: path) {
            let url = URL(fileURLWithPath: path)
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
            return candidateName
        }
        return nil
    }
}
