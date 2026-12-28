import AppKit
import ImageIO

enum PoseKind {
    case resting
    case held
    case dialogue
    case transition
}

struct RenderedPose {
    var image: NSImage?
    var mirrored: Bool
}

private final class SpriteAnimationBox: NSObject, @unchecked Sendable {
    let animation: SpriteAnimation
    let estimatedBytes: Int

    init(_ animation: SpriteAnimation, estimatedBytes: Int) {
        self.animation = animation
        self.estimatedBytes = estimatedBytes
    }
}

final class PoseRenderer: @unchecked Sendable {
    private let fileManager: FileManager
    private let pack: CatAssetPack
    private let fallbackPack: CatAssetPack?
    private let predecodeQueue = DispatchQueue(label: "com.lion.QiaobaDockCat.predecode", qos: .utility)
    private let stateLock = NSLock()
    private var _targetMaxPixelSize: Int = 360
    private var walkAnimationCache: SpriteAnimation?
    private let animationCache: NSCache<NSString, SpriteAnimationBox> = {
        let cache = NSCache<NSString, SpriteAnimationBox>()
        cache.countLimit = 4
        cache.totalCostLimit = 12 * 1024 * 1024  // 12 MB hard bitmap budget
        return cache
    }()

    init(pack: CatAssetPack, fallbackPack: CatAssetPack? = nil, fileManager: FileManager = .default) {
        self.pack = pack
        self.fallbackPack = fallbackPack
        self.fileManager = fileManager
    }

    var logicalCanvasSize: CGSize? {
        pack.manifest.logicalCanvasSize ?? fallbackPack?.manifest.logicalCanvasSize
    }

    var targetMaxPixelSize: Int {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _targetMaxPixelSize
    }

    /// Updates Retina decode pixel budget from user scale % and backing scale factor.
    /// Avoids decoding 640x640 (1.64 MB/frame) when Qiaoba renders at ~128-180pt (~320px Retina).
    func updateDecodeBudget(scalePercent: Double, backingScale: CGFloat) {
        let canvas = logicalCanvasSize ?? CGSize(width: 640, height: 640)
        let maxSide = max(canvas.width, canvas.height)
        let scale = CGFloat(max(1, min(100, scalePercent)) / 100.0)
        let desiredPx = Int(ceil(maxSide * scale * max(1.0, backingScale)))
        // Snap to 64px buckets in [256, 512] so tiny scale tweaks don't thrash cache.
        let bucketed = min(512, max(256, ((desiredPx + 63) / 64) * 64))

        stateLock.lock()
        let changed = (bucketed != _targetMaxPixelSize)
        if changed {
            _targetMaxPixelSize = bucketed
            walkAnimationCache = nil
        }
        stateLock.unlock()

        if changed {
            animationCache.removeAllObjects()
        }
    }

    func clearVolatileCaches() {
        animationCache.removeAllObjects()
    }

    func clearAllCaches() {
        animationCache.removeAllObjects()
        stateLock.lock()
        walkAnimationCache = nil
        stateLock.unlock()
    }

    func firstImage(for pose: PoseKind) -> NSImage? {
        poseImages(for: pose).first
    }

    func randomPose(for pose: PoseKind, fallback: PoseKind? = nil) -> RenderedPose {
        let images = poseImages(for: pose)
        let fallbackImages = fallback.map { poseImages(for: $0) } ?? []
        return RenderedPose(image: (images.isEmpty ? fallbackImages : images).randomElement(), mirrored: Bool.random())
    }

    func poseImages(for pose: PoseKind) -> [NSImage] {
        let images = poseImages(for: pose, in: pack)
        guard images.isEmpty, let fallbackPack else {
            return images
        }
        return poseImages(for: pose, in: fallbackPack)
    }

    /// Finds a pose image whose filename starts with `filenamePrefix` (case-insensitive)
    /// in the active pack, then in the fallback pack. Falls back to any image for the pose.
    func namedImage(for pose: PoseKind, filenamePrefix: String) -> NSImage? {
        let prefix = filenamePrefix.lowercased()
        var candidatePacks: [CatAssetPack] = [pack]
        if let fallbackPack {
            candidatePacks.append(fallbackPack)
        }
        for candidatePack in candidatePacks {
            let matches = poseImageURLs(for: pose, in: candidatePack)
                .filter { $0.lastPathComponent.lowercased().hasPrefix(prefix) }
                .compactMap { decodeImage(at: $0, in: candidatePack) }
            if let image = matches.first {
                return image
            }
        }
        return firstImage(for: pose)
    }

    private func poseImages(for pose: PoseKind, in pack: CatAssetPack) -> [NSImage] {
        poseImageURLs(for: pose, in: pack).compactMap { decodeImage(at: $0, in: pack) }
    }

    private func poseImageURLs(for pose: PoseKind, in pack: CatAssetPack) -> [URL] {
        let directoryURL: URL
        switch pose {
        case .resting:
            directoryURL = pack.restingPosesDirectoryURL
        case .held:
            directoryURL = pack.heldPosesDirectoryURL
        case .dialogue:
            directoryURL = pack.dialoguePosesDirectoryURL
        case .transition:
            directoryURL = pack.transitionPosesDirectoryURL
        }
        guard let urls = try? fileManager.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        return urls
            .filter { url in
                let values = try? url.resourceValues(forKeys: [.isRegularFileKey])
                return values?.isRegularFile == true
            }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    func animationFrames(_ keyPath: KeyPath<AssetManifest.Animations, AssetManifest.Animation>) -> SpriteAnimation {
        stateLock.lock()
        let cachedWalk = walkAnimationCache
        stateLock.unlock()
        if let cachedWalk {
            return cachedWalk
        }

        let animation = pack.manifest.animations[keyPath: keyPath]
        let (frames, cgFrames, _) = framesForAnimation(in: pack, named: "walk")
        if !frames.isEmpty {
            let result = SpriteAnimation(frames: frames, cgFrames: cgFrames, fps: max(animation.fps, 0.5), loops: true)
            stateLock.lock()
            walkAnimationCache = result
            stateLock.unlock()
            return result
        }

        if let fallbackPack {
            let (fallbackFrames, fallbackCGs, _) = framesForAnimation(in: fallbackPack, named: "walk")
            if !fallbackFrames.isEmpty {
                let fallbackAnimation = fallbackPack.manifest.animations[keyPath: keyPath]
                let result = SpriteAnimation(frames: fallbackFrames, cgFrames: fallbackCGs, fps: max(fallbackAnimation.fps, 0.5), loops: true)
                stateLock.lock()
                walkAnimationCache = result
                stateLock.unlock()
                return result
            }
        }

        let fallback = firstImage(for: .dialogue).map { [$0] } ?? []
        return SpriteAnimation(frames: fallback, fps: max(animation.fps, 0.5), loops: true)
    }

    func walkAnimationSourcePack() -> CatAssetPack? {
        if !animationFrameURLs(in: pack, named: "walk").isEmpty {
            return pack
        }
        if let fallbackPack, !animationFrameURLs(in: fallbackPack, named: "walk").isEmpty {
            return fallbackPack
        }
        return nil
    }

    func namedAnimation(_ name: String, loops: Bool = true) -> SpriteAnimation? {
        if name == "walk" {
            var walk = animationFrames(\.walk)
            walk.loops = loops
            return walk
        }
        let cacheKey = "\(pack.id)|\(name)" as NSString
        if let cached = animationCache.object(forKey: cacheKey) {
            var anim = cached.animation
            anim.loops = loops
            return anim
        }

        let (frames, cgFrames, totalBytes) = framesForAnimation(in: pack, named: name)
        if !frames.isEmpty {
            let fps = pack.manifest.animations.animation(named: name)?.fps ?? 8.0
            let animation = SpriteAnimation(frames: frames, cgFrames: cgFrames, fps: max(fps, 0.5), loops: loops)
            animationCache.setObject(SpriteAnimationBox(animation, estimatedBytes: totalBytes), forKey: cacheKey, cost: totalBytes)
            return animation
        }

        if let fallbackPack {
            let (fallbackFrames, fallbackCGs, fallbackBytes) = framesForAnimation(in: fallbackPack, named: name)
            if !fallbackFrames.isEmpty {
                let fps = fallbackPack.manifest.animations.animation(named: name)?.fps ?? 8.0
                let animation = SpriteAnimation(frames: fallbackFrames, cgFrames: fallbackCGs, fps: max(fps, 0.5), loops: loops)
                animationCache.setObject(SpriteAnimationBox(animation, estimatedBytes: fallbackBytes), forKey: cacheKey, cost: fallbackBytes)
                return animation
            }
        }

        return nil
    }

    /// Lightweight asynchronous pre-decode (keep startup list minimal, e.g. ["walk", "idle"]).
    func predecodeAnimations(_ names: [String]) {
        for name in names {
            if name == "walk" {
                predecodeQueue.async { [weak self] in
                    _ = self?.animationFrames(\.walk)
                }
                continue
            }
            let keyString = "\(pack.id)|\(name)"
            if animationCache.object(forKey: keyString as NSString) != nil {
                continue
            }
            predecodeQueue.async { [weak self] in
                guard let self else { return }
                let (frames, cgFrames, totalBytes) = self.framesForAnimation(in: self.pack, named: name)
                let resolvedFrames: [NSImage]
                let resolvedCGs: [CGImage]
                let resolvedBytes: Int
                let fps: Double
                if !frames.isEmpty {
                    resolvedFrames = frames
                    resolvedCGs = cgFrames
                    resolvedBytes = totalBytes
                    fps = self.pack.manifest.animations.animation(named: name)?.fps ?? 8.0
                } else if let fallbackPack = self.fallbackPack {
                    let (fbFrames, fbCGs, fbBytes) = self.framesForAnimation(in: fallbackPack, named: name)
                    resolvedFrames = fbFrames
                    resolvedCGs = fbCGs
                    resolvedBytes = fbBytes
                    fps = fallbackPack.manifest.animations.animation(named: name)?.fps ?? 8.0
                } else {
                    return
                }
                guard !resolvedFrames.isEmpty else { return }
                let anim = SpriteAnimation(frames: resolvedFrames, cgFrames: resolvedCGs, fps: max(fps, 0.5), loops: true)
                self.animationCache.setObject(
                    SpriteAnimationBox(anim, estimatedBytes: resolvedBytes),
                    forKey: keyString as NSString,
                    cost: resolvedBytes
                )
            }
        }
    }

    func animationSourceSize(_ animation: SpriteAnimation) -> CGSize {
        if let canvas = logicalCanvasSize {
            return canvas
        }
        return animation.frames.reduce(CGSize.zero) { size, image in
            CGSize(width: max(size.width, image.size.width), height: max(size.height, image.size.height))
        }
    }

    // MARK: - Retina-budgeted ImageIO decoding

    private func animationFrameURLs(in pack: CatAssetPack, named name: String) -> [URL] {
        if let manifestFrames = pack.manifest.animations.animation(named: name)?.frames, !manifestFrames.isEmpty {
            let urls = manifestFrames.map { pack.url(for: $0) }.filter { fileManager.fileExists(atPath: $0.path) }
            if !urls.isEmpty {
                return urls
            }
        }
        let directoryURL = pack.animationDirectoryURL(named: name)
        guard let urls = try? fileManager.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return urls
            .filter { url in
                let values = try? url.resourceValues(forKeys: [.isRegularFileKey])
                return values?.isRegularFile == true
            }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    private func framesForAnimation(in pack: CatAssetPack, named name: String) -> ([NSImage], [CGImage], Int) {
        let urls = animationFrameURLs(in: pack, named: name)
        var images: [NSImage] = []
        var cgImages: [CGImage] = []
        images.reserveCapacity(urls.count)
        cgImages.reserveCapacity(urls.count)
        var totalBytes = 0
        for url in urls {
            autoreleasepool {
                if let (img, cg, bytes) = decodeImageWithCost(at: url, in: pack) {
                    images.append(img)
                    cgImages.append(cg)
                    totalBytes += bytes
                }
            }
        }
        return (images, cgImages, totalBytes)
    }

    private func decodeImage(at url: URL, in pack: CatAssetPack) -> NSImage? {
        decodeImageWithCost(at: url, in: pack)?.0
    }

    /// Decodes directly into a compact 8-bit premultiplied BGRA CGImage sized for Retina display.
    /// Avoids ImageIO's macOS 26/27 RGBA16F thumbnail path (which burns CPU & 32MB+ purgeable RAM)
    /// and lets CatView zero-copy upload straight to CoreAnimation/Metal.
    private func decodeImageWithCost(at url: URL, in pack: CatAssetPack) -> (NSImage, CGImage, Int)? {
        let maxPx = targetMaxPixelSize
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let rawCG = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary)
        else {
            if let fallback = NSImage(contentsOf: url),
               let cg = fallback.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                return (fallback, cg, max(1, cg.bytesPerRow * cg.height))
            }
            return nil
        }

        let srcW = rawCG.width
        let srcH = rawCG.height
        let longest = max(srcW, srcH)
        let dstW: Int
        let dstH: Int
        if longest > maxPx && longest > 0 {
            let ratio = Double(maxPx) / Double(longest)
            dstW = max(1, Int(round(Double(srcW) * ratio)))
            dstH = max(1, Int(round(Double(srcH) * ratio)))
        } else {
            dstW = srcW
            dstH = srcH
        }

        let finalCG: CGImage
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        if let ctx = CGContext(
            data: nil,
            width: dstW,
            height: dstH,
            bitsPerComponent: 8,
            bytesPerRow: dstW * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) {
            ctx.interpolationQuality = .high
            ctx.draw(rawCG, in: CGRect(x: 0, y: 0, width: dstW, height: dstH))
            finalCG = ctx.makeImage() ?? rawCG
        } else {
            finalCG = rawCG
        }

        let logicalSize = pack.manifest.logicalCanvasSize ?? CGSize(width: srcW, height: srcH)
        // Zero-copy NSImage wrapper around finalCG (avoids NSBitmapImageRep's full pixel buffer duplication).
        let image = NSImage(cgImage: finalCG, size: logicalSize)
        let bytes = max(1, finalCG.bytesPerRow * finalCG.height)
        return (image, finalCG, bytes)
    }
}
