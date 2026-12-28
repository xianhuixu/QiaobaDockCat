import AppKit
import Combine
import Foundation

struct QuickNoteRecord: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let title: String
    let body: String
    let folderName: String
    let createdAt: Date

    init(
        id: UUID = UUID(),
        title: String,
        body: String,
        folderName: String,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.body = body
        self.folderName = folderName
        self.createdAt = createdAt
    }
}

enum AppleNotesError: LocalizedError, Sendable, Equatable {
    case emptyContent
    case permissionDenied(String)
    case executionFailed(String)

    var errorDescription: String? {
        switch self {
        case .emptyContent:
            return "标题和正文不能同时为空，写点什么再保存吧。"
        case .permissionDenied:
            return "DockCat 还没有获得访问“备忘录”的自动化权限。"
        case .executionFailed(let message):
            return "创建备忘录失败：\(message)"
        }
    }

    var failureReason: String? {
        switch self {
        case .emptyContent:
            return nil
        case .permissionDenied(let message):
            return message.isEmpty ? nil : message
        case .executionFailed(let message):
            return message.isEmpty ? nil : message
        }
    }

    var recoverySuggestion: String? {
        switch self {
        case .permissionDenied:
            return "请在“系统设置 → 隐私与安全性 → 自动化”中允许 DockCat 控制“备忘录”，然后重试。"
        case .emptyContent, .executionFailed:
            return nil
        }
    }
}

@MainActor
final class AppleNotesService: ObservableObject {
    @Published var folders: [String] = ["备忘录", "Notes"]
    @Published var recentNotes: [QuickNoteRecord] = []
    @Published var isSaving: Bool = false

    private let fileManager: FileManager
    private let recentNotesURL: URL
    private let maximumRecentNotes = 10

    init(fileManager: FileManager = .default, applicationSupportURL: URL? = nil) {
        self.fileManager = fileManager
        let supportRoot = applicationSupportURL ?? Self.defaultApplicationSupportDirectory(fileManager: fileManager)
        self.recentNotesURL = supportRoot
            .appendingPathComponent("DockCat", isDirectory: true)
            .appendingPathComponent("recent_notes.json", isDirectory: false)
        self.recentNotes = Self.loadRecentNotes(from: recentNotesURL)
    }

    /// Reads folder names from Notes without blocking the main actor.
    /// A denied or failed Apple Events request leaves the current list untouched.
    func refreshFolders() async {
        do {
            let output = try await Self.executeAppleScript(
                Self.listFoldersScript,
                environment: [:]
            )
            guard !Task.isCancelled else { return }

            var seen = Set<String>()
            var discovered: [String] = []
            for rawLine in output.split(whereSeparator: \.isNewline) {
                let name = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty, !Self.isDeletedFolderName(name), seen.insert(name).inserted else {
                    continue
                }
                discovered.append(name)
            }
            if !discovered.isEmpty {
                folders = discovered
            }
        } catch {
            DockCatLog.app.warning("Apple Notes folder refresh failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Creates a native Apple Notes note. User content is passed through the
    /// process environment into a static AppleScript; it is never interpolated
    /// into script source. The note body is HTML-escaped before transmission.
    func createNote(
        title: String,
        body: String,
        folderName: String?,
        openAfterCreate: Bool
    ) async throws -> QuickNoteRecord {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty || !trimmedBody.isEmpty else {
            throw AppleNotesError.emptyContent
        }

        isSaving = true
        defer { isSaving = false }

        let safeBody = Self.safeHTML(from: body)
        let noteHTML = "<html><body><div>" + safeBody + "</div></body></html>"
        let requestedFolder = (folderName ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let output: String
        do {
            output = try await Self.executeAppleScript(
                Self.createNoteScript,
                environment: [
                    "DOCKCAT_NOTE_TITLE": title,
                    "DOCKCAT_NOTE_BODY_HTML": noteHTML,
                    "DOCKCAT_NOTE_FOLDER": requestedFolder,
                    "DOCKCAT_NOTE_OPEN": openAfterCreate ? "1" : "0"
                ]
            )
        } catch {
            throw Self.appleNotesError(from: error)
        }

        let resolvedFolder = output.trimmingCharacters(in: .whitespacesAndNewlines)
        let record = QuickNoteRecord(
            title: title,
            body: body,
            folderName: resolvedFolder.isEmpty
                ? (requestedFolder.isEmpty ? (folders.first ?? "备忘录") : requestedFolder)
                : resolvedFolder,
            createdAt: Date()
        )

        recentNotes.insert(record, at: 0)
        if recentNotes.count > maximumRecentNotes {
            recentNotes = Array(recentNotes.prefix(maximumRecentNotes))
        }
        persistRecentNotes()
        return record
    }

    /// Opens the exact Privacy & Security > Automation pane used by macOS.
    func openAutomationPrivacySettings() {
        guard let settingsURL = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation"
        ) else {
            return
        }
        NSWorkspace.shared.open(settingsURL)
    }

    /// Opens the system Notes application directly.
    func openNotesApp() {
        let workspace = NSWorkspace.shared
        let notesURL = workspace.urlForApplication(withBundleIdentifier: "com.apple.Notes")
            ?? URL(fileURLWithPath: "/System/Applications/Notes.app", isDirectory: true)
        if !workspace.open(notesURL) {
            DockCatLog.app.error("Unable to open Apple Notes.")
        }
    }

    // MARK: - Safe HTML

    nonisolated static func safeHTML(from text: String) -> String {
        let escaped = text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
        let normalized = escaped
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        return normalized.replacingOccurrences(of: "\n", with: "<br>")
    }

    // MARK: - Recent-note persistence

    private func persistRecentNotes() {
        do {
            try fileManager.createDirectory(
                at: recentNotesURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(recentNotes)
            try data.write(to: recentNotesURL, options: [.atomic])
        } catch {
            DockCatLog.app.error("Unable to save recent quick notes: \(error.localizedDescription, privacy: .public)")
        }
    }

    private static func loadRecentNotes(from url: URL) -> [QuickNoteRecord] {
        do {
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let decoded = try decoder.decode([QuickNoteRecord].self, from: data)
            return Array(decoded.prefix(10))
        } catch CocoaError.fileReadNoSuchFile {
            return []
        } catch {
            DockCatLog.app.error("Unable to load recent quick notes: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    private static func defaultApplicationSupportDirectory(fileManager: FileManager) -> URL {
        if let url = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            return url
        }
        return URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent("Library/Application Support", isDirectory: true)
    }

    // MARK: - AppleScript bridge

    private nonisolated static func executeAppleScript(
        _ script: String,
        environment extraEnvironment: [String: String]
    ) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", script]

            var environment = ProcessInfo.processInfo.environment
            for (key, value) in extraEnvironment {
                environment[key] = value
            }
            process.environment = environment

            let standardOutput = Pipe()
            let standardError = Pipe()
            process.standardOutput = standardOutput
            process.standardError = standardError

            do {
                try process.run()
            } catch {
                throw AppleScriptFailure.launchFailed(error.localizedDescription)
            }
            process.waitUntilExit()

            let outputData = standardOutput.fileHandleForReading.readDataToEndOfFile()
            let errorData = standardError.fileHandleForReading.readDataToEndOfFile()
            let output = String(decoding: outputData, as: UTF8.self)
            let errorOutput = String(decoding: errorData, as: UTF8.self)

            guard process.terminationStatus == 0 else {
                throw AppleScriptFailure.processFailed(
                    exitCode: process.terminationStatus,
                    errorOutput: errorOutput,
                    output: output
                )
            }
            return output
        }.value
    }

    private nonisolated static func appleNotesError(from error: Error) -> AppleNotesError {
        guard let failure = error as? AppleScriptFailure else {
            return .executionFailed(error.localizedDescription)
        }

        switch failure {
        case .launchFailed(let message):
            return .executionFailed("无法启动 osascript：\(message)")
        case .processFailed(_, let errorOutput, let output):
            let stderr = errorOutput.trimmingCharacters(in: .whitespacesAndNewlines)
            let stdout = output.trimmingCharacters(in: .whitespacesAndNewlines)
            let message = [stderr, stdout]
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            let fallback = "osascript 未能完成请求。"
            let detail = message.isEmpty ? fallback : message
            if isPermissionError(detail) {
                return .permissionDenied(detail)
            }
            return .executionFailed(detail)
        }
    }

    private nonisolated static func isPermissionError(_ message: String) -> Bool {
        let lowered = message.lowercased()
        return lowered.contains("-1743")
            || lowered.contains("not authorized to send apple events")
            || lowered.contains("not authorised to send apple events")
            || lowered.contains("erraeeventnotpermitted")
    }

    private nonisolated static func isDeletedFolderName(_ name: String) -> Bool {
        let lowered = name.lowercased()
        return lowered == "最近删除" || lowered == "recently deleted"
    }

    private enum AppleScriptFailure: Error, Sendable {
        case launchFailed(String)
        case processFailed(exitCode: Int32, errorOutput: String, output: String)
    }

    private static let listFoldersScript = """
    tell application "Notes"
        set folderNames to {}
        repeat with aFolder in (every folder)
            set end of folderNames to (name of aFolder as text)
        end repeat
    end tell
    set AppleScript's text item delimiters to linefeed
    return folderNames as text
    """

    private static let createNoteScript = """
    on run
        set noteTitle to system attribute "DOCKCAT_NOTE_TITLE"
        set noteHTML to system attribute "DOCKCAT_NOTE_BODY_HTML"
        set requestedFolder to system attribute "DOCKCAT_NOTE_FOLDER"
        set shouldOpenNote to ((system attribute "DOCKCAT_NOTE_OPEN") is "1")
        set targetFolder to missing value

        tell application "Notes"
            if requestedFolder is not "" then
                try
                    set matchingFolders to (every folder whose name is requestedFolder)
                    if (count of matchingFolders) > 0 then
                        set targetFolder to item 1 of matchingFolders
                    end if
                end try
            end if

            if targetFolder is missing value then
                try
                    set targetFolder to (first folder of default account whose name is not "Recently Deleted" and name is not "最近删除")
                end try
            end if

            if targetFolder is missing value then
                try
                    set targetFolder to (first folder whose name is not "Recently Deleted" and name is not "最近删除")
                end try
            end if

            if targetFolder is missing value then
                error "DockCat 没有找到可用的备忘录文件夹。" number 1001
            end if

            set resolvedFolderName to (name of targetFolder as text)
            set newNote to make new note at targetFolder with properties {name:noteTitle, body:noteHTML}
            if shouldOpenNote then
                show newNote
                activate
            end if
            return resolvedFolderName
        end tell
    end run
    """
}
