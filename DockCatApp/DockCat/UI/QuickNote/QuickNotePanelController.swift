import AppKit
import SwiftUI

@MainActor
final class QuickNotePanelController {
    var onNoteCreated: ((QuickNoteRecord) -> Void)?

    private let notesService: AppleNotesService
    private var panel: QuickNoteFloatingPanel?

    init(notesService: AppleNotesService) {
        self.notesService = notesService
    }

    func show(relativeTo anchorFrame: NSRect? = nil) {
        let panel = panel ?? makePanel()
        self.panel = panel
        position(panel, relativeTo: anchorFrame)
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()

        Task { [weak self] in
            await self?.notesService.refreshFolders()
        }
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

    private func makePanel() -> QuickNoteFloatingPanel {
        let size = NSSize(width: 420, height: 440)
        let panel = QuickNoteFloatingPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .fullSizeContentView, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        panel.title = "新建速记"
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
            rootView: QuickNotePanelView(
                notesService: notesService,
                onNoteCreated: { [weak self] record in
                    self?.onNoteCreated?(record)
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

private final class QuickNoteFloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
private struct QuickNotePanelView: View {
    @ObservedObject var notesService: AppleNotesService
    let onNoteCreated: (QuickNoteRecord) -> Void
    let onClose: () -> Void

    @State private var title = ""
    @State private var bodyText = ""
    @State private var selectedFolder: String
    @State private var openAfterCreate = true
    @State private var showRecentNotes = false
    @State private var isRefreshingFolders = false
    @State private var displayedError: ErrorPresentation?
    @FocusState private var focusedField: Field?

    private let amber = Color(red: 1.0, green: 0.77, blue: 0.32)
    private let amberDeep = Color(red: 0.98, green: 0.58, blue: 0.20)
    private let ink = Color(red: 0.22, green: 0.14, blue: 0.04)

    init(
        notesService: AppleNotesService,
        onNoteCreated: @escaping (QuickNoteRecord) -> Void,
        onClose: @escaping () -> Void
    ) {
        self.notesService = notesService
        self.onNoteCreated = onNoteCreated
        self.onClose = onClose
        _selectedFolder = State(initialValue: notesService.folders.first ?? "备忘录")
    }

    private enum Field: Hashable {
        case title
        case body
    }

    private struct ErrorPresentation: Equatable {
        let title: String
        let message: String
        let detail: String?
        let showsPermissionButton: Bool
    }

    private var folderOptions: [String] {
        var options = notesService.folders.isEmpty ? ["备忘录"] : notesService.folders
        if !selectedFolder.isEmpty, !options.contains(selectedFolder) {
            options.append(selectedFolder)
        }
        return options
    }

    var body: some View {
        VStack(spacing: 9) {
            header
            titleField
            controlsRow
            if let displayedError {
                errorBanner(displayedError)
            }
            editorSection
            recentSection
            footer
        }
        .padding(.horizontal, 18)
        .padding(.top, 14)
        .padding(.bottom, 14)
        .frame(width: 420, height: 440, alignment: .top)
        .background(backgroundLayer)
        .preferredColorScheme(.dark)
        .tint(amber)
        .onAppear {
            focusedField = .title
        }
        .onChange(of: notesService.folders) { newFolders in
            if !newFolders.contains(selectedFolder) {
                selectedFolder = newFolders.first ?? "备忘录"
            }
        }
        .onExitCommand {
            onClose()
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
                .fill(amber.opacity(0.11))
                .frame(width: 230, height: 230)
                .blur(radius: 55)
                .offset(x: 150, y: -180)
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
                Image(systemName: "note.text")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(amber)
            }
            .frame(width: 34, height: 34)

            VStack(alignment: .leading, spacing: 1) {
                Text("新建速记")
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.96))
                Text("乔巴替你收好，这一瞬的灵感")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color.white.opacity(0.52))
            }

            Spacer(minLength: 4)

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

    private var titleField: some View {
        TextField("给速记起个标题…", text: $title)
            .textFieldStyle(.plain)
            .font(.system(size: 14, weight: .semibold))
            .focused($focusedField, equals: .title)
            .onSubmit {
                focusedField = .body
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.black.opacity(0.20))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color.white.opacity(0.085), lineWidth: 1)
            )
    }

    private var controlsRow: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                Image(systemName: "folder.fill")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(amber)
                Picker("目标文件夹", selection: $selectedFolder) {
                    ForEach(folderOptions, id: \.self) { folder in
                        Text(folder).tag(folder)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: 132)

                Button {
                    refreshFolders()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(isRefreshingFolders ? 0.38 : 0.72))
                        .frame(width: 22, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isRefreshingFolders)
                .help("刷新备忘录文件夹")
            }
            .padding(.leading, 9)
            .padding(.trailing, 4)
            .frame(height: 30)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.white.opacity(0.075))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(Color.white.opacity(0.06), lineWidth: 1)
            )

            Spacer(minLength: 0)

            Toggle("保存后打开备忘录", isOn: $openAfterCreate)
                .toggleStyle(.checkbox)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.82))
                .fixedSize()
        }
        .frame(height: 30)
    }

    private func errorBanner(_ error: ErrorPresentation) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(amber)

            VStack(alignment: .leading, spacing: 2) {
                Text(error.title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.95))
                    .lineLimit(1)
                Text(error.message)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color.white.opacity(0.66))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 4)

            if error.showsPermissionButton {
                Button("打开设置") {
                    notesService.openAutomationPrivacySettings()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(amber)
                .help("打开系统设置中的“自动化”权限")
            }

            Button {
                displayedError = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.55))
                    .frame(width: 18, height: 22)
            }
            .buttonStyle(.plain)
            .help("关闭提示")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.orange.opacity(0.14))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.orange.opacity(0.27), lineWidth: 1)
        )
        .help(error.detail ?? error.message)
    }

    private var editorSection: some View {
        ZStack(alignment: .topLeading) {
            if bodyText.isEmpty {
                Text("把想法写在这里…\n可以换行，保存时会安全地写入备忘录。")
                    .font(.system(size: 12.5))
                    .lineSpacing(3)
                    .foregroundStyle(Color.white.opacity(0.30))
                    .padding(.horizontal, 13)
                    .padding(.vertical, 12)
                    .allowsHitTesting(false)
            }
            editorWithTransparentBackground
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.black.opacity(0.16))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var editorBase: some View {
        TextEditor(text: $bodyText)
            .font(.system(size: 13))
            .lineSpacing(3)
            .focused($focusedField, equals: .body)
            .padding(5)
            .background(Color.clear)
    }

    @ViewBuilder
    private var editorWithTransparentBackground: some View {
        if #available(macOS 13.0, *) {
            editorBase
                .scrollContentBackground(.hidden)
        } else {
            editorBase
        }
    }

    private var recentSection: some View {
        VStack(spacing: 5) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    showRecentNotes.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 11, weight: .semibold))
                    Text("最近速记")
                        .font(.system(size: 11.5, weight: .semibold))
                    Text("\(notesService.recentNotes.count)")
                        .font(.system(size: 9.5, weight: .bold, design: .rounded))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(Color.white.opacity(0.10)))
                    Spacer(minLength: 0)
                    Text(showRecentNotes ? "收起" : "展开")
                        .font(.system(size: 10))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .bold))
                        .rotationEffect(.degrees(showRecentNotes ? 180 : 0))
                }
                .foregroundStyle(Color.white.opacity(0.76))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .frame(height: 22)

            if showRecentNotes {
                recentNotesList
                    .frame(height: 86)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    @ViewBuilder
    private var recentNotesList: some View {
        if notesService.recentNotes.isEmpty {
            VStack(spacing: 4) {
                Image(systemName: "pawprint")
                    .font(.system(size: 15))
                    .foregroundStyle(amber.opacity(0.55))
                Text("还没有速记，写下第一条吧")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color.white.opacity(0.5))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.white.opacity(0.04))
            )
        } else {
            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(spacing: 5) {
                    ForEach(notesService.recentNotes) { note in
                        recentNoteRow(note)
                    }
                }
                .padding(.horizontal, 2)
                .padding(.vertical, 1)
            }
        }
    }

    private func recentNoteRow(_ note: QuickNoteRecord) -> some View {
        HStack(alignment: .top, spacing: 8) {
            RoundedRectangle(cornerRadius: 2)
                .fill(amber.opacity(0.72))
                .frame(width: 3, height: 26)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(note.title.isEmpty ? "无标题速记" : note.title)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.93))
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    Text(note.createdAt.formatted(date: .numeric, time: .shortened))
                        .font(.system(size: 9.5))
                        .foregroundStyle(Color.white.opacity(0.42))
                }
                if !note.body.isEmpty {
                    Text(note.body.replacingOccurrences(of: "\n", with: " "))
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color.white.opacity(0.58))
                        .lineLimit(1)
                }
                Text(note.folderName)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(amber.opacity(0.8))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.white.opacity(0.055))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color.white.opacity(0.055), lineWidth: 1)
        )
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Text("写完，乔巴会为你开心地冒个泡")
                .font(.system(size: 10.5))
                .foregroundStyle(Color.white.opacity(0.45))
                .lineLimit(1)

            Spacer(minLength: 0)

            Button {
                save()
            } label: {
                HStack(spacing: 6) {
                    if notesService.isSaving {
                        ProgressView()
                            .controlSize(.small)
                            .tint(ink)
                    } else {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10.5, weight: .bold))
                    }
                    Text(notesService.isSaving ? "保存中…" : "保存速记")
                        .font(.system(size: 12.5, weight: .semibold))
                    Text("⌘↩")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(Color.black.opacity(0.13))
                        )
                }
                .foregroundStyle(ink)
                .padding(.horizontal, 12)
                .frame(height: 34)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [amber, amberDeep],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .stroke(Color.white.opacity(0.25), lineWidth: 0.7)
                )
                .shadow(color: Color.black.opacity(0.25), radius: 6, x: 0, y: 3)
                .opacity(notesService.isSaving ? 0.72 : 1)
            }
            .buttonStyle(.plain)
            .disabled(notesService.isSaving)
            .keyboardShortcut(.return, modifiers: .command)
            .help("保存到 Apple 备忘录 (⌘↩)")
        }
        .frame(height: 34)
    }

    private func refreshFolders() {
        guard !isRefreshingFolders else { return }
        isRefreshingFolders = true
        Task { @MainActor in
            await notesService.refreshFolders()
            isRefreshingFolders = false
        }
    }

    private func save() {
        guard !notesService.isSaving else { return }
        displayedError = nil
        let pendingTitle = title
        let pendingBody = bodyText
        let pendingFolder = selectedFolder
        let pendingOpen = openAfterCreate

        Task { @MainActor in
            do {
                let record = try await notesService.createNote(
                    title: pendingTitle,
                    body: pendingBody,
                    folderName: pendingFolder.isEmpty ? nil : pendingFolder,
                    openAfterCreate: pendingOpen
                )
                title = ""
                bodyText = ""
                showRecentNotes = false
                focusedField = .title
                onNoteCreated(record)
                onClose()
            } catch let error as AppleNotesError {
                present(error)
            } catch {
                displayedError = ErrorPresentation(
                    title: "这次没能写进备忘录",
                    message: error.localizedDescription,
                    detail: error.localizedDescription,
                    showsPermissionButton: false
                )
            }
        }
    }

    private func present(_ error: AppleNotesError) {
        switch error {
        case .emptyContent:
            displayedError = ErrorPresentation(
                title: "还差一点内容",
                message: "写个标题或正文，再按 ⌘↩ 保存。",
                detail: error.localizedDescription,
                showsPermissionButton: false
            )
        case .permissionDenied(let detail):
            displayedError = ErrorPresentation(
                title: "需要「备忘录」自动化权限",
                message: "到 系统设置 → 隐私与安全性 → 自动化 中允许 DockCat 控制备忘录，然后重试。",
                detail: detail,
                showsPermissionButton: true
            )
        case .executionFailed(let detail):
            displayedError = ErrorPresentation(
                title: "这次没能写进备忘录",
                message: detail,
                detail: detail,
                showsPermissionButton: false
            )
        }
    }
}
