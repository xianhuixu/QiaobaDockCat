import AppKit
import ImageIO

@MainActor
final class AppIconController {
    typealias FileIconApplier = (NSImage, String) -> Bool

    private enum IconMode: Equatable {
        case sleep
        case empty
    }

    private let bundle: Bundle
    private let fileIconApplier: FileIconApplier
    private var iconSource: AppIconSource?
    private var activeMode: IconMode?
    private var cachedIcons: [IconMode: NSImage] = [:]

    init(
        bundle: Bundle = .main,
        fileIconApplier: @escaping FileIconApplier = { image, path in
            NSWorkspace.shared.setIcon(image, forFile: path, options: [])
        }
    ) {
        self.bundle = bundle
        self.fileIconApplier = fileIconApplier
    }

    func updateIconSource(_ iconSource: AppIconSource?) {
        self.iconSource = iconSource
        self.activeMode = nil
        self.cachedIcons.removeAll()
    }

    func showSleepIcon() {
        applyIcon(mode: .sleep, url: iconSource?.sleepURL, fallbackName: "icon_sleep")
    }

    func showEmptyIcon() {
        applyIcon(mode: .empty, url: iconSource?.emptyURL, fallbackName: "icon_empty")
    }

    @discardableResult
    func applyPersistentFileIconIfNeeded() -> Bool {
        guard
            shouldApplyPersistentFileIcon,
            iconSource?.usesCustomIcons == true,
            let sleepURL = iconSource?.sleepURL,
            let image = NSImage(contentsOf: sleepURL)
        else {
            return false
        }

        let didApply = fileIconApplier(image, bundle.bundlePath)
        if !didApply {
            DockCatLog.app.error("Failed to apply persistent custom app icon to \(self.bundle.bundlePath)")
        }
        return didApply
    }

    private var shouldApplyPersistentFileIcon: Bool {
        let path = bundle.bundleURL.standardizedFileURL.path
        // Built-in default-qiaoba already ships a full AppIcon.icns inside the app bundle;
        // avoid redundant NSWorkspace.setIcon writes on every launch (prevents ISMutableIcns faults & startup I/O).
        if let sleepPath = iconSource?.sleepURL.path,
           sleepPath.contains("/DefaultCat/") || sleepPath.contains("/default-qiaoba/") {
            return false
        }
        return !path.contains("/DerivedData/")
            && !path.contains("/Build/Products/")
    }

    private func applyIcon(mode: IconMode, url: URL?, fallbackName name: String) {
        // Deduplicate: macOS 26/27 Dock icon updates trigger expensive RGBA16F compositing.
        guard activeMode != mode else { return }

        if let cached = cachedIcons[mode] {
            NSApplication.shared.applicationIconImage = cached
            activeMode = mode
            return
        }

        if let resolved = resolveIconImage(url: url, fallbackName: name) {
            cachedIcons[mode] = resolved
            NSApplication.shared.applicationIconImage = resolved
            activeMode = mode
        }
    }

    private func resolveIconImage(url: URL?, fallbackName name: String) -> NSImage? {
        if let url, let compact = Self.compactDockIcon(from: url) {
            return compact
        }

        let candidates = [
            bundle.url(forResource: name, withExtension: "png"),
            bundle.url(forResource: name, withExtension: "png", subdirectory: "AppIcon"),
            bundle.url(forResource: name, withExtension: "png", subdirectory: "Resources/AppIcon")
        ].compactMap { $0 }
        guard let url = candidates.first, let compact = Self.compactDockIcon(from: url) else {
            DockCatLog.app.error("Missing Dock icon image \(name)")
            return nil
        }
        return compact
    }

    /// Decodes Dock icon into a compact 256x256 8-bit BGRA CGImage (256 KB vs 32 MB macOS 27 RGBA16F compositing).
    private static func compactDockIcon(from url: URL) -> NSImage? {
        autoreleasepool {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let rawCG = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary)
            else {
                return nil
            }
            let side = 256
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
            guard let ctx = CGContext(
                data: nil,
                width: side,
                height: side,
                bitsPerComponent: 8,
                bytesPerRow: side * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) else {
                return NSImage(cgImage: rawCG, size: NSSize(width: 128, height: 128))
            }
            ctx.interpolationQuality = .high
            let srcW = CGFloat(rawCG.width)
            let srcH = CGFloat(rawCG.height)
            let scale = min(CGFloat(side) / max(1, srcW), CGFloat(side) / max(1, srcH))
            let drawW = srcW * scale
            let drawH = srcH * scale
            let drawRect = CGRect(
                x: (CGFloat(side) - drawW) / 2,
                y: (CGFloat(side) - drawH) / 2,
                width: drawW,
                height: drawH
            )
            ctx.draw(rawCG, in: drawRect)
            guard let cg = ctx.makeImage() else { return nil }
            return NSImage(cgImage: cg, size: NSSize(width: 128, height: 128))
        }
    }
}
