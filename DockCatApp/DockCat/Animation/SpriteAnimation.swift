import AppKit

struct SpriteAnimation: @unchecked Sendable {
    var frames: [NSImage]
    var cgFrames: [CGImage]
    var fps: Double
    var loops: Bool

    init(frames: [NSImage], cgFrames: [CGImage]? = nil, fps: Double, loops: Bool) {
        self.frames = frames
        if let cgFrames, cgFrames.count == frames.count {
            self.cgFrames = cgFrames
        } else {
            self.cgFrames = frames.compactMap { image in
                if let rep = image.representations.first as? NSBitmapImageRep, let cg = rep.cgImage {
                    return cg
                }
                return image.cgImage(forProposedRect: nil, context: nil, hints: nil)
            }
        }
        self.fps = fps
        self.loops = loops
    }

    var frameCount: Int {
        cgFrames.isEmpty ? frames.count : cgFrames.count
    }

    var frameDuration: TimeInterval {
        guard fps > 0 else { return 1.0 / 6.0 }
        return 1.0 / fps
    }
}
