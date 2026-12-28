import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class AppLauncherPanelController {
    var onAppLaunched: ((AppShortcut) -> Void)?

    private let store: AppShortcutStore
    private var panel: AppLauncherFloatingPanel?

    init(store: AppShortcutStore) {
        self.store = store
    }

    func show(relativeTo anchorFrame: NSRect? = nil) {
        let panel = panel ?? makePanel()
        self.panel = panel
        position(panel, relativeTo: anchorFrame)
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
    }

    func toggle(relativeTo anchorFrame: NSRect? = nil) {
        if let panel, panel.isVisible {
            hide()
        } else {
            show(relativeTo: anchorFrame)
        }
    }

    func hide() {
        panel?.makeFirstResponder(nil)
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }

    private func makePanel() -> AppLauncherFloatingPanel {
        let size = NSSize(width: 440, height: 420)
        let panel = AppLauncherFloatingPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .fullSizeContentView, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        panel.title = "应用启动台"
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.titlebarSeparatorStyle = .none
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.animationBehavior = .utilityWindow
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true

        let effectView = NSVisualEffectView()
        effectView.material = .hudWindow
        effectView.blendingMode = .behindWindow
        effectView.state = .followsWindowActiveState
        effectView.wantsLayer = true
        effectView.layer?.backgroundColor = NSColor.clear.cgColor
        effectView.layer?.cornerRadius = 16
        effectView.layer?.masksToBounds = true

        let hostingView = NSHostingView(
            rootView: AppLauncherPanelView(
                store: store,
                onAppLaunched: { [weak self] shortcut in
                    self?.onAppLaunched?(shortcut)
                },
                onClose: { [weak self] in
                    self?.hide()
                }
            )
        )
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        effectView.addSubview(hostingView)
        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: effectView.leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: effectView.trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: effectView.topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: effectView.bottomAnchor)
        ])
        panel.contentView = effectView
        return panel
    }

    private func position(_ panel: NSPanel, relativeTo anchorFrame: NSRect?) {
        let size = panel.frame.size
        let margin: CGFloat = 10
        let gap: CGFloat = 10
        let screen: NSScreen?

        if let anchorFrame {
            let anchorCenter = NSPoint(x: anchorFrame.midX, y: anchorFrame.midY)
            screen = NSScreen.screens.first(where: { $0.frame.contains(anchorCenter) })
                ?? NSScreen.main
                ?? NSScreen.screens.first
        } else {
            let mouseLocation = NSEvent.mouseLocation
            screen = NSScreen.screens.first(where: { $0.frame.contains(mouseLocation) })
                ?? NSScreen.main
                ?? NSScreen.screens.first
        }

        guard let screen else {
            panel.center()
            return
        }

        let visible = screen.visibleFrame
        var originX = visible.midX - size.width / 2
        var originY = visible.midY - size.height / 2

        if let anchorFrame {
            originX = anchorFrame.midX - size.width / 2
            let above = anchorFrame.maxY + gap
            let below = anchorFrame.minY - size.height - gap
            if above + size.height <= visible.maxY {
                originY = above
            } else if below >= visible.minY {
                originY = below
            }
        }

        let minimumX = visible.minX + margin
        let maximumX = max(minimumX, visible.maxX - size.width - margin)
        let minimumY = visible.minY + margin
        let maximumY = max(minimumY, visible.maxY - size.height - margin)
        originX = min(max(originX, minimumX), maximumX)
        originY = min(max(originY, minimumY), maximumY)
        panel.setFrameOrigin(NSPoint(x: originX.rounded(), y: originY.rounded()))
    }
}

private final class AppLauncherFloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
private struct AppLauncherPanelView: View {
    @ObservedObject var store: AppShortcutStore
    let onAppLaunched: (AppShortcut) -> Void
    let onClose: () -> Void

    @State private var searchText = ""
    @State private var isEditing = false
    @State private var hoveredShortcutID: UUID?
    @State private var showResetConfirmation = false
    @FocusState private var isSearchFocused: Bool

    private let amber = Color(red: 1.0, green: 0.77, blue: 0.32)
    private let amberDeep = Color(red: 0.98, green: 0.58, blue: 0.20)
    private let ink = Color(red: 0.22, green: 0.14, blue: 0.04)

    private var gridColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(minimum: 56), spacing: 8), count: 4)
    }

    private var query: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredShortcuts: [AppShortcut] {
        guard !query.isEmpty else { return store.shortcuts }
        return store.shortcuts.filter { shortcut in
            shortcut.name.localizedCaseInsensitiveContains(query)
                || shortcut.category.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        VStack(spacing: 9) {
            header
            toolbar
            content
            footer
        }
        .padding(.horizontal, 18)
        .padding(.top, 14)
        .padding(.bottom, 14)
        .frame(width: 440, height: 420, alignment: .top)
        .background(backgroundLayer)
        .preferredColorScheme(.dark)
        .tint(amber)
        .onExitCommand {
            onClose()
        }
        .alert("恢复默认快捷方式？", isPresented: $showResetConfirmation) {
            Button("恢复默认", role: .destructive) {
                searchText = ""
                hoveredShortcutID = nil
                isEditing = false
                withAnimation(.easeInOut(duration: 0.18)) {
                    store.resetToDetectedDefaults()
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("当前列表（包括你手动添加的软件）会被本机探测到的常用软件替换。")
        }
    }

    private var backgroundLayer: some View {
        ZStack {
            LinearGradient(
                colors: [Color.white.opacity(0.055), Color.black.opacity(0.12)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Circle()
                .fill(amber.opacity(0.10))
                .frame(width: 250, height: 250)
                .blur(radius: 60)
                .offset(x: 165, y: -175)
        }
        .ignoresSafeArea()
    }

    private var header: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(amber.opacity(0.18))
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(amber.opacity(0.32), lineWidth: 1)
                Image(systemName: "square.grid.2x2.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(amber)
            }
            .frame(width: 34, height: 34)

            VStack(alignment: .leading, spacing: 1) {
                Text("应用启动台")
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.96))
                Text("乔巴的桌面快捷方式，一点就到")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color.white.opacity(0.52))
            }

            Spacer(minLength: 4)

            Button {
                toggleEditing()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: isEditing ? "checkmark" : "slider.horizontal.3")
                        .font(.system(size: 9.5, weight: .bold))
                    Text(isEditing ? "完成" : "编辑")
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .foregroundStyle(isEditing ? ink : Color.white.opacity(0.82))
                .padding(.horizontal, 9)
                .frame(height: 26)
                .background(
                    Capsule()
                        .fill(isEditing ? amber : Color.white.opacity(0.08))
                )
            }
            .buttonStyle(.plain)
            .help(isEditing ? "完成排序和删除" : "编辑排序 / 删除")

            Button {
                onClose()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.72))
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(Color.white.opacity(0.08)))
            }
            .buttonStyle(.plain)
            .help("关闭")
        }
        .frame(height: 36)
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.52))
                TextField("搜索应用或分类", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .focused($isSearchFocused)
                    .disabled(isEditing)
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.white.opacity(0.4))
                    }
                    .buttonStyle(.plain)
                    .disabled(isEditing)
                    .help("清除搜索")
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.black.opacity(0.20))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(Color.white.opacity(0.08), lineWidth: 1)
            )
            .opacity(isEditing ? 0.50 : 1)

            Button {
                addApp()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "plus")
                        .font(.system(size: 10.5, weight: .bold))
                    Text("添加软件")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .foregroundStyle(ink)
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [amber, amberDeep],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .stroke(Color.white.opacity(0.25), lineWidth: 0.7)
                )
                .shadow(color: Color.black.opacity(0.2), radius: 4, x: 0, y: 2)
            }
            .buttonStyle(.plain)
            .help("从“应用程序”添加软件")
        }
        .frame(height: 32)
    }

    @ViewBuilder
    private var content: some View {
        if store.shortcuts.isEmpty {
            emptyState(isSearchResult: false)
        } else if filteredShortcuts.isEmpty {
            emptyState(isSearchResult: true)
        } else {
            ScrollView(.vertical, showsIndicators: true) {
                LazyVGrid(columns: gridColumns, spacing: 8) {
                    ForEach(filteredShortcuts) { shortcut in
                        shortcutTile(shortcut)
                    }
                }
                .padding(.horizontal, 3)
                .padding(.top, 4)
                .padding(.bottom, 5)
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func emptyState(isSearchResult: Bool) -> some View {
        VStack(spacing: 7) {
            ZStack {
                Circle()
                    .fill(amber.opacity(0.11))
                Image(systemName: isSearchResult ? "magnifyingglass" : "square.grid.2x2")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(amber.opacity(0.8))
            }
            .frame(width: 58, height: 58)

            Text(isSearchResult ? "没有找到“\(query)”" : "启动台还是空的")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.9))
                .lineLimit(1)

            Text(isSearchResult ? "试试应用名称，或者“开发”“效率”这样的分类。" : "把常用 App 放进来，之后点一下就能出发。")
                .font(.system(size: 10.5))
                .foregroundStyle(Color.white.opacity(0.48))
                .multilineTextAlignment(.center)

            if isSearchResult {
                Button("清除搜索") {
                    searchText = ""
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(amber)
            } else {
                Button("+ 添加软件") {
                    addApp()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(amber)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.white.opacity(0.035))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    Color.white.opacity(0.075),
                    style: StrokeStyle(lineWidth: 1, dash: [5, 5])
                )
        )
    }

    private func shortcutTile(_ shortcut: AppShortcut) -> some View {
        let isHovered = hoveredShortcutID == shortcut.id && !isEditing
        let isFirst = store.shortcuts.first?.id == shortcut.id
        let isLast = store.shortcuts.last?.id == shortcut.id

        return ZStack(alignment: .topTrailing) {
            Button {
                launch(shortcut)
            } label: {
                tileLabel(shortcut, isHovered: isHovered)
            }
            .buttonStyle(.plain)
            .allowsHitTesting(!isEditing)
            .onHover { hovering in
                guard !isEditing else { return }
                withAnimation(.spring(response: 0.26, dampingFraction: 0.78)) {
                    if hovering {
                        hoveredShortcutID = shortcut.id
                    } else if hoveredShortcutID == shortcut.id {
                        hoveredShortcutID = nil
                    }
                }
            }
            .help(isEditing ? "编辑模式下不可启动" : "打开 \(shortcut.name)")

            if isEditing {
                editOverlay(
                    shortcut: shortcut,
                    canMoveUp: !isFirst,
                    canMoveDown: !isLast
                )
                .transition(.opacity)
            }
        }
        .frame(height: isEditing ? 126 : 102)
        .animation(.easeInOut(duration: 0.16), value: isEditing)
    }

    private func tileLabel(_ shortcut: AppShortcut, isHovered: Bool) -> some View {
        VStack(spacing: 3) {
            Image(nsImage: store.icon(for: shortcut))
                .resizable()
                .interpolation(.high)
                .antialiased(true)
                .aspectRatio(contentMode: .fit)
                .frame(width: 52, height: 52)
                .shadow(color: Color.black.opacity(0.24), radius: 4, x: 0, y: 2)

            Text(shortcut.name)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.94))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.78)
                .frame(height: 26, alignment: .top)

            Text(shortcut.category)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.46))
                .lineLimit(1)

            if isEditing {
                Color.clear
                    .frame(height: 20)
            }
        }
        .padding(.top, 5)
        .padding(.horizontal, 3)
        .frame(maxWidth: .infinity)
        .frame(height: isEditing ? 126 : 102, alignment: .top)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(Color.white.opacity(isHovered ? 0.085 : 0))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .stroke(Color.white.opacity(isHovered ? 0.14 : 0), lineWidth: 1)
        )
        .scaleEffect(isHovered ? 1.045 : 1)
        .offset(y: isHovered ? -2 : 0)
        .shadow(
            color: Color.black.opacity(isHovered ? 0.28 : 0),
            radius: isHovered ? 9 : 0,
            x: 0,
            y: isHovered ? 5 : 0
        )
        .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .animation(.spring(response: 0.28, dampingFraction: 0.74), value: isHovered)
    }

    private func editOverlay(
        shortcut: AppShortcut,
        canMoveUp: Bool,
        canMoveDown: Bool
    ) -> some View {
        VStack(spacing: 0) {
            HStack {
                Spacer(minLength: 0)
                Button {
                    withAnimation(.easeOut(duration: 0.15)) {
                        store.remove(id: shortcut.id)
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .black))
                        .foregroundStyle(Color.white)
                        .frame(width: 19, height: 19)
                        .background(Circle().fill(Color(red: 0.94, green: 0.30, blue: 0.28)))
                        .overlay(Circle().stroke(Color.white.opacity(0.40), lineWidth: 0.8))
                        .shadow(color: Color.black.opacity(0.25), radius: 2, x: 0, y: 1)
                }
                .buttonStyle(.plain)
                .help("删除 \(shortcut.name)")
            }

            Spacer(minLength: 0)

            HStack(spacing: 5) {
                editMoveButton(
                    systemName: "chevron.up",
                    help: "上移 \(shortcut.name)",
                    isDisabled: !canMoveUp
                ) {
                    withAnimation(.easeOut(duration: 0.15)) {
                        store.moveUp(id: shortcut.id)
                    }
                }
                editMoveButton(
                    systemName: "chevron.down",
                    help: "下移 \(shortcut.name)",
                    isDisabled: !canMoveDown
                ) {
                    withAnimation(.easeOut(duration: 0.15)) {
                        store.moveDown(id: shortcut.id)
                    }
                }
            }
        }
        .padding(.top, -7)
        .padding(.trailing, -5)
        .padding(.bottom, 6)
    }

    private func editMoveButton(
        systemName: String,
        help: String,
        isDisabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(Color.white.opacity(isDisabled ? 0.25 : 0.92))
                .frame(width: 27, height: 20)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.white.opacity(isDisabled ? 0.055 : 0.13))
                )
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .help(help)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button {
                showResetConfirmation = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 9.5, weight: .semibold))
                    Text("恢复默认探测")
                        .font(.system(size: 10.5, weight: .medium))
                }
                .foregroundStyle(Color.white.opacity(0.62))
                .padding(.horizontal, 8)
                .frame(height: 24)
                .background(Capsule().fill(Color.white.opacity(0.06)))
                .overlay(Capsule().stroke(Color.white.opacity(0.07), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .help("重新探测本机常用软件并替换当前列表")

            Spacer(minLength: 0)

            Text(isEditing ? "用箭头调整顺序，点 × 删除" : "共 \(store.shortcuts.count) 个快捷方式")
                .font(.system(size: 10.5))
                .foregroundStyle(Color.white.opacity(0.45))
                .lineLimit(1)
        }
        .frame(height: 26)
    }

    private func toggleEditing() {
        isSearchFocused = false
        if !isEditing {
            searchText = ""
            hoveredShortcutID = nil
        }
        withAnimation(.easeInOut(duration: 0.16)) {
            isEditing.toggle()
        }
    }

    private func addApp() {
        let openPanel = NSOpenPanel()
        openPanel.title = "添加软件"
        openPanel.message = "选择要放进启动台的应用程序"
        openPanel.prompt = "添加"
        openPanel.allowedContentTypes = [.application]
        openPanel.allowsMultipleSelection = false
        openPanel.canChooseDirectories = false
        openPanel.canChooseFiles = true
        openPanel.showsHiddenFiles = false
        openPanel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)

        if openPanel.runModal() == .OK, let url = openPanel.url {
            withAnimation(.easeOut(duration: 0.18)) {
                store.addApp(from: url)
            }
        }
    }

    private func launch(_ shortcut: AppShortcut) {
        guard !isEditing else { return }
        if store.launch(shortcut) {
            onAppLaunched(shortcut)
            onClose()
        }
    }
}
