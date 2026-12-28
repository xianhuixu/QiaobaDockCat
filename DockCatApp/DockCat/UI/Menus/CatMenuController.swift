import AppKit

@MainActor
final class CatMenuController: NSObject {
    var onPet: (() -> Void)?
    var onPlayAction: (() -> Void)?
    var onToggleScreenEdges: (() -> Void)?
    var onOuting: (() -> Void)?
    var onSettings: (() -> Void)?
    var onSleep: (() -> Void)?
    var onOpenKimi: (() -> Void)?
    var onOpenQuickNote: (() -> Void)?
    var onOpenAppLauncher: (() -> Void)?
    var onOpenHealthCenter: (() -> Void)?
    var onToggleQuickHub: (() -> Void)?

    func show(snapshot: CatStatusSnapshot, language: AppLanguage, screenEdgesEnabled: Bool = false, at event: NSEvent, in view: NSView) {
        let strings = AppStrings(language: language)
        let menu = NSMenu()
        menu.addItem(CatStatusMenuPresenter.statusItem(snapshot: snapshot, language: language))
        menu.addItem(NSMenuItem.separator())
        for item in quickActionItems() {
            menu.addItem(item)
        }
        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: strings.menuPet, action: #selector(pet), keyEquivalent: ""))
        menu.addItem(quickItem("陪乔巴玩（随机动作）", symbolName: "pawprint.fill", action: #selector(playAction)))
        let edgeItem = quickItem("沿屏幕边缘晃悠", symbolName: "rectangle.dashed", action: #selector(toggleScreenEdges))
        edgeItem.state = screenEdgesEnabled ? .on : .off
        menu.addItem(edgeItem)
        menu.addItem(NSMenuItem(title: strings.menuGoOut, action: #selector(outing), keyEquivalent: ""))
        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: strings.menuSettings, action: #selector(settings), keyEquivalent: ","))
        menu.addItem(NSMenuItem(title: strings.menuSleep, action: #selector(sleep), keyEquivalent: "q"))
        for item in menu.items {
            item.target = self
        }
        NSMenu.popUpContextMenu(menu, with: event, for: view)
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

    @objc private func settings() {
        onSettings?()
    }

    @objc private func sleep() {
        onSleep?()
    }
}
