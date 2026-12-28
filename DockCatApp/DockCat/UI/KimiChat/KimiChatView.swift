import AppKit
import SwiftUI

private enum KimiPalette {
    static let accent = Color(red: 0.19, green: 0.47, blue: 0.94)
    static let accentLight = Color(red: 0.36, green: 0.68, blue: 0.99)
    static let accentDeep = Color(red: 0.15, green: 0.34, blue: 0.80)
    static let warm = Color(red: 0.96, green: 0.57, blue: 0.27)
    static let success = Color(red: 0.24, green: 0.68, blue: 0.45)
}

@MainActor
struct KimiChatView: View {
    @ObservedObject var service: KimiCodeService
    private let catAvatarImage: (() -> NSImage?)?

    @State private var draft = ""
    @State private var editorHeight: CGFloat = 34
    @State private var copiedMessageID: UUID?
    @State private var showQuickCommands = true
    @Environment(\.colorScheme) private var colorScheme

    private static let bottomAnchorID = "kimi-chat-bottom-anchor"
    private static let quickPrompts: [(symbol: String, text: String)] = [
        ("sparkles", "伸个懒腰，然后帮我开个番茄钟"),
        ("pawprint.fill", "去屏幕边缘溜达一圈，再跟我说句加油的话"),
        ("lightbulb", "帮我总结今天的工作思路"),
        ("folder", "检查当前目录代码结构")
    ]

    init(service: KimiCodeService, catAvatarImage: (() -> NSImage?)? = nil) {
        _service = ObservedObject(wrappedValue: service)
        self.catAvatarImage = catAvatarImage
    }

    var body: some View {
        ZStack {
            backdrop
            VStack(spacing: 0) {
                header
                hairline
                messageArea
                composer
            }
        }
        .frame(minWidth: 400, maxWidth: .infinity, minHeight: 440, maxHeight: .infinity)
    }

    // MARK: - Header

    private var header: some View {
        VStack(spacing: 10) {
            HStack(alignment: .center, spacing: 11) {
                avatarBadge

                VStack(alignment: .leading, spacing: 4) {
                    Text("和乔巴一起问 Kimi Code")
                        .font(.system(size: 15.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.84)
                    statusCapsule
                }

                Spacer(minLength: 8)

                iconAction(systemName: "plus.bubble", helpText: "新会话") {
                    beginNewSession()
                }
                iconAction(systemName: "terminal", helpText: "在终端中接力") {
                    service.openInTerminal()
                }
            }

            HStack(spacing: 8) {
                permissionModePicker
                Spacer(minLength: 4)
                workingDirectoryButton
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 33)
        .padding(.bottom, 11)
    }

    private var portraitImage: NSImage? {
        catAvatarImage?()
    }

    private var avatarBadge: some View {
        ZStack {
            Circle()
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 1.0, green: 0.80, blue: 0.55),
                            Color(red: 0.96, green: 0.49, blue: 0.46)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            if let portraitImage {
                Image(nsImage: portraitImage)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
                    .frame(width: 36, height: 36)
                    .clipShape(Circle())
            } else {
                Image(systemName: "pawprint.fill")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: 38, height: 38)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(Color.white.opacity(0.62), lineWidth: 1))
        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.24 : 0.13), radius: 5, x: 0, y: 2)
        .accessibilityLabel("乔巴头像")
    }

    private var statusTint: Color {
        if service.isRunning {
            return KimiPalette.accent
        }
        if service.statusText == "就绪" {
            return KimiPalette.success
        }
        if service.statusText.contains("失败")
            || service.statusText.contains("出错")
            || service.statusText.contains("未找到")
            || service.statusText.contains("不可用")
        {
            return KimiPalette.warm
        }
        return Color(nsColor: .secondaryLabelColor)
    }

    private var statusCapsule: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(statusTint)
                .frame(width: 6, height: 6)
            Text(service.statusText)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 2.5)
        .background(Capsule().fill(statusTint.opacity(0.12)))
        .overlay(Capsule().strokeBorder(statusTint.opacity(0.18), lineWidth: 0.5))
        .help("Kimi CLI：\(service.cliPath)")
    }

    private var permissionModePicker: some View {
        HStack(spacing: 2) {
            ForEach(KimiPermissionMode.allCases, id: \.self) { mode in
                let isSelected = service.permissionMode == mode
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        service.permissionMode = mode
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: mode.symbolName)
                            .font(.system(size: 10.5, weight: .semibold))
                        Text(mode.displayName)
                            .font(.system(size: 11.5, weight: .semibold))
                        if mode == .yolo {
                            Text("--yolo")
                                .font(.system(size: 9, weight: .medium, design: .monospaced))
                                .opacity(isSelected ? 0.82 : 0.56)
                        }
                    }
                    .foregroundStyle(isSelected ? permissionTint(for: mode) : Color(nsColor: .secondaryLabelColor))
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(
                        Capsule(style: .continuous)
                            .fill(
                                isSelected
                                    ? Color(nsColor: .controlBackgroundColor)
                                        .opacity(colorScheme == .dark ? 0.56 : 0.84)
                                    : Color.clear
                            )
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(
                                isSelected ? permissionTint(for: mode).opacity(0.20) : Color.clear,
                                lineWidth: 0.5
                            )
                    )
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(mode.explanation)
                .accessibilityLabel("\(mode.displayName)，\(mode.explanation)")
            }
        }
        .padding(2.5)
        .background(
            Capsule(style: .continuous)
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.055))
        )
        .overlay(Capsule(style: .continuous).strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5))
        .animation(.easeInOut(duration: 0.16), value: service.permissionMode)
        .fixedSize(horizontal: true, vertical: false)
    }

    private func permissionTint(for mode: KimiPermissionMode) -> Color {
        mode == .yolo ? KimiPalette.warm : KimiPalette.accent
    }

    private var workingDirectoryButton: some View {
        Button(action: chooseWorkingDirectory) {
            HStack(spacing: 5) {
                Image(systemName: "folder")
                    .font(.system(size: 11, weight: .medium))
                Text(directoryDisplayName)
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .foregroundStyle(Color(nsColor: .secondaryLabelColor))
            .padding(.horizontal, 9)
            .frame(height: 29)
            .background(Capsule().fill(Color.primary.opacity(0.05)))
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("工作目录：\(service.workingDirectory)\n点击选择其他目录")
        .accessibilityLabel("选择工作目录，当前为 \(service.workingDirectory)")
    }

    private var directoryDisplayName: String {
        let standardized = URL(fileURLWithPath: service.workingDirectory).standardizedFileURL.path
        if standardized == NSHomeDirectory() {
            return "个人目录"
        }
        let name = URL(fileURLWithPath: standardized).lastPathComponent
        return name.isEmpty ? standardized : name
    }

    private func iconAction(
        systemName: String,
        helpText: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                .frame(width: 29, height: 29)
                .background(Circle().fill(Color.primary.opacity(0.055)))
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.075), lineWidth: 0.5))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(helpText)
        .accessibilityLabel(helpText)
    }

    private var hairline: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.075))
            .frame(height: 0.5)
            .padding(.horizontal, 16)
    }

    // MARK: - Conversation and empty state

    private var messageArea: some View {
        Group {
            if service.messages.isEmpty {
                emptyState
            } else {
                conversation
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(spacing: 14) {
                    ForEach(service.messages) { message in
                        messageRow(message)
                            .id(message.id)
                    }
                    Color.clear
                        .frame(height: 1)
                        .id(Self.bottomAnchorID)
                }
                .padding(.horizontal, 16)
                .padding(.top, 15)
                .padding(.bottom, 10)
            }
            .onAppear {
                proxy.scrollTo(Self.bottomAnchorID, anchor: .bottom)
            }
            .onChange(of: service.messages) { _ in
                proxy.scrollTo(Self.bottomAnchorID, anchor: .bottom)
            }
        }
    }

    @ViewBuilder
    private func messageRow(_ message: KimiChatMessage) -> some View {
        switch message.role {
        case .user:
            HStack(alignment: .top, spacing: 0) {
                Spacer(minLength: 48)
                KimiUserMessageView(message: message)
            }
        case .assistant:
            HStack(alignment: .top, spacing: 0) {
                KimiAssistantMessageView(
                    message: message,
                    isCopied: copiedMessageID == message.id,
                    onCopy: { copyMessage(message) }
                )
                Spacer(minLength: 28)
            }
        case .system:
            HStack {
                Spacer(minLength: 0)
                Text(message.text)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(Color.primary.opacity(0.055))
                    )
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 28)
        case .error:
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(KimiPalette.warm)
                    .padding(.top, 1)
                Text(message.text)
                    .font(.system(size: 12))
                    .foregroundStyle(.primary)
                    .lineSpacing(2.5)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: 420, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(KimiPalette.warm.opacity(colorScheme == .dark ? 0.15 : 0.10))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(KimiPalette.warm.opacity(0.22), lineWidth: 0.6)
            )
        }
    }

    private var emptyState: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 14) {
                welcomePortrait
                VStack(spacing: 6) {
                    Text("今天想让乔巴做什么，或问点什么？")
                        .font(.system(size: 17, weight: .semibold, design: .rounded))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.center)
                    Text("可以直接用自然语言指挥乔巴表演、巡逻、开番茄钟、记备忘录，\n也可以随时向 Kimi Code 提问写代码。")
                        .font(.system(size: 12))
                        .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                        .lineSpacing(3)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(spacing: 8) {
                    ForEach(Array(Self.quickPrompts.indices), id: \.self) { index in
                        quickPromptButton(Self.quickPrompts[index])
                    }
                }
                .padding(.top, 4)

                Text("点击胶囊会立即发送 · 当前目录 \(directoryDisplayName)")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 24)
            .padding(.top, 24)
            .padding(.bottom, 22)
        }
    }

    private var welcomePortrait: some View {
        ZStack {
            Circle()
                .fill(Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.30 : 0.56))
            if let portraitImage {
                Image(nsImage: portraitImage)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
                    .frame(width: 70, height: 70)
                    .clipShape(Circle())
            } else {
                Image(systemName: "pawprint.fill")
                    .font(.system(size: 27, weight: .bold))
                    .foregroundStyle(KimiPalette.accent)
            }
        }
        .frame(width: 78, height: 78)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(KimiPalette.warm.opacity(0.32), lineWidth: 1.1))
        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.18 : 0.08), radius: 8, x: 0, y: 3)
    }

    private func quickPromptButton(_ prompt: (symbol: String, text: String)) -> some View {
        Button {
            sendPrompt(prompt.text)
        } label: {
            HStack(spacing: 9) {
                Image(systemName: prompt.symbol)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(KimiPalette.accent)
                    .frame(width: 18)
                Text(prompt.text)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.84)
                Spacer(minLength: 8)
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 13)
            .frame(height: 36)
            .frame(maxWidth: 330)
            .background(
                Capsule(style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.32 : 0.60))
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(
                        Color.white.opacity(colorScheme == .dark ? 0.12 : 0.65),
                        lineWidth: 0.8
                    )
            )
            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.12 : 0.04), radius: 4, x: 0, y: 2)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(service.isRunning)
        .opacity(service.isRunning ? 0.55 : 1)
        .help("点击立即发送")
    }

    // MARK: - Composer

    private var isDraftEmpty: Bool {
        draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var composer: some View {
        VStack(spacing: 7) {
            quickCommandBar

            HStack(alignment: .bottom, spacing: 9) {
                ZStack(alignment: .topLeading) {
                    if draft.isEmpty {
                        Text("问问 Kimi，或直接指挥乔巴行动…")
                            .font(.system(size: 13.5))
                            .foregroundStyle(.tertiary)
                            .padding(.leading, 8)
                            .padding(.top, 6)
                            .allowsHitTesting(false)
                    }
                    KimiPromptEditor(
                        text: $draft,
                        measuredHeight: $editorHeight,
                        onSubmit: submitDraft
                    )
                    .frame(height: editorHeight)
                }
                .padding(.leading, 5)
                .padding(.trailing, 2)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .fill(
                            Color(nsColor: .textBackgroundColor)
                                .opacity(colorScheme == .dark ? 0.34 : 0.68)
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .strokeBorder(
                            colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.08),
                            lineWidth: 0.7
                        )
                )
                .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.14 : 0.04), radius: 6, x: 0, y: 2)

                sendButton
            }

            HStack(spacing: 4) {
                Text("Enter 发送 · /cat 秒控 · 自然语言指挥乔巴")
                Spacer(minLength: 8)
                if service.isRunning {
                    Text("可继续输入，停止后发送")
                } else {
                    Text(service.permissionMode == .yolo ? "自动执行已开启" : "安全问答模式")
                }
            }
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(.tertiary)
            .padding(.horizontal, 5)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .background(
            LinearGradient(
                colors: [Color.clear, Color.black.opacity(colorScheme == .dark ? 0.10 : 0.025)],
                startPoint: .top,
                endPoint: .bottom
            )
        )
    }

    private var quickCommandBar: some View {
        VStack(spacing: 5) {
            HStack(spacing: 6) {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        showQuickCommands.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "pawprint.fill")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(KimiPalette.warm)
                        Text("快捷指挥")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                        Image(systemName: showQuickCommands ? "chevron.down" : "chevron.up")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.primary.opacity(colorScheme == .dark ? 0.09 : 0.05)))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(showQuickCommands ? "收起快捷指挥栏" : "展开快捷指挥栏")

                Text("一键零延迟触发")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.tertiary)

                Spacer(minLength: 4)
            }

            if showQuickCommands {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(QiaobaQuickCommand.presets) { preset in
                            Button {
                                service.executeQuickCommand(preset)
                            } label: {
                                HStack(spacing: 4.5) {
                                    Image(systemName: preset.symbol)
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(KimiPalette.warm)
                                    Text(preset.title)
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 9.5)
                                .frame(height: 25)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(
                                            Color(nsColor: .controlBackgroundColor)
                                                .opacity(colorScheme == .dark ? 0.42 : 0.72)
                                        )
                                )
                                .overlay(
                                    Capsule(style: .continuous)
                                        .strokeBorder(
                                            KimiPalette.warm.opacity(colorScheme == .dark ? 0.24 : 0.28),
                                            lineWidth: 0.6
                                        )
                                )
                                .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .help("点击立刻让乔巴执行「\(preset.title)」")
                        }
                    }
                    .padding(.vertical, 1)
                }
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
    }

    private var sendButtonTint: Color {
        if service.isRunning {
            return Color(red: 0.91, green: 0.35, blue: 0.32)
        }
        return service.permissionMode == .yolo ? KimiPalette.warm : KimiPalette.accent
    }

    private var sendButton: some View {
        Button {
            if service.isRunning {
                service.cancel()
            } else {
                submitDraft()
            }
        } label: {
            ZStack {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [sendButtonTint.opacity(0.86), sendButtonTint],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                Image(systemName: service.isRunning ? "stop.fill" : "arrow.up")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
            }
            .frame(width: 35, height: 35)
            .overlay(Circle().strokeBorder(Color.white.opacity(0.20), lineWidth: 0.7))
            .shadow(color: sendButtonTint.opacity(0.28), radius: 6, x: 0, y: 3)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!service.isRunning && isDraftEmpty)
        .opacity(service.isRunning || !isDraftEmpty ? 1 : 0.42)
        .help(service.isRunning ? "停止生成" : "发送（Enter）")
        .accessibilityLabel(service.isRunning ? "停止生成" : "发送消息")
    }

    // MARK: - Backdrop

    private var backdrop: some View {
        GeometryReader { proxy in
            ZStack {
                LinearGradient(
                    colors: [
                        KimiPalette.accent.opacity(colorScheme == .dark ? 0.20 : 0.10),
                        Color.clear,
                        KimiPalette.warm.opacity(colorScheme == .dark ? 0.08 : 0.05)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                Circle()
                    .fill(KimiPalette.accent.opacity(colorScheme == .dark ? 0.16 : 0.10))
                    .frame(width: 250, height: 250)
                    .blur(radius: 72)
                    .position(x: proxy.size.width - 25, y: 12)
                Circle()
                    .fill(KimiPalette.warm.opacity(colorScheme == .dark ? 0.09 : 0.07))
                    .frame(width: 230, height: 230)
                    .blur(radius: 70)
                    .position(x: 10, y: proxy.size.height - 20)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    // MARK: - Actions

    private func submitDraft() {
        let prompt = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, !service.isRunning else { return }
        draft = ""
        service.send(prompt: prompt)
    }

    private func sendPrompt(_ prompt: String) {
        guard !service.isRunning else { return }
        service.send(prompt: prompt)
    }

    private func beginNewSession() {
        draft = ""
        copiedMessageID = nil
        service.startNewSession()
    }

    private func copyMessage(_ message: KimiChatMessage) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(message.text, forType: .string)
        copiedMessageID = message.id
    }

    private func chooseWorkingDirectory() {
        let panel = NSOpenPanel()
        panel.title = "选择工作目录"
        panel.message = "Kimi Code 将在这个目录中读取文件与执行任务"
        panel.prompt = "选择这个目录"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = true
        let currentURL = URL(fileURLWithPath: service.workingDirectory, isDirectory: true)
        if FileManager.default.fileExists(atPath: currentURL.path) {
            panel.directoryURL = currentURL
        }
        if panel.runModal() == .OK, let url = panel.url {
            service.workingDirectory = url.path
        }
    }
}

// MARK: - Message bubbles

private struct KimiUserMessageView: View {
    let message: KimiChatMessage

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            Text(message.text)
                .font(.system(size: 13.5))
                .lineSpacing(3)
                .foregroundStyle(.white)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 13)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [KimiPalette.accentLight, KimiPalette.accent],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.7)
                )
                .shadow(color: KimiPalette.accent.opacity(0.20), radius: 8, x: 0, y: 3)
            Text(message.timestamp, style: .time)
                .font(.system(size: 9.5))
                .foregroundStyle(.tertiary)
                .padding(.trailing, 4)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("你：\(message.text)")
    }
}

private struct KimiAssistantMessageView: View {
    let message: KimiChatMessage
    let isCopied: Bool
    let onCopy: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: "sparkles")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(KimiPalette.accent)
                Text("KIMI CODE")
                    .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                    .tracking(0.6)
                    .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                Spacer(minLength: 6)
                if !message.text.isEmpty {
                    Button(action: onCopy) {
                        Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(
                                isCopied ? KimiPalette.success : Color(nsColor: .secondaryLabelColor)
                            )
                            .frame(width: 25, height: 22)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(
                                        isCopied
                                            ? KimiPalette.success.opacity(0.14)
                                            : Color.primary.opacity(0.055)
                                    )
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .help(isCopied ? "已复制" : "复制回复")
                    .accessibilityLabel(isCopied ? "已复制回复" : "复制回复")
                }
            }

            if message.text.isEmpty {
                if message.isStreaming {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.72)
                        Text("正在思考…")
                            .font(.system(size: 12.5))
                            .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                    }
                    .frame(minHeight: 22, alignment: .leading)
                } else {
                    Text("（空回复）")
                        .font(.system(size: 12.5))
                        .italic()
                        .foregroundStyle(.tertiary)
                }
            } else {
                KimiMarkdownText(source: message.text)
                if message.isStreaming {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.65)
                        Text("正在生成…")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.tertiary)
                    }
                }
            }

            if !message.executedBadges.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        Image(systemName: "pawprint.fill")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(KimiPalette.success)
                        ForEach(Array(message.executedBadges.enumerated()), id: \.offset) { _, badge in
                            Text(badge)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(KimiPalette.success)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(KimiPalette.success.opacity(colorScheme == .dark ? 0.18 : 0.12))
                                )
                                .overlay(
                                    Capsule(style: .continuous)
                                        .strokeBorder(KimiPalette.success.opacity(0.24), lineWidth: 0.5)
                                )
                        }
                    }
                }
                .padding(.top, 1)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: 400, alignment: .leading)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(.ultraThinMaterial)
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(
                        Color(nsColor: .controlBackgroundColor)
                            .opacity(colorScheme == .dark ? 0.24 : 0.44)
                    )
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    Color.white.opacity(colorScheme == .dark ? 0.11 : 0.60),
                    lineWidth: 0.7
                )
        )
        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.14 : 0.055), radius: 8, x: 0, y: 3)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Kimi Code 的回复")
    }
}

// MARK: - Markdown

private enum KimiMarkdownBlock {
    case prose(String)
    case heading(level: Int, text: String)
    case code(language: String?, content: String)
}

private struct KimiMarkdownText: View {
    let source: String

    @Environment(\.colorScheme) private var colorScheme

    private var blocks: [KimiMarkdownBlock] {
        Self.parseBlocks(source)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.indices), id: \.self) { index in
                blockView(blocks[index])
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func blockView(_ block: KimiMarkdownBlock) -> some View {
        switch block {
        case .prose(let text):
            Text(Self.attributed(text))
                .font(.system(size: 13.5))
                .foregroundStyle(.primary)
                .lineSpacing(3.2)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        case .heading(let level, let text):
            Text(Self.attributed(text))
                .font(.system(size: headingSize(for: level), weight: .semibold, design: .rounded))
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        case .code(let language, let content):
            KimiCodeBlock(language: language, content: content, colorScheme: colorScheme)
        }
    }

    private func headingSize(for level: Int) -> CGFloat {
        switch level {
        case 1:
            return 16.5
        case 2:
            return 15.2
        default:
            return 14.2
        }
    }

    private static func attributed(_ source: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )
        return (try? AttributedString(markdown: source, options: options)) ?? AttributedString(source)
    }

    private static func parseBlocks(_ source: String) -> [KimiMarkdownBlock] {
        var blocks: [KimiMarkdownBlock] = []
        var proseLines: [String] = []
        var codeLines: [String] = []
        var codeLanguage: String?
        var insideCodeFence = false

        func flushProse() {
            guard !proseLines.isEmpty else { return }
            let text = proseLines.joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            proseLines.removeAll(keepingCapacity: true)
            if !text.isEmpty {
                blocks.append(.prose(text))
            }
        }

        for line in source.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if insideCodeFence {
                    blocks.append(
                        .code(
                            language: codeLanguage,
                            content: codeLines.joined(separator: "\n")
                        )
                    )
                    codeLines.removeAll(keepingCapacity: true)
                    codeLanguage = nil
                    insideCodeFence = false
                } else {
                    flushProse()
                    insideCodeFence = true
                    let info = trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces)
                    codeLanguage = info.isEmpty ? nil : String(info)
                }
                continue
            }

            if insideCodeFence {
                codeLines.append(line)
                continue
            }

            let leadingHashes = trimmed.prefix(while: { $0 == "#" }).count
            if (1...4).contains(leadingHashes) {
                let afterHashes = trimmed.dropFirst(leadingHashes)
                if afterHashes.hasPrefix(" ") {
                    flushProse()
                    let headingText = afterHashes.dropFirst()
                        .trimmingCharacters(in: .whitespaces)
                    if !headingText.isEmpty {
                        blocks.append(.heading(level: leadingHashes, text: headingText))
                    }
                    continue
                }
            }

            proseLines.append(line)
        }

        if insideCodeFence {
            blocks.append(
                .code(
                    language: codeLanguage,
                    content: codeLines.joined(separator: "\n")
                )
            )
        } else {
            flushProse()
        }
        return blocks
    }
}

private struct KimiCodeBlock: View {
    let language: String?
    let content: String
    let colorScheme: ColorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let language, !language.isEmpty {
                Text(language.uppercased())
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .tracking(0.5)
                    .foregroundStyle(.tertiary)
            }
            Text(verbatim: content.isEmpty ? " " : content)
                .font(.system(size: 12, weight: .regular, design: .monospaced))
                .foregroundStyle(.primary)
                .lineSpacing(2.4)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(
                    Color(nsColor: .textBackgroundColor)
                        .opacity(colorScheme == .dark ? 0.36 : 0.56)
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
    }
}

// MARK: - Growing prompt editor

private struct KimiPromptEditor: NSViewRepresentable {
    @Binding var text: String
    @Binding var measuredHeight: CGFloat
    let onSubmit: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.verticalScrollElasticity = .none

        let textView = NSTextView()
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.isEditable = true
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.backgroundColor = .clear
        textView.textColor = .labelColor
        textView.font = .systemFont(ofSize: 13.5)
        textView.textContainerInset = NSSize(width: 3, height: 6)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = .zero
        textView.maxSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(
            width: 0,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.string = text
        textView.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))

        scrollView.documentView = textView
        context.coordinator.textView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = context.coordinator.textView else { return }

        if textView.string != text {
            textView.string = text
            textView.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        }
        context.coordinator.updateLayout(scrollView: scrollView, textView: textView)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: KimiPromptEditor
        weak var textView: NSTextView?
        private var lastReportedHeight: CGFloat = 0

        init(_ parent: KimiPromptEditor) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            if parent.text != textView.string {
                parent.text = textView.string
            }
        }

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard commandSelector == #selector(NSResponder.insertNewline(_:)) else { return false }
            // Let the input method commit its marked text before treating Return as a send.
            guard !textView.hasMarkedText() else { return false }

            if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                textView.insertText("\n", replacementRange: textView.selectedRange())
                return true
            }

            parent.onSubmit()
            return true
        }

        func updateLayout(scrollView: NSScrollView, textView: NSTextView) {
            let width = scrollView.contentSize.width
            guard width > 1 else { return }

            let inset = textView.textContainerInset
            let font = textView.font ?? NSFont.systemFont(ofSize: 13.5)
            let paragraphStyle = NSMutableParagraphStyle()
            paragraphStyle.lineBreakMode = .byWordWrapping
            paragraphStyle.lineSpacing = 2
            let measurementText = textView.string.hasSuffix("\n") ? textView.string + " " : textView.string
            let measuringWidth = max(20, width - inset.width * 2)
            let bounds = (measurementText as NSString).boundingRect(
                with: NSSize(width: measuringWidth, height: CGFloat.greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: font, .paragraphStyle: paragraphStyle]
            )
            let contentHeight = ceil(bounds.height) + inset.height * 2 + 2
            let visibleHeight = min(max(contentHeight, 32), 112)
            let documentHeight = max(contentHeight, visibleHeight)

            if abs(textView.frame.width - width) > 0.5 || abs(textView.frame.height - documentHeight) > 0.5 {
                textView.frame = NSRect(x: 0, y: 0, width: width, height: documentHeight)
            }

            let isScrollable = contentHeight > 113
            scrollView.hasVerticalScroller = isScrollable
            scrollView.verticalScrollElasticity = isScrollable ? .automatic : .none

            if abs(lastReportedHeight - visibleHeight) > 0.5 {
                lastReportedHeight = visibleHeight
                let heightBinding = parent.$measuredHeight
                let newHeight = visibleHeight
                // SwiftUI must not be mutated synchronously from inside its layout pass.
                Task { @MainActor in
                    heightBinding.wrappedValue = newHeight
                }
            }
        }
    }
}
