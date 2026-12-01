import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Visual baseline comparator (docs/VISUAL_BASELINES.md, "Comparison").
//
//   visual_compare --self-test
//   visual_compare compare <actual.png> <baseline.png> [--mask x,y,w,h]... [--out <dir>]
//
// Exit 0 pass, 1 fail, 2 usage. A pixel differs when its largest channel difference exceeds 24
// of 255. Pass only if differing pixels are under 0.2% of the image and no group of them is
// larger than 64 pixels. Differing pixels within 4 pixels of each other (Chebyshev distance)
// belong to one group, so a missing label made of separate glyph strokes still counts as one
// group. Masked pixels are ignored in both images.

struct Raster {
    let width: Int
    let height: Int
    var pixels: [UInt8]  // RGBA, premultiplied last, row 0 at the top
}

struct Mask { let x: Int, y: Int, w: Int, h: Int }

struct Verdict {
    var pass: Bool
    var reason: String
    var fraction = 0.0
    var largestGroup = 0
    var box = ""
    var diff: Raster?
}

nonisolated(unsafe) var channelThreshold = 24
let maxFraction = 0.002
let maxGroup = 64
let gap = 4

func load(_ url: URL) -> Raster? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
        let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else { return nil }
    return raster(image)
}

func raster(_ image: CGImage) -> Raster? {
    let w = image.width
    let h = image.height
    var pixels = [UInt8](repeating: 0, count: w * h * 4)
    let ok = pixels.withUnsafeMutableBytes { bytes -> Bool in
        guard
            let context = CGContext(
                data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8,
                bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                    | CGBitmapInfo.byteOrder32Big.rawValue)
        else { return false }
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return true
    }
    return ok ? Raster(width: w, height: h, pixels: pixels) : nil
}

func writePNG(_ r: Raster, to url: URL) {
    var pixels = r.pixels
    pixels.withUnsafeMutableBytes { bytes in
        guard
            let context = CGContext(
                data: bytes.baseAddress, width: r.width, height: r.height, bitsPerComponent: 8,
                bytesPerRow: r.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                    | CGBitmapInfo.byteOrder32Big.rawValue),
            let image = context.makeImage(),
            let dest = CGImageDestinationCreateWithURL(
                url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { return }
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
    }
}

func isBlank(_ r: Raster) -> Bool {
    guard r.pixels.count >= 4 else { return true }
    let first = Array(r.pixels[0..<4])
    var i = 4
    while i < r.pixels.count {
        if r.pixels[i] != first[0] || r.pixels[i + 1] != first[1] || r.pixels[i + 2] != first[2]
            || r.pixels[i + 3] != first[3]
        {
            return false
        }
        i += 4
    }
    return true
}

func compare(actual: Raster, baseline: Raster, masks: [Mask] = []) -> Verdict {
    guard actual.width == baseline.width, actual.height == baseline.height else {
        return Verdict(
            pass: false,
            reason:
                "size-mismatch actual=\(actual.width)x\(actual.height) baseline=\(baseline.width)x\(baseline.height)"
        )
    }
    if isBlank(actual) && !isBlank(baseline) {
        return Verdict(pass: false, reason: "blank-image", fraction: 1)
    }
    let w = actual.width
    let h = actual.height
    var masked = [Bool](repeating: false, count: w * h)
    for m in masks {
        for y in max(0, m.y)..<max(0, min(h, m.y + m.h)) {
            for x in max(0, m.x)..<max(0, min(w, m.x + m.w)) { masked[y * w + x] = true }
        }
    }
    var differs = [Bool](repeating: false, count: w * h)
    var count = 0
    for i in 0..<(w * h) where !masked[i] {
        let o = i * 4
        var largest = 0
        for c in 0..<4 {
            largest = max(largest, abs(Int(actual.pixels[o + c]) - Int(baseline.pixels[o + c])))
        }
        if largest > channelThreshold {
            differs[i] = true
            count += 1
        }
    }
    let fraction = Double(count) / Double(w * h)
    // Group differing pixels, merging any two within `gap` pixels.
    var seen = [Bool](repeating: false, count: w * h)
    var largest = 0
    var box = (minX: 0, minY: 0, maxX: 0, maxY: 0)
    if count > 0 {
        for start in 0..<(w * h) where differs[start] && !seen[start] {
            var stack = [start]
            seen[start] = true
            var size = 0
            var b = (minX: w, minY: h, maxX: 0, maxY: 0)
            while let p = stack.popLast() {
                size += 1
                let px = p % w
                let py = p / w
                b = (min(b.minX, px), min(b.minY, py), max(b.maxX, px), max(b.maxY, py))
                for ny in max(0, py - gap)...min(h - 1, py + gap) {
                    for nx in max(0, px - gap)...min(w - 1, px + gap) {
                        let q = ny * w + nx
                        if differs[q] && !seen[q] {
                            seen[q] = true
                            stack.append(q)
                        }
                    }
                }
            }
            if size > largest {
                largest = size
                box = b
            }
        }
    }
    var diff = Raster(width: w, height: h, pixels: [UInt8](repeating: 0, count: w * h * 4))
    for i in 0..<(w * h) {
        let o = i * 4
        let v = UInt8(clamping: Int(baseline.pixels[o]) / 4 + 40)
        (diff.pixels[o], diff.pixels[o + 1], diff.pixels[o + 2], diff.pixels[o + 3]) =
            differs[i] ? (255, 0, 0, 255) : (v, v, v, 255)
    }
    let boxText =
        "x=\(box.minX) y=\(box.minY) w=\(box.maxX - box.minX + 1) h=\(box.maxY - box.minY + 1)"
    if channelThreshold == 0 && count > 0 {
        return Verdict(
            pass: false, reason: "not-identical", fraction: fraction, largestGroup: largest,
            box: boxText, diff: diff)
    }
    if fraction >= maxFraction {
        return Verdict(
            pass: false, reason: "too-many-pixels", fraction: fraction, largestGroup: largest,
            box: boxText, diff: diff)
    }
    if largest > maxGroup {
        return Verdict(
            pass: false, reason: "group-too-large", fraction: fraction, largestGroup: largest,
            box: boxText, diff: diff)
    }
    return Verdict(
        pass: true, reason: "match", fraction: fraction, largestGroup: largest, box: boxText)
}

// MARK: self-test

func synthetic(
    width: Int = 1000, height: Int = 700, labelText: String? = "Date Modified",
    buttonShift: Int = 0, blank: Bool = false
) -> Raster {
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    pixels.withUnsafeMutableBytes { bytes in
        let context = CGContext(
            data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                | CGBitmapInfo.byteOrder32Big.rawValue)!
        context.setFillColor(CGColor(red: 0.13, green: 0.13, blue: 0.14, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        if blank { return }
        // Striped rows and a header, like a list.
        for row in 0..<12 where row % 2 == 1 {
            context.setFillColor(CGColor(red: 0.17, green: 0.17, blue: 0.18, alpha: 1))
            context.fill(CGRect(x: 0, y: height - 120 - row * 44, width: width, height: 44))
        }
        // A control: a rounded button that can be shifted.
        context.setFillColor(CGColor(red: 0.2, green: 0.45, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 600 + buttonShift, y: 80, width: 160, height: 48))
        if let labelText {
            let font = CTFontCreateWithName("Helvetica" as CFString, 26, nil)
            let attributed = NSAttributedString(
                string: labelText,
                attributes: [
                    NSAttributedString.Key(kCTFontAttributeName as String): font,
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String):
                        CGColor(red: 0.9, green: 0.9, blue: 0.9, alpha: 1),
                ])
            let line = CTLineCreateWithAttributedString(attributed)
            context.textPosition = CGPoint(x: 100, y: height - 60)
            CTLineDraw(line, context)
        }
    }
    return Raster(width: width, height: height, pixels: pixels)
}

func selfTest() -> Bool {
    var ok = true
    func expect(_ name: String, _ verdict: Verdict, pass: Bool, reasonPrefix: String? = nil) {
        let good =
            verdict.pass == pass && (reasonPrefix.map { verdict.reason.hasPrefix($0) } ?? true)
        if !good { ok = false }
        print(
            "VISUALCOMPARE: \(good ? "PASS" : "FAIL") control \(name): verdict=\(verdict.pass ? "pass" : "fail") reason=\(verdict.reason) fraction=\(String(format: "%.5f", verdict.fraction)) largestGroup=\(verdict.largestGroup)"
        )
    }
    let base = synthetic()
    expect("identical-passes", compare(actual: synthetic(), baseline: base), pass: true)
    // One-pixel antialiasing noise: isolated single pixels, well apart, large channel change.
    var noisy = base
    var state: UInt64 = 7
    for _ in 0..<60 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        let x = Int(state >> 33) % (noisy.width / 20) * 20
        let y = Int(state >> 13) % (noisy.height / 20) * 20
        let o = (y * noisy.width + x) * 4
        noisy.pixels[o] = noisy.pixels[o] &+ 80
    }
    expect("one-pixel-noise-passes", compare(actual: noisy, baseline: base), pass: true)
    expect(
        "3pt-shift-fails (6 px at 2x)",
        compare(actual: synthetic(buttonShift: 6), baseline: base), pass: false,
        reasonPrefix: "group-too-large")
    expect(
        "missing-label-fails",
        compare(actual: synthetic(labelText: nil), baseline: base), pass: false)
    expect(
        "blank-fails", compare(actual: synthetic(blank: true), baseline: base), pass: false,
        reasonPrefix: "blank-image")
    expect(
        "wrong-size-fails", compare(actual: synthetic(width: 1004), baseline: base), pass: false,
        reasonPrefix: "size-mismatch")
    // A mask must hide exactly its own rectangle: the shifted button passes only when masked.
    expect(
        "mask-hides-its-region",
        compare(
            actual: synthetic(buttonShift: 6), baseline: base,
            masks: [Mask(x: 580, y: 560, w: 200, h: 80)]), pass: true)
    expect(
        "mask-elsewhere-does-not-hide",
        compare(
            actual: synthetic(buttonShift: 6), baseline: base,
            masks: [Mask(x: 0, y: 0, w: 200, h: 80)]), pass: false)
    // The documented blind spot of a recorded mask: a defect INSIDE it is not caught, a defect
    // right next to it is. Mask is the 48 x 50 px box at the button; defects are 14 x 14 px
    // (196 px, larger than the 64 px group limit) so a pass cannot be explained by size.
    func block(_ r: Raster, x: Int, y: Int, size: Int) -> Raster {
        var out = r
        for yy in y..<(y + size) {
            for xx in x..<(x + size) {
                let o = (yy * out.width + xx) * 4
                out.pixels[o] = 255
                out.pixels[o + 1] = 0
                out.pixels[o + 2] = 0
            }
        }
        return out
    }
    let button = Mask(x: 700, y: 300, w: 48, h: 50)
    expect(
        "defect-inside-mask-NOT-caught (documented blind spot)",
        compare(actual: block(base, x: 710, y: 310, size: 14), baseline: base, masks: [button]),
        pass: true)
    expect(
        "defect-just-outside-mask-IS-caught",
        compare(
            actual: block(base, x: 700 + 48 + 1, y: 310, size: 14), baseline: base, masks: [button]),
        pass: false, reasonPrefix: "group-too-large")
    expect(
        "defect-just-above-mask-IS-caught",
        compare(
            actual: block(base, x: 710, y: 300 - 1 - 14, size: 14), baseline: base, masks: [button]),
        pass: false, reasonPrefix: "group-too-large")
    // Low contrast: a 718 x 48 px band 11 levels brighter than its surroundings, like the ghost
    // stripes. The default threshold (24) does not see it, which is why a surface that guards
    // against such a defect records a lower threshold; the lower threshold does.
    func bandRaster() -> Raster {
        var r = Raster(width: 1000, height: 700, pixels: base.pixels)
        for yy in 400..<448 where yy < r.height {
            for xx in 100..<min(818, r.width) {
                let o = (yy * r.width + xx) * 4
                r.pixels[o] = r.pixels[o] &+ 11
                r.pixels[o + 1] = r.pixels[o + 1] &+ 11
                r.pixels[o + 2] = r.pixels[o + 2] &+ 11
            }
        }
        return r
    }
    expect(
        "low-contrast-band-NOT-seen-at-default-threshold",
        compare(actual: bandRaster(), baseline: base), pass: true)
    channelThreshold = 6
    expect(
        "low-contrast-band-seen-at-threshold-6",
        compare(actual: bandRaster(), baseline: base), pass: false)
    expect(
        "identical-still-passes-at-threshold-6", compare(actual: synthetic(), baseline: base),
        pass: true)
    channelThreshold = 24
    print("RESULT: \(ok ? "PASS" : "FAIL") visual compare controls")
    return ok
}

// MARK: main

func main() -> Int32 {
    let args = Array(CommandLine.arguments.dropFirst())
    if args == ["--self-test"] { return selfTest() ? 0 : 1 }
    guard args.count >= 3, args[0] == "compare" else {
        FileHandle.standardError.write(
            Data(
                "usage: visual_compare --self-test | compare <actual> <baseline> [--mask x,y,w,h]... [--exact] [--out dir]\n"
                    .utf8))
        return 2
    }
    var masks: [Mask] = []
    var out: URL?
    var i = 3
    while i < args.count {
        if args[i] == "--threshold", i + 1 < args.count, let n = Int(args[i + 1]), n >= 0 {
            // A lower per-surface threshold, only where renders are proven byte-identical. The
            // ghost-stripe bands differ from the background by about 11 of 255 levels, below
            // the default 24.
            channelThreshold = n
            i += 2
        } else if args[i] == "--exact" {
            // Determinism check: any channel difference outside the masks is a difference.
            channelThreshold = 0
            i += 1
        } else if args[i] == "--mask", i + 1 < args.count {
            let n = args[i + 1].split(separator: ",").compactMap { Int($0) }
            guard n.count == 4 else { return 2 }
            masks.append(Mask(x: n[0], y: n[1], w: n[2], h: n[3]))
            i += 2
        } else if args[i] == "--out", i + 1 < args.count {
            out = URL(fileURLWithPath: args[i + 1])
            i += 2
        } else {
            return 2
        }
    }
    guard let actual = load(URL(fileURLWithPath: args[1])),
        let baseline = load(URL(fileURLWithPath: args[2]))
    else {
        print("VISUALCOMPARE: FAIL unreadable-image")
        return 1
    }
    let verdict = compare(actual: actual, baseline: baseline, masks: masks)
    if verdict.pass {
        print(
            "VISUALCOMPARE: PASS \(verdict.reason) fraction=\(String(format: "%.5f", verdict.fraction)) largestGroup=\(verdict.largestGroup)"
        )
        return 0
    }
    var paths = ""
    if let out {
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let name = URL(fileURLWithPath: args[2]).deletingPathExtension().lastPathComponent
        let actualCopy = out.appendingPathComponent(name + ".actual.png")
        try? FileManager.default.removeItem(at: actualCopy)
        try? FileManager.default.copyItem(at: URL(fileURLWithPath: args[1]), to: actualCopy)
        paths = " actual=\(actualCopy.path)"
        if let diff = verdict.diff {
            let diffURL = out.appendingPathComponent(name + ".diff.png")
            writePNG(diff, to: diffURL)
            paths += " diff=\(diffURL.path)"
        }
    }
    print(
        "VISUALCOMPARE: FAIL \(verdict.reason) fraction=\(String(format: "%.5f", verdict.fraction)) largestGroup=\(verdict.largestGroup) box[\(verdict.box)]\(paths)"
    )
    return 1
}

exit(main())
