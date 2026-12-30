import AppKit
import Combine
import Foundation

@MainActor
final class KimiCodeService: ObservableObject {
    nonisolated static let workingDirectoryDefaultsKey = "kimiChat.workingDirectory"
    nonisolated static let cliPathDefaultsKey = "kimiChat.cliPath"
    nonisolated static let preferredWorkingDirectory = "/Users/lion/Desktop/Vibe Coding/dockcat"
    private static let maxRetainedMessages = 200

    @Published var messages: [KimiChatMessage] = []
    @Published var isRunning: Bool = false
    @Published var currentSessionID: String?
    @Published var permissionMode: KimiPermissionMode = .standard
    @Published var workingDirectory: String {
        didSet {
            guard oldValue != workingDirectory else { return }
            defaults.set(workingDirectory, forKey: Self.workingDirectoryDefaultsKey)
        }
    }
    @Published var cliPath: String {
        didSet {
            guard oldValue != cliPath else { return }
            defaults.set(cliPath, forKey: Self.cliPathDefaultsKey)
        }
    }
    @Published var statusText: String = "就绪"

    /// Lets the main controller switch Qiaoba into the "book thinking" pose while the CLI works.
    var onThinkingStateChanged: ((Bool) -> Void)?
    /// Executes structured Qiaoba commands parsed from Kimi replies or quick command chips,
    /// returning human-readable badges describing what was performed.
    var onExecuteCommands: (([QiaobaCommand]) -> [String])?

    private let defaults: UserDefaults

    private var runningProcess: Process?
    private var stdoutPipe: Pipe?
    private var stderrPipe: Pipe?
    private var activeRunID: UUID?
    private var assistantMessageID: UUID?
    private var rawAssistantText = ""
    private var injectedProtocolForCurrentSession = false
    private var receivedJSONEvent = false
    private var stdoutBuffer = Data()
    private var stderrBuffer = Data()
    private var stdoutReachedEOF = false
    private var stderrReachedEOF = false
    private var exitStatusCode: Int32?
    private var exitWasSignaled = false
    private var runErrorMessage: String?
    private var finalizeTask: Task<Void, Never>?
    private var thinkingNotificationActive = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.workingDirectory = Self.initialWorkingDirectory(defaults: defaults)
        self.cliPath = Self.initialCLIPath(defaults: defaults)

        if defaults.string(forKey: Self.workingDirectoryDefaultsKey) != workingDirectory {
            defaults.set(workingDirectory, forKey: Self.workingDirectoryDefaultsKey)
        }
    }

    // MARK: - Public actions

    /// Zero-latency execution for curated Quick Command Chips in the chat composer.
    func executeQuickCommand(_ preset: QiaobaQuickCommand) {
        messages.append(KimiChatMessage(role: .user, text: preset.userEcho))
        let badges = onExecuteCommands?(preset.commands) ?? []
        messages.append(
            KimiChatMessage(
                role: .assistant,
                text: preset.replyLine,
                isStreaming: false,
                executedBadges: badges
            )
        )
        trimMessagesIfNeeded()
        if !isRunning {
            statusText = badges.isEmpty ? "就绪" : "已指挥乔巴"
        }
    }

    func send(prompt: String) {
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrompt.isEmpty else { return }

        // Direct `/cat ...` or `/乔巴 ...` commands execute locally with zero latency.
        if let direct = QiaobaCommandParser.parseDirectSlashCommand(trimmedPrompt) {
            messages.append(KimiChatMessage(role: .user, text: trimmedPrompt))
            let badges = onExecuteCommands?(direct.commands) ?? []
            messages.append(
                KimiChatMessage(
                    role: .assistant,
                    text: direct.reply,
                    isStreaming: false,
                    executedBadges: badges
                )
            )
            trimMessagesIfNeeded()
            if !isRunning {
                statusText = badges.isEmpty ? "就绪" : "已指挥乔巴"
            }
            return
        }

        guard !isRunning else { return }

        messages.append(KimiChatMessage(role: .user, text: trimmedPrompt))

        let directoryPath = workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isDirectory(directoryPath) else {
            reportImmediateError(
                "工作目录不存在或不可访问：\n\(workingDirectory)\n请点击工具栏的目录按钮重新选择。",
                status: "工作目录不可用"
            )
            return
        }

        let executablePath = cliPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard FileManager.default.isExecutableFile(atPath: executablePath) else {
            reportImmediateError(
                "找不到可执行的 Kimi CLI：\n\(executablePath)\n请检查 Kimi Code 已安装，并确认 CLI 路径可执行。",
                status: "未找到 Kimi CLI"
            )
            return
        }

        var promptSections: [String] = []
        let shouldInjectProtocol = !injectedProtocolForCurrentSession
        if shouldInjectProtocol {
            promptSections.append(QiaobaCommandParser.sessionProtocolPreamble)
        }
        if permissionMode == .standard {
            promptSections.append(
                "[权限模式：安全问答] 本次对话处于只读安全模式：请勿修改、创建或删除任何本地文件，也勿执行会改变系统/仓库状态的写操作或命令；如需改动请给出建议步骤即可（但允许按协议使用 [[QIAOBA:...]] 控制桌面宠物乔巴）。"
            )
        }
        promptSections.append(trimmedPrompt)
        let effectivePrompt = promptSections.joined(separator: "\n")

        // Note: Kimi Code CLI 2.11+ forbids combining `--prompt` (`-p`) with `--yolo`/`--auto`.
        // Non-interactive `-p` already supports autonomous tool execution; `--yolo` is only passed
        // during interactive Terminal handoff (`openInTerminal`).
        var arguments = ["-p", effectivePrompt, "--output-format", "stream-json"]
        if let sessionID = currentSessionID?.trimmingCharacters(in: .whitespacesAndNewlines), !sessionID.isEmpty {
            arguments.append(contentsOf: ["-S", sessionID])
        }

        let runID = UUID()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        process.currentDirectoryURL = URL(fileURLWithPath: directoryPath, isDirectory: true)
        process.environment = Self.environmentForCLI()
        process.standardInput = FileHandle.nullDevice

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        // Hopping through explicitly-isolated sendable closures keeps FileHandle and Process
        // out of the main actor boundary; only Data and primitive values cross threads.
        let onStdout: @MainActor @Sendable (Data) -> Void = { [weak self] data in
            self?.consumeStdout(data, runID: runID)
        }
        let onStderr: @MainActor @Sendable (Data) -> Void = { [weak self] data in
            self?.consumeStderr(data, runID: runID)
        }
        let onStdoutEOF: @MainActor @Sendable () -> Void = { [weak self] in
            self?.streamDidReachEOF(isStdout: true, runID: runID)
        }
        let onStderrEOF: @MainActor @Sendable () -> Void = { [weak self] in
            self?.streamDidReachEOF(isStdout: false, runID: runID)
        }
        let onExit: @MainActor @Sendable (Int32, Bool) -> Void = { [weak self] status, wasSignaled in
            self?.processDidExit(runID: runID, status: status, wasSignaled: wasSignaled)
        }

        outPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                Task { @MainActor in onStdoutEOF() }
            } else {
                Task { @MainActor in onStdout(data) }
            }
        }
        errPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                Task { @MainActor in onStderrEOF() }
            } else {
                Task { @MainActor in onStderr(data) }
            }
        }
        process.terminationHandler = { finishedProcess in
            let status = finishedProcess.terminationStatus
            let wasSignaled = finishedProcess.terminationReason == .uncaughtSignal
            Task { @MainActor in onExit(status, wasSignaled) }
        }

        do {
            try process.run()
        } catch {
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            process.terminationHandler = nil
            reportImmediateError(
                "无法启动 Kimi CLI：\n\(error.localizedDescription)\n请确认该文件可执行，并检查当前工作目录。",
                status: "启动失败"
            )
            return
        }

        let placeholder = KimiChatMessage(role: .assistant, text: "", isStreaming: true)
        if shouldInjectProtocol {
            injectedProtocolForCurrentSession = true
        }
        activeRunID = runID
        runningProcess = process
        stdoutPipe = outPipe
        stderrPipe = errPipe
        assistantMessageID = placeholder.id
        rawAssistantText = ""
        receivedJSONEvent = false
        stdoutBuffer = Data()
        stderrBuffer = Data()
        stdoutReachedEOF = false
        stderrReachedEOF = false
        exitStatusCode = nil
        exitWasSignaled = false
        runErrorMessage = nil
        messages.append(placeholder)
        trimMessagesIfNeeded()
        isRunning = true
        statusText = "正在思考…"
        notifyThinking(true)
    }

    func cancel() {
        guard isRunning, let runID = activeRunID else { return }
        if let process = runningProcess, process.isRunning {
            process.terminate()
        }
        finalizeRun(runID: runID, cancelled: true)
    }

    func startNewSession() {
        if isRunning {
            cancel()
        }
        finalizeTask?.cancel()
        finalizeTask = nil
        activeRunID = nil
        runningProcess = nil
        stdoutPipe?.fileHandleForReading.readabilityHandler = nil
        stderrPipe?.fileHandleForReading.readabilityHandler = nil
        stdoutPipe = nil
        stderrPipe = nil
        assistantMessageID = nil
        rawAssistantText = ""
        injectedProtocolForCurrentSession = false
        receivedJSONEvent = false
        stdoutBuffer = Data()
        stderrBuffer = Data()
        stdoutReachedEOF = false
        stderrReachedEOF = false
        exitStatusCode = nil
        exitWasSignaled = false
        runErrorMessage = nil
        currentSessionID = nil
        messages = []
        isRunning = false
        statusText = "就绪"
        notifyThinking(false)
    }

    func openInTerminal() {
        let executablePath = cliPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !executablePath.isEmpty else {
            appendOperationalError("CLI 路径为空，无法在终端中接力。", status: "未配置 Kimi CLI")
            return
        }

        var command = "cd \(Self.shellSingleQuoted(workingDirectory)) && \(Self.shellSingleQuoted(executablePath))"
        if let sessionID = currentSessionID?.trimmingCharacters(in: .whitespacesAndNewlines), !sessionID.isEmpty {
            command += " -S \(Self.shellSingleQuoted(sessionID))"
        }
        for flag in permissionMode.terminalArguments {
            command += " \(Self.shellSingleQuoted(flag))"
        }

        let appleScriptLiteral = command
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
        let source = """
        tell application "Terminal"
            activate
            do script "\(appleScriptLiteral)"
        end tell
        """
        guard let script = NSAppleScript(source: source) else {
            appendOperationalError("无法创建终端接力脚本。", status: "终端接力失败")
            return
        }

        var errorInfo: NSDictionary?
        script.executeAndReturnError(&errorInfo)
        if let errorInfo {
            let detail = (errorInfo["NSAppleScriptErrorMessage"] as? String)
                ?? (errorInfo["NSAppleScriptErrorBriefMessage"] as? String)
                ?? "未知错误"
            appendOperationalError("无法在终端中接力：\(detail)", status: "终端接力失败")
        } else if !isRunning {
            statusText = "已接力到终端"
        }
    }

    // MARK: - Initial values and process helpers

    nonisolated private static func initialWorkingDirectory(defaults: UserDefaults) -> String {
        if let stored = defaults.string(forKey: workingDirectoryDefaultsKey) {
            let trimmed = stored.trimmingCharacters(in: .whitespacesAndNewlines)
            if isDirectory(trimmed) {
                return trimmed
            }
        }
        if isDirectory(preferredWorkingDirectory) {
            return preferredWorkingDirectory
        }
        return NSHomeDirectory()
    }

    nonisolated private static func initialCLIPath(defaults: UserDefaults) -> String {
        if let custom = defaults.string(forKey: cliPathDefaultsKey) {
            let trimmed = custom.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        let candidates = [
            NSHomeDirectory() + "/.kimi-code/bin/kimi",
            "/opt/homebrew/bin/kimi",
            "/usr/local/bin/kimi"
        ]
        if let executable = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
            return executable
        }
        return candidates[0]
    }

    nonisolated private static func isDirectory(_ path: String) -> Bool {
        guard !path.isEmpty else { return false }
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    nonisolated private static func environmentForCLI() -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        let preferredPaths = [
            NSHomeDirectory() + "/.kimi-code/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin"
        ].joined(separator: ":")
        if let existing = environment["PATH"], !existing.isEmpty {
            environment["PATH"] = preferredPaths + ":" + existing
        } else {
            environment["PATH"] = preferredPaths
        }
        return environment
    }

    nonisolated private static func shellSingleQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private func trimMessagesIfNeeded() {
        var excess = messages.count - Self.maxRetainedMessages
        guard excess > 0 else { return }
        var index = 0
        while excess > 0 && index < messages.count {
            if let activeID = assistantMessageID, messages[index].id == activeID {
                index += 1
                continue
            }
            messages.remove(at: index)
            excess -= 1
        }
    }

    private func reportImmediateError(_ text: String, status: String) {
        messages.append(KimiChatMessage(role: .error, text: text))
        trimMessagesIfNeeded()
        isRunning = false
        statusText = status
        notifyThinking(false)
    }

    private func appendOperationalError(_ text: String, status: String) {
        messages.append(KimiChatMessage(role: .error, text: text))
        trimMessagesIfNeeded()
        if !isRunning {
            statusText = status
            notifyThinking(false)
        }
    }

    private func notifyThinking(_ active: Bool) {
        guard active != thinkingNotificationActive else { return }
        thinkingNotificationActive = active
        onThinkingStateChanged?(active)
    }

    // MARK: - stdout / stderr handling

    private func consumeStdout(_ data: Data, runID: UUID) {
        guard runID == activeRunID else { return }
        stdoutBuffer.append(data)

        while let newline = stdoutBuffer.firstIndex(of: 0x0A) {
            let lineData = stdoutBuffer[stdoutBuffer.startIndex..<newline]
            stdoutBuffer.removeSubrange(stdoutBuffer.startIndex...newline)
            handleStdoutLine(String(decoding: lineData, as: UTF8.self))
        }
    }

    private func consumeStderr(_ data: Data, runID: UUID) {
        guard runID == activeRunID else { return }
        stderrBuffer.append(data)
        let maximumStderrBytes = 128 * 1024
        if stderrBuffer.count > maximumStderrBytes {
            stderrBuffer = Data(stderrBuffer.suffix(maximumStderrBytes))
        }
    }

    private func streamDidReachEOF(isStdout: Bool, runID: UUID) {
        guard runID == activeRunID else { return }
        if isStdout {
            stdoutReachedEOF = true
        } else {
            stderrReachedEOF = true
        }
        finalizeIfStreamsFinished(runID: runID)
    }

    private func processDidExit(runID: UUID, status: Int32, wasSignaled: Bool) {
        guard runID == activeRunID else { return }
        exitStatusCode = status
        exitWasSignaled = wasSignaled
        if stdoutReachedEOF && stderrReachedEOF {
            scheduleFinalization(runID: runID, delayNanoseconds: 25_000_000)
        } else {
            // EOF notifications normally arrive right after exit. This bounded fallback keeps a
            // pipe quirk from leaving the chat stuck in the running state.
            scheduleFinalization(runID: runID, delayNanoseconds: 450_000_000)
        }
    }

    private func finalizeIfStreamsFinished(runID: UUID) {
        guard runID == activeRunID,
              stdoutReachedEOF,
              stderrReachedEOF,
              exitStatusCode != nil
        else {
            return
        }
        scheduleFinalization(runID: runID, delayNanoseconds: 25_000_000)
    }

    private func scheduleFinalization(runID: UUID, delayNanoseconds: UInt64) {
        finalizeTask?.cancel()
        finalizeTask = Task { @MainActor [weak self] in
            if delayNanoseconds > 0 {
                do {
                    try await Task.sleep(nanoseconds: delayNanoseconds)
                } catch {
                    return
                }
            }
            guard let self, self.activeRunID == runID else { return }
            self.flushBufferedStdout()
            self.finalizeRun(runID: runID, cancelled: false)
        }
    }

    private func flushBufferedStdout() {
        guard !stdoutBuffer.isEmpty else { return }
        let line = String(decoding: stdoutBuffer, as: UTF8.self)
        stdoutBuffer = Data()
        if !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            handleStdoutLine(line)
        }
    }

    private func finalizeRun(runID: UUID, cancelled: Bool) {
        guard runID == activeRunID else { return }

        finalizeTask?.cancel()
        finalizeTask = nil
        flushBufferedStdout()
        let stderrText = String(decoding: stderrBuffer, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let assistantIndex = assistantMessageID.flatMap { id in
            messages.lastIndex(where: { $0.id == id })
        }
        let finalRawText = rawAssistantText
        let parsedResponse = QiaobaCommandParser.parse(finalRawText, stripIncompleteTail: false)
        var pendingCommands: [QiaobaCommand] = []

        if !cancelled, let index = assistantIndex {
            if !parsedResponse.commands.isEmpty {
                pendingCommands = parsedResponse.commands
                messages[index].text = parsedResponse.cleanText.isEmpty
                    ? "收到喵～已经照做啦！"
                    : parsedResponse.cleanText
            } else if !finalRawText.isEmpty {
                messages[index].text = parsedResponse.cleanText
            }
        }

        let hasAssistantText = assistantIndex.map {
            !messages[$0].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        } ?? false

        if cancelled {
            if let index = assistantIndex, !hasAssistantText {
                messages.remove(at: index)
            }
            statusText = "已取消"
        } else {
            let status = exitStatusCode ?? -1
            let wasSignaled = exitWasSignaled
            let reportedError = runErrorMessage?.trimmingCharacters(in: .whitespacesAndNewlines)
            let didFail = wasSignaled || status != 0 || (reportedError?.isEmpty == false)
            var failureText: String?

            if let reportedError, !reportedError.isEmpty {
                var components = [reportedError]
                if !stderrText.isEmpty, !reportedError.contains(stderrText) {
                    components.append(Self.clipped(stderrText, maximumCharacters: 3500))
                }
                failureText = components.joined(separator: "\n\n")
            } else if wasSignaled || status != 0 {
                var components: [String] = []
                if wasSignaled {
                    components.append("Kimi Code 被信号终止（退出码 \(status)）。")
                } else {
                    components.append("Kimi Code 执行失败（退出码 \(status)）。")
                }
                if stderrText.isEmpty {
                    components.append("没有收到可显示的错误详情，请检查 CLI 配置与工作目录。")
                } else {
                    components.append(Self.clipped(stderrText, maximumCharacters: 3500))
                }
                failureText = components.joined(separator: "\n\n")
            }

            if !hasAssistantText {
                if let index = assistantIndex {
                    if didFail {
                        messages.remove(at: index)
                    } else {
                        messages[index].role = .system
                        messages[index].text = "Kimi Code 已完成，这次没有返回可显示的文本。"
                    }
                }
            }

            if let failureText {
                messages.append(KimiChatMessage(role: .error, text: failureText))
                trimMessagesIfNeeded()
            }

            if didFail {
                if currentSessionID == nil {
                    injectedProtocolForCurrentSession = false
                }
                if wasSignaled {
                    statusText = "执行被中断"
                } else if status != 0 {
                    statusText = "执行失败（退出码 \(status)）"
                } else {
                    statusText = "执行出错"
                }
            } else {
                statusText = "就绪"
            }
        }

        for index in messages.indices where messages[index].isStreaming {
            messages[index].isStreaming = false
        }

        stdoutPipe?.fileHandleForReading.readabilityHandler = nil
        stderrPipe?.fileHandleForReading.readabilityHandler = nil
        runningProcess = nil
        let targetMessageIDForBadges = assistantMessageID
        stdoutPipe = nil
        stderrPipe = nil
        activeRunID = nil
        assistantMessageID = nil
        rawAssistantText = ""
        receivedJSONEvent = false
        stdoutBuffer = Data()
        stderrBuffer = Data()
        stdoutReachedEOF = false
        stderrReachedEOF = false
        exitStatusCode = nil
        exitWasSignaled = false
        runErrorMessage = nil
        isRunning = false
        notifyThinking(false)

        // Dispatch parsed Qiaoba commands AFTER notifyThinking(false) so normal state restoration
        // does not immediately overwrite the newly commanded animation or state.
        if !cancelled, !pendingCommands.isEmpty {
            let badges = onExecuteCommands?(pendingCommands) ?? []
            if !badges.isEmpty,
               let msgID = targetMessageIDForBadges,
               let idx = messages.lastIndex(where: { $0.id == msgID }) {
                messages[idx].executedBadges = badges
                statusText = "已指挥乔巴"
            }
        }
    }

    nonisolated private static func clipped(_ text: String, maximumCharacters: Int) -> String {
        guard text.count > maximumCharacters else { return text }
        return "…" + String(text.suffix(maximumCharacters))
    }

    // MARK: - stream-json parsing

    private func handleStdoutLine(_ rawLine: String) {
        guard activeRunID != nil else { return }
        let withoutNewlines = rawLine.trimmingCharacters(in: .newlines)
        guard !withoutNewlines.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        let line = withoutNewlines.hasPrefix("\u{FEFF}")
            ? String(withoutNewlines.dropFirst())
            : withoutNewlines

        guard let data = line.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let event = object as? [String: Any]
        else {
            // In `--output-format stream-json`, child shell commands executed by Kimi's Bash tool
            // can print raw non-JSON lines directly to stdout. Once we know we are in a JSON stream,
            // ignore those raw tool lines so they do not pollute the assistant's reply bubble.
            if !receivedJSONEvent {
                applyAssistantText(line, isDelta: false)
                statusText = "正在回复…"
            }
            return
        }
        receivedJSONEvent = true
        handleEvent(event)
    }

    private func handleEvent(_ event: [String: Any]) {
        captureSessionID(from: event)

        // Some stream formats wrap a delta in an `event` envelope.
        if let nestedEvent = event["event"] as? [String: Any] {
            captureSessionID(from: nestedEvent)
            handleEvent(nestedEvent)
            return
        }

        let message = (event["message"] as? [String: Any]) ?? event
        captureSessionID(from: message)

        let role = (stringValue(event["role"]) ?? stringValue(message["role"]))?.lowercased()
        let typeValue = (stringValue(event["type"]) ?? stringValue(message["type"]) ?? "").lowercased()
        let subtypeValue = (stringValue(event["subtype"]) ?? stringValue(message["subtype"]) ?? "").lowercased()
        let messageType = (stringValue(message["type"]) ?? "").lowercased()
        let typeHint = "\(typeValue) \(subtypeValue)"

        let contentValue: Any? = message["content"] ?? event["content"]
        let deltaValue: Any? = message["delta"] ?? event["delta"]

        let roleIsTool = role == "tool" || role == "function" || role == "function_call"
        let roleIsThought = role == "thought" || role == "thinking" || role == "reasoning"
        let typeIsTool = isToolType(typeValue) || isToolType(subtypeValue)
        let typeIsThought = isThoughtType(typeValue) || isThoughtType(subtypeValue)
        let hasToolCallsArray = (event["tool_calls"] as? [Any])?.isEmpty == false
            || (message["tool_calls"] as? [Any])?.isEmpty == false
        let hasTool = roleIsTool
            || typeIsTool
            || hasToolCallsArray
            || containsSpecialContent(contentValue, matching: isToolType)
            || containsSpecialContent(deltaValue, matching: isToolType)
        let hasThought = roleIsThought
            || typeIsThought
            || containsSpecialContent(contentValue, matching: isThoughtType)
            || containsSpecialContent(deltaValue, matching: isThoughtType)

        let errorFlag = boolValue(event["is_error"])
            || boolValue(event["isError"])
            || boolValue(message["is_error"])
            || boolValue(message["isError"])
        let isError = role == "error"
            || typeValue.contains("error")
            || messageType.contains("error")
            || errorFlag
            || event["error"] != nil
            || message["error"] != nil
        if isError {
            if let detail = extractErrorText(from: event) ?? extractErrorText(from: message),
               !detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                runErrorMessage = detail
            }
            statusText = "执行出错"
            return
        }

        if role == "meta" || role == "system" || role == "user" {
            return
        }
        if roleIsTool {
            updateToolStatus(event: event, message: message)
            return
        }
        if roleIsThought {
            statusText = "正在思考…"
            return
        }
        if typeIsTool {
            updateToolStatus(event: event, message: message)
            return
        }
        if typeIsThought {
            statusText = "正在思考…"
            return
        }

        guard role == nil || role == "assistant" || role == "model" || role == "bot" else {
            return
        }

        var displayedText = false
        if let chunk = extractTextChunk(event: event, message: message, typeHint: typeHint) {
            applyAssistantText(chunk.text, isDelta: chunk.isDelta)
            statusText = "正在回复…"
            displayedText = true
        }

        if hasTool {
            updateToolStatus(event: event, message: message)
        } else if hasThought && !displayedText {
            statusText = "正在思考…"
        }
    }

    private func applyAssistantText(_ chunk: String, isDelta: Bool) {
        guard !chunk.isEmpty,
              let messageID = assistantMessageID,
              let index = messages.firstIndex(where: { $0.id == messageID })
        else {
            return
        }

        let current = rawAssistantText
        let mergedRaw: String
        if current.isEmpty {
            mergedRaw = chunk
        } else if isDelta {
            mergedRaw = current + chunk
        } else if chunk == current {
            mergedRaw = current
        } else if chunk.hasPrefix(current) {
            mergedRaw = chunk
        } else if chunk.count <= current.count && (current.hasPrefix(chunk) || current.hasSuffix(chunk)) {
            mergedRaw = current
        } else {
            mergedRaw = current + chunk
        }

        rawAssistantText = mergedRaw
        let visibleText = QiaobaCommandParser.parse(mergedRaw, stripIncompleteTail: true).cleanText
        if messages[index].text != visibleText {
            messages[index].text = visibleText
        }
        if !messages[index].isStreaming {
            messages[index].isStreaming = true
        }
    }

    private func extractTextChunk(
        event: [String: Any],
        message: [String: Any],
        typeHint: String
    ) -> (text: String, isDelta: Bool)? {
        let suggestsDelta = typeHint.contains("delta") || typeHint.contains("chunk")

        if let deltaValue = message["delta"] ?? event["delta"] {
            if containsSpecialContent(deltaValue, matching: isThoughtType)
                || containsSpecialContent(deltaValue, matching: isToolType)
            {
                return nil
            }
            if let text = extractTextValue(deltaValue), !text.isEmpty {
                return (text, true)
            }
        }

        if let contentValue = message["content"] ?? event["content"],
           let text = extractTextValue(contentValue), !text.isEmpty
        {
            return (text, suggestsDelta)
        }

        if let textValue = message["text"] ?? event["text"],
           let text = extractTextValue(textValue), !text.isEmpty
        {
            return (text, suggestsDelta)
        }

        return nil
    }

    /// Extracts displayable assistant text while deliberately ignoring thinking and tool blocks.
    private func extractTextValue(_ value: Any?) -> String? {
        if let string = value as? String {
            return string
        }
        if let array = value as? [Any] {
            var pieces: [String] = []
            for item in array {
                if let text = extractTextValue(item), !text.isEmpty {
                    pieces.append(text)
                }
            }
            return pieces.isEmpty ? nil : pieces.joined()
        }
        if let dictionary = value as? [String: Any] {
            let blockType = (stringValue(dictionary["type"]) ?? "").lowercased()
            if isThoughtType(blockType) || isToolType(blockType) {
                return nil
            }
            if let text = dictionary["text"] as? String {
                return text
            }
            if let content = dictionary["content"] as? String {
                return content
            }
            if let value = dictionary["value"] as? String {
                return value
            }
            if let delta = dictionary["delta"], let text = extractTextValue(delta) {
                return text
            }
            if let content = dictionary["content"], let text = extractTextValue(content) {
                return text
            }
        }
        return nil
    }

    private func containsSpecialContent(_ value: Any?, matching predicate: (String) -> Bool) -> Bool {
        guard let value else { return false }
        if let array = value as? [Any] {
            return array.contains { containsSpecialContent($0, matching: predicate) }
        }
        guard let dictionary = value as? [String: Any] else { return false }
        if let type = stringValue(dictionary["type"]), predicate(type.lowercased()) {
            return true
        }
        if let delta = dictionary["delta"], containsSpecialContent(delta, matching: predicate) {
            return true
        }
        if let content = dictionary["content"], containsSpecialContent(content, matching: predicate) {
            return true
        }
        return false
    }

    private func isToolType(_ value: String) -> Bool {
        let normalized = value.lowercased()
            .replacingOccurrences(of: "-", with: "_")
            .replacingOccurrences(of: ".", with: "_")
        return normalized.contains("tool")
            || normalized.contains("function_call")
            || normalized == "function"
    }

    private func isThoughtType(_ value: String) -> Bool {
        let normalized = value.lowercased()
        return normalized.contains("thought")
            || normalized.contains("thinking")
            || normalized.contains("reasoning")
    }

    private func updateToolStatus(event: [String: Any], message: [String: Any]) {
        let toolName = findToolName(in: event) ?? findToolName(in: message)
        if let toolName {
            let trimmed = toolName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                statusText = "正在调用工具：\(String(trimmed.prefix(18)))…"
                return
            }
        }
        statusText = "正在调用工具…"
    }

    private func findToolName(in value: Any?) -> String? {
        if let array = value as? [Any] {
            for item in array {
                if let name = findToolName(in: item) {
                    return name
                }
            }
            return nil
        }
        guard let dictionary = value as? [String: Any] else { return nil }
        for key in ["tool_name", "toolName", "name"] {
            if let name = dictionary[key] as? String,
               !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                return name
            }
        }
        for key in ["delta", "content", "tool", "function", "tool_calls"] {
            if let name = findToolName(in: dictionary[key]) {
                return name
            }
        }
        return nil
    }

    private func extractErrorText(from object: [String: Any]) -> String? {
        for key in ["error", "detail", "reason", "error_description"] {
            if let text = plainTextValue(object[key]), !text.isEmpty {
                return text
            }
        }
        if let text = extractTextValue(object["message"]), !text.isEmpty {
            return text
        }
        if let text = object["message"] as? String, !text.isEmpty {
            return text
        }
        if let dictionary = object["message"] as? [String: Any] {
            for key in ["error", "detail", "message", "content"] {
                if let text = plainTextValue(dictionary[key]), !text.isEmpty {
                    return text
                }
            }
        }
        if let text = extractTextValue(object["content"]), !text.isEmpty {
            return text
        }
        return nil
    }

    private func plainTextValue(_ value: Any?) -> String? {
        if let string = value as? String {
            return string
        }
        guard let dictionary = value as? [String: Any] else { return nil }
        for key in ["message", "error", "detail", "text", "reason"] {
            if let string = dictionary[key] as? String, !string.isEmpty {
                return string
            }
        }
        if let text = extractTextValue(dictionary["content"]), !text.isEmpty {
            return text
        }
        return nil
    }

    private func captureSessionID(from object: [String: Any]) {
        for key in ["session_id", "sessionId"] {
            if let raw = object[key] as? String {
                let sessionID = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !sessionID.isEmpty {
                    if currentSessionID != sessionID {
                        currentSessionID = sessionID
                    }
                    return
                }
            }
        }
        if let nestedSession = object["session"] as? [String: Any],
           let raw = nestedSession["id"] as? String
        {
            let sessionID = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !sessionID.isEmpty, currentSessionID != sessionID {
                currentSessionID = sessionID
            }
        }
    }

    private func stringValue(_ value: Any?) -> String? {
        value as? String
    }

    private func boolValue(_ value: Any?) -> Bool {
        if let boolean = value as? Bool {
            return boolean
        }
        if let number = value as? NSNumber {
            return number.boolValue
        }
        return false
    }
}
