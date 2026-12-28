import CoreGraphics
import Foundation

struct AssetManifest: Codable, Equatable {
    struct StaticPoses: Codable, Equatable {
        var resting: String
        var held: String
        var dialogue: String
        var transition: String

        enum CodingKeys: String, CodingKey {
            case resting
            case held
            case dialogue
            case transition
        }

        enum LegacyCodingKeys: String, CodingKey {
            case stand
            case stretch
        }

        init(resting: String, held: String, dialogue: String, transition: String) {
            self.resting = resting
            self.held = held
            self.dialogue = dialogue
            self.transition = transition
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let legacyContainer = try decoder.container(keyedBy: LegacyCodingKeys.self)
            resting = try container.decodeIfPresent(String.self, forKey: .resting) ?? "poses/resting"
            held = try container.decodeIfPresent(String.self, forKey: .held) ?? "poses/held"
            dialogue = try container.decodeIfPresent(String.self, forKey: .dialogue)
                ?? legacyContainer.decodeIfPresent(String.self, forKey: .stand)
                ?? "poses/dialogue"
            transition = try container.decodeIfPresent(String.self, forKey: .transition)
                ?? legacyContainer.decodeIfPresent(String.self, forKey: .stretch)
                ?? "poses/transition"
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(resting, forKey: .resting)
            try container.encode(held, forKey: .held)
            try container.encode(dialogue, forKey: .dialogue)
            try container.encode(transition, forKey: .transition)
        }
    }

    struct Animation: Codable, Equatable {
        var fps: Double
        var frames: [String]

        enum CodingKeys: String, CodingKey {
            case fps
            case frames
        }

        init(fps: Double, frames: [String] = []) {
            self.fps = fps
            self.frames = frames
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            fps = try container.decodeIfPresent(Double.self, forKey: .fps) ?? 8.0
            frames = try container.decodeIfPresent([String].self, forKey: .frames) ?? []
        }
    }

    /// Dynamic animation registry backed by `[String: Animation]` with strong `walk` validation
    /// and full backward compatibility with legacy manifest.json files.
    struct Animations: Codable, Equatable {
        private struct DynamicKey: CodingKey {
            var stringValue: String
            var intValue: Int? { nil }

            init?(stringValue: String) {
                self.stringValue = stringValue
            }

            init?(intValue: Int) {
                return nil
            }
        }

        var entries: [String: Animation]

        var walk: Animation {
            get { entries["walk"] ?? Animation(fps: 12.0, frames: []) }
            set { entries["walk"] = newValue }
        }

        init(walk: Animation, extra: [String: Animation] = [:]) {
            var merged = extra
            merged["walk"] = walk
            self.entries = merged
        }

        init(entries: [String: Animation]) {
            var normalized = entries
            if normalized["walk"] == nil {
                normalized["walk"] = Animation(fps: 3.0, frames: [])
            }
            self.entries = normalized
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: DynamicKey.self)
            var decoded: [String: Animation] = [:]
            for key in container.allKeys {
                if let animation = try container.decodeIfPresent(Animation.self, forKey: key) {
                    decoded[key.stringValue] = animation
                }
            }
            if decoded["walk"] == nil {
                decoded["walk"] = Animation(fps: 3.0, frames: [])
            }
            self.entries = decoded
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: DynamicKey.self)
            for key in entries.keys.sorted() {
                guard let codingKey = DynamicKey(stringValue: key),
                      let value = entries[key] else { continue }
                try container.encode(value, forKey: codingKey)
            }
        }

        subscript(name: String) -> Animation? {
            get { entries[name] }
            set {
                if name == "walk", newValue == nil {
                    entries["walk"] = Animation(fps: 3.0, frames: [])
                } else {
                    entries[name] = newValue
                }
            }
        }

        func animation(named name: String) -> Animation? {
            entries[name]
        }

        var availableNames: [String] {
            entries.keys.sorted()
        }
    }

    struct AppIcons: Codable, Equatable {
        var sleep: String
        var empty: String
    }

    struct Anchor: Codable, Equatable {
        var x: Double
        var y: Double
    }

    var id: String
    var name: String
    var author: String
    var canvasWidth: Int
    var canvasHeight: Int
    var defaultAnchor: Anchor
    var poses: StaticPoses
    var animations: Animations
    var appIcons: AppIcons? = nil

    var logicalCanvasSize: CGSize? {
        guard canvasWidth > 0, canvasHeight > 0 else { return nil }
        return CGSize(width: CGFloat(canvasWidth), height: CGFloat(canvasHeight))
    }

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case author
        case canvasWidth = "canvas_width"
        case canvasHeight = "canvas_height"
        case defaultAnchor = "default_anchor"
        case poses
        case animations
        case appIcons = "app_icons"
    }

    init(
        id: String,
        name: String,
        author: String,
        canvasWidth: Int,
        canvasHeight: Int,
        defaultAnchor: Anchor,
        poses: StaticPoses,
        animations: Animations,
        appIcons: AppIcons? = nil
    ) {
        self.id = id
        self.name = name
        self.author = author
        self.canvasWidth = canvasWidth
        self.canvasHeight = canvasHeight
        self.defaultAnchor = defaultAnchor
        self.poses = poses
        self.animations = animations
        self.appIcons = appIcons
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        author = try container.decode(String.self, forKey: .author)
        canvasWidth = try container.decode(Int.self, forKey: .canvasWidth)
        canvasHeight = try container.decode(Int.self, forKey: .canvasHeight)
        defaultAnchor = try container.decode(Anchor.self, forKey: .defaultAnchor)
        poses = try container.decodeIfPresent(StaticPoses.self, forKey: .poses)
            ?? StaticPoses(resting: "poses/resting", held: "poses/held", dialogue: "poses/dialogue", transition: "poses/transition")
        animations = try container.decodeIfPresent(Animations.self, forKey: .animations)
            ?? Animations(walk: Animation(fps: 3, frames: []))
        appIcons = try container.decodeIfPresent(AppIcons.self, forKey: .appIcons)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(author, forKey: .author)
        try container.encode(canvasWidth, forKey: .canvasWidth)
        try container.encode(canvasHeight, forKey: .canvasHeight)
        try container.encode(defaultAnchor, forKey: .defaultAnchor)
        try container.encode(poses, forKey: .poses)
        try container.encode(animations, forKey: .animations)
        try container.encodeIfPresent(appIcons, forKey: .appIcons)
    }
}
