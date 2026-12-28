import AppKit

/// Coordinates the macOS main menu bar, Dock menu, and cat right-click context menu.
@MainActor
final class AppMenuCoordinator: NSObject {
    struct Actions {
        let stateProvider: () -> CatState
        let statusProvider: () -> CatStatusSnapshot
        let settingsProvider: () -> AppSettings
        let onPet: () -> Void
        let onPlayAction: () -> Void
        let onToggleScreenEdges: () -> Void
        let onOuting: () -> Void
        let onRecall: () -> Void
        let onSettings: () -> Void
        let onOpenKimi: () -> Void
        let onOpenQuickNote: () -> Void
        let onOpenAppLauncher: () -> Void
        let onOpenHealthCenter: () -> Void
        let onToggleQuickHub: () -> Void
    }

    private let dockMenuController = DockMenuController()
    private let catMenuController = CatMenuController()
    private var actions: Actions?

    func configure(actions: Actions) {
        self.actions = actions

        catMenuController.onPet = actions.onPet
        catMenuController.onPlayAction = actions.onPlayAction
        catMenuController.onToggleScreenEdges = actions.onToggleScreenEdges
        catMenuController.onOuting = actions.onOuting
        catMenuController.onSettings = actions.onSettings
        catMenuController.onSleep = { NSApplication.shared.terminate(nil) }
        catMenuController.onOpenKimi = actions.onOpenKimi
        catMenuController.onOpenQuickNote = actions.onOpenQuickNote
        catMenuController.onOpenAppLauncher = actions.onOpenAppLauncher
        catMenuController.onOpenHealthCenter = actions.onOpenHealthCenter
        catMenuController.onToggleQuickHub = actions.onToggleQuickHub

        dockMenuController.stateProvider = actions.stateProvider
        dockMenuController.statusProvider = actions.statusProvider
        dockMenuController.settingsProvider = actions.settingsProvider
        dockMenuController.onPet = actions.onPet
        dockMenuController.onPlayAction = actions.onPlayAction
        dockMenuController.onToggleScreenEdges = actions.onToggleScreenEdges
        dockMenuController.onOuting = actions.onOuting
        dockMenuController.onRecall = actions.onRecall
        dockMenuController.onSettings = actions.onSettings
        dockMenuController.onSleep = { NSApplication.shared.terminate(nil) }
        dockMenuController.onOpenKimi = actions.onOpenKimi
        dockMenuController.onOpenQuickNote = actions.onOpenQuickNote
        dockMenuController.onOpenAppLauncher = actions.onOpenAppLauncher
        dockMenuController.onOpenHealthCenter = actions.onOpenHealthCenter
        dockMenuController.onToggleQuickHub = actions.onToggleQuickHub

        rebuildApplicationMenu(language: actions.settingsProvider().language)
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        dockMenuController.applicationDockMenu(sender)
    }

    func showContextMenu(
        snapshot: CatStatusSnapshot,
        language: AppLanguage,
        screenEdgesEnabled: Bool,
        at event: NSEvent,
        in view: NSView
    ) {
        catMenuController.show(
            snapshot: snapshot,
            language: language,
            screenEdgesEnabled: screenEdgesEnabled,
            at: event,
            in: view
        )
    }

    func rebuildApplicationMenu(language: AppLanguage) {
        let strings = AppStrings(language: language)
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "DockCat")
        appMenu.addItem(menuItem(strings.menuPet, #selector(petFromMenu)))
        appMenu.addItem(menuItem(strings.menuGoOut, #selector(startOutingFromMenu)))
        appMenu.addItem(menuItem(strings.menuSettings, #selector(openSettingsFromMenu), keyEquivalent: ","))
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(menuItem(strings.menuSleep, #selector(quitFromMenu), keyEquivalent: "q"))
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(NSMenuItem(title: "Undo", action: #selector(UndoManager.undo), keyEquivalent: "z"))
        editMenu.addItem(NSMenuItem(title: "Redo", action: #selector(UndoManager.redo), keyEquivalent: "Z"))
        editMenu.addItem(NSMenuItem.separator())
        editMenu.addItem(NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        editMenu.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        editMenu.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        NSApplication.shared.mainMenu = mainMenu
    }

    private func menuItem(_ title: String, _ action: Selector, keyEquivalent: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: keyEquivalent)
        item.target = self
        return item
    }

    @objc private func startOutingFromMenu() { actions?.onOuting() }
    @objc private func petFromMenu() { actions?.onPet() }
    @objc private func openSettingsFromMenu() { actions?.onSettings() }
    @objc private func quitFromMenu() { NSApplication.shared.terminate(nil) }
}
