import AppKit
import Combine
import Foundation

@MainActor
final class AppShortcutStore: ObservableObject {
    @Published private(set) var shortcuts: [AppShortcut] = []

    let storageURL: URL

    private let fileManager: FileManager
    private let applicationDirectories: [URL]
    private let includeAbsoluteFallbacks: Bool
    private var iconCache: [String: NSImage] = [:]
    private let maximumDetectedShortcuts = 10

    init(
        fileManager: FileManager = .default,
        applicationSupportURL: URL? = nil,
        applicationDirectories: [URL]? = nil
    ) {
        self.fileManager = fileManager
        let supportRoot = applicationSupportURL ?? Self.defaultApplicationSupportDirectory(fileManager: fileManager)
        self.storageURL = supportRoot
            .appendingPathComponent("DockCat", isDirectory: true)
            .appendingPathComponent("app_shortcuts.json", isDirectory: false)

        let directories = applicationDirectories ?? Self.defaultApplicationDirectories(fileManager: fileManager)
        self.applicationDirectories = directories
        self.includeAbsoluteFallbacks = applicationDirectories == nil

        if let stored = Self.loadShortcuts(from: storageURL, fileManager: fileManager) {
            self.shortcuts = stored
        } else {
            self.shortcuts = Self.detectDefaults(
                fileManager: fileManager,
                applicationDirectories: directories,
                includeAbsoluteFallbacks: includeAbsoluteFallbacks,
                limit: maximumDetectedShortcuts
            )
            persistShortcuts()
        }
    }

    func addApp(from url: URL) {
        let normalizedURL = url.standardizedFileURL
        guard Self.isApplicationBundle(normalizedURL, fileManager: fileManager) else { return }
        let path = normalizedURL.path
        guard !shortcuts.contains(where: {
            URL(fileURLWithPath: $0.appPath).standardizedFileURL.path == path
        }) else {
            return
        }

        let bundle = Bundle(url: normalizedURL)
        let bundleIdentifier = bundle?.bundleIdentifier
        let shortcut = AppShortcut(
            name: Self.displayName(for: normalizedURL, bundle: bundle),
            appPath: path,
            bundleIdentifier: bundleIdentifier,
            category: Self.category(forBundleIdentifier: bundleIdentifier, path: path)
        )
        shortcuts.append(shortcut)
        persistShortcuts()
    }

    func remove(id: UUID) {
        guard let index = shortcuts.firstIndex(where: { $0.id == id }) else { return }
        shortcuts.remove(at: index)
        persistShortcuts()
    }

    /// Matches `Array.move(fromOffsets:toOffset:)` semantics: indices describe
    /// the list before any items are removed, and the destination is an offset
    /// in that same original list (so `shortcuts.count` appends to the end).
    func move(from source: IndexSet, to destination: Int) {
        let validIndices = source.filter { shortcuts.indices.contains($0) }.sorted()
        guard !validIndices.isEmpty else { return }

        var reordered = shortcuts
        let moving = validIndices.map { reordered[$0] }
        for index in validIndices.reversed() {
            reordered.remove(at: index)
        }
        let removedBeforeDestination = validIndices.filter { $0 < destination }.count
        let insertionIndex = min(
            max(destination - removedBeforeDestination, 0),
            reordered.count
        )
        reordered.insert(contentsOf: moving, at: insertionIndex)

        guard reordered != shortcuts else { return }
        shortcuts = reordered
        persistShortcuts()
    }

    func moveUp(id: UUID) {
        guard let index = shortcuts.firstIndex(where: { $0.id == id }), index > 0 else { return }
        shortcuts.swapAt(index, index - 1)
        persistShortcuts()
    }

    func moveDown(id: UUID) {
        guard let index = shortcuts.firstIndex(where: { $0.id == id }),
              index < shortcuts.count - 1
        else {
            return
        }
        shortcuts.swapAt(index, index + 1)
        persistShortcuts()
    }

    /// Starts the app through Launch Services. The return value reports whether
    /// a valid application bundle was found and the launch request was accepted;
    /// asynchronous Launch Services failures are logged.
    func launch(_ shortcut: AppShortcut) -> Bool {
        let url = URL(fileURLWithPath: shortcut.appPath, isDirectory: true)
        guard Self.isApplicationBundle(url, fileManager: fileManager) else { return false }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
            if let error {
                DockCatLog.app.error(
                    "Unable to launch shortcut at \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)"
                )
            }
        }
        return true
    }

    func icon(for shortcut: AppShortcut) -> NSImage {
        let cacheKey = URL(fileURLWithPath: shortcut.appPath).standardizedFileURL.path
        if let cached = iconCache[cacheKey] {
            return cached
        }
        let icon = NSWorkspace.shared.icon(forFile: shortcut.appPath)
        icon.size = NSSize(width: 64, height: 64)
        iconCache[cacheKey] = icon
        return icon
    }

    func resetToDetectedDefaults() {
        shortcuts = Self.detectDefaults(
            fileManager: fileManager,
            applicationDirectories: applicationDirectories,
            includeAbsoluteFallbacks: includeAbsoluteFallbacks,
            limit: maximumDetectedShortcuts
        )
        iconCache.removeAll(keepingCapacity: true)
        persistShortcuts()
    }

    // MARK: - Persistence

    private func persistShortcuts() {
        do {
            try fileManager.createDirectory(
                at: storageURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(shortcuts)
            try data.write(to: storageURL, options: [.atomic])
        } catch {
            DockCatLog.app.error(
                "Unable to save app shortcuts: \(error.localizedDescription, privacy: .public)"
            )
        }
    }

    private static func loadShortcuts(from url: URL, fileManager: FileManager) -> [AppShortcut]? {
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        do {
            let data = try Data(contentsOf: url)
            return try JSONDecoder().decode([AppShortcut].self, from: data)
        } catch {
            DockCatLog.app.error(
                "Unable to read app shortcuts, using detected defaults: \(error.localizedDescription, privacy: .public)"
            )
            return nil
        }
    }

    private static func defaultApplicationSupportDirectory(fileManager: FileManager) -> URL {
        if let url = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            return url
        }
        return URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent("Library/Application Support", isDirectory: true)
    }

    private static func defaultApplicationDirectories(fileManager: FileManager) -> [URL] {
        [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications", isDirectory: true),
            fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
        ]
    }

    // MARK: - Default app detection

    private struct CuratedCandidate {
        let name: String
        let relativePaths: [String]
        let absolutePaths: [String]
        let category: String

        init(name: String, relativePaths: [String], absolutePaths: [String] = [], category: String) {
            self.name = name
            self.relativePaths = relativePaths
            self.absolutePaths = absolutePaths
            self.category = category
        }
    }

    private static let curatedCandidates: [CuratedCandidate] = [
        CuratedCandidate(
            name: "Safari",
            relativePaths: ["Safari.app"],
            absolutePaths: ["/System/Cryptexes/App/System/Applications/Safari.app"],
            category: "常用"
        ),
        CuratedCandidate(name: "Google Chrome", relativePaths: ["Google Chrome.app"], category: "常用"),
        CuratedCandidate(name: "Arc", relativePaths: ["Arc.app"], category: "常用"),
        CuratedCandidate(name: "备忘录", relativePaths: ["Notes.app", "备忘录.app"], category: "效率"),
        CuratedCandidate(
            name: "终端",
            relativePaths: ["Utilities/Terminal.app", "Terminal.app"],
            category: "开发"
        ),
        CuratedCandidate(
            name: "访达",
            relativePaths: [],
            absolutePaths: ["/System/Library/CoreServices/Finder.app"],
            category: "常用"
        ),
        CuratedCandidate(name: "Visual Studio Code", relativePaths: ["Visual Studio Code.app"], category: "开发"),
        CuratedCandidate(name: "Cursor", relativePaths: ["Cursor.app"], category: "开发"),
        CuratedCandidate(name: "微信", relativePaths: ["WeChat.app", "微信.app"], category: "常用"),
        CuratedCandidate(name: "音乐", relativePaths: ["Music.app"], category: "常用"),
        CuratedCandidate(name: "日历", relativePaths: ["Calendar.app"], category: "效率"),
        CuratedCandidate(name: "计算器", relativePaths: ["Calculator.app"], category: "常用"),
        CuratedCandidate(
            name: "系统设置",
            relativePaths: ["System Settings.app", "System Preferences.app"],
            category: "效率"
        )
    ]

    private static let categoryByBundleIdentifier: [String: String] = [
        "com.apple.Terminal": "开发",
        "com.googlecode.iterm2": "开发",
        "com.microsoft.VSCode": "开发",
        "com.todesktop.230313mzl4w4u92": "开发",
        "com.apple.dt.Xcode": "开发",
        "com.apple.Notes": "效率",
        "com.apple.iCal": "效率",
        "com.apple.systempreferences": "效率"
    ]

    private static func detectDefaults(
        fileManager: FileManager,
        applicationDirectories: [URL],
        includeAbsoluteFallbacks: Bool,
        limit: Int
    ) -> [AppShortcut] {
        var result: [AppShortcut] = []
        var seenPaths = Set<String>()
        var seenBundleIdentifiers = Set<String>()

        func append(
            url: URL,
            preferredName: String?,
            preferredCategory: String? = nil,
            bundle: Bundle? = nil
        ) {
            guard result.count < limit else { return }
            let normalizedURL = url.standardizedFileURL
            let path = normalizedURL.path
            guard !seenPaths.contains(path) else { return }

            let resolvedBundle = bundle ?? Bundle(url: normalizedURL)
            let bundleIdentifier = resolvedBundle?.bundleIdentifier
            if let bundleIdentifier, seenBundleIdentifiers.contains(bundleIdentifier) {
                return
            }

            seenPaths.insert(path)
            if let bundleIdentifier {
                seenBundleIdentifiers.insert(bundleIdentifier)
            }
            result.append(
                AppShortcut(
                    name: preferredName ?? displayName(for: normalizedURL, bundle: resolvedBundle),
                    appPath: path,
                    bundleIdentifier: bundleIdentifier,
                    category: preferredCategory
                        ?? category(forBundleIdentifier: bundleIdentifier, path: path)
                )
            )
        }

        for candidate in curatedCandidates {
            guard result.count < limit else { break }
            guard let url = firstExistingApplication(
                for: candidate,
                directories: applicationDirectories,
                fileManager: fileManager,
                includeAbsoluteFallbacks: includeAbsoluteFallbacks
            ) else {
                continue
            }
            append(
                url: url,
                preferredName: candidate.name,
                preferredCategory: candidate.category
            )
        }

        guard result.count < limit else { return result }

        // If a machine has fewer curated apps, fill remaining slots with other
        // real applications in the three standard locations.
        for directory in applicationDirectories {
            guard result.count < limit else { break }
            for url in applicationURLs(in: directory, fileManager: fileManager) {
                guard result.count < limit else { break }
                append(url: url, preferredName: nil)
            }
            let utilities = directory.appendingPathComponent("Utilities", isDirectory: true)
            for url in applicationURLs(in: utilities, fileManager: fileManager) {
                guard result.count < limit else { break }
                append(url: url, preferredName: nil)
            }
        }
        return result
    }

    private static func firstExistingApplication(
        for candidate: CuratedCandidate,
        directories: [URL],
        fileManager: FileManager,
        includeAbsoluteFallbacks: Bool
    ) -> URL? {
        for directory in directories {
            for relativePath in candidate.relativePaths {
                let url = directory.appendingPathComponent(relativePath, isDirectory: true)
                if isApplicationBundle(url, fileManager: fileManager) {
                    return url
                }
            }
        }
        guard includeAbsoluteFallbacks else { return nil }
        for absolutePath in candidate.absolutePaths {
            let url = URL(fileURLWithPath: absolutePath, isDirectory: true)
            if isApplicationBundle(url, fileManager: fileManager) {
                return url
            }
        }
        return nil
    }

    private static func applicationURLs(in directory: URL, fileManager: FileManager) -> [URL] {
        let contents = (try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []
        return contents
            .filter { isApplicationBundle($0, fileManager: fileManager) }
            .sorted {
                $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
            }
    }

    private static func isApplicationBundle(_ url: URL, fileManager: FileManager) -> Bool {
        guard url.pathExtension.caseInsensitiveCompare("app") == .orderedSame else { return false }
        var isDirectory: ObjCBool = false
        return fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    private static func displayName(for url: URL, bundle: Bundle?) -> String {
        let candidates: [String?] = [
            bundle?.localizedInfoDictionary?["CFBundleDisplayName"] as? String,
            bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String,
            bundle?.localizedInfoDictionary?["CFBundleName"] as? String,
            bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String
        ]
        if let name = candidates.compactMap({ $0 }).first(where: { !$0.isEmpty }) {
            return name
        }
        return url.deletingPathExtension().lastPathComponent
    }

    private static func category(forBundleIdentifier bundleIdentifier: String?, path: String) -> String {
        if let bundleIdentifier, let category = categoryByBundleIdentifier[bundleIdentifier] {
            return category
        }
        let lowercasedPath = path.lowercased()
        if lowercasedPath.contains("xcode")
            || lowercasedPath.contains("visual studio code")
            || lowercasedPath.contains("cursor.app")
            || lowercasedPath.contains("terminal")
            || lowercasedPath.contains("iterm")
            || lowercasedPath.contains("sublime")
            || lowercasedPath.contains("android studio")
        {
            return "开发"
        }
        if lowercasedPath.contains("notes.app")
            || lowercasedPath.contains("calendar.app")
            || lowercasedPath.contains("settings.app")
            || lowercasedPath.contains("preferences.app")
        {
            return "效率"
        }
        return "常用"
    }
}
