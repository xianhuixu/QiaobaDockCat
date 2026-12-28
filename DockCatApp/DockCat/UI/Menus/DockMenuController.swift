import AppKit

@MainActor
final class DockMenuController: NSObject {
    var stateProvider: (() -> CatState)?
    var statusProvider: (() -> CatStatusSnapshot?)?
    var settingsProvider: (() -> AppSettings)?
    var onPet: (() -> Void)?
    var onPlayAction: (() -> Void)?
    var onToggleScreenEdges: (() -> Void)?
    var onOuting: (() -> Void)?
    var onRecall: (() -> Void)?
    var onSettings: (() -> Void)?
    var onSleep: (() -> Void)?
    var onOpenKimi: (() -> Void)?
    var onOpenQuickNote: (() -> Void)?
    var onOpenAppLauncher: (() -> Void)?
    var onOpenHealthCenter: (() -> Void)?
    var onToggleQuickHub: (() -> Void)?

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        let state = stateProvider?()
        let currentSettings = settingsProvider?() ?? .defaults
        let strings = AppStrings(language: currentSettings.language)
        if let snapshot = statusProvider?() {
            menu.addItem(CatStatusMenuPresenter.statusItem(snapshot: snapshot, language: currentSettings.language))
            menu.addItem(NSMenuItem.separator())
        }
        for item in quickActionItems() {
            menu.addItem(item)
        }
        menu.addItem(NSMenuItem.separator())
        if case .outing(.away) = state {
            menu.addItem(item(strings.recall(currentSettings.catName), #selector(recall)))
        } else {
            menu.addItem(item(strings.menuPet, #selector(pet)))
            menu.addItem(quickItem("陪乔巴玩（随机动作）", symbolName: "pawprint.fill", action: #selector(playAction)))
            let edgeItem = quickItem("沿屏幕边缘晃悠", symbolName: "rectangle.dashed", action: #selector(toggleScreenEdges))
            edgeItem.state = (currentSettings.catActivityScope == .screenEdges) ? .on : .off
            menu.addItem(edgeItem)
            menu.addItem(item(strings.menuGoOut, #selector(outing)))
        }
        menu.addItem(item(strings.menuSettings, #selector(settings)))
        menu.addItem(item(strings.menuSleep, #selector(sleep)))
        return menu
    }

    private func quickActionItems() -> [NSMenuItem] {
        [
            quickItem("问 Kimi Code...", symbolName: "sparkles", action: #selector(openKimi)),
            quickItem("快速新建备忘录...", symbolName: "note.text.badge.plus", action: #selector(openQuickNote)),
            quickItem("快捷软件启动台...", symbolName: "square.grid.2x2", action: #selector(openAppLauncher)),
            quickItem("健康提醒与番茄钟...", symbolName: "heart.text.square", action: #selector(openHealthCenter)),
            quickItem("打开乔巴快捷舱...", symbolName: "menubar.rectangle", action: #selector(toggleQuickHub))
        ]
    }

    private func quickItem(_ title: String, symbolName: String, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: title)
        item.target = self
        return item
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func openKimi() {
        onOpenKimi?()
    }

    @objc private func openQuickNote() {
        onOpenQuickNote?()
    }

    @objc private func openAppLauncher() {
        onOpenAppLauncher?()
    }

    @objc private func openHealthCenter() {
        onOpenHealthCenter?()
    }

    @objc private func toggleQuickHub() {
        onToggleQuickHub?()
    }

    @objc private func pet() {
        onPet?()
    }

    @objc private func playAction() {
        onPlayAction?()
    }

    @objc private func toggleScreenEdges() {
        onToggleScreenEdges?()
    }

    @objc private func outing() {
        onOuting?()
    }

    @objc private func recall() {
        onRecall?()
    }

    @objc private func settings() {
        onSettings?()
    }

    @objc private func sleep() {
        onSleep?()
    }
}
