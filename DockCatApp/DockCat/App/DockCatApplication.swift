import AppKit

@MainActor
final class DockCatApplication: NSObject, NSApplicationDelegate {
    private let settingsStore = SettingsStore()
    private let usageStatisticsStore = UsageStatisticsStore()
    private let collectableInventoryStore = CollectableInventoryStore()
    private let userDataBackupStore = UserDataBackupStore()
    private let outingCatalogLoader = OutingCatalogLoader()
    private let assetLoader = AssetPackLoader()
    private let stateScheduler = StateScheduler()
    private let dockObserver = DockObserver()
    private let appIconStore = AppIconStore()
    private let iconController = AppIconController()
    private let menuCoordinator = AppMenuCoordinator()
    private let behaviorDirector = CatBehaviorDirector()
    private let typingQuietMonitor = TypingQuietMonitor()
    private var lastSleepCornerIsLeft: Bool?
    private var nextActionShouldWhisper = false

    private var settings: AppSettings = .defaults
    private var activitySpace = DockGeometry.currentActivitySpace(
        activityDisplayID: AppSettings.defaults.activityDisplayID,
        startPositionPercent: AppSettings.defaults.startPositionPercent
    )
    private var outingCatalog: OutingCatalog = .empty
    private var collectableInventory: CollectableInventory = .empty
    private var defaultAssetPack: CatAssetPack!
    private var assetPack: CatAssetPack!
    private var renderer: PoseRenderer!
    private var catWindow: CatWindowController!
    private var interactionController: CatInteractionController!
    private var stateMachine: CatStateMachine!
    private var settingsWindowController: SettingsWindowController!
    private var usageSessionTracker: UsageSessionTracker!
    private var motionController: CatMotionController!
    private var outingCoordinator: OutingAndGiftCoordinator!
    private var companionCoordinator: CompanionExperienceCoordinator!
    private var memoryPressureSource: DispatchSourceMemoryPressure?
    private var startupTimer: Timer?
    private var stateEndDate: Date?
    private var shouldUseStartPositionForNextTransition = false

    private var strings: AppStrings {
        AppStrings(language: settings.language)
    }

    // MARK: - NSApplicationDelegate

    func applicationDidFinishLaunching(_ notification: Notification) {
        RuntimeDiagnostics.record("applicationDidFinishLaunching")
        settings = settingsStore.load()
        activitySpace = currentActivitySpace()
        outingCatalog = outingCatalogLoader.loadCatalog()
        collectableInventory = collectableInventoryStore.load()
        configureUsageSessionTracker()

        assetLoader.prepareCustomPacksDirectory(refreshDefaultPackBackup: true)
        defaultAssetPack = assetLoader.loadDefaultPack()
        assetPack = assetLoader.loadSelectedPack(selectedID: settings.selectedAssetPackID)
        RuntimeDiagnostics.record("loaded assetPack id=\(assetPack.id) root=\(assetPack.rootURL.path)")

        iconController.updateIconSource(appIconStore.prepareActiveIconSource(selectedPack: assetPack))
        iconController.applyPersistentFileIconIfNeeded()

        renderer = PoseRenderer(pack: assetPack, fallbackPack: defaultAssetPack)
        renderer.updateDecodeBudget(
            scalePercent: settings.catScalePercent,
            backingScale: NSScreen.main?.backingScaleFactor ?? 2.0
        )

        catWindow = CatWindowController()
        settingsWindowController = SettingsWindowController(
            store: settingsStore,
            settings: settings,
            usageStatistics: usageSessionTracker.snapshot,
            outingCatalog: outingCatalog,
            collectableInventory: collectableInventory,
            dialogueImage: nil
        )
        configureSettingsAssetPackActions()
        catWindow.setLogicalCanvasSize(renderer.logicalCanvasSize)
        catWindow.setImageScale(percent: settings.catScalePercent)

        configureStateMachine()
        configureMotionController()
        configureCoordinators()
        configureMemoryPressureMonitor()
        // Pre-decode only immediate startup clips so cold-start RAM & CPU stay ultra-low.
        renderer.predecodeAnimations(["walk", "idle"])

        configureInteraction()
        configureMenus()
        configureDockObserver()
        RuntimeDiagnostics.record("activitySpace frame=\(activitySpace.screenFrame) visible=\(activitySpace.visibleFrame) edge=\(activitySpace.dockEdge) entrance=\(activitySpace.entrancePoint)")

        iconController.showSleepIcon()
        catWindow.hide()
        companionCoordinator.configure()

#if DEBUG
        if outingCoordinator.showDebugOutingGiftPreviewIfRequested() {
            return
        }
#endif
        if !outingCoordinator.restoreActiveOutingIfNeeded() {
            scheduleStartupStretch()
        }
        configureBehaviorDirector()
        configureTypingQuietMonitor()
    }

    func applicationWillTerminate(_ notification: Notification) {
        iconController.showSleepIcon()
        outingCoordinator?.clearInterruptedOutingIfNeeded()
        outingCoordinator?.stop()
        companionCoordinator?.stop()
        behaviorDirector.pause()
        typingQuietMonitor.stop()
        memoryPressureSource?.cancel()
        memoryPressureSource = nil
        startupTimer?.invalidate()
        motionController?.stopAll()
        usageSessionTracker?.stop()
        removeUsageSessionObservers()
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        menuCoordinator.applicationDockMenu(sender)
    }

    // MARK: - Setup & Wiring

    private func configureStateMachine() {
        stateMachine = CatStateMachine(
            initialPosition: startPositionAnchor(),
            entranceProvider: { [weak self] in
                guard let self else { return .zero }
                return self.startPositionAnchor()
            },
            walkingDurationRange: durationRange(
                minimum: settings.walkDurationMinimum,
                maximum: settings.walkDurationMaximum,
                fallback: AppSettings.defaults.walkDurationMinimum ... AppSettings.defaults.walkDurationMaximum
            ),
            restingDurationRange: durationRange(
                minimum: settings.restDurationMinimum,
                maximum: settings.restDurationMaximum,
                fallback: AppSettings.defaults.restDurationMinimum ... AppSettings.defaults.restDurationMaximum
            )
        )
        stateMachine.onTransition = { [weak self] _, newState in
            self?.stateScheduler.cancel()
            self?.motionController?.stopAll()
            self?.stateEndDate = nil
            self?.applyState(newState)
        }
        stateMachine.onDurationScheduled = { [weak self] state, duration in
            self?.stateEndDate = Date().addingTimeInterval(duration)
            self?.stateScheduler.schedule(after: duration) { [weak self] in
                self?.stateMachine.finishScheduledState(state)
            }
        }
    }

    private func configureMotionController() {
        motionController = CatMotionController(
            renderer: renderer,
            assetPack: assetPack,
            catWindow: catWindow,
            stateMachine: stateMachine,
            settingsProvider: { [weak self] in self?.settings ?? .defaults },
            activitySpaceProvider: { [weak self] in
                self?.activitySpace ?? DockGeometry.currentActivitySpace(
                    activityDisplayID: AppSettings.defaults.activityDisplayID,
                    startPositionPercent: AppSettings.defaults.startPositionPercent
                )
            },
            clampedPointProvider: { [weak self] point in
                self?.clampedCatPoint(point) ?? point
            },
            outingReturnTargetProvider: { [weak self] in
                self?.startPositionAnchor() ?? .zero
            }
        )
    }

    private func configureCoordinators() {
        outingCoordinator = OutingAndGiftCoordinator(
            context: .init(
                settings: { [weak self] in self?.settings ?? .defaults },
                updateSettings: { [weak self] mutate in
                    guard let self else { return }
                    mutate(&self.settings)
                },
                strings: { [weak self] in self?.strings ?? AppStrings(language: .chinese) },
                collectableInventory: { [weak self] in self?.collectableInventory ?? .empty },
                updateCollectableInventory: { [weak self] mutate in
                    guard let self else { return }
                    mutate(&self.collectableInventory)
                },
                outingCatalog: { [weak self] in self?.outingCatalog ?? .empty },
                renderer: { [weak self] in self!.renderer },
                catWindow: { [weak self] in self!.catWindow },
                motionController: { [weak self] in self!.motionController },
                stateMachine: { [weak self] in self!.stateMachine },
                usageSessionTracker: { [weak self] in self!.usageSessionTracker },
                settingsWindowController: { [weak self] in self!.settingsWindowController },
                clampedCatPoint: { [weak self] pt in self?.clampedCatPoint(pt) ?? pt },
                startPositionAnchor: { [weak self] in self?.startPositionAnchor() ?? .zero },
                onSaveBackup: { [weak self] in self?.saveUserDataBackup() },
                onClearCachesForAway: { [weak self] in
                    self?.renderer.clearVolatileCaches()
                    self?.catWindow.clearImageCache()
                }
            ),
            settingsStore: settingsStore,
            usageStatisticsStore: usageStatisticsStore,
            collectableInventoryStore: collectableInventoryStore,
            userDataBackupStore: userDataBackupStore
        )

        companionCoordinator = CompanionExperienceCoordinator(
            context: .init(
                settings: { [weak self] in self?.settings ?? .defaults },
                renderer: { [weak self] in self!.renderer },
                catWindow: { [weak self] in self!.catWindow },
                motionController: { [weak self] in self!.motionController },
                stateMachine: { [weak self] in self!.stateMachine },
                stateScheduler: { [weak self] in self!.stateScheduler },
                usageSessionTracker: { [weak self] in self!.usageSessionTracker },
                clampedCatPoint: { [weak self] pt in self?.clampedCatPoint(pt) ?? pt },
                currentCatScreenFrame: { [weak self] in self?.currentCatScreenFrame() ?? .zero },
                onApplyState: { [weak self] state in self?.applyState(state) },
                onClearStateEndDate: { [weak self] in self?.stateEndDate = nil },
                onSyncBehaviorDirectorGate: { [weak self] in self?.syncBehaviorDirectorGate() },
                onSaveBackup: { [weak self] in self?.saveUserDataBackup() },
                onPetCat: { [weak self] in self?.petCat() },
                onShowSettings: { [weak self] in self?.showSettings() },
                onBringCatToFront: { [weak self] in self?.bringCatToFront() },
                onTriggerSpontaneousAction: { [weak self] action, duration in
                    self?.behaviorDirector.triggerManualAction(action, duration: duration)
                },
                onSetScreenEdgesEnabled: { [weak self] enabled in self?.setScreenEdgesEnabled(enabled) },
                onAdjustCatScale: { [weak self] delta, explicit in
                    self?.adjustCatScale(delta: delta, explicitPercent: explicit) ?? 26
                },
                onBeginOuting: { [weak self] in self?.beginOutingFlow() },
                onRecallOuting: { [weak self] in self?.outingCoordinator.showRecallConfirmation() }
            )
        )
    }

    private func configureMemoryPressureMonitor() {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.renderer?.clearVolatileCaches()
                self?.catWindow?.clearImageCache()
            }
        }
        memoryPressureSource = source
        source.resume()
    }

    private func configureInteraction() {
        interactionController = CatInteractionController(catView: catWindow.catView)
        interactionController.onClick = { [weak self] _ in
            self?.companionCoordinator.toggleQuickHub()
        }
        interactionController.onContextMenu = { [weak self] event in
            guard let self else { return }
            self.companionCoordinator.hideQuickHub()
            self.menuCoordinator.showContextMenu(
                snapshot: self.statusSnapshot(),
                language: self.settings.language,
                screenEdgesEnabled: self.settings.catActivityScope == .screenEdges,
                at: event,
                in: self.catWindow.catView
            )
        }
        interactionController.onBeginDrag = { [weak self] in
            guard let self else { return }
            self.companionCoordinator.dismissTransientBubbleForUserAction()
            self.companionCoordinator.hideQuickHub()
            if self.catWindow.surfaceEdge != .bottom {
                self.motionController.setPerimeterEdge(.bottom)
            }
            self.stateMachine.beginDrag()
        }
        interactionController.onDrag = { [weak self] point in
            guard let self else { return }
            if case .outing(.leaving) = self.stateMachine.state {
                let outingPoint = self.outingWalkOutDragPoint(point)
                self.stateMachine.updateOutingWalkPosition(outingPoint)
                self.catWindow.setAnchor(outingPoint)
                self.catWindow.setMirrored(false)
                return
            }
            if case .outing(.returning) = self.stateMachine.state {
                return
            }
            let clamped = (self.settings.catActivityScope == .screenEdges)
                ? self.activitySpace.desktopClampedPoint(point, contentSize: self.catWindow.catFrameSize)
                : self.clampedCatPoint(point)
            self.stateMachine.updateVisiblePosition(clamped)
            self.catWindow.setAnchor(clamped)
        }
        interactionController.onEndDrag = { [weak self] point in
            guard let self else { return }
            if case .outing(.leaving) = self.stateMachine.state {
                let outingPoint = self.outingWalkOutDragPoint(point)
                self.stateMachine.updateOutingWalkPosition(outingPoint)
                self.catWindow.setAnchor(outingPoint)
                self.catWindow.setMirrored(false)
                return
            }
            if case .outing(.returning) = self.stateMachine.state {
                return
            }
            let clamped: CGPoint
            if self.settings.catActivityScope == .screenEdges {
                let snapped = self.activitySpace.nearestPerimeterEdge(for: point, catFrameSize: self.catWindow.catFrameSize)
                self.motionController.setPerimeterEdge(snapped.edge)
                let finalCoord: CGFloat = snapped.edge.isVertical ? point.y : point.x
                clamped = self.activitySpace.perimeterPoint(on: snapped.edge, coord: finalCoord, catFrameSize: self.catWindow.catFrameSize)
            } else {
                clamped = self.clampedCatPoint(point)
            }
            if case .dragged = self.stateMachine.state {
                self.stateMachine.endDrag(at: clamped)
            } else {
                self.stateMachine.updateVisiblePosition(clamped)
                self.catWindow.setAnchor(clamped)
            }
        }
    }

    private func configureMenus() {
        menuCoordinator.configure(actions: .init(
            stateProvider: { [weak self] in self?.stateMachine.state ?? .resting },
            statusProvider: { [weak self] in self?.statusSnapshot() ?? CatStatusSnapshot(state: .resting, stateEndDate: nil, outingEndDate: nil) },
            settingsProvider: { [weak self] in self?.settings ?? .defaults },
            onPet: { [weak self] in self?.petCat() },
            onPlayAction: { [weak self] in self?.playRandomAction() },
            onToggleScreenEdges: { [weak self] in self?.toggleScreenEdgesMode() },
            onOuting: { [weak self] in self?.beginOutingFlow() },
            onRecall: { [weak self] in self?.outingCoordinator.showRecallConfirmation() },
            onSettings: { [weak self] in self?.showSettings() },
            onOpenKimi: { [weak self] in self?.companionCoordinator.openKimiChat() },
            onOpenQuickNote: { [weak self] in self?.companionCoordinator.openQuickNote() },
            onOpenAppLauncher: { [weak self] in self?.companionCoordinator.openAppLauncher() },
            onOpenHealthCenter: { [weak self] in self?.companionCoordinator.openHealthCenter() },
            onToggleQuickHub: { [weak self] in self?.companionCoordinator.toggleQuickHub() }
        ))

        settingsWindowController.onSave = { [weak self] updated in
            guard let self else { return }
            let previousAssetPackID = self.settings.selectedAssetPackID
            let previousCatActivityScope = self.settings.catActivityScope
            let previousLanguage = self.settings.language
            self.settings = updated
            self.companionCoordinator.applySettings(updated)
            if updated.language != previousLanguage {
                self.menuCoordinator.rebuildApplicationMenu(language: updated.language)
            }
            if updated.selectedAssetPackID != previousAssetPackID {
                self.reloadSelectedAssetPack()
                self.applyState(self.stateMachine.state)
            }
            self.renderer.updateDecodeBudget(
                scalePercent: updated.catScalePercent,
                backingScale: self.catWindow.panel.backingScaleFactor
            )
            self.catWindow.setImageScale(percent: updated.catScalePercent)
            self.activitySpace = self.currentActivitySpace()
            if updated.catActivityScope != .screenEdges {
                self.motionController.setPerimeterEdge(.bottom)
            }
            let shouldResetPosition = previousCatActivityScope != updated.catActivityScope && updated.catActivityScope == .dockEdge
            let point = shouldResetPosition ? self.startPositionAnchor() : self.clampedCatPoint(self.stateMachine.position)
            self.updateCurrentPositionPreservingState(point)
            if previousCatActivityScope != updated.catActivityScope, case .walking = self.stateMachine.state {
                self.applyState(.walking)
            }
            self.updateStateMachineParameters()
            self.saveUserDataBackup()
        }
    }

    private func configureSettingsAssetPackActions() {
        settingsWindowController.assetPackIDsProvider = { [weak self] in
            self?.assetLoader.customPackIDs() ?? []
        }
        settingsWindowController.onOpenAssetPacksFolder = { [weak self] in
            guard let self else { return }
            self.assetLoader.prepareCustomPacksDirectory()
            NSWorkspace.shared.open(self.assetLoader.customPacksRoot())
        }
        settingsWindowController.onRestoreData = { [weak self] in
            self?.outingCoordinator.beginUserDataRestore()
        }
        settingsWindowController.onRedeemGiftCode = { [weak self] language in
            self?.outingCoordinator.beginGiftCodeRedemption(language: language)
        }
        settingsWindowController.onLoadAssetPack = { [weak self] selectedID in
            guard let self else {
                return AssetPackPreviewResult(
                    report: AssetPackValidationReport(
                        requestedID: selectedID,
                        pack: nil,
                        errorDescription: "DockCat 尚未准备好资源包加载器。",
                        poseStatuses: [],
                        walkFrameCount: 0,
                        hasValidSleepIcon: false,
                        hasValidEmptyIcon: false
                    ),
                    dialogueImage: nil
                )
            }
            let report = self.assetLoader.validationReport(for: selectedID)
            let previewImage = report.pack.map {
                PoseRenderer(pack: $0, fallbackPack: self.defaultAssetPack).randomPose(for: .dialogue).image
            } ?? self.renderer.randomPose(for: .dialogue).image
            return AssetPackPreviewResult(report: report, dialogueImage: previewImage)
        }
    }

    // MARK: - Sleep / Wake & Workspace Observers

    private func configureUsageSessionTracker() {
        usageSessionTracker = UsageSessionTracker(
            statistics: usageStatisticsStore.load(),
            onChange: { [weak self] statistics in
                self?.usageStatisticsStore.save(statistics)
            }
        )
        usageSessionTracker.start()
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        workspaceCenter.addObserver(self, selector: #selector(workspaceWillSleep), name: NSWorkspace.willSleepNotification, object: nil)
        workspaceCenter.addObserver(self, selector: #selector(workspaceDidWake), name: NSWorkspace.didWakeNotification, object: nil)
        workspaceCenter.addObserver(self, selector: #selector(screensDidSleep), name: NSWorkspace.screensDidSleepNotification, object: nil)
        workspaceCenter.addObserver(self, selector: #selector(screensDidWake), name: NSWorkspace.screensDidWakeNotification, object: nil)
    }

    private func removeUsageSessionObservers() {
        let center = NSWorkspace.shared.notificationCenter
        center.removeObserver(self, name: NSWorkspace.willSleepNotification, object: nil)
        center.removeObserver(self, name: NSWorkspace.didWakeNotification, object: nil)
        center.removeObserver(self, name: NSWorkspace.screensDidSleepNotification, object: nil)
        center.removeObserver(self, name: NSWorkspace.screensDidWakeNotification, object: nil)
    }

    @objc private func workspaceWillSleep() {
        usageSessionTracker.screenDidSleep()
        pauseVisualsForSleep()
    }

    @objc private func workspaceDidWake() {
        usageSessionTracker.screenDidWake()
        outingCoordinator.resolveActiveOutingAfterWake()
        resumeVisualsAfterWake()
    }

    @objc private func screensDidSleep() {
        usageSessionTracker.screenDidSleep()
        pauseVisualsForSleep()
    }

    @objc private func screensDidWake() {
        usageSessionTracker.screenDidWake()
        outingCoordinator.resolveActiveOutingAfterWake()
        resumeVisualsAfterWake()
    }

    private func pauseVisualsForSleep() {
        behaviorDirector.pause()
        motionController.stopAll()
        catWindow.setMotionMode(.none)
        renderer.clearVolatileCaches()
        catWindow.clearImageCache()
    }

    private func resumeVisualsAfterWake() {
        let state = stateMachine.state
        guard !state.isOuting, state != .dragged, companionCoordinator.transientBubbleKind == nil else { return }
        applyState(state)
        behaviorDirector.resume()
    }

    private func configureDockObserver() {
        dockObserver.onChange = { [weak self] in
            guard let self else { return }
            self.activitySpace = self.currentActivitySpace()
            let clamped = self.clampedCatPoint(self.stateMachine.position)
            self.stateMachine.updateVisiblePosition(clamped)
            self.catWindow.setAnchor(clamped)
            self.catWindow.refreshVisibilityAfterWorkspaceChange()
        }
        dockObserver.start()
    }

    // MARK: - State Application

    private func applyState(_ state: CatState) {
        motionController.stopAll()
        switch state {
        case .transitioning:
            catWindow.hideBubble()
            iconController.showEmptyIcon()
            let activeEdge = motionController.activeSurfaceEdge()
            motionController.playTransitionPose(surfaceEdge: activeEdge)
            let point: CGPoint
            if shouldUseStartPositionForNextTransition {
                motionController.setPerimeterEdge(.bottom)
                point = startPositionAnchor()
                shouldUseStartPositionForNextTransition = false
            } else {
                point = motionController.anchorPointForCurrentEdge(stateMachine.position)
            }
            stateMachine.updateVisiblePosition(point)
            catWindow.show(at: point)

        case .walking:
            catWindow.hideBubble()
            iconController.showEmptyIcon()
            motionController.startWalk()

        case .resting:
            catWindow.hideBubble()
            iconController.showEmptyIcon()
            motionController.setPerimeterEdge(.bottom)
            motionController.playRestingPose(surfaceEdge: .bottom)
            placeAtSleepCorner()

        case .dragged:
            catWindow.hideBubble()
            motionController.playHeldPose()

        case .dialogue(let type):
            motionController.playIdlePose()
            let point = clampedCatPoint(stateMachine.position)
            stateMachine.updateVisiblePosition(point)
            catWindow.show(at: point)
            showLegacyReminder(type)

        case .outing(let phase):
            iconController.showEmptyIcon()
            outingCoordinator.applyOutingPhase(phase)
        }

        if state.isLongDuration || state == .transitioning {
            companionCoordinator.applyCompanionPoseIfNeeded()
        }
        syncBehaviorDirectorGate()
    }

    private func showLegacyReminder(_ type: ReminderType) {
        catWindow.showBubble(
            message: type.message(settings: settings),
            primaryTitle: strings.done,
            secondaryTitle: strings.snoozeFiveMinutes,
            onPrimary: { [weak self] in
                guard let self else { return }
                self.usageSessionTracker.recordCompletedReminder(type)
                self.saveUserDataBackup()
                self.catWindow.hideBubble()
                self.stateMachine.finishReminder()
            },
            onSecondary: { [weak self] in
                guard let self else { return }
                self.catWindow.hideBubble()
                self.stateMachine.finishReminder()
            }
        )
    }

    // MARK: - Behavior Director & Interactions

    private func configureBehaviorDirector() {
        behaviorDirector.onTriggerAction = { [weak self] action, duration in
            guard let self else { return }
            let whisper = self.nextActionShouldWhisper
            self.nextActionShouldWhisper = false
            self.executeSpontaneousAction(action, duration: duration, showWhisper: whisper)
        }
        behaviorDirector.onFinishAction = { [weak self] in
            guard let self else { return }
            let state = self.stateMachine.state
            guard state == .walking || state == .resting,
                  !self.companionCoordinator.isBusyWithCompanionFocus else {
                self.syncBehaviorDirectorGate()
                return
            }
            self.applyState(state)
        }
        behaviorDirector.start()
        syncBehaviorDirectorGate()
    }

    private func syncBehaviorDirectorGate() {
        let state = stateMachine.state
        let allow = (state == .walking || state == .resting)
            && !companionCoordinator.isBusyWithCompanionFocus
            && !typingQuietMonitor.isTypingActive
        behaviorDirector.setInterruptible(allow)
    }

    private func executeSpontaneousAction(_ action: SpontaneousAction, duration: TimeInterval, showWhisper: Bool) {
        let state = stateMachine.state
        guard !state.isOuting, state != .dragged else { return }
        let result = motionController.playSpontaneousAction(action)
        if action == .curledSleep || action == .bellySunbath {
            motionController.setPerimeterEdge(.bottom)
            placeAtSleepCorner()
        }
        if showWhisper, result.activeEdge == .bottom, let line = QiaobaActionWhispers.randomLine(for: result.whisperKey) {
            companionCoordinator.showActionWhisper(line, duration: duration)
        }
    }

    private func configureTypingQuietMonitor() {
        companionCoordinator.isQuietForTyping = { [weak self] in
            self?.typingQuietMonitor.isTypingActive ?? false
        }
        typingQuietMonitor.onTypingActiveChanged = { [weak self] active in
            guard let self else { return }
            if active, companionCoordinator.transientBubbleKind == nil {
                catWindow.hideBubble()
            }
            syncBehaviorDirectorGate()
        }
        typingQuietMonitor.start()
    }

    private func placeAtSleepCorner() {
        let space = activitySpace
        let frameSize = catWindow.catFrameSize
        let range = space.perimeterTravelRange(on: .bottom, catFrameSize: frameSize)
        let leftX = range.lowerBound
        let rightX = range.upperBound
        let currentX = stateMachine.position.x

        let chosenX: CGFloat
        if abs(currentX - leftX) < 24 {
            chosenX = leftX
            lastSleepCornerIsLeft = true
        } else if abs(currentX - rightX) < 24 {
            chosenX = rightX
            lastSleepCornerIsLeft = false
        } else {
            let useLeft = lastSleepCornerIsLeft.map { !$0 } ?? Bool.random()
            lastSleepCornerIsLeft = useLeft
            chosenX = useLeft ? leftX : rightX
        }

        let point = space.perimeterPoint(on: .bottom, coord: chosenX, catFrameSize: frameSize)
        stateMachine.updateVisiblePosition(point)
        catWindow.setAnchor(point)
        catWindow.show(at: point)
    }

    private func toggleScreenEdgesMode() {
        setScreenEdgesEnabled(settings.catActivityScope != .screenEdges)
    }

    private func setScreenEdgesEnabled(_ enabled: Bool) {
        let targetScope: CatActivityScope = enabled ? .screenEdges : .dockEdge
        guard settings.catActivityScope != targetScope else { return }
        settings.catActivityScope = targetScope
        if enabled {
            let snapped = activitySpace.nearestPerimeterEdge(for: stateMachine.position, catFrameSize: catWindow.catFrameSize)
            motionController.setPerimeterEdge(snapped.edge)
            stateMachine.updateVisiblePosition(snapped.point)
            catWindow.setAnchor(snapped.point)
            catWindow.emitReactionSymbol("🐾", color: .systemOrange)
        } else {
            motionController.setPerimeterEdge(.bottom)
            let point = clampedCatPoint(stateMachine.position)
            stateMachine.updateVisiblePosition(point)
            catWindow.setAnchor(point)
        }
        settingsStore.save(settings)
        saveUserDataBackup()
        if case .walking = stateMachine.state { applyState(.walking) }
        else if case .resting = stateMachine.state { applyState(.resting) }
    }

    private func adjustCatScale(delta: Int?, explicitPercent: Int?) -> Int {
        let base = explicitPercent ?? (Int(round(settings.catScalePercent)) + (delta ?? 0))
        let clamped = max(10, min(50, base))
        settings.catScalePercent = Double(clamped)
        settingsStore.save(settings)
        renderer.updateDecodeBudget(scalePercent: settings.catScalePercent, backingScale: catWindow.panel.backingScaleFactor)
        catWindow.setImageScale(percent: settings.catScalePercent)
        let point = clampedCatPoint(stateMachine.position)
        updateCurrentPositionPreservingState(point)
        saveUserDataBackup()
        return clamped
    }

    private func playRandomAction() {
        let state = stateMachine.state
        guard !state.isOuting, state != .dragged, !companionCoordinator.isBusyWithCompanionFocus else { return }
        companionCoordinator.hideQuickHub()
        nextActionShouldWhisper = true
        behaviorDirector.triggerManualAction(behaviorDirector.randomPlayAction(), duration: 4.4)
    }

    private func petCat() {
        let state = stateMachine.state
        guard !state.isOuting, state != .dragged else { return }
        companionCoordinator.hideQuickHub()
        catWindow.emitReactionSymbol("♡", color: .systemPink)
        guard !companionCoordinator.isBusyWithCompanionFocus else {
            catWindow.playHappyHop()
            return
        }
        nextActionShouldWhisper = true
        behaviorDirector.triggerManualAction(behaviorDirector.randomPetReaction(), duration: 4.2)
    }

    private func beginOutingFlow() {
        companionCoordinator.dismissTransientBubbleForUserAction()
        stateMachine.beginOutingPrompt()
    }

    private func bringCatToFront() {
        guard !stateMachine.state.isOuting else { return }
        companionCoordinator.hideQuickHub()
        catWindow.show(at: clampedCatPoint(stateMachine.position))
        NSApp.activate(ignoringOtherApps: true)
    }

    private func showSettings() {
        RuntimeDiagnostics.record("showSettings requested")
        settingsWindowController.update(settings: settings)
        settingsWindowController.update(usageStatistics: usageSessionTracker.snapshot)
        settingsWindowController.update(collectableInventory: collectableInventory)
        settingsWindowController.update(dialogueImage: renderer.randomPose(for: .dialogue).image)
        DispatchQueue.main.async { [weak self] in
            RuntimeDiagnostics.record("showSettings presenting")
            self?.settingsWindowController.show()
        }
    }

    private func scheduleStartupStretch() {
        startupTimer?.invalidate()
        startupTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.shouldUseStartPositionForNextTransition = true
                self.stateMachine.start()
            }
        }
    }

    // MARK: - Helpers & Geometry

    private func saveUserDataBackup() {
        userDataBackupStore.save(
            settings: settings,
            usageStatistics: usageSessionTracker.snapshot,
            collectableInventory: collectableInventory
        )
    }

    private func statusSnapshot() -> CatStatusSnapshot {
        CatStatusSnapshot(
            state: stateMachine.state,
            stateEndDate: stateEndDate,
            outingEndDate: settings.activeOutingEndDate
        )
    }

    private func currentActivitySpace() -> ActivitySpace {
        DockGeometry.currentActivitySpace(
            activityDisplayID: settings.activityDisplayID,
            startPositionPercent: settings.startPositionPercent
        )
    }

    private func currentCatScreenFrame() -> NSRect {
        catWindow.panel.convertToScreen(catWindow.catView.frame)
    }

    private func startPositionAnchor() -> CGPoint {
        activitySpace.dockEdgeClampedPoint(
            CGPoint(
                x: activitySpace.entrancePoint.x - catWindow.catFrameSize.width / 2,
                y: activitySpace.baselineY
            ),
            contentWidth: catWindow.catFrameSize.width
        )
    }

    private func clampedCatPoint(_ point: CGPoint) -> CGPoint {
        activitySpace.clampedPoint(point, contentSize: catWindow.catFrameSize, scope: settings.catActivityScope)
    }

    private func outingWalkOutDragPoint(_ point: CGPoint) -> CGPoint {
        if settings.catActivityScope == .desktop {
            let visibleRange = activitySpace.desktopWalkRangeForContent(width: catWindow.catFrameSize.width)
            let targetX = activitySpace.screenFrame.maxX + catWindow.catFrameSize.width
            let yRange = activitySpace.desktopYRangeForContent(height: catWindow.catFrameSize.height)
            return CGPoint(
                x: GeometryUtils.clamped(point.x, to: visibleRange.lowerBound ... targetX),
                y: GeometryUtils.clamped(point.y, to: yRange)
            )
        }
        let visibleRange = activitySpace.dockEdgeWalkRangeForContent(width: catWindow.catFrameSize.width)
        let targetX = activitySpace.screenFrame.maxX + catWindow.catFrameSize.width
        return CGPoint(
            x: GeometryUtils.clamped(point.x, to: visibleRange.lowerBound ... targetX),
            y: activitySpace.baselineY
        )
    }

    private func updateCurrentPositionPreservingState(_ point: CGPoint) {
        switch stateMachine.state {
        case .outing(.away):
            return
        case .outing(.leaving), .outing(.returning):
            stateMachine.updateOutingWalkPosition(point)
        default:
            stateMachine.updateVisiblePosition(point)
        }
        catWindow.setAnchor(point)
    }

    private func updateStateMachineParameters() {
        stateMachine.updateParameters(
            walkingDurationRange: durationRange(
                minimum: settings.walkDurationMinimum,
                maximum: settings.walkDurationMaximum,
                fallback: AppSettings.defaults.walkDurationMinimum ... AppSettings.defaults.walkDurationMaximum
            ),
            restingDurationRange: durationRange(
                minimum: settings.restDurationMinimum,
                maximum: settings.restDurationMaximum,
                fallback: AppSettings.defaults.restDurationMinimum ... AppSettings.defaults.restDurationMaximum
            )
        )
    }

    private func reloadSelectedAssetPack() {
        assetPack = assetLoader.loadSelectedPack(selectedID: settings.selectedAssetPackID)
        renderer = PoseRenderer(pack: assetPack, fallbackPack: defaultAssetPack)
        renderer.updateDecodeBudget(
            scalePercent: settings.catScalePercent,
            backingScale: catWindow.panel.backingScaleFactor
        )
        motionController?.updateAssetPack(assetPack, renderer: renderer)
        renderer.predecodeAnimations(["walk", "idle"])
        RuntimeDiagnostics.record("reloaded assetPack id=\(assetPack.id) root=\(assetPack.rootURL.path)")
        iconController.updateIconSource(appIconStore.prepareActiveIconSource(selectedPack: assetPack))
        settingsWindowController.update(dialogueImage: renderer.randomPose(for: .dialogue).image)
    }

    private func durationRange(
        minimum: TimeInterval,
        maximum: TimeInterval,
        fallback: ClosedRange<TimeInterval>
    ) -> ClosedRange<TimeInterval> {
        let lower = max(1, minimum)
        let upper = max(1, maximum)
        guard lower <= upper else { return fallback }
        return lower ... upper
    }
}
