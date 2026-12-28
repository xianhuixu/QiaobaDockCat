import Foundation

struct AppShortcut: Identifiable, Codable, Equatable, Hashable, Sendable {
    let id: UUID
    let name: String
    let appPath: String
    let bundleIdentifier: String?
    let category: String

    init(
        id: UUID = UUID(),
        name: String,
        appPath: String,
        bundleIdentifier: String? = nil,
        category: String = "常用"
    ) {
        self.id = id
        self.name = name
        self.appPath = appPath
        self.bundleIdentifier = bundleIdentifier
        self.category = category
    }
}
