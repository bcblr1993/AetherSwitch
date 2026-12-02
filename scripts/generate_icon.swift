import AppKit
import CoreGraphics
import Darwin
import Foundation

// Usage:
//   swift generate_icon.swift --master <input-image> --png-out <1024-png> --icns-out <AppIcon.icns>
// When --master is an opaque raster master (e.g. Concept JPEG on light background), it extracts the
// squircle via corner flood-fill matte + anti-aliased edge feathering and places it inside the HIG
// 824x824 frame (origin 100,100) on a transparent 1024x1024 sRGB canvas with soft macOS Dock shadow.
// When --master is already a transparent PNG (e.g. website_content/.../icon.png or a 512px PNG), it
// preserves transparency, resizes via a single CGContext to 1024x1024 if needed, validates non-blank
// pixel content, and writes a stripped zlib level-9 lossless PNG + all .iconset resolutions -> .icns.

struct IconOptions {
    var masterPath: String?
    var pngOutPath: String?
    var icnsOutPath: String?
}

func parseArgs() -> IconOptions {
    var opts = IconOptions()
    let args = Array(CommandLine.arguments.dropFirst())
    var i = 0
    while i < args.count {
        switch args[i] {
        case "--master" where i + 1 < args.count:
            opts.masterPath = args[i + 1]; i += 2
        case "--png-out" where i + 1 < args.count:
            opts.pngOutPath = args[i + 1]; i += 2
        case "--icns-out" where i + 1 < args.count:
            opts.icnsOutPath = args[i + 1]; i += 2
        default:
            if opts.pngOutPath == nil && !args[i].hasPrefix("-") {
                opts.pngOutPath = args[i]
            }
            i += 1
        }
    }
    return opts
}

func makeBitmapContext(width: Int, height: Int) throws -> (CGContext, CGColorSpace) {
    guard width > 0, height > 0 else {
        throw NSError(domain: "GenerateIcon", code: 10, userInfo: [NSLocalizedDescriptionKey: "Invalid bitmap dimensions \(width)x\(height)"])
    }
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    guard let ctx = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: space,
        bitmapInfo: bitmapInfo
    ) else {
        throw NSError(domain: "GenerateIcon", code: 11, userInfo: [NSLocalizedDescriptionKey: "Failed to create CGContext \(width)x\(height)"])
    }
    ctx.interpolationQuality = .high
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    return (ctx, space)
}

func makeBitmapContext(pixels: Int) throws -> (CGContext, CGColorSpace) {
    try makeBitmapContext(width: pixels, height: pixels)
}

private enum LibZ {
    typealias Compress2Fn = @convention(c) (
        UnsafeMutablePointer<UInt8>,
        UnsafeMutablePointer<UInt>,
        UnsafePointer<UInt8>,
        UInt,
        Int32
    ) -> Int32

    typealias Uncompress2Fn = @convention(c) (
        UnsafeMutablePointer<UInt8>,
        UnsafeMutablePointer<UInt>,
        UnsafePointer<UInt8>,
        UnsafeMutablePointer<UInt>
    ) -> Int32

    typealias CRC32Fn = @convention(c) (UInt, UnsafePointer<UInt8>?, UInt32) -> UInt

    static let handle: UnsafeMutableRawPointer? = dlopen("/usr/lib/libz.1.dylib", RTLD_LAZY)
    static let compress2: Compress2Fn? = handle.flatMap { dlsym($0, "compress2") }.map { unsafeBitCast($0, to: Compress2Fn.self) }
    static let uncompress2: Uncompress2Fn? = handle.flatMap { dlsym($0, "uncompress2") }.map { unsafeBitCast($0, to: Uncompress2Fn.self) }
    static let crc32: CRC32Fn? = handle.flatMap { dlsym($0, "crc32") }.map { unsafeBitCast($0, to: CRC32Fn.self) }
}

private func readBE32(_ data: Data, at offset: Int) -> UInt32 {
    (UInt32(data[offset]) << 24)
        | (UInt32(data[offset + 1]) << 16)
        | (UInt32(data[offset + 2]) << 8)
        | UInt32(data[offset + 3])
}

private func appendBE32(_ value: UInt32, to data: inout Data) {
    var big = value.bigEndian
    withUnsafeBytes(of: &big) { data.append(contentsOf: $0) }
}

private func appendChunk(type: String, payload: Data, to out: inout Data, crcFn: LibZ.CRC32Fn) {
    let typeBytes = Array(type.utf8)
    precondition(typeBytes.count == 4)
    appendBE32(UInt32(payload.count), to: &out)
    out.append(contentsOf: typeBytes)
    out.append(payload)
    var crc = typeBytes.withUnsafeBufferPointer { ptr in
        crcFn(0, ptr.baseAddress, UInt32(ptr.count))
    }
    if !payload.isEmpty {
        crc = payload.withUnsafeBytes { raw in
            crcFn(crc, raw.bindMemory(to: UInt8.self).baseAddress, UInt32(payload.count))
        }
    }
    appendBE32(UInt32(truncatingIfNeeded: crc), to: &out)
}

private func paethPredictor(_ a: Int, _ b: Int, _ c: Int) -> Int {
    let p = a + b - c
    let pa = abs(p - a)
    let pb = abs(p - b)
    let pc = abs(p - c)
    if pa <= pb && pa <= pc { return a }
    if pb <= pc { return b }
    return c
}

/// Re-encodes canonical PNG pixels with adaptive per-row filtering, zlib level 9 compression,
/// and strips non-essential metadata chunks (keeping only IHDR, sRGB, IDAT, IEND).
func optimizeLosslessPNG(_ pngData: Data) -> Data {
    let sig = Data([137, 80, 78, 71, 13, 10, 26, 10])
    guard pngData.count > 8, pngData.prefix(8) == sig,
          let compressFn = LibZ.compress2,
          let uncompressFn = LibZ.uncompress2,
          let crcFn = LibZ.crc32 else {
        return pngData
    }

    var offset = 8
    var ihdrPayload: Data?
    var compressedIDAT = Data()
    while offset + 12 <= pngData.count {
        let length = Int(readBE32(pngData, at: offset))
        guard length >= 0, offset + 12 + length <= pngData.count else { return pngData }
        let chunkType = String(decoding: pngData[(offset + 4)..<(offset + 8)], as: UTF8.self)
        let payload = pngData[(offset + 8)..<(offset + 8 + length)]
        if chunkType == "IHDR" {
            ihdrPayload = Data(payload)
        } else if chunkType == "IDAT" {
            compressedIDAT.append(payload)
        } else if chunkType == "PLTE" || chunkType == "tRNS" {
            // Palette / transparency-indexed PNG: skip scanline re-filtering cleanly
            return pngData
        }
        offset += 12 + length
        if chunkType == "IEND" { break }
    }

    guard let ihdr = ihdrPayload, ihdr.count == 13 else { return pngData }
    let width = Int(readBE32(ihdr, at: 0))
    let height = Int(readBE32(ihdr, at: 4))
    let bitDepth = Int(ihdr[8])
    let colorType = Int(ihdr[9])
    let interlace = Int(ihdr[12])
    let channels: Int
    switch colorType {
    case 0: channels = 1
    case 2: channels = 3
    case 4: channels = 2
    case 6: channels = 4
    default: return pngData
    }
    guard width > 0, height > 0, bitDepth == 8, interlace == 0 else { return pngData }

    let bpp = channels
    let stride = width * bpp
    let rawExpectedCount = height * (1 + stride)
    var rawBytes = [UInt8](repeating: 0, count: rawExpectedCount)
    var destLen = UInt(rawExpectedCount)
    var srcLen = UInt(compressedIDAT.count)
    let uncompressRC = compressedIDAT.withUnsafeBytes { srcRaw in
        uncompressFn(&rawBytes, &destLen, srcRaw.bindMemory(to: UInt8.self).baseAddress!, &srcLen)
    }
    guard uncompressRC == 0, Int(destLen) == rawExpectedCount else { return pngData }

    // Unfilter all scanlines first so Up/Avg/Paeth operate on decoded pixels cleanly.
    var decoded = [UInt8](repeating: 0, count: height * stride)
    for row in 0..<height {
        let srcRowStart = row * (1 + stride)
        let filter = rawBytes[srcRowStart]
        let dstRowStart = row * stride
        for col in 0..<stride {
            let x = Int(rawBytes[srcRowStart + 1 + col])
            let a = col >= bpp ? Int(decoded[dstRowStart + col - bpp]) : 0
            let b = row > 0 ? Int(decoded[dstRowStart - stride + col]) : 0
            let c = (row > 0 && col >= bpp) ? Int(decoded[dstRowStart - stride + col - bpp]) : 0
            let recon: Int
            switch filter {
            case 0: recon = x
            case 1: recon = (x + a) & 0xFF
            case 2: recon = (x + b) & 0xFF
            case 3: recon = (x + ((a + b) >> 1)) & 0xFF
            case 4: recon = (x + paethPredictor(a, b, c)) & 0xFF
            default: return pngData
            }
            decoded[dstRowStart + col] = UInt8(recon)
        }
    }

    // Re-filter each scanline adaptively (minimum signed-byte sum heuristic) before level-9 zlib.
    var filtered = [UInt8](repeating: 0, count: rawExpectedCount)
    var candidate = [UInt8](repeating: 0, count: stride)
    for row in 0..<height {
        let rowStart = row * stride
        let outStart = row * (1 + stride)
        var bestFilter: UInt8 = 0
        var bestScore = Int.max
        var bestRow = [UInt8](repeating: 0, count: stride)

        for filter in UInt8(0)...UInt8(4) {
            var score = 0
            for col in 0..<stride {
                let x = Int(decoded[rowStart + col])
                let a = col >= bpp ? Int(decoded[rowStart + col - bpp]) : 0
                let b = row > 0 ? Int(decoded[rowStart - stride + col]) : 0
                let c = (row > 0 && col >= bpp) ? Int(decoded[rowStart - stride + col - bpp]) : 0
                let diff: Int
                switch filter {
                case 0: diff = x
                case 1: diff = (x - a) & 0xFF
                case 2: diff = (x - b) & 0xFF
                case 3: diff = (x - ((a + b) >> 1)) & 0xFF
                default: diff = (x - paethPredictor(a, b, c)) & 0xFF
                }
                let u = UInt8(diff)
                candidate[col] = u
                let signed = Int(Int8(bitPattern: u))
                score += abs(signed)
                if score >= bestScore { break }
            }
            if score < bestScore {
                bestScore = score
                bestFilter = filter
                bestRow = candidate
            }
        }
        filtered[outStart] = bestFilter
        filtered.replaceSubrange((outStart + 1)..<(outStart + 1 + stride), with: bestRow)
    }

    var bound = filtered.count + (filtered.count / 100) + 64
    var compressedOut = [UInt8](repeating: 0, count: bound)
    var outLen = UInt(bound)
    let compressRC = filtered.withUnsafeBufferPointer { srcPtr in
        compressFn(&compressedOut, &outLen, srcPtr.baseAddress!, UInt(filtered.count), 9)
    }
    guard compressRC == 0 else { return pngData }
    bound = Int(outLen)

    var result = Data(sig)
    appendChunk(type: "IHDR", payload: ihdr, to: &result, crcFn: crcFn)
    appendChunk(type: "sRGB", payload: Data([0]), to: &result, crcFn: crcFn)
    appendChunk(type: "IDAT", payload: Data(compressedOut.prefix(bound)), to: &result, crcFn: crcFn)
    appendChunk(type: "IEND", payload: Data(), to: &result, crcFn: crcFn)
    return result.count <= pngData.count ? result : pngData
}

func writePNG(_ image: CGImage, to path: String) throws {
    let rep = NSBitmapImageRep(cgImage: image)
    rep.size = NSSize(width: image.width, height: image.height)
    guard let encoded = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "GenerateIcon", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG"])
    }
    let finalData = optimizeLosslessPNG(encoded)
    let url = URL(fileURLWithPath: path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try finalData.write(to: url, options: .atomic)
}

func extractSquircleMasterPNG(from rep: NSBitmapImageRep) throws -> CGImage {
    let w = rep.pixelsWide
    let h = rep.pixelsHigh
    guard w > 0, h > 0 else {
        throw NSError(domain: "GenerateIcon", code: 12, userInfo: [NSLocalizedDescriptionKey: "Invalid image dimensions \(w)x\(h)"])
    }

    var visited = [Bool](repeating: false, count: w * h)
    var isBG = [Bool](repeating: false, count: w * h)
    var lum = [Double](repeating: 1.0, count: w * h)
    var colors = [(Double, Double, Double)](repeating: (0, 0, 0), count: w * h)

    for y in 0..<h {
        for x in 0..<w {
            let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) ?? .white
            let r = Double(c.redComponent), g = Double(c.greenComponent), b = Double(c.blueComponent)
            let idx = y * w + x
            colors[idx] = (r, g, b)
            lum[idx] = 0.299 * r + 0.587 * g + 0.114 * b
        }
    }

    var queue = [(Int, Int)]()
    queue.reserveCapacity((w * h) / 2)
    for seed in [(0, 0), (w - 1, 0), (0, h - 1), (w - 1, h - 1)] {
        let idx = seed.1 * w + seed.0
        if !visited[idx] && lum[idx] > 0.42 {
            visited[idx] = true
            isBG[idx] = true
            queue.append(seed)
        }
    }

    var head = 0
    let cardinal = [(1, 0), (-1, 0), (0, 1), (0, -1)]
    let diagonals = [(1, 1), (1, -1), (-1, 1), (-1, -1)]
    while head < queue.count {
        let (x, y) = queue[head]; head += 1
        for (dx, dy) in cardinal {
            let nx = x + dx, ny = y + dy
            guard nx >= 0, nx < w, ny >= 0, ny < h else { continue }
            let idx = ny * w + nx
            if visited[idx] { continue }
            if lum[idx] > 0.42 {
                visited[idx] = true
                isBG[idx] = true
                queue.append((nx, ny))
            }
        }
    }

    var minX = w, minY = h, maxX = -1, maxY = -1
    for y in 0..<h {
        for x in 0..<w where !isBG[y * w + x] {
            minX = min(minX, x); minY = min(minY, y)
            maxX = max(maxX, x); maxY = max(maxY, y)
        }
    }
    guard minX <= maxX, minY <= maxY else {
        throw NSError(
            domain: "GenerateIcon",
            code: 13,
            userInfo: [NSLocalizedDescriptionKey: "Blank or all-white input image: no foreground squircle subject detected"]
        )
    }

    let (matteCtx, space) = try makeBitmapContext(width: w, height: h)
    let raw = matteCtx.data!.assumingMemoryBound(to: UInt8.self)
    for y in 0..<h {
        for x in 0..<w {
            let idx = y * w + x
            let p = idx * 4
            if isBG[idx] {
                raw[p] = 0; raw[p + 1] = 0; raw[p + 2] = 0; raw[p + 3] = 0
                continue
            }
            let (r, g, b) = colors[idx]
            var bgCardinal = 0
            for (dx, dy) in cardinal {
                let nx = x + dx, ny = y + dy
                if nx < 0 || nx >= w || ny < 0 || ny >= h || isBG[ny * w + nx] { bgCardinal += 1 }
            }
            var bgDiag = 0
            for (dx, dy) in diagonals {
                let nx = x + dx, ny = y + dy
                if nx < 0 || nx >= w || ny < 0 || ny >= h || isBG[ny * w + nx] { bgDiag += 1 }
            }
            var alpha = 1.0
            if bgCardinal >= 2 {
                alpha = 0.35
            } else if bgCardinal == 1 {
                alpha = min(1.0, max(0.40, (0.45 - lum[idx]) / 0.25))
            } else if bgDiag >= 1 && lum[idx] > 0.28 {
                alpha = 0.85
            }
            raw[p] = UInt8(min(255, max(0, Int(round(r * alpha * 255)))))
            raw[p + 1] = UInt8(min(255, max(0, Int(round(g * alpha * 255)))))
            raw[p + 2] = UInt8(min(255, max(0, Int(round(b * alpha * 255)))))
            raw[p + 3] = UInt8(min(255, max(0, Int(round(alpha * 255)))))
        }
    }

    let cropRect = CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    guard let cropped = matteCtx.makeImage()?.cropping(to: cropRect) else {
        throw NSError(domain: "GenerateIcon", code: 14, userInfo: [NSLocalizedDescriptionKey: "Failed to crop extracted icon subject"])
    }

    let (canvas, _) = try makeBitmapContext(pixels: 1024)
    let shadowColor = CGColor(colorSpace: space, components: [0.0, 0.02, 0.06, 0.30])!
    canvas.setShadow(offset: CGSize(width: 0, height: -12), blur: 22, color: shadowColor)
    let targetBox: CGFloat = 824
    let scale = min(targetBox / cropRect.width, targetBox / cropRect.height)
    let drawW = cropRect.width * scale
    let drawH = cropRect.height * scale
    let drawX = 100 + (targetBox - drawW) / 2
    let drawY = 100 + (targetBox - drawH) / 2
    canvas.draw(cropped, in: CGRect(x: drawX, y: drawY, width: drawW, height: drawH))
    guard let result = canvas.makeImage() else {
        throw NSError(domain: "GenerateIcon", code: 15, userInfo: [NSLocalizedDescriptionKey: "Failed to rasterize 1024x1024 canvas"])
    }
    return result
}

func normalizeTransparentMaster(_ rep: NSBitmapImageRep, cgImage: CGImage) throws -> CGImage {
    let w = rep.pixelsWide
    let h = rep.pixelsHigh
    var hasVisibleContent = false
    for y in stride(from: 0, to: h, by: max(1, h / 128)) {
        for x in stride(from: 0, to: w, by: max(1, w / 128)) {
            if let c = rep.colorAt(x: x, y: y), c.alphaComponent > 0.01 {
                hasVisibleContent = true
                break
            }
        }
        if hasVisibleContent { break }
    }
    guard hasVisibleContent else {
        throw NSError(domain: "GenerateIcon", code: 16, userInfo: [NSLocalizedDescriptionKey: "Blank transparent PNG input: no visible pixels found"])
    }

    if w == 1024 && h == 1024 {
        return cgImage
    }
    let (canvas, _) = try makeBitmapContext(pixels: 1024)
    let scale = min(1024.0 / CGFloat(w), 1024.0 / CGFloat(h))
    let drawW = CGFloat(w) * scale
    let drawH = CGFloat(h) * scale
    canvas.draw(cgImage, in: CGRect(x: (1024.0 - drawW) / 2, y: (1024.0 - drawH) / 2, width: drawW, height: drawH))
    guard let resized = canvas.makeImage() else {
        throw NSError(domain: "GenerateIcon", code: 17, userInfo: [NSLocalizedDescriptionKey: "Failed to resize transparent master to 1024x1024"])
    }
    return resized
}

func buildIconsetAndICNS(master1024: CGImage, icnsOutPath: String) throws {
    let tmpDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("aetherswitch-iconset-\(UUID().uuidString)")
    let iconsetDir = tmpDir.appendingPathComponent("AppIcon.iconset")
    try FileManager.default.createDirectory(at: iconsetDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmpDir) }

    let entries: [(name: String, px: Int)] = [
        ("icon_16x16.png", 16),
        ("icon_16x16@2x.png", 32),
        ("icon_32x32.png", 32),
        ("icon_32x32@2x.png", 64),
        ("icon_128x128.png", 128),
        ("icon_128x128@2x.png", 256),
        ("icon_256x256.png", 256),
        ("icon_256x256@2x.png", 512),
        ("icon_512x512.png", 512),
        ("icon_512x512@2x.png", 1024)
    ]

    let (sharedCtx, _) = try makeBitmapContext(pixels: 1024)
    for entry in entries {
        let rect = CGRect(x: 0, y: 0, width: entry.px, height: entry.px)
        sharedCtx.clear(rect)
        sharedCtx.draw(master1024, in: rect)
        guard let fullImage = sharedCtx.makeImage(),
              let cropped = fullImage.cropping(to: CGRect(x: 0, y: 1024 - entry.px, width: entry.px, height: entry.px)) else {
            throw NSError(domain: "GenerateIcon", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed to scale icon to \(entry.px)"])
        }
        try writePNG(cropped, to: iconsetDir.appendingPathComponent(entry.name).path)
    }

    let outURL = URL(fileURLWithPath: icnsOutPath)
    try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    proc.arguments = ["-c", "icns", iconsetDir.path, "-o", outURL.path]
    let pipe = Pipe()
    proc.standardError = pipe
    try proc.run()
    let errData = pipe.fileHandleForReading.readDataToEndOfFile()
    proc.waitUntilExit()
    guard proc.terminationStatus == 0 else {
        let err = String(data: errData, encoding: .utf8) ?? "unknown"
        throw NSError(domain: "GenerateIcon", code: 4, userInfo: [NSLocalizedDescriptionKey: "iconutil failed: \(err)"])
    }
}

do {
    let opts = parseArgs()
    guard let masterPath = opts.masterPath else {
        fputs("Usage: generate_icon.swift --master <input-image> [--png-out <1024.png>] [--icns-out <AppIcon.icns>]\n", stderr)
        exit(1)
    }
    let masterURL = URL(fileURLWithPath: masterPath)
    guard let rep = NSBitmapImageRep(data: try Data(contentsOf: masterURL)),
          let inputCG = rep.cgImage else {
        fputs("Failed to load master image at \(masterPath)\n", stderr)
        exit(1)
    }

    let hasTransparentCorners: Bool = {
        let w = rep.pixelsWide, h = rep.pixelsHigh
        guard rep.hasAlpha, w > 0, h > 0 else { return false }
        let corners = [(0, 0), (w - 1, 0), (0, h - 1), (w - 1, h - 1)]
        return corners.allSatisfy { (rep.colorAt(x: $0.0, y: $0.1)?.alphaComponent ?? 1.0) < 0.01 }
    }()

    let master1024: CGImage = if hasTransparentCorners {
        try normalizeTransparentMaster(rep, cgImage: inputCG)
    } else {
        try extractSquircleMasterPNG(from: rep)
    }

    if let pngOutPath = opts.pngOutPath {
        try writePNG(master1024, to: pngOutPath)
        print("wrote PNG: \(pngOutPath)")
    }
    if let icnsOutPath = opts.icnsOutPath {
        try buildIconsetAndICNS(master1024: master1024, icnsOutPath: icnsOutPath)
        print("wrote ICNS: \(icnsOutPath)")
    }
} catch {
    fputs("Error: \(error.localizedDescription)\n", stderr)
    exit(1)
}
