import Foundation
import Vision
import CoreImage
import AppKit
import CoreVideo
import ImageIO

// MARK: - Errors

enum MatteError: Error, CustomStringConvertible {
    case invalidArgument(String)
    case imageLoadFailed(String)
    case imageWriteFailed(String)
    case visionFailed(String)
    case maskConvertFailed(String)
    case contextCreationFailed(String)

    var description: String {
        switch self {
        case .invalidArgument(let m): return "Invalid argument: \(m)"
        case .imageLoadFailed(let m): return "Image load failed: \(m)"
        case .imageWriteFailed(let m): return "Image write failed: \(m)"
        case .visionFailed(let m): return "Vision failed: \(m)"
        case .maskConvertFailed(let m): return "Mask convert failed: \(m)"
        case .contextCreationFailed(let m): return "Context creation failed: \(m)"
        }
    }
}

// MARK: - Config

struct Config {
    var bgColor: (Float, Float, Float) = (0.5, 0.5, 0.5)
    var bgHexSource: String = "808080"
    var decontaminate: Bool = true
    var refineWhiskers: Bool = true
    var alphaGamma: Float = 1.0
    var erodeFringe: Float = 0.0
    var jsonReport: Bool = false
}

// MARK: - CLI Parsing

func parseHexColor(_ raw: String) -> (Float, Float, Float)? {
    var s = raw
    if s.hasPrefix("#") { s.removeFirst() }
    guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
    let r = Float((v >> 16) & 0xFF) / 255.0
    let g = Float((v >> 8) & 0xFF) / 255.0
    let b = Float(v & 0xFF) / 255.0
    return (r, g, b)
}

struct ParsedArgs {
    var input: String?
    var output: String?
    var inputDir: String?
    var outputDir: String?
    var config: Config
}

func parseArguments(_ argv: [String]) throws -> ParsedArgs {
    var input: String?
    var output: String?
    var inputDir: String?
    var outputDir: String?
    var config = Config()
    var i = 0
    while i < argv.count {
        let a = argv[i]
        switch a {
        case "--input":
            i += 1
            guard i < argv.count else { throw MatteError.invalidArgument("--input requires a value") }
            input = argv[i]
        case "--output":
            i += 1
            guard i < argv.count else { throw MatteError.invalidArgument("--output requires a value") }
            output = argv[i]
        case "--input-dir":
            i += 1
            guard i < argv.count else { throw MatteError.invalidArgument("--input-dir requires a value") }
            inputDir = argv[i]
        case "--output-dir":
            i += 1
            guard i < argv.count else { throw MatteError.invalidArgument("--output-dir requires a value") }
            outputDir = argv[i]
        case "--bg-hex":
            i += 1
            guard i < argv.count else { throw MatteError.invalidArgument("--bg-hex requires a value") }
            let raw = argv[i]
            guard let c = parseHexColor(raw) else {
                throw MatteError.invalidArgument("Bad --bg-hex value: \(raw)")
            }
            config.bgColor = c
            config.bgHexSource = raw.hasPrefix("#") ? String(raw.dropFirst()) : raw
        case "--decontaminate":
            config.decontaminate = true
        case "--no-decontaminate":
            config.decontaminate = false
        case "--refine-whiskers":
            config.refineWhiskers = true
        case "--no-refine-whiskers":
            config.refineWhiskers = false
        case "--alpha-gamma":
            i += 1
            guard i < argv.count, let v = Float(argv[i]) else {
                throw MatteError.invalidArgument("Bad --alpha-gamma")
            }
            config.alphaGamma = v
        case "--erode-fringe":
            i += 1
            guard i < argv.count, let v = Float(argv[i]) else {
                throw MatteError.invalidArgument("Bad --erode-fringe")
            }
            config.erodeFringe = v
        case "--json-report":
            config.jsonReport = true
        case "-h", "--help":
            print("""
            Usage:
              vision_matte --input <in.png> --output <out.png> [options]
              vision_matte --input-dir <dir> --output-dir <dir> [options]

            Options:
              --bg-hex <RRGGBB>       Background color hint (default: 808080)
              --decontaminate         Enable edge color decontamination (default: on)
              --no-decontaminate      Disable edge color decontamination
              --refine-whiskers       Preserve bright thin white whiskers (default: on)
              --no-refine-whiskers    Disable whisker refinement
              --alpha-gamma <float>   Alpha gamma adjustment (default: 1.0)
              --erode-fringe <float>  Fringe erosion amount 0..1 (default: 0.0)
              --json-report           Print JSON report to stdout
              -h, --help              Show this help message
            """)
            exit(0)
        default:
            throw MatteError.invalidArgument("Unknown argument: \(a)")
        }
        i += 1
    }
    return ParsedArgs(input: input, output: output, inputDir: inputDir, outputDir: outputDir, config: config)
}

// MARK: - Image Loading

func loadCGImage(url: URL) throws -> CGImage {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else {
        throw MatteError.imageLoadFailed("Cannot open \(url.path)")
    }
    guard let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
        throw MatteError.imageLoadFailed("Cannot decode \(url.path)")
    }
    return img
}

func loadStraightFloatRGBA(_ cgImage: CGImage) throws -> (pixels: [Float], width: Int, height: Int) {
    let width = cgImage.width
    let height = cgImage.height
    guard width > 0 && height > 0 else {
        throw MatteError.imageLoadFailed("Empty CGImage")
    }
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
    guard let ctx = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: bitmapInfo
    ) else {
        throw MatteError.contextCreationFailed("Source CGContext")
    }
    // In a bitmap CGContext, memory row 0 corresponds to the top of the drawn CGImage
    // (matching Vision CVPixelBuffer row order and CGImage output layout).
    ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
    guard let dataPtr = ctx.data else {
        throw MatteError.contextCreationFailed("CGContext data nil")
    }
    let bytes = dataPtr.bindMemory(to: UInt8.self, capacity: width * height * 4)
    var out = [Float](repeating: 0, count: width * height * 4)
    let pixelCount = width * height
    for i in 0..<pixelCount {
        let r = Float(bytes[i * 4 + 0]) / 255.0
        let g = Float(bytes[i * 4 + 1]) / 255.0
        let b = Float(bytes[i * 4 + 2]) / 255.0
        let a = Float(bytes[i * 4 + 3]) / 255.0
        if a > 0.001 {
            let inv = 1.0 / a
            out[i * 4 + 0] = min(1.0, r * inv)
            out[i * 4 + 1] = min(1.0, g * inv)
            out[i * 4 + 2] = min(1.0, b * inv)
            out[i * 4 + 3] = a
        }
    }
    return (out, width, height)
}

// MARK: - PNG Writing

func writePNG(rgbaFloats: [Float], width: Int, height: Int, to url: URL) throws {
    let pixelCount = width * height
    var bytes = [UInt8](repeating: 0, count: pixelCount * 4)
    for i in 0..<(pixelCount * 4) {
        let v = max(0, min(1, rgbaFloats[i]))
        bytes[i] = UInt8(v * 255.0 + 0.5)
    }
    try writePNGBytes(bytes, width: width, height: height, to: url)
}

func writePNGBytes(_ bytes: [UInt8], width: Int, height: Int, to url: URL) throws {
    // Preferred path: straight-alpha CGImage -> PNG (no premultiplication).
    if let cg = makeCGImage(bytes: bytes, width: width, height: height, straight: true) {
        try writeCGImage(cg, to: url)
        return
    }
    // Fallback: premultiply before creating CGImage.
    var premul = [UInt8](repeating: 0, count: width * height * 4)
    let pixelCount = width * height
    for i in 0..<pixelCount {
        let a = Float(bytes[i * 4 + 3]) / 255.0
        premul[i * 4 + 0] = UInt8(min(255, max(0, Float(bytes[i * 4 + 0]) * a + 0.5)))
        premul[i * 4 + 1] = UInt8(min(255, max(0, Float(bytes[i * 4 + 1]) * a + 0.5)))
        premul[i * 4 + 2] = UInt8(min(255, max(0, Float(bytes[i * 4 + 2]) * a + 0.5)))
        premul[i * 4 + 3] = bytes[i * 4 + 3]
    }
    guard let cg = makeCGImage(bytes: premul, width: width, height: height, straight: false) else {
        throw MatteError.imageWriteFailed("Cannot create CGImage (both alpha paths failed)")
    }
    try writeCGImage(cg, to: url)
}

func makeCGImage(bytes: [UInt8], width: Int, height: Int, straight: Bool) -> CGImage? {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let alphaInfo: CGImageAlphaInfo = straight ? .last : .premultipliedLast
    let bitmapInfo = CGBitmapInfo(rawValue: alphaInfo.rawValue)
    guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
    return CGImage(
        width: width,
        height: height,
        bitsPerComponent: 8,
        bitsPerPixel: 32,
        bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: bitmapInfo,
        provider: provider,
        decode: nil,
        shouldInterpolate: false,
        intent: .defaultIntent
    )
}

func writeCGImage(_ cgImage: CGImage, to url: URL) throws {
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
        throw MatteError.imageWriteFailed("Cannot create destination: \(url.path)")
    }
    CGImageDestinationAddImage(dest, cgImage, nil)
    if !CGImageDestinationFinalize(dest) {
        throw MatteError.imageWriteFailed("Finalize failed: \(url.path)")
    }
}

// MARK: - Vision Matting

func runVisionMask(
    on cgImage: CGImage,
    ciContext: CIContext
) throws -> (mask: [Float], instanceCount: Int, warning: String?) {
    let request = VNGenerateForegroundInstanceMaskRequest()
    let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
    do {
        try handler.perform([request])
    } catch {
        throw MatteError.visionFailed("perform: \(error)")
    }
    let pixelCount = cgImage.width * cgImage.height
    guard let obs = request.results?.first else {
        return ([Float](repeating: 0, count: pixelCount), 0, "No foreground observation returned")
    }
    let instances = obs.allInstances
    if instances.isEmpty {
        return ([Float](repeating: 0, count: pixelCount), 0, "Foreground mask has zero instances")
    }
    let buffer: CVPixelBuffer
    do {
        buffer = try obs.generateScaledMaskForImage(forInstances: instances, from: handler)
    } catch {
        throw MatteError.visionFailed("generateScaledMaskForImage: \(error)")
    }
    let mask = try pixelBufferToFloatMask(
        buffer,
        ciContext: ciContext,
        targetWidth: cgImage.width,
        targetHeight: cgImage.height
    )
    return (mask, instances.count, nil)
}

func pixelBufferToFloatMask(
    _ pb: CVPixelBuffer,
    ciContext: CIContext,
    targetWidth: Int,
    targetHeight: Int
) throws -> [Float] {
    let pw = CVPixelBufferGetWidth(pb)
    let ph = CVPixelBufferGetHeight(pb)
    let format = CVPixelBufferGetPixelFormatType(pb)
    var out = [Float](repeating: 0, count: targetWidth * targetHeight)

    if format == kCVPixelFormatType_OneComponent32Float {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else {
            throw MatteError.maskConvertFailed("Base address nil (f32)")
        }
        let rowBytes = CVPixelBufferGetBytesPerRow(pb)
        let ptr = base.assumingMemoryBound(to: Float32.self)
        let strideFloats = rowBytes / MemoryLayout<Float32>.size
        let yLim = min(ph, targetHeight)
        let xLim = min(pw, targetWidth)
        for y in 0..<yLim {
            let row = ptr.advanced(by: y * strideFloats)
            for x in 0..<xLim {
                out[y * targetWidth + x] = Float(row[x])
            }
        }
        return out
    }

    if format == kCVPixelFormatType_OneComponent8 {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else {
            throw MatteError.maskConvertFailed("Base address nil (u8)")
        }
        let rowBytes = CVPixelBufferGetBytesPerRow(pb)
        let ptr = base.assumingMemoryBound(to: UInt8.self)
        let yLim = min(ph, targetHeight)
        let xLim = min(pw, targetWidth)
        for y in 0..<yLim {
            let row = ptr.advanced(by: y * rowBytes)
            for x in 0..<xLim {
                out[y * targetWidth + x] = Float(row[x]) / 255.0
            }
        }
        return out
    }

    // Fallback via CIContext render into L8 buffer.
    let ci = CIImage(cvPixelBuffer: pb)
    let cs = CGColorSpaceCreateDeviceGray()
    var bytes = [UInt8](repeating: 0, count: targetWidth * targetHeight)
    bytes.withUnsafeMutableBytes { raw in
        guard let ptr = raw.baseAddress else { return }
        ciContext.render(
            ci,
            toBitmap: ptr,
            rowBytes: targetWidth,
            bounds: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight),
            format: .L8,
            colorSpace: cs
        )
    }
    for i in 0..<(targetWidth * targetHeight) {
        out[i] = Float(bytes[i]) / 255.0
    }
    return out
}

// MARK: - Background Estimation

func estimateBackgroundColor(
    pixels: [Float],
    alpha: [Float],
    width: Int,
    height: Int,
    fallback: (Float, Float, Float)
) -> (Float, Float, Float) {
    let border = 6
    var sumR: Float = 0
    var sumG: Float = 0
    var sumB: Float = 0
    var count = 0
    for y in 0..<height {
        for x in 0..<width {
            let inBorder = (x < border || x >= width - border || y < border || y >= height - border)
            if !inBorder { continue }
            let idx = y * width + x
            if alpha[idx] < 0.05 {
                sumR += pixels[idx * 4 + 0]
                sumG += pixels[idx * 4 + 1]
                sumB += pixels[idx * 4 + 2]
                count += 1
            }
        }
    }
    if count < 16 {
        return fallback
    }
    let n = Float(count)
    return (sumR / n, sumG / n, sumB / n)
}

// MARK: - Decontamination

func localOpaqueAvg(
    _ alpha: [Float],
    _ rgba: [Float],
    _ width: Int,
    _ height: Int,
    _ cx: Int,
    _ cy: Int
) -> (Float, Float, Float)? {
    var sr: Float = 0
    var sg: Float = 0
    var sb: Float = 0
    var sa: Float = 0
    let rad = 2
    let yLo = max(0, cy - rad)
    let yHi = min(height - 1, cy + rad)
    let xLo = max(0, cx - rad)
    let xHi = min(width - 1, cx + rad)
    for y in yLo...yHi {
        for x in xLo...xHi {
            let idx = y * width + x
            let a = alpha[idx]
            if a >= 0.85 {
                sr += rgba[idx * 4 + 0] * a
                sg += rgba[idx * 4 + 1] * a
                sb += rgba[idx * 4 + 2] * a
                sa += a
            }
        }
    }
    if sa > 0.01 {
        return (sr / sa, sg / sa, sb / sa)
    }
    return nil
}

func decontaminateAndApplyMask(
    out: inout [Float],
    source: [Float],
    mask: [Float],
    bg: (Float, Float, Float),
    width: Int,
    height: Int
) {
    let pixelCount = width * height
    for idx in 0..<pixelCount {
        var a = mask[idx]
        if a < 0.03 { a = 0 }
        else if a > 0.97 { a = 1 }

        let sr = source[idx * 4 + 0]
        let sg = source[idx * 4 + 1]
        let sb = source[idx * 4 + 2]

        var r = sr
        var g = sg
        var b = sb

        if a > 0.02 && a < 0.98 {
            let denom = max(a, 0.08)
            r = max(0, min(1, (sr - (1 - a) * bg.0) / denom))
            g = max(0, min(1, (sg - (1 - a) * bg.1) / denom))
            b = max(0, min(1, (sb - (1 - a) * bg.2) / denom))

            if a < 0.45 {
                let x = idx % width
                let y = idx / width
                if let loc = localOpaqueAvg(mask, source, width, height, x, y) {
                    let t = 1.0 - a / 0.45
                    r = r * (1 - t) + loc.0 * t
                    g = g * (1 - t) + loc.1 * t
                    b = b * (1 - t) + loc.2 * t
                }
            }
        }

        out[idx * 4 + 0] = r
        out[idx * 4 + 1] = g
        out[idx * 4 + 2] = b
        out[idx * 4 + 3] = a
    }
}

// MARK: - Morphological Dilation (separable sliding window)

func dilateBool(_ mask: [Bool], width: Int, height: Int, radius: Int) -> [Bool] {
    var tmp = [Bool](repeating: false, count: width * height)

    // Horizontal pass
    for y in 0..<height {
        var count = 0
        let initEnd = min(width, radius + 1)
        for xx in 0..<initEnd {
            if mask[y * width + xx] { count += 1 }
        }
        for x in 0..<width {
            tmp[y * width + x] = count > 0
            let xLeave = x - radius
            if xLeave >= 0 && mask[y * width + xLeave] { count -= 1 }
            let xEnter = x + radius + 1
            if xEnter < width && mask[y * width + xEnter] { count += 1 }
        }
    }

    var out = [Bool](repeating: false, count: width * height)

    // Vertical pass
    for x in 0..<width {
        var count = 0
        let initEnd = min(height, radius + 1)
        for yy in 0..<initEnd {
            if tmp[yy * width + x] { count += 1 }
        }
        for y in 0..<height {
            out[y * width + x] = count > 0
            let yLeave = y - radius
            if yLeave >= 0 && tmp[yLeave * width + x] { count -= 1 }
            let yEnter = y + radius + 1
            if yEnter < height && tmp[yEnter * width + x] { count += 1 }
        }
    }
    return out
}

// MARK: - Whisker Preservation

func refineWhiskersPixels(
    out: inout [Float],
    source: [Float],
    mask: [Float],
    bg: (Float, Float, Float),
    width: Int,
    height: Int
) {
    let pixelCount = width * height
    var coreMask = [Bool](repeating: false, count: pixelCount)
    for i in 0..<pixelCount {
        if mask[i] > 0.5 { coreMask[i] = true }
    }
    let dilated = dilateBool(coreMask, width: width, height: height, radius: 28)
    let bgLuma: Float = 0.299 * bg.0 + 0.587 * bg.1 + 0.114 * bg.2

    for idx in 0..<pixelCount {
        if !dilated[idx] { continue }
        let r = source[idx * 4 + 0]
        let g = source[idx * 4 + 1]
        let b = source[idx * 4 + 2]
        let luma: Float = 0.299 * r + 0.587 * g + 0.114 * b
        let mx = max(r, max(g, b))
        let mn = min(r, min(g, b))
        let sat = mx - mn
        let contrast = luma - bgLuma
        if contrast > 0.14 && sat < 0.14 {
            let wa = min(1.0, max(0.0, (contrast - 0.12) / 0.28)) * 0.95
            if wa > out[idx * 4 + 3] {
                out[idx * 4 + 3] = wa
                let denom = max(wa, 0.1)
                out[idx * 4 + 0] = max(0, min(1, (r - (1 - wa) * bg.0) / denom))
                out[idx * 4 + 1] = max(0, min(1, (g - (1 - wa) * bg.1) / denom))
                out[idx * 4 + 2] = max(0, min(1, (b - (1 - wa) * bg.2) / denom))
            }
        }
    }
}

// MARK: - Alpha Post-Processing

func applyAlphaGamma(_ rgba: inout [Float], gamma: Float) {
    let invGamma = 1.0 / gamma
    var i = 3
    while i < rgba.count {
        let a = rgba[i]
        if a > 0 && a < 1 {
            rgba[i] = powf(a, invGamma)
        }
        i += 4
    }
}

func applyErodeFringe(_ rgba: inout [Float], erode: Float) {
    let e = min(0.999, max(0.0, erode))
    var i = 3
    while i < rgba.count {
        let a = rgba[i]
        if a > 0 && a < 1 {
            rgba[i] = min(1, max(0, (a - e) / (1 - e)))
        }
        i += 4
    }
}

// MARK: - Per-Image Pipeline

func processImage(
    inputURL: URL,
    outputURL: URL,
    config: Config,
    ciContext: CIContext
) throws -> [String: Any] {
    let cgImage = try loadCGImage(url: inputURL)
    let (sourceRGBA, width, height) = try loadStraightFloatRGBA(cgImage)
    let (mask, instanceCount, visionWarning) = try runVisionMask(on: cgImage, ciContext: ciContext)

    var report: [String: Any] = [
        "input": inputURL.path,
        "output": outputURL.path,
        "width": width,
        "height": height,
        "instances": instanceCount,
        "success": true,
    ]
    if let w = visionWarning { report["warning"] = w }

    if instanceCount == 0 {
        let empty = [Float](repeating: 0, count: width * height * 4)
        try writePNG(rgbaFloats: empty, width: width, height: height, to: outputURL)
        report["transparent_output"] = true
        return report
    }

    let bg = estimateBackgroundColor(
        pixels: sourceRGBA,
        alpha: mask,
        width: width,
        height: height,
        fallback: config.bgColor
    )
    let bgHex = String(
        format: "%02X%02X%02X",
        Int(max(0, min(255, bg.0 * 255 + 0.5))),
        Int(max(0, min(255, bg.1 * 255 + 0.5))),
        Int(max(0, min(255, bg.2 * 255 + 0.5)))
    )
    report["bg_estimate_hex"] = bgHex

    var out = sourceRGBA
    if config.decontaminate {
        decontaminateAndApplyMask(
            out: &out,
            source: sourceRGBA,
            mask: mask,
            bg: bg,
            width: width,
            height: height
        )
    } else {
        for i in 0..<(width * height) {
            out[i * 4 + 3] = mask[i]
        }
    }

    if config.refineWhiskers {
        refineWhiskersPixels(
            out: &out,
            source: sourceRGBA,
            mask: mask,
            bg: bg,
            width: width,
            height: height
        )
    }

    if config.alphaGamma != 1.0 {
        applyAlphaGamma(&out, gamma: config.alphaGamma)
    }
    if config.erodeFringe > 0 {
        applyErodeFringe(&out, erode: config.erodeFringe)
    }

    try writePNG(rgbaFloats: out, width: width, height: height, to: outputURL)
    return report
}

// MARK: - Batch Mode

func listImages(in dir: URL) throws -> [URL] {
    let fm = FileManager.default
    let contents = try fm.contentsOfDirectory(
        at: dir,
        includingPropertiesForKeys: nil,
        options: [.skipsHiddenFiles]
    )
    let exts: Set<String> = ["png", "jpg", "jpeg"]
    let filtered = contents.filter { exts.contains($0.pathExtension.lowercased()) }
    return filtered.sorted { a, b in
        a.lastPathComponent.compare(b.lastPathComponent, options: .numeric) == .orderedAscending
    }
}

func runBatch(
    inputDir: URL,
    outputDir: URL,
    config: Config,
    ciContext: CIContext
) throws -> [[String: Any]] {
    let fm = FileManager.default
    try fm.createDirectory(at: outputDir, withIntermediateDirectories: true)
    let images = try listImages(in: inputDir)
    var reports: [[String: Any]] = []
    for img in images {
        let outName = img.deletingPathExtension().lastPathComponent + ".png"
        let outURL = outputDir.appendingPathComponent(outName)
        do {
            let report = try processImage(
                inputURL: img,
                outputURL: outURL,
                config: config,
                ciContext: ciContext
            )
            reports.append(report)
        } catch {
            reports.append([
                "input": img.path,
                "output": outURL.path,
                "success": false,
                "error": "\(error)",
            ])
        }
    }
    return reports
}

// MARK: - Entry

do {
    let parsed = try parseArguments(Array(CommandLine.arguments.dropFirst()))
    let ciContext = CIContext()

    if let inputDir = parsed.inputDir, let outputDir = parsed.outputDir {
        let reports = try runBatch(
            inputDir: URL(fileURLWithPath: inputDir),
            outputDir: URL(fileURLWithPath: outputDir),
            config: parsed.config,
            ciContext: ciContext
        )
        if parsed.config.jsonReport {
            let payload: [String: Any] = ["mode": "batch", "images": reports]
            let data = try JSONSerialization.data(
                withJSONObject: payload,
                options: [.prettyPrinted, .sortedKeys]
            )
            if let s = String(data: data, encoding: .utf8) {
                print(s)
            }
        }
    } else if let input = parsed.input, let output = parsed.output {
        let report = try processImage(
            inputURL: URL(fileURLWithPath: input),
            outputURL: URL(fileURLWithPath: output),
            config: parsed.config,
            ciContext: ciContext
        )
        if parsed.config.jsonReport {
            let data = try JSONSerialization.data(
                withJSONObject: report,
                options: [.prettyPrinted, .sortedKeys]
            )
            if let s = String(data: data, encoding: .utf8) {
                print(s)
            }
        }
    } else {
        throw MatteError.invalidArgument(
            "Provide --input/--output (single) or --input-dir/--output-dir (batch)"
        )
    }
} catch {
    fputs("Error: \(error)\n", stderr)
    exit(1)
}
