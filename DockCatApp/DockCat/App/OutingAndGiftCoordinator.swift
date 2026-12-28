import AppKit
import UniformTypeIdentifiers

/// Owns Qiaoba's outing lifecycle (duration prompt, timers, wake resolution, rewards, recall),
/// gift-code redemption windows, and user-data backup restore flows.
@MainActor
final class OutingAndGiftCoordinator {
    struct Context {
        var settings: () -> AppSettings
        var updateSettings: ((inout AppSettings) -> Void) -> Void
        var strings: () -> AppStrings
        var collectableInventory: () -> CollectableInventory
        var updateCollectableInventory: ((inout CollectableInventory) -> Void) -> Void
        var outingCatalog: () -> OutingCatalog
        var renderer: () -> PoseRenderer
        var catWindow: () -> CatWindowController
        var motionController: () -> CatMotionController
        var stateMachine: () -> CatStateMachine
        var usageSessionTracker: () -> UsageSessionTracker
        var settingsWindowController: () -> SettingsWindowController
        var clampedCatPoint: (CGPoint) -> CGPoint
        var startPositionAnchor: () -> CGPoint
        var onSaveBackup: () -> Void
        var onClearCachesForAway: () -> Void
    }

    private let context: Context
    private let settingsStore: SettingsStore
    private let usageStatisticsStore: UsageStatisticsStore
    private let collectableInventoryStore: CollectableInventoryStore
    private let userDataBackupStore: UserDataBackupStore
    private let giftCodeRedeemer = GiftCodeRedeemer()
    private let outingWakeResolver = OutingWakeResolver()

    private var outingTimer: Timer?
    private var pendingOutingDuration: TimeInterval?
    private var pendingOutingReturnReward: OutingReward?
    private var giftCodeInputWindow: NSWindow?
    private var giftCodeSuccessWindow: NSWindow?
    private var giftCodeCallbackTargets: [OutingCallbackTarget] = []

    init(
        context: Context,
        settingsStore: SettingsStore,
        usageStatisticsStore: UsageStatisticsStore,
        collectableInventoryStore: CollectableInventoryStore,
        userDataBackupStore: UserDataBackupStore
    ) {
        self.context = context
        self.settingsStore = settingsStore
        self.usageStatisticsStore = usageStatisticsStore
        self.collectableInventoryStore = collectableInventoryStore
        self.userDataBackupStore = userDataBackupStore
    }

    func stop() {
        outingTimer?.invalidate()
        outingTimer = nil
    }

    func clearInterruptedOutingIfNeeded() {
        guard case .outing = context.stateMachine().state else { return }
        context.updateSettings {
            $0.activeOutingEndDate = nil
            $0.activeOutingDuration = nil
        }
        settingsStore.save(context.settings())
        pendingOutingDuration = nil
        pendingOutingReturnReward = nil
    }

    // MARK: - Outing State Phases

    func applyOutingPhase(_ phase: OutingPhase) {
        let catWindow = context.catWindow()
        let renderer = context.renderer()
        let stateMachine = context.stateMachine()

        switch phase {
        case .asking:
            let pose = renderer.randomPose(for: .dialogue)
            catWindow.setImage(pose.image, mirrored: pose.mirrored)
            catWindow.show(at: context.clampedCatPoint(stateMachine.position))
            askOutingDuration()
        case .confirmingDeparture:
            catWindow.show(at: context.clampedCatPoint(stateMachine.position))
            showOutingDepartureResponse()
        case .leaving:
            context.motionController().startOutingWalkOut()
        case .away:
            catWindow.hide()
            context.onClearCachesForAway()
        case .returning:
            context.motionController().startOutingWalkIn()
        case .returned:
            let pose = renderer.randomPose(for: .dialogue)
            catWindow.setImage(pose.image, mirrored: pose.mirrored)
            showOutingReturnBubble()
        }
    }

    func restoreActiveOutingIfNeeded() -> Bool {
        let settings = context.settings()
        guard settings.activeOutingEndDate != nil else { return false }

        context.stateMachine().restoreOutingAway()
        switch outingWakeResolver.resolution(
            endDate: settings.activeOutingEndDate,
            plannedDuration: settings.activeOutingDuration,
            defaultDuration: settings.defaultOutingDuration
        ) {
        case .noActiveOuting:
            return false
        case .reschedule(let remaining, let plannedDuration):
            scheduleOutingReturn(after: remaining, plannedDuration: plannedDuration)
        case .returnNow(let plannedDuration):
            returnFromOuting(drawReward: true, plannedDuration: plannedDuration)
        }
        return true
    }

    func resolveActiveOutingAfterWake() {
        switch context.stateMachine().state {
        case .outing(.leaving), .outing(.away):
            break
        default:
            return
        }

        let settings = context.settings()
        switch outingWakeResolver.resolution(
            endDate: settings.activeOutingEndDate,
            plannedDuration: settings.activeOutingDuration,
            defaultDuration: settings.defaultOutingDuration
        ) {
        case .noActiveOuting:
            return
        case .reschedule(let remaining, let plannedDuration):
            scheduleOutingReturn(after: remaining, plannedDuration: plannedDuration)
        case .returnNow(let plannedDuration):
            returnFromOuting(drawReward: true, plannedDuration: plannedDuration)
        }
    }

    func showRecallConfirmation() {
        guard case .outing(.away) = context.stateMachine().state else { return }
        let pose = context.renderer().randomPose(for: .dialogue)
        let catWindow = context.catWindow()
        let strings = context.strings()
        catWindow.setImage(pose.image, mirrored: pose.mirrored)
        catWindow.show(at: context.startPositionAnchor())
        catWindow.showBubble(
            message: strings.recallConfirmation(catName: context.settings().catName),
            primaryTitle: strings.confirm,
            secondaryTitle: strings.cancel,
            onPrimary: { [weak self] in
                guard let self else { return }
                self.context.catWindow().hideBubble()
                self.returnFromOuting(forceEvent: true)
            },
            onSecondary: { [weak self] in
                guard let self else { return }
                self.context.catWindow().hideBubble()
                self.context.catWindow().hide()
            }
        )
    }

    private func askOutingDuration() {
        let strings = context.strings()
        let settings = context.settings()
        context.catWindow().showInputBubble(
            message: strings.askOutingDuration(catName: settings.catName),
            value: "\(Int(settings.defaultOutingDuration / 60))",
            primaryTitle: strings.outingPrimary,
            secondaryTitle: strings.cancel,
            minuteUnit: strings.minuteUnit,
            onPrimary: { [weak self] value in
                self?.confirmOuting(minutesText: value)
            },
            onSecondary: { [weak self] in
                guard let self else { return }
                self.context.catWindow().hideBubble()
                self.context.stateMachine().enterRandomLongDurationState()
            }
        )
    }

    private func confirmOuting(minutesText: String) {
        let minutes = max(1, Int(minutesText) ?? Int(context.settings().defaultOutingDuration / 60))
        pendingOutingDuration = TimeInterval(minutes * 60)
        context.stateMachine().confirmOuting()
    }

    private func showOutingDepartureResponse() {
        let strings = context.strings()
        context.catWindow().showBubble(
            message: strings.outingDeparture(settings: context.settings()),
            primaryTitle: strings.ok,
            onPrimary: { [weak self] in
                self?.startConfirmedOuting()
            }
        )
    }

    private func startConfirmedOuting() {
        guard let duration = pendingOutingDuration else { return }
        context.catWindow().hideBubble()
        context.updateSettings {
            $0.activeOutingEndDate = Date().addingTimeInterval(duration)
            $0.activeOutingDuration = duration
        }
        settingsStore.save(context.settings())
        scheduleOutingReturn(after: duration, plannedDuration: duration)
        pendingOutingDuration = nil
        context.stateMachine().departOuting()
    }

    private func returnFromOuting(
        drawReward: Bool = false,
        forceEvent: Bool = false,
        plannedDuration: TimeInterval? = nil
    ) {
        outingTimer?.invalidate()
        let settings = context.settings()
        if forceEvent {
            prepareOutingReturnEvent()
        } else if drawReward {
            prepareOutingReturnReward(
                plannedDuration: plannedDuration ?? settings.activeOutingDuration ?? settings.defaultOutingDuration
            )
        } else {
            pendingOutingReturnReward = nil
        }
        context.updateSettings {
            $0.activeOutingEndDate = nil
            $0.activeOutingDuration = nil
        }
        settingsStore.save(context.settings())
        context.stateMachine().returnFromOuting()
    }

    private func scheduleOutingReturn(after interval: TimeInterval, plannedDuration: TimeInterval) {
        outingTimer?.invalidate()
        let delay = max(0.1, interval)
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.returnFromOuting(drawReward: true, plannedDuration: plannedDuration)
            }
        }
        timer.tolerance = min(5.0, delay * 0.05)
        RunLoop.main.add(timer, forMode: .common)
        outingTimer = timer
    }

    private func prepareOutingReturnReward(plannedDuration: TimeInterval) {
        let generator = OutingRewardGenerator(catalog: context.outingCatalog())
        guard let reward = generator.reward(forOutingDuration: plannedDuration) else {
            pendingOutingReturnReward = nil
            return
        }
        recordOutingReward(reward)
    }

    private func prepareOutingReturnEvent() {
        let generator = OutingRewardGenerator(catalog: context.outingCatalog())
        guard let reward = generator.eventReward() else {
            pendingOutingReturnReward = nil
            return
        }
        recordOutingReward(reward)
    }

    private func recordOutingReward(_ reward: OutingReward) {
        pendingOutingReturnReward = reward
        switch reward {
        case .event:
            if context.collectableInventory().recentNewCollectableID != nil {
                context.updateCollectableInventory { $0.clearRecentNewMarker() }
                collectableInventoryStore.save(context.collectableInventory())
            }
            context.usageSessionTracker().recordOutingEvent()
        case .collectable(let collectable):
            context.updateCollectableInventory { _ = $0.recordCollectable(collectable.id) }
            collectableInventoryStore.save(context.collectableInventory())
            context.usageSessionTracker().recordOutingCollectable()
        }
    }

    private func showOutingReturnBubble() {
        let strings = context.strings()
        let salutation = context.settings().userSalutation
        let catWindow = context.catWindow()

        switch pendingOutingReturnReward {
        case .event(let event):
            catWindow.showBubble(
                message: strings.outingReturnEvent(salutation: salutation, event: event),
                primaryTitle: strings.welcomeBack,
                onPrimary: { [weak self] in self?.finishOutingReturn() }
            )
        case .collectable(let collectable):
            catWindow.showImageBubble(
                message: strings.outingReturnCollectable(salutation: salutation),
                image: collectableImage(collectable),
                imageTitle: strings.collectableName(collectable),
                primaryTitle: strings.receiveGift,
                onPrimary: { [weak self] in self?.finishOutingReturn() }
            )
        case nil:
            catWindow.showBubble(
                message: strings.outingReturnPlain(salutation: salutation),
                primaryTitle: strings.welcomeBack,
                onPrimary: { [weak self] in self?.finishOutingReturn() }
            )
        }
    }

    private func finishOutingReturn() {
        pendingOutingReturnReward = nil
        context.catWindow().hideBubble()
        context.stateMachine().welcomeBack()
        context.onSaveBackup()
    }

    func collectableImage(_ collectable: OutingCollectable) -> NSImage? {
        NSImage(contentsOf: context.outingCatalog().imageURL(for: collectable))
    }

    // MARK: - User Data Backup Restore

    func beginUserDataRestore() {
        guard confirmUserDataRestore() else { return }
        let strings = context.strings()

        let panel = NSOpenPanel()
        panel.title = strings.restoreDataChooseFileTitle
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.json]
        panel.directoryURL = userDataBackupStore.backupDirectoryURL

        let response = panel.runModal()
        guard response == .OK, let url = panel.url else { return }

        do {
            let result = try userDataBackupStore.restoreData(from: url, outingCatalog: context.outingCatalog())
            applyUserDataRestore(result)
            showUserDataRestoreSuccess(skippedCollectableNames: result.skippedCollectableNames)
        } catch {
            DockCatLog.app.error("Failed to restore user data backup: \(error.localizedDescription)")
            showAlert(title: strings.restoreDataFailureTitle, message: strings.restoreDataInvalidFileMessage)
        }
    }

    private func confirmUserDataRestore() -> Bool {
        let strings = context.strings()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = strings.restoreDataConfirmTitle
        alert.informativeText = strings.restoreDataConfirmMessage
        alert.addButton(withTitle: strings.settingsRestoreData)
        alert.addButton(withTitle: strings.alertCancel)
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func applyUserDataRestore(_ result: UserDataRestoreResult) {
        context.updateCollectableInventory { $0 = result.collectableInventory }
        collectableInventoryStore.save(result.collectableInventory)
        usageStatisticsStore.save(result.usageStatistics)
        context.usageSessionTracker().replaceStatistics(result.usageStatistics)
        context.settingsWindowController().update(usageStatistics: context.usageSessionTracker().snapshot)
        context.settingsWindowController().update(collectableInventory: result.collectableInventory)
        context.onSaveBackup()
    }

    private func showUserDataRestoreSuccess(skippedCollectableNames: [String]) {
        let strings = context.strings()
        var message = strings.restoreDataSuccessMessage
        if !skippedCollectableNames.isEmpty {
            message += "\n\n\(strings.restoreDataSkippedCollectablesHeader)\n"
            message += skippedCollectableNames.map { "• \($0)" }.joined(separator: "\n")
        }
        showAlert(title: strings.restoreDataSuccessTitle, message: message)
    }

    // MARK: - Gift Code Redemption

    func beginGiftCodeRedemption(language: AppLanguage) {
        showGiftCodeInputWindow(language: language)
    }

    private func redeemGiftCode(_ code: String, language: AppLanguage) {
        let codeStrings = AppStrings(language: language)
        let catalog = context.outingCatalog()
        guard let collectableID = giftCodeRedeemer.collectableID(for: code, in: catalog),
              let collectable = catalog.collectables.first(where: { $0.id == collectableID })
        else {
            showAlert(title: codeStrings.giftCodeInvalidTitle, message: "", okTitle: codeStrings.assetPackAlertOK)
            return
        }

        context.updateCollectableInventory { _ = $0.recordCollectable(collectable.id) }
        collectableInventoryStore.save(context.collectableInventory())
        context.settingsWindowController().update(collectableInventory: context.collectableInventory())
        context.onSaveBackup()
        showGiftCodeSuccess(collectable, language: language)
    }

    private func showGiftCodeInputWindow(language: AppLanguage) {
        giftCodeInputWindow?.close()
        giftCodeInputWindow = nil
        giftCodeCallbackTargets.removeAll()
        let codeStrings = AppStrings(language: language)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 292, height: 150),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.title = codeStrings.settingsRedeemGiftCode
        window.isReleasedWhenClosed = false
        window.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2)
        window.collectionBehavior = [.canJoinAllSpaces]
        window.center()

        let contentView = NSView()
        window.contentView = contentView

        let titleLabel = NSTextField(labelWithString: codeStrings.giftCodeInputTitle)
        titleLabel.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        titleLabel.alignment = .center

        let subtitleLabel = NSTextField(labelWithString: codeStrings.giftCodeInputSubtitle)
        subtitleLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.alignment = .center

        let codeField = NSTextField(string: "")
        codeField.isEditable = true
        codeField.isSelectable = true
        codeField.usesSingleLineMode = true

        let cancelButton = NSButton(title: codeStrings.alertCancel, target: nil, action: nil)
        cancelButton.bezelStyle = .rounded
        cancelButton.keyEquivalent = "\u{1b}"

        let submitButton = NSButton(title: codeStrings.giftCodeSubmit, target: nil, action: nil)
        submitButton.bezelStyle = .rounded
        submitButton.keyEquivalent = "\r"

        let buttonRow = NSStackView(views: [cancelButton, submitButton])
        buttonRow.orientation = .horizontal
        buttonRow.alignment = .centerY
        buttonRow.distribution = .fillEqually
        buttonRow.spacing = 10

        for view in [titleLabel, subtitleLabel, codeField, buttonRow] {
            view.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(view)
        }

        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 14),
            titleLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
            titleLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),
            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 4),
            subtitleLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
            subtitleLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),
            codeField.topAnchor.constraint(equalTo: subtitleLabel.bottomAnchor, constant: 10),
            codeField.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            codeField.widthAnchor.constraint(equalToConstant: 176),
            buttonRow.topAnchor.constraint(equalTo: codeField.bottomAnchor, constant: 14),
            buttonRow.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            buttonRow.widthAnchor.constraint(equalToConstant: 184),
            buttonRow.heightAnchor.constraint(equalToConstant: 28)
        ])

        let cancelTarget = OutingCallbackTarget { [weak self] in
            window.close()
            self?.giftCodeInputWindow = nil
            self?.giftCodeCallbackTargets.removeAll()
        }
        let submitTarget = OutingCallbackTarget { [weak self] in
            let code = codeField.stringValue
            window.close()
            self?.giftCodeInputWindow = nil
            self?.giftCodeCallbackTargets.removeAll()
            self?.redeemGiftCode(code, language: language)
        }
        giftCodeCallbackTargets = [cancelTarget, submitTarget]
        cancelButton.target = cancelTarget
        cancelButton.action = #selector(OutingCallbackTarget.invoke)
        submitButton.target = submitTarget
        submitButton.action = #selector(OutingCallbackTarget.invoke)

        giftCodeInputWindow = window
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(codeField)
        NSApp.activate(ignoringOtherApps: true)
        window.orderFrontRegardless()
    }

    private func showGiftCodeSuccess(_ collectable: OutingCollectable, language: AppLanguage) {
        giftCodeSuccessWindow?.close()
        let codeStrings = AppStrings(language: language)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 204),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.title = codeStrings.settingsRedeemGiftCode
        window.isReleasedWhenClosed = false
        window.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2)
        window.collectionBehavior = [.canJoinAllSpaces]
        window.center()

        let contentView = NSView()
        window.contentView = contentView

        let titleLabel = NSTextField(labelWithString: codeStrings.giftCodeSuccessTitle)
        titleLabel.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        titleLabel.alignment = .center

        let imageView = NSImageView()
        imageView.image = collectableImage(collectable)
        imageView.imageScaling = .scaleProportionallyUpOrDown

        let nameLabel = NSTextField(labelWithString: codeStrings.collectableName(collectable))
        nameLabel.alignment = .center
        nameLabel.font = .systemFont(ofSize: NSFont.systemFontSize)
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.maximumNumberOfLines = 1

        let okButton = NSButton(title: codeStrings.giftCodeDone, target: nil, action: nil)
        okButton.bezelStyle = .rounded
        okButton.keyEquivalent = "\r"

        for view in [titleLabel, imageView, nameLabel, okButton] {
            view.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(view)
        }

        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 16),
            titleLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 18),
            titleLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -18),
            imageView.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 10),
            imageView.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            imageView.widthAnchor.constraint(equalToConstant: 80),
            imageView.heightAnchor.constraint(equalToConstant: 80),
            nameLabel.topAnchor.constraint(equalTo: imageView.bottomAnchor, constant: 4),
            nameLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 18),
            nameLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -18),
            okButton.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 16),
            okButton.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            okButton.widthAnchor.constraint(equalToConstant: 96)
        ])

        let okTarget = OutingCallbackTarget { [weak self] in
            window.close()
            self?.giftCodeSuccessWindow = nil
            self?.giftCodeCallbackTargets.removeAll()
        }
        giftCodeCallbackTargets.append(okTarget)
        okButton.target = okTarget
        okButton.action = #selector(OutingCallbackTarget.invoke)

        giftCodeSuccessWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        window.orderFrontRegardless()
    }

    private func showAlert(title: String, message: String, okTitle: String? = nil) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = title
        if !message.isEmpty {
            alert.informativeText = message
        }
        alert.addButton(withTitle: okTitle ?? context.strings().assetPackAlertOK)
        alert.runModal()
    }

#if DEBUG
    func showDebugOutingGiftPreviewIfRequested() -> Bool {
        guard let collectableID = debugOutingGiftPreviewID() else { return false }
        guard let collectable = context.outingCatalog().collectables.first(where: { $0.id == collectableID }) else {
            DockCatLog.app.warning("Debug outing gift preview collectable not found: \(collectableID)")
            return false
        }
        let pose = context.renderer().randomPose(for: .dialogue)
        let point = context.startPositionAnchor()
        let catWindow = context.catWindow()
        let strings = context.strings()
        context.stateMachine().updateVisiblePosition(point)
        catWindow.setImage(pose.image, mirrored: pose.mirrored)
        catWindow.show(at: point)
        catWindow.showImageBubble(
            message: strings.outingReturnCollectable(salutation: context.settings().userSalutation),
            image: collectableImage(collectable),
            imageTitle: strings.collectableName(collectable),
            primaryTitle: strings.receiveGift,
            onPrimary: { [weak self] in
                self?.context.catWindow().hideBubble()
            }
        )
        RuntimeDiagnostics.record("debug outing gift preview collectableID=\(collectableID)")
        return true
    }

    private func debugOutingGiftPreviewID() -> String? {
        let arguments = ProcessInfo.processInfo.arguments
        let flag = "--preview-outing-gift"
        for (index, argument) in arguments.enumerated() {
            if argument == flag, arguments.indices.contains(index + 1) {
                return arguments[index + 1]
            }
            if argument.hasPrefix("\(flag)=") {
                let value = String(argument.dropFirst(flag.count + 1))
                return value.isEmpty ? nil : value
            }
        }
        return nil
    }
#endif
}

private final class OutingCallbackTarget: NSObject {
    private let callback: () -> Void

    init(_ callback: @escaping () -> Void) {
        self.callback = callback
    }

    @objc func invoke() {
        callback()
    }
}
