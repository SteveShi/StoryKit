import CoreGraphics
import CoreText
import Foundation
import Metal

/// Zero-JSON streaming CoreGraphics + CoreText rasterizer for Cartographer's binary DisplayList stream.
/// Reads compact binary opcodes directly from a raw pointer (`UnsafeRawBufferPointer`) + string table
/// inside a single `autoreleasepool`, eliminating Objective-C `JSONSerialization` and intermediate Swift ASTs.
public enum VectorDisplayListRasterizer {
    public struct RasterResult: Sendable {
        public let width: Int
        public let height: Int
        public let bytesPerRow: Int
        public let bgraPixels: Data
    }

    private struct ClipEntry {
        let path: CGPath
        let evenOdd: Bool
        let within: Int32
        let matrix: CGAffineTransform?
    }

    /// Streams binary opcodes straight into premultiplied BGRA8 pixels ready for Metal upload or PNG export.
    public static func rasterizeBinary(
        meta: MapSheetMeta,
        opsBuffer: UnsafeRawBufferPointer,
        strings: [String],
        maxDimensionPx: Int = 2304,
        skipBaseMapFills: Bool = false
    ) -> RasterResult? {
        let srcW = max(1.0, meta.width)
        let srcH = max(1.0, meta.height)
        let scale = min(1.0, Double(maxDimensionPx) / max(srcW, srcH))
        let outW = max(1, Int((srcW * scale).rounded()))
        let outH = max(1, Int((srcH * scale).rounded()))
        let bytesPerRow = outW * 4
        var pixels = Data(count: bytesPerRow * outH)

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

        let ok = pixels.withUnsafeMutableBytes { buf -> Bool in
            guard let base = buf.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: outW,
                      height: outH,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: colorSpace,
                      bitmapInfo: bitmapInfo
                  ) else {
                return false
            }

            ctx.setAllowsAntialiasing(true)
            ctx.setShouldAntialias(true)
            ctx.setAllowsFontSmoothing(true)
            ctx.setShouldSmoothFonts(true)
            ctx.interpolationQuality = .high

            // Flip Y to match SVG / Canvas2D top-left origin
            ctx.translateBy(x: 0, y: CGFloat(outH))
            ctx.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))

            if !skipBaseMapFills {
                let p = meta.paperRGB
                ctx.setFillColor(red: CGFloat(p.x), green: CGFloat(p.y), blue: CGFloat(p.z), alpha: 1.0)
                ctx.fill(CGRect(x: 0, y: 0, width: srcW, height: srcH))
            }

            var clips: [Int32: ClipEntry] = [:]
            clips.reserveCapacity(meta.clipCount)
            var fontCache: [String: CTFont] = [:]
            let fontLock = NSLock()

            var pos = 0
            let len = opsBuffer.count

            @inline(__always) func readU8() -> UInt8 {
                guard pos < len else { return 0 }
                let v = opsBuffer.load(fromByteOffset: pos, as: UInt8.self)
                pos += 1
                return v
            }
            @inline(__always) func readU32() -> UInt32 {
                guard pos + 4 <= len else { pos = len; return 0 }
                let v = opsBuffer.loadUnaligned(fromByteOffset: pos, as: UInt32.self)
                pos += 4
                return UInt32(littleEndian: v)
            }
            @inline(__always) func readI32() -> Int32 {
                Int32(bitPattern: readU32())
            }
            @inline(__always) func readF32() -> Float {
                Float(bitPattern: readU32())
            }
            @inline(__always) func readMatrix() -> CGAffineTransform {
                let a = CGFloat(readF32())
                let b = CGFloat(readF32())
                let c = CGFloat(readF32())
                let d = CGFloat(readF32())
                let tx = CGFloat(readF32())
                let ty = CGFloat(readF32())
                return CGAffineTransform(a: a, b: b, c: c, d: d, tx: tx, ty: ty)
            }

            var segmentOpen = false
            var segIndex = -1
            var hasSkippedFirstMap = false
            var skipCurrentSeg = false
            var strokesOnlyCurrentSeg = false

            while pos < len {
                let op = readU8()
                switch op {
                case 1: // DEFINE_CLIP
                    let id = Int32(bitPattern: readU32())
                    let dIdx = Int(readU32())
                    let evenOdd = readU8() != 0
                    let within = readI32()
                    let hasMat = readU8() != 0
                    let mat = hasMat ? readMatrix() : nil
                    if dIdx >= 0 && dIdx < strings.count {
                        clips[id] = ClipEntry(
                            path: parseSVGPath(strings[dIdx]),
                            evenOdd: evenOdd,
                            within: within,
                            matrix: mat
                        )
                    }

                case 2: // BEGIN_SEGMENT
                    if segmentOpen { ctx.restoreGState() }
                    segIndex += 1
                    let isMap = readU8() != 0
                    let isFurniture = readU8() != 0

                    skipCurrentSeg = false
                    strokesOnlyCurrentSeg = false
                    if skipBaseMapFills && segIndex == 0 && !isMap {
                        skipCurrentSeg = true
                    } else if skipBaseMapFills && !hasSkippedFirstMap && isMap && !isFurniture {
                        hasSkippedFirstMap = true
                        strokesOnlyCurrentSeg = true
                    }

                    ctx.saveGState()
                    segmentOpen = true
                    if isMap {
                        ctx.translateBy(x: CGFloat(meta.M), y: CGFloat(meta.M))
                        ctx.clip(to: CGRect(x: 0, y: 0, width: meta.MW, height: meta.MH))
                    }

                case 3: // DRAW_PATH
                    let dIdx = Int(readU32())
                    let opacity = CGFloat(readF32())
                    let flags = readU8()
                    let fillRGBA = readU32()
                    let strokeRGBA = readU32()
                    let strokeW = CGFloat(readF32())
                    let capCode = readU8()
                    let joinCode = readU8()
                    let clipId = readI32()
                    let dashCount = Int(readU8())
                    var dash: [CGFloat] = []
                    if dashCount > 0 {
                        dash.reserveCapacity(dashCount)
                        for _ in 0..<dashCount { dash.append(CGFloat(readF32())) }
                    }
                    let mat: CGAffineTransform? = ((flags & 8) != 0) ? readMatrix() : nil

                    guard !skipCurrentSeg, dIdx >= 0, dIdx < strings.count else { continue }
                    let hasFill = (flags & 1) != 0
                    let evenOdd = (flags & 2) != 0
                    let hasStroke = (flags & 4) != 0
                    if strokesOnlyCurrentSeg && !hasStroke { continue }

                    ctx.saveGState()
                    if opacity < 0.999 { ctx.setAlpha(opacity) }
                    if clipId >= 0 { applyClipChain(clipId, clips: clips, in: ctx) }
                    if let mat { ctx.concatenate(mat) }

                    let cgPath = parseSVGPath(strings[dIdx])
                    if !strokesOnlyCurrentSeg && hasFill {
                        let (r, g, b, a) = unpackRGBA(fillRGBA)
                        if a > 0.001 {
                            ctx.setFillColor(red: r, green: g, blue: b, alpha: a)
                            ctx.addPath(cgPath)
                            ctx.fillPath(using: evenOdd ? .evenOdd : .winding)
                        }
                    }
                    if hasStroke && strokeW > 0.001 {
                        let (r, g, b, a) = unpackRGBA(strokeRGBA)
                        if a > 0.001 {
                            ctx.setStrokeColor(red: r, green: g, blue: b, alpha: a)
                            ctx.setLineWidth(strokeW)
                            ctx.setLineCap(capCode == 1 ? .round : (capCode == 2 ? .square : .butt))
                            ctx.setLineJoin(joinCode == 1 ? .round : (joinCode == 2 ? .bevel : .miter))
                            ctx.setLineDash(phase: 0, lengths: dash)
                            ctx.addPath(cgPath)
                            ctx.strokePath()
                        }
                    }
                    ctx.restoreGState()

                case 4: // DRAW_TEXT
                    let textIdx = Int(readU32())
                    let fontIdx = Int(readU32())
                    let x = Double(readF32())
                    let y = Double(readF32())
                    let opacity = CGFloat(readF32())
                    let alignCode = readU8()
                    let baseCode = readU8()
                    let flags = readU8()
                    let fillRGBA = readU32()
                    let strokeRGBA = readU32()
                    let strokeW = CGFloat(readF32())
                    let mat: CGAffineTransform? = ((flags & 4) != 0) ? readMatrix() : nil

                    guard !skipCurrentSeg, !strokesOnlyCurrentSeg,
                          textIdx >= 0, textIdx < strings.count,
                          fontIdx >= 0, fontIdx < strings.count else { continue }
                    let text = strings[textIdx]
                    guard !text.isEmpty else { continue }

                    ctx.saveGState()
                    if opacity < 0.999 { ctx.setAlpha(opacity) }
                    if let mat { ctx.concatenate(mat) }

                    drawTextItem(
                        text: text,
                        x: x,
                        y: y,
                        fontSpec: strings[fontIdx],
                        alignCode: alignCode,
                        baseCode: baseCode,
                        hasFill: (flags & 1) != 0,
                        fillRGBA: fillRGBA,
                        hasStroke: (flags & 2) != 0,
                        strokeRGBA: strokeRGBA,
                        strokeWidth: strokeW,
                        fontCache: &fontCache,
                        fontLock: fontLock,
                        in: ctx
                    )
                    ctx.restoreGState()

                default:
                    pos = len
                }
            }

            if segmentOpen { ctx.restoreGState() }
            return true
        }

        guard ok else { return nil }
        return RasterResult(width: outW, height: outH, bytesPerRow: bytesPerRow, bgraPixels: pixels)
    }

    // Persistent cross-frame caches to eliminate per-frame CTFont & SVG path parsing churn during 120Hz pan/zoom.
    nonisolated(unsafe) private static var sharedFontCache: [String: CTFont] = [:]
    private static let sharedFontLock = NSLock()
    nonisolated(unsafe) private static let sharedPathCache: NSCache<NSString, CGPath> = {
        let c = NSCache<NSString, CGPath>()
        c.countLimit = 4096
        return c
    }()

    /// Streams viewport-space Canvas2D binary opcodes (opcodes 3..10) into a transparent premultiplied BGRA8 buffer
    /// at exact native pixel dimensions for dynamic LOD vector detail, dynamic labels, and dynamic chrome.
    public static func rasterizeViewportBinary(
        widthPx: Int,
        heightPx: Int,
        opsBuffer: UnsafeRawBufferPointer,
        strings: [String]
    ) -> RasterResult? {
        let outW = max(1, widthPx)
        let outH = max(1, heightPx)
        let bytesPerRow = outW * 4
        var pixels = Data(count: bytesPerRow * outH)

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

        let ok = pixels.withUnsafeMutableBytes { buf -> Bool in
            guard let base = buf.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: outW,
                      height: outH,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: colorSpace,
                      bitmapInfo: bitmapInfo
                  ) else {
                return false
            }

            ctx.setAllowsAntialiasing(true)
            ctx.setShouldAntialias(true)
            ctx.setAllowsFontSmoothing(true)
            ctx.setShouldSmoothFonts(true)
            ctx.interpolationQuality = .high

            // Flip Y to match Canvas2D top-left pixel origin
            ctx.translateBy(x: 0, y: CGFloat(outH))
            ctx.scaleBy(x: 1, y: -1)
            let baseCTM = ctx.ctm

            var saveDepth = 0

            var pos = 0
            let len = opsBuffer.count

            @inline(__always) func readU8() -> UInt8 {
                guard pos < len else { return 0 }
                let v = opsBuffer.load(fromByteOffset: pos, as: UInt8.self)
                pos += 1
                return v
            }
            @inline(__always) func readU32() -> UInt32 {
                guard pos + 4 <= len else { pos = len; return 0 }
                let v = opsBuffer.loadUnaligned(fromByteOffset: pos, as: UInt32.self)
                pos += 4
                return UInt32(littleEndian: v)
            }
            @inline(__always) func readI32() -> Int32 {
                Int32(bitPattern: readU32())
            }
            @inline(__always) func readF32() -> Float {
                Float(bitPattern: readU32())
            }
            @inline(__always) func readMatrix() -> CGAffineTransform {
                let a = CGFloat(readF32())
                let b = CGFloat(readF32())
                let c = CGFloat(readF32())
                let d = CGFloat(readF32())
                let tx = CGFloat(readF32())
                let ty = CGFloat(readF32())
                return CGAffineTransform(a: a, b: b, c: c, d: d, tx: tx, ty: ty)
            }

            while pos < len {
                let op = readU8()
                switch op {
                case 3: // DRAW_PATH
                    let dIdx = Int(readU32())
                    let opacity = CGFloat(readF32())
                    let flags = readU8()
                    let fillRGBA = readU32()
                    let strokeRGBA = readU32()
                    let strokeW = CGFloat(readF32())
                    let capCode = readU8()
                    let joinCode = readU8()
                    _ = readI32() // clipId unused in viewport stream
                    let dashCount = Int(readU8())
                    var dash: [CGFloat] = []
                    if dashCount > 0 {
                        dash.reserveCapacity(dashCount)
                        for _ in 0..<dashCount { dash.append(CGFloat(readF32())) }
                    }
                    let mat: CGAffineTransform? = ((flags & 8) != 0) ? readMatrix() : nil

                    guard dIdx >= 0, dIdx < strings.count else { continue }
                    let hasFill = (flags & 1) != 0
                    let evenOdd = (flags & 2) != 0
                    let hasStroke = (flags & 4) != 0

                    ctx.saveGState()
                    if opacity < 0.999 { ctx.setAlpha(opacity) }
                    if let mat { ctx.concatenate(mat) }

                    let cgPath = parseSVGPath(strings[dIdx])
                    if hasFill {
                        let (r, g, b, a) = unpackRGBA(fillRGBA)
                        if a > 0.001 {
                            ctx.setFillColor(red: r, green: g, blue: b, alpha: a)
                            ctx.addPath(cgPath)
                            ctx.fillPath(using: evenOdd ? .evenOdd : .winding)
                        }
                    }
                    if hasStroke && strokeW > 0.001 {
                        let (r, g, b, a) = unpackRGBA(strokeRGBA)
                        if a > 0.001 {
                            ctx.setStrokeColor(red: r, green: g, blue: b, alpha: a)
                            ctx.setLineWidth(strokeW)
                            ctx.setLineCap(capCode == 1 ? .round : (capCode == 2 ? .square : .butt))
                            ctx.setLineJoin(joinCode == 1 ? .round : (joinCode == 2 ? .bevel : .miter))
                            ctx.setLineDash(phase: 0, lengths: dash)
                            ctx.addPath(cgPath)
                            ctx.strokePath()
                        }
                    }
                    ctx.restoreGState()

                case 4: // DRAW_TEXT
                    let textIdx = Int(readU32())
                    let fontIdx = Int(readU32())
                    let x = Double(readF32())
                    let y = Double(readF32())
                    let opacity = CGFloat(readF32())
                    let alignCode = readU8()
                    let baseCode = readU8()
                    let flags = readU8()
                    let fillRGBA = readU32()
                    let strokeRGBA = readU32()
                    let strokeW = CGFloat(readF32())
                    let mat: CGAffineTransform? = ((flags & 4) != 0) ? readMatrix() : nil

                    guard textIdx >= 0, textIdx < strings.count,
                          fontIdx >= 0, fontIdx < strings.count else { continue }
                    let text = strings[textIdx]
                    guard !text.isEmpty else { continue }

                    ctx.saveGState()
                    if opacity < 0.999 { ctx.setAlpha(opacity) }
                    if let mat { ctx.concatenate(mat) }

                    drawTextItem(
                        text: text,
                        x: x,
                        y: y,
                        fontSpec: strings[fontIdx],
                        alignCode: alignCode,
                        baseCode: baseCode,
                        hasFill: (flags & 1) != 0,
                        fillRGBA: fillRGBA,
                        hasStroke: (flags & 2) != 0,
                        strokeRGBA: strokeRGBA,
                        strokeWidth: strokeW,
                        fontCache: &sharedFontCache,
                        fontLock: sharedFontLock,
                        in: ctx
                    )
                    ctx.restoreGState()

                case 5: // SAVE
                    ctx.saveGState()
                    saveDepth += 1

                case 6: // RESTORE
                    if saveDepth > 0 {
                        ctx.restoreGState()
                        saveDepth -= 1
                    }

                case 7: // SET_TRANSFORM
                    let m = readMatrix()
                    let cur = ctx.ctm
                    let det = cur.a * cur.d - cur.b * cur.c
                    if abs(det) > 1e-9 {
                        let delta = m.concatenating(baseCTM).concatenating(cur.inverted())
                        ctx.concatenate(delta)
                    }

                case 8: // CLIP_PATH
                    let dIdx = Int(readU32())
                    let evenOdd = readU8() != 0
                    if dIdx >= 0 && dIdx < strings.count {
                        ctx.addPath(parseSVGPath(strings[dIdx]))
                        ctx.clip(using: evenOdd ? .evenOdd : .winding)
                    }

                case 9: // CLIP_RECT
                    let rx = CGFloat(readF32())
                    let ry = CGFloat(readF32())
                    let rw = CGFloat(readF32())
                    let rh = CGFloat(readF32())
                    ctx.clip(to: CGRect(x: rx, y: ry, width: rw, height: rh))

                case 10: // CONCAT_TRANSFORM
                    let m = readMatrix()
                    ctx.concatenate(m)

                default:
                    pos = len
                }
            }

            while saveDepth > 0 {
                ctx.restoreGState()
                saveDepth -= 1
            }
            return true
        }

        guard ok else { return nil }
        return RasterResult(width: outW, height: outH, bytesPerRow: bytesPerRow, bgraPixels: pixels)
    }

    public static func makeTexture(device: MTLDevice, from raster: RasterResult) -> MTLTexture? {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: raster.width,
            height: raster.height,
            mipmapped: false
        )
        desc.usage = [.shaderRead]
        desc.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        raster.bgraPixels.withUnsafeBytes { buf in
            guard let base = buf.baseAddress else { return }
            tex.replace(
                region: MTLRegionMake2D(0, 0, raster.width, raster.height),
                mipmapLevel: 0,
                withBytes: base,
                bytesPerRow: raster.bytesPerRow
            )
        }
        return tex
    }

    public static func makeCGImage(from raster: RasterResult) -> CGImage? {
        guard let provider = CGDataProvider(data: raster.bgraPixels as CFData) else { return nil }
        let bitmapInfo = CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)
        return CGImage(
            width: raster.width,
            height: raster.height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: raster.bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    // MARK: - Helpers

    @inline(__always)
    private static func unpackRGBA(_ packed: UInt32) -> (CGFloat, CGFloat, CGFloat, CGFloat) {
        let r = CGFloat((packed >> 24) & 0xff) / 255.0
        let g = CGFloat((packed >> 16) & 0xff) / 255.0
        let b = CGFloat((packed >> 8) & 0xff) / 255.0
        let a = CGFloat(packed & 0xff) / 255.0
        return (r, g, b, a)
    }

    private static func applyClipChain(_ id: Int32, clips: [Int32: ClipEntry], in ctx: CGContext) {
        guard let entry = clips[id] else { return }
        if entry.within >= 0 {
            applyClipChain(entry.within, clips: clips, in: ctx)
        }
        if var m = entry.matrix, let transformed = entry.path.copy(using: &m) {
            ctx.addPath(transformed)
        } else {
            ctx.addPath(entry.path)
        }
        ctx.clip(using: entry.evenOdd ? .evenOdd : .winding)
    }

    private static func drawTextItem(
        text: String,
        x: Double,
        y: Double,
        fontSpec: String,
        alignCode: UInt8,
        baseCode: UInt8,
        hasFill: Bool,
        fillRGBA: UInt32,
        hasStroke: Bool,
        strokeRGBA: UInt32,
        strokeWidth: CGFloat,
        fontCache: inout [String: CTFont],
        fontLock: NSLock,
        in ctx: CGContext
    ) {
        let ctFont = CartographerKernel.resolveCTFont(spec: fontSpec, cache: &fontCache, lock: fontLock)
        // Build ONE CTLine per text draw using context foreground color (3x fewer CoreText allocations!)
        let attrs: [CFString: Any] = [
            kCTFontAttributeName: ctFont,
            kCTForegroundColorFromContextAttributeName: kCFBooleanTrue as Any,
        ]
        let attrStr = CFAttributedStringCreate(nil, text as CFString, attrs as CFDictionary)!
        let line = CTLineCreateWithAttributedString(attrStr)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))

        var drawX = CGFloat(x)
        if alignCode == 1 { drawX -= width * 0.5 }
        else if alignCode == 2 { drawX -= width }

        var drawY = CGFloat(y)
        switch baseCode {
        case 1: drawY += (ascent - descent) * 0.5
        case 2: drawY += ascent
        case 3: drawY -= descent
        default: break
        }

        ctx.saveGState()
        ctx.translateBy(x: drawX, y: drawY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.textMatrix = .identity

        if hasStroke && strokeWidth > 0.05 {
            let (r, g, b, a) = unpackRGBA(strokeRGBA)
            if a > 0.01 {
                ctx.setTextDrawingMode(.stroke)
                ctx.setLineWidth(strokeWidth)
                ctx.setLineJoin(.round)
                ctx.setStrokeColor(red: r, green: g, blue: b, alpha: a)
                ctx.textPosition = .zero
                CTLineDraw(line, ctx)
            }
        }

        if hasFill {
            let (r, g, b, a) = unpackRGBA(fillRGBA)
            if a > 0.01 {
                ctx.setTextDrawingMode(.fill)
                ctx.setFillColor(red: r, green: g, blue: b, alpha: a)
                ctx.textPosition = .zero
                CTLineDraw(line, ctx)
            }
        }
        ctx.restoreGState()
    }

    // MARK: - Fast SVG Path Parser

    private static func parseSVGPath(_ d: String) -> CGPath {
        if d.utf8.count <= 2048 {
            let key = d as NSString
            if let cached = sharedPathCache.object(forKey: key) {
                return cached
            }
            let built = parseSVGPathUncached(d)
            sharedPathCache.setObject(built, forKey: key)
            return built
        }
        return parseSVGPathUncached(d)
    }

    private static func parseSVGPathUncached(_ d: String) -> CGPath {
        let path = CGMutablePath()
        let bytes = Array(d.utf8)
        let n = bytes.count
        var i = 0
        var cmd: UInt8 = 0
        var cx: CGFloat = 0
        var cy: CGFloat = 0
        var sx: CGFloat = 0
        var sy: CGFloat = 0
        var lastCtrlX: CGFloat = 0
        var lastCtrlY: CGFloat = 0
        var prevCmd: UInt8 = 0

        func skipSep() {
            while i < n {
                let b = bytes[i]
                if b == 32 || b == 9 || b == 10 || b == 13 || b == 44 { i += 1 } else { break }
            }
        }
        func isCmdByte(_ b: UInt8) -> Bool { (b >= 65 && b <= 90) || (b >= 97 && b <= 122) }
        func hasNumber() -> Bool {
            skipSep()
            guard i < n else { return false }
            let b = bytes[i]
            return (b >= 48 && b <= 57) || b == 45 || b == 43 || b == 46
        }
        func readNumber() -> CGFloat {
            skipSep()
            guard i < n else { return 0 }
            let start = i
            if bytes[i] == 45 || bytes[i] == 43 { i += 1 }
            while i < n && bytes[i] >= 48 && bytes[i] <= 57 { i += 1 }
            if i < n && bytes[i] == 46 {
                i += 1
                while i < n && bytes[i] >= 48 && bytes[i] <= 57 { i += 1 }
            }
            if i < n && (bytes[i] == 101 || bytes[i] == 69) {
                i += 1
                if i < n && (bytes[i] == 45 || bytes[i] == 43) { i += 1 }
                while i < n && bytes[i] >= 48 && bytes[i] <= 57 { i += 1 }
            }
            guard i > start else { return 0 }
            let s = String(decoding: bytes[start..<i], as: UTF8.self)
            return CGFloat(Double(s) ?? 0)
        }
        func readFlag() -> Int {
            skipSep()
            guard i < n else { return 0 }
            let b = bytes[i]
            if b == 48 || b == 49 { i += 1; return Int(b - 48) }
            return Int(readNumber())
        }

        while i < n {
            skipSep()
            guard i < n else { break }
            if isCmdByte(bytes[i]) { cmd = bytes[i]; i += 1 } else if cmd == 0 { break }

            switch cmd {
            case 77, 109:
                let rel = (cmd == 109)
                let x = readNumber() + (rel ? cx : 0)
                let y = readNumber() + (rel ? cy : 0)
                path.move(to: CGPoint(x: x, y: y))
                cx = x; cy = y; sx = x; sy = y
                prevCmd = cmd
                cmd = rel ? 108 : 76
            case 76, 108:
                let rel = (cmd == 108)
                let x = readNumber() + (rel ? cx : 0)
                let y = readNumber() + (rel ? cy : 0)
                path.addLine(to: CGPoint(x: x, y: y))
                cx = x; cy = y; prevCmd = cmd
            case 72, 104:
                let rel = (cmd == 104)
                let x = readNumber() + (rel ? cx : 0)
                path.addLine(to: CGPoint(x: x, y: cy))
                cx = x; prevCmd = cmd
            case 86, 118:
                let rel = (cmd == 118)
                let y = readNumber() + (rel ? cy : 0)
                path.addLine(to: CGPoint(x: cx, y: y))
                cy = y; prevCmd = cmd
            case 81, 113:
                let rel = (cmd == 113)
                let x1 = readNumber() + (rel ? cx : 0)
                let y1 = readNumber() + (rel ? cy : 0)
                let x = readNumber() + (rel ? cx : 0)
                let y = readNumber() + (rel ? cy : 0)
                path.addQuadCurve(to: CGPoint(x: x, y: y), control: CGPoint(x: x1, y: y1))
                lastCtrlX = x1; lastCtrlY = y1; cx = x; cy = y; prevCmd = cmd
            case 84, 116:
                let rel = (cmd == 116)
                let x1 = (prevCmd == 81 || prevCmd == 113 || prevCmd == 84 || prevCmd == 116) ? (2 * cx - lastCtrlX) : cx
                let y1 = (prevCmd == 81 || prevCmd == 113 || prevCmd == 84 || prevCmd == 116) ? (2 * cy - lastCtrlY) : cy
                let x = readNumber() + (rel ? cx : 0)
                let y = readNumber() + (rel ? cy : 0)
                path.addQuadCurve(to: CGPoint(x: x, y: y), control: CGPoint(x: x1, y: y1))
                lastCtrlX = x1; lastCtrlY = y1; cx = x; cy = y; prevCmd = cmd
            case 67, 99:
                let rel = (cmd == 99)
                let x1 = readNumber() + (rel ? cx : 0)
                let y1 = readNumber() + (rel ? cy : 0)
                let x2 = readNumber() + (rel ? cx : 0)
                let y2 = readNumber() + (rel ? cy : 0)
                let x = readNumber() + (rel ? cx : 0)
                let y = readNumber() + (rel ? cy : 0)
                path.addCurve(to: CGPoint(x: x, y: y), control1: CGPoint(x: x1, y: y1), control2: CGPoint(x: x2, y: y2))
                lastCtrlX = x2; lastCtrlY = y2; cx = x; cy = y; prevCmd = cmd
            case 65, 97:
                let rel = (cmd == 97)
                let rx = abs(readNumber())
                let ry = abs(readNumber())
                let xAxisRot = readNumber()
                let largeArc = readFlag() != 0
                let sweep = readFlag() != 0
                let x = readNumber() + (rel ? cx : 0)
                let y = readNumber() + (rel ? cy : 0)
                appendSVGArc(to: path, x0: cx, y0: cy, rx: rx, ry: ry, phiDeg: xAxisRot, largeArc: largeArc, sweep: sweep, x: x, y: y)
                cx = x; cy = y; prevCmd = cmd
            case 90, 122:
                path.closeSubpath()
                cx = sx; cy = sy; prevCmd = cmd; cmd = 0
            default:
                if !hasNumber() { break }
                _ = readNumber()
            }
        }
        return path
    }

    private static func appendSVGArc(
        to path: CGMutablePath,
        x0: CGFloat, y0: CGFloat,
        rx rxIn: CGFloat, ry ryIn: CGFloat,
        phiDeg: CGFloat,
        largeArc: Bool,
        sweep: Bool,
        x: CGFloat, y: CGFloat
    ) {
        if rxIn < 1e-4 || ryIn < 1e-4 || (abs(x - x0) < 1e-5 && abs(y - y0) < 1e-5) {
            path.addLine(to: CGPoint(x: x, y: y))
            return
        }
        let phi = phiDeg * .pi / 180.0
        let cosP = cos(phi), sinP = sin(phi)
        let dx2 = (x0 - x) * 0.5, dy2 = (y0 - y) * 0.5
        let x1p = cosP * dx2 + sinP * dy2
        let y1p = -sinP * dx2 + cosP * dy2

        var rx = rxIn, ry = ryIn
        let lambda = (x1p * x1p) / (rx * rx) + (y1p * y1p) / (ry * ry)
        if lambda > 1.0 { let s = sqrt(lambda); rx *= s; ry *= s }
        let nRx2 = rx * rx, nRy2 = ry * ry
        let num = max(0, nRx2 * nRy2 - nRx2 * y1p * y1p - nRy2 * x1p * x1p)
        let den = max(1e-9, nRx2 * y1p * y1p + nRy2 * x1p * x1p)
        let coef = sqrt(num / den) * (largeArc == sweep ? -1.0 : 1.0)
        let cxp = coef * (rx * y1p / ry), cyp = coef * (-ry * x1p / rx)
        let centerX = cosP * cxp - sinP * cyp + (x0 + x) * 0.5
        let centerY = sinP * cxp + cosP * cyp + (y0 + y) * 0.5

        func angle(_ ux: CGFloat, _ uy: CGFloat, _ vx: CGFloat, _ vy: CGFloat) -> CGFloat {
            let dot = ux * vx + uy * vy
            let len = max(1e-9, hypot(ux, uy) * hypot(vx, vy))
            let a = acos(max(-1, min(1, dot / len)))
            return (ux * vy - uy * vx) < 0 ? -a : a
        }

        let theta1 = angle(1, 0, (x1p - cxp) / rx, (y1p - cyp) / ry)
        var dTheta = angle((x1p - cxp) / rx, (y1p - cyp) / ry, (-x1p - cxp) / rx, (-y1p - cyp) / ry)
        if !sweep && dTheta > 0 { dTheta -= 2 * .pi }
        if sweep && dTheta < 0 { dTheta += 2 * .pi }

        let segs = max(1, Int(ceil(abs(dTheta) / (.pi / 2.0))))
        let delta = dTheta / CGFloat(segs)
        let alpha = (4.0 / 3.0) * tan(delta * 0.25)

        var t1 = theta1
        for _ in 0..<segs {
            let t2 = t1 + delta
            let c1 = cos(t1), s1 = sin(t1), c2 = cos(t2), s2 = sin(t2)
            func mapPt(_ px: CGFloat, _ py: CGFloat) -> CGPoint {
                let ex = px * rx, ey = py * ry
                return CGPoint(x: cosP * ex - sinP * ey + centerX, y: sinP * ex + cosP * ey + centerY)
            }
            path.addCurve(to: mapPt(c2, s2), control1: mapPt(c1 - alpha * s1, s1 + alpha * c1), control2: mapPt(c2 + alpha * s2, s2 - alpha * c2))
            t1 = t2
        }
    }
}
