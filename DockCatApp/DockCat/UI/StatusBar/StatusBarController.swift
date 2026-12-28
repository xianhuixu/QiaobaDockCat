import AppKit
import Combine

struct StatusBarShortcutItem: Identifiable {
    let id: UUID
    let name: String
    let icon: NSImage?

    init(id: UUID = UUID(), name: String, icon: NSImage? = nil) {
        self.id = id
        self.name = name
        self.icon = icon
    }
}

@MainActor
final class StatusBarController: NSObject, NSMenuDelegate {
    struct Callbacks {
        var onToggleQuickHub: () -> Void
        var onOpenKimi: () -> Void
        var onOpenQuickNote: () -> Void
        var onOpenAppLauncher: () -> Void
        var onOpenHealthCenter: () -> Void
        var onTogglePomodoro: () -> Void
        var onTriggerReminder: (HealthReminderKind) -> Void
        var onLaunchShortcutID: (UUID) -> Void
        var shortcutItemsProvider: () -> [StatusBarShortcutItem]
        var onBringCatToFront: () -> Void
        var onOpenSettings: () -> Void
        var onQuit: () -> Void

        init(
            onToggleQuickHub: @escaping () -> Void = {},
            onOpenKimi: @escaping () -> Void = {},
            onOpenQuickNote: @escaping () -> Void = {},
            onOpenAppLauncher: @escaping () -> Void = {},
            onOpenHealthCenter: @escaping () -> Void = {},
            onTogglePomodoro: @escaping () -> Void = {},
            onTriggerReminder: @escaping (HealthReminderKind) -> Void = { _ in },
            onLaunchShortcutID: @escaping (UUID) -> Void = { _ in },
            shortcutItemsProvider: @escaping () -> [StatusBarShortcutItem] = { [] },
            onBringCatToFront: @escaping () -> Void = {},
            onOpenSettings: @escaping () -> Void = {},
            onQuit: @escaping () -> Void = {}
        ) {
            self.onToggleQuickHub = onToggleQuickHub
            self.onOpenKimi = onOpenKimi
            self.onOpenQuickNote = onOpenQuickNote
            self.onOpenAppLauncher = onOpenAppLauncher
            self.onOpenHealthCenter = onOpenHealthCenter
            self.onTogglePomodoro = onTogglePomodoro
            self.onTriggerReminder = onTriggerReminder
            self.onLaunchShortcutID = onLaunchShortcutID
            self.shortcutItemsProvider = shortcutItemsProvider
            self.onBringCatToFront = onBringCatToFront
            self.onOpenSettings = onOpenSettings
            self.onQuit = onQuit
        }
    }

    private let callbacks: Callbacks
    private let healthManager: HealthCenterManager
    private let statusItem: NSStatusItem
    private let menu: NSMenu
    private var cancellables = Set<AnyCancellable>()
    private var lastTitle: String?
    private var lastImagePosition: NSControl.ImagePosition?
    private var lastToolTip: String?

    init(callbacks: Callbacks, healthManager: HealthCenterManager) {
        self.callbacks = callbacks
        self.healthManager = healthManager
        self.menu = NSMenu(title: "乔巴桌宠")
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        configureStatusItem()
        configureMenu()
        observeHealthManager()
        updateStatusItem()
    }

    // MARK: - NSStatusItem

    private func configureStatusItem() {
        guard let button = statusItem.button else { return }
        let symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        let image = NSImage(
            systemSymbolName: "pawprint.fill",
            accessibilityDescription: "乔巴桌宠"
        )?.withSymbolConfiguration(symbolConfiguration)
        image?.isTemplate = true
        button.image = image
        button.imagePosition = .imageLeading
        button.imageScaling = .scaleProportionallyDown
        button.title = ""
        button.font = NSFont.monospacedDigitSystemFont(
            ofSize: NSFont.smallSystemFontSize,
            weight: .medium
        )
        button.toolTip = "乔巴桌宠"
        button.setAccessibilityLabel("乔巴桌宠")
    }

    private func configureMenu() {
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
    }

    private func observeHealthManager() {
        Publishers.Merge4(
            healthManager.$pomodoroPhase.removeDuplicates().map { _ in () },
            healthManager.$pomodoroRemainingSeconds.removeDuplicates().map { _ in () },
            healthManager.$todayRecord.removeDuplicates().map { _ in () },
            healthManager.$suspensionReasons.removeDuplicates().map { _ in () }
        )
        .sink { [weak self] _ in
            self?.updateStatusItem()
        }
        .store(in: &cancellables)
    }

    private func updateStatusItem() {
        guard let button = statusItem.button else { return }
        let isRunning = healthManager.pomodoroPhase != .idle
        let remaining = healthManager.formattedPomodoroRemaining()

        let newTitle: String
        let newPosition: NSControl.ImagePosition
        let newToolTip: String
        let newA11y: String
        if isRunning {
            newTitle = remaining
            newPosition = .imageLeading
            let phaseTitle = healthManager.isSuspended
                ? "\(healthManager.suspensionStatusText)已暂停"
                : healthManager.pomodoroPhase.title
            newToolTip = "乔巴桌宠 · \(phaseTitle) · 剩余 \(remaining)"
            newA11y = "乔巴桌宠，\(phaseTitle)，剩余 \(remaining)"
        } else {
            newTitle = ""
            newPosition = .imageOnly
            newToolTip = "乔巴桌宠 · 今日健康 \(healthManager.totalCheckInsToday()) 次打卡"
            newA11y = "乔巴桌宠，今日健康 \(healthManager.totalCheckInsToday()) 次打卡"
        }

        if newTitle != lastTitle {
            button.title = newTitle
            lastTitle = newTitle
        }
        if newPosition != lastImagePosition {
            button.imagePosition = newPosition
            lastImagePosition = newPosition
        }
        if newToolTip != lastToolTip {
            button.toolTip = newToolTip
            button.setAccessibilityLabel(newA11y)
            lastToolTip = newToolTip
        }
    }

    // MARK: - NSMenuDelegate

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === self.menu else { return }
        rebuildMenu()
    }

    private func rebuildMenu() {
        menu.removeAllItems()

        let shortcuts = callbacks.shortcutItemsProvider()
        let record = healthManager.todayRecord
        let totalCheckIns = healthManager.totalCheckInsToday()
        let phase = healthManager.pomodoroPhase
        let focusMinutes = max(1, healthManager.config.pomodoroFocusMinutes)
        let breakMinutes = max(1, healthManager.config.pomodoroBreakMinutes)
        let isQuietNow = healthManager.config.quietHours.enabled
            && healthManager.isQuietHoursActive()

        let header = makeInfoItem("乔巴桌宠", imageName: "pawprint.fill")
        header.attributedTitle = NSAttributedString(
            string: "乔巴桌宠",
            attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold)]
        )
        menu.addItem(header)
        menu.addItem(makeActionItem(
            "乔巴快捷舱",
            action: #selector(toggleQuickHub),
            imageName: "sparkles"
        ))
        menu.addItem(makeActionItem(
            "和 Kimi 聊聊",
            action: #selector(openKimi),
            imageName: "bubble.left.fill"
        ))
        menu.addItem(makeActionItem(
            "写一条快速备忘录",
            action: #selector(openQuickNote),
            imageName: "note.text"
        ))
        menu.addItem(makeActionItem(
            "打开快捷软件启动器",
            action: #selector(openAppLauncher),
            imageName: "square.grid.2x2.fill"
        ))
        menu.addItem(.separator())

        if phase == .idle {
            menu.addItem(makeInfoItem(
                "番茄钟：准备就绪 · 专注 \(focusMinutes) 分钟 / 休息 \(breakMinutes) 分钟",
                imageName: "timer"
            ))
            menu.addItem(makeActionItem(
                "开始番茄专注（\(focusMinutes) 分钟）",
                action: #selector(togglePomodoro),
                imageName: "play.fill"
            ))
        } else {
            let phaseText = healthManager.isSuspended
                ? "\(healthManager.suspensionStatusText)·已暂停"
                : (phase == .focusing ? "专注中" : "休息中")
            menu.addItem(makeInfoItem(
                "番茄钟：\(phaseText) · 剩余 \(healthManager.formattedPomodoroRemaining()) · 今日已完成 \(record.pomodoroCompleted) 轮",
                imageName: "timer"
            ))
            menu.addItem(makeActionItem(
                phase == .focusing ? "停止当前专注" : "停止休息",
                action: #selector(togglePomodoro),
                imageName: "stop.fill"
            ))
        }

        let syncNote = healthManager.isSuspended ? " · \(healthManager.suspensionStatusText)暂停提醒" : (isQuietNow ? " · 安静时段中" : "")
        let checkInSummary = "今日健康打卡：\(totalCheckIns) 次\(syncNote)"
        menu.addItem(makeInfoItem(checkInSummary, imageName: "heart.fill"))
        menu.addItem(makeInfoItem(makeTodayBreakdown(record)))
        menu.addItem(.separator())

        let remindersItem = NSMenuItem(title: "立即提醒", action: nil, keyEquivalent: "")
        remindersItem.image = menuSymbolImage("bell.fill")
        remindersItem.submenu = makeReminderMenu()
        menu.addItem(remindersItem)
        menu.addItem(makeActionItem(
            "打开健康中心",
            action: #selector(openHealthCenter),
            imageName: "heart.fill"
        ))
        menu.addItem(.separator())

        let shortcutsItem = NSMenuItem(title: "快捷软件", action: nil, keyEquivalent: "")
        shortcutsItem.image = menuSymbolImage("square.grid.2x2.fill")
        shortcutsItem.submenu = makeShortcutMenu(shortcuts)
        menu.addItem(shortcutsItem)
        menu.addItem(makeActionItem(
            "打开快捷软件启动器",
            action: #selector(openAppLauncher),
            imageName: "square.grid.2x2.fill"
        ))
        menu.addItem(.separator())

        menu.addItem(makeActionItem(
            "把乔巴叫到前台",
            action: #selector(bringCatToFront),
            imageName: "macwindow"
        ))
        menu.addItem(makeActionItem(
            "设置…",
            action: #selector(openSettings),
            imageName: "gearshape.fill",
            keyEquivalent: ","
        ))
        menu.addItem(.separator())
        menu.addItem(makeActionItem(
            "退出乔巴桌宠",
            action: #selector(quit),
            imageName: "power",
            keyEquivalent: "q"
        ))
    }

    private func makeReminderMenu() -> NSMenu {
        let submenu = NSMenu(title: "立即提醒")
        submenu.autoenablesItems = false
        for kind in HealthReminderKind.allCases {
            let item = NSMenuItem(
                title: "\(kind.title)提醒",
                action: #selector(triggerReminder(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.image = menuSymbolImage(kind.symbolName)
            item.representedObject = kind.rawValue
            submenu.addItem(item)
        }
        return submenu
    }

    private func makeShortcutMenu(_ shortcuts: [StatusBarShortcutItem]) -> NSMenu {
        let submenu = NSMenu(title: "快捷软件")
        submenu.autoenablesItems = false
        guard !shortcuts.isEmpty else {
            let emptyItem = NSMenuItem(
                title: "还没有添加快捷软件",
                action: nil,
                keyEquivalent: ""
            )
            emptyItem.isEnabled = false
            submenu.addItem(emptyItem)
            return submenu
        }

        for shortcut in shortcuts {
            let item = NSMenuItem(
                title: shortcut.name,
                action: #selector(launchShortcut(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = shortcut.id.uuidString
            if let icon = shortcut.icon {
                let image = (icon.copy() as? NSImage) ?? icon
                image.size = NSSize(width: 16, height: 16)
                item.image = image
            }
            submenu.addItem(item)
        }
        return submenu
    }

    private func makeInfoItem(_ title: String, imageName: String? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        if let imageName {
            item.image = menuSymbolImage(imageName)
        }
        return item
    }

    private func makeActionItem(
        _ title: String,
        action: Selector,
        imageName: String? = nil,
        keyEquivalent: String = ""
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: keyEquivalent)
        item.target = self
        if let imageName {
            item.image = menuSymbolImage(imageName)
        }
        return item
    }

    private func menuSymbolImage(_ name: String) -> NSImage? {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        image?.isTemplate = true
        return image
    }

    private func makeTodayBreakdown(_ record: DailyHealthRecord) -> String {
        let parts = HealthReminderKind.allCases.map { kind in
            "\(shortTitle(for: kind)) \(record.count(for: kind))"
        }
        return parts.joined(separator: "  ·  ")
    }

    private func shortTitle(for kind: HealthReminderKind) -> String {
        switch kind {
        case .water: return "喝水"
        case .movement: return "起身"
        case .eyeRest: return "护眼"
        case .neckStretch: return "肩颈"
        case .postureBreath: return "呼吸"
        case .custom: return "自定义"
        }
    }

    // MARK: - Actions

    @objc private func toggleQuickHub() {
        callbacks.onToggleQuickHub()
    }

    @objc private func openKimi() {
        callbacks.onOpenKimi()
    }

    @objc private func openQuickNote() {
        callbacks.onOpenQuickNote()
    }

    @objc private func openAppLauncher() {
        callbacks.onOpenAppLauncher()
    }

    @objc private func openHealthCenter() {
        callbacks.onOpenHealthCenter()
    }

    @objc private func togglePomodoro() {
        callbacks.onTogglePomodoro()
    }

    @objc private func triggerReminder(_ sender: NSMenuItem) {
        guard let rawValue = sender.representedObject as? String,
              let kind = HealthReminderKind(rawValue: rawValue) else { return }
        callbacks.onTriggerReminder(kind)
    }

    @objc private func launchShortcut(_ sender: NSMenuItem) {
        guard let rawValue = sender.representedObject as? String,
              let id = UUID(uuidString: rawValue) else { return }
        callbacks.onLaunchShortcutID(id)
    }

    @objc private func bringCatToFront() {
        callbacks.onBringCatToFront()
    }

    @objc private func openSettings() {
        callbacks.onOpenSettings()
    }

    @objc private func quit() {
        callbacks.onQuit()
    }
}
