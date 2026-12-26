// Test tool, not part of the app: what do Apple's frameworks read from a gain map JPEG?
//
//   reader control expected.json OUTDIR     Apple's Core Image writes a three-colour gain map JPEG
//   reader read    expected.json FILE...    ImageIO and Core Image read each file
//
// All values are linear sRGB with SDR white = 1.0, unless "codes" (8-bit sRGB) is said.

import CoreGraphics
import CoreImage
import Foundation
import ImageIO

// ---- pass limits (set before the first run) ------------------------------------------------

/// SDR picture: each channel within this many 8-bit sRGB codes of the SDR render.
let sdrCodes: Float = 3
/// "Apple reads our file as we meant it": within max(this, share of the value) of our own decoder.
let readAbs: Float = 0.05
let readRel: Float = 0.05
/// "The file reproduces the picture": within max(this, share of the value) of the HDR render.
let originalAbs: Float = 0.10
let originalRel: Float = 0.10

// ---- expected values -----------------------------------------------------------------------

struct Point: Decodable {
    let name: String
    let x: Int
    let y: Int
    let hdr: [Float]
    let sdr: [Float]
    let sdrDark: [Float]
}

struct TestFile: Decodable {
    let file: String
    let channels: Int
    let headroomStops: Float
    let darkSdr: Bool
    /// "p3": this file is Display P3; its points and our decoder's values are linear Display P3,
    /// so that colours outside sRGB are compared without negative numbers or clipping.
    let space: String?
    let points: [Point]?
    let ourDecoder: [[Float]]
}

struct Expected: Decodable {
    let width: Int
    let height: Int
    let points: [Point]
    let files: [TestFile]
}

let linear = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
let linearP3 = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!
let context = CIContext(options: [.workingColorSpace: linear])

// ---- pixels --------------------------------------------------------------------------------

/// Mean of a (2r+1) square around (x, y), counted from the top left. `space` nil: values as they are.
func sample(_ image: CIImage, x: Int, y: Int, radius r: Int, space: CGColorSpace?) -> [Float] {
    let n = 2 * r + 1
    let height = Int(image.extent.height)
    let bounds = CGRect(x: x - r, y: height - 1 - y - r, width: n, height: n)
    var buffer = [Float](repeating: 0, count: n * n * 4)
    buffer.withUnsafeMutableBytes { raw in
        context.render(image, toBitmap: raw.baseAddress!, rowBytes: n * 16, bounds: bounds, format: .RGBAf, colorSpace: space)
    }
    var sum: [Float] = [0, 0, 0]
    for i in 0..<(n * n) {
        for c in 0..<3 { sum[c] += buffer[i * 4 + c] / Float(n * n) }
    }
    return sum
}

func yesNo(_ b: Bool) -> String {
    b ? "yes" : "no"
}

func text(_ v: [Float]) -> String {
    String(format: "%7.3f %7.3f %7.3f", v[0], v[1], v[2])
}

/// 8-bit sRGB code of a linear value. `unclipped`: below 0 and above 1 keep counting (mirrored below 0).
func code(_ v: Float, unclipped: Bool) -> Float {
    let c = unclipped ? abs(v) : min(max(v, 0), 1)
    let encoded = 255 * (c <= 0.0031308 ? 12.92 * c : 1.055 * pow(c, 1 / 2.4) - 0.055)
    return unclipped && v < 0 ? -encoded : encoded
}

func near(_ got: [Float], _ want: [Float], _ absolute: Float, _ relative: Float) -> Bool {
    (0..<3).allSatisfy { abs(got[$0] - want[$0]) <= max(absolute, relative * abs(want[$0])) }
}

struct Score {
    var passed = 0
    var total = 0
    var worst: Float = 0
    var worstAt = ""
    mutating func add(_ ok: Bool, _ difference: Float, _ name: String) {
        total += 1
        if ok { passed += 1 }
        if difference >= worst {
            worst = difference
            worstAt = name
        }
    }
    var line: String {
        total == 0 ? "not measured" : "\(passed == total ? "PASS" : "FAIL") \(passed)/\(total), largest difference \(String(format: "%.3f", worst)) at \(worstAt)"
    }
}

func largest(_ a: [Float], _ b: [Float]) -> Float {
    (0..<3).map { abs(a[$0] - b[$0]) }.max()!
}

// ---- the file's own bytes ------------------------------------------------------------------

struct Picture {
    var jfif = ""
    var width = 0
    var height = 0
    var components = 0
    var appleText = false
    var hdrgm = false
    var iso = false
}

/// The JPEG pictures in a file, by walking its header segments.
func pictures(_ data: Data) -> [Picture] {
    let b = [UInt8](data)
    var found: [Picture] = []
    var i = 0
    while i + 3 < b.count {
        if !(b[i] == 0xFF && b[i + 1] == 0xD8 && b[i + 2] == 0xFF) {
            i += 1
            continue
        }
        var p = Picture()
        var at = i + 2
        while at + 3 < b.count && b[at] == 0xFF && b[at + 1] != 0xDA {
            let marker = b[at + 1]
            let length = Int(b[at + 2]) << 8 | Int(b[at + 3])
            let body = Array(b[(at + 4)..<min(at + 2 + length, b.count)])
            let chars = String(decoding: body, as: UTF8.self)
            if marker == 0xE0 && body.starts(with: Array("JFIF".utf8)) {
                p.jfif = "length \(body.count), ends in AMPF: \(body.suffix(4).elementsEqual(Array("AMPF".utf8)) ? "yes" : "no")"
            }
            if marker == 0xE1 {
                if chars.contains("ns.apple.com/HDRGainMap") { p.appleText = true }
                if chars.contains("ns.adobe.com/hdr-gain-map") { p.hdrgm = true }
            }
            if marker == 0xE2 && chars.contains("urn:iso:std:iso:ts:21496") { p.iso = true }
            if (0xC0...0xC2).contains(marker) && body.count >= 6 {
                p.height = Int(body[1]) << 8 | Int(body[2])
                p.width = Int(body[3]) << 8 | Int(body[4])
                p.components = Int(body[5])
            }
            at += 2 + length
        }
        found.append(p)
        i = max(at, i + 2)
    }
    return found
}

// ---- reading -------------------------------------------------------------------------------

func describeAuxiliary(_ source: CGImageSource) {
    let kinds: [(String, CFString)] = [("ISO", kCGImageAuxiliaryDataTypeISOGainMap), ("Apple's older", kCGImageAuxiliaryDataTypeHDRGainMap)]
    for (label, kind) in kinds {
        guard let info = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, kind) as NSDictionary? else {
            print("  ImageIO gain map, \(label) type: none")
            continue
        }
        let keys = info.allKeys.map { "\($0)" }.sorted().joined(separator: ", ")
        print("  ImageIO gain map, \(label) type: FOUND (entries: \(keys))")
        if let d = info[kCGImageAuxiliaryDataInfoDataDescription as String] {
            print("    description: \("\(d)".replacingOccurrences(of: "\n", with: " "))")
        }
        if let d = info[kCGImageAuxiliaryDataInfoData as String] as? Data {
            print("    data bytes: \(d.count)")
        }
        if let m = info[kCGImageAuxiliaryDataInfoMetadata as String] {
            if let xmp = CGImageMetadataCreateXMPData(m as! CGImageMetadata, nil) {
                print("    metadata Apple parsed:")
                print(String(decoding: xmp as Data, as: UTF8.self))
            }
        }
    }
}

/// Values of the gain map Core Image hands out, at three points: tells one channel from three.
func describeMapPixels(_ url: URL, _ e: Expected, _ points: [Point]) {
    guard let map = CIImage(contentsOf: url, options: [.auxiliaryHDRGainMap: true]) else {
        print("  Core Image gain map picture: none")
        return
    }
    print("  Core Image gain map picture: \(Int(map.extent.width)) x \(Int(map.extent.height))")
    var spread: Float = 0
    for p in points {
        let v = sample(map, x: p.x * Int(map.extent.width) / e.width, y: p.y * Int(map.extent.height) / e.height, radius: 1, space: nil)
        spread = max(spread, abs(v[0] - v[1]), abs(v[0] - v[2]))
        if p.name == "red spot" || p.name == "green patch" || p.name == "grey background" {
            print("    \(p.name): \(text(v))")
        }
    }
    print("  Core Image sees gain map channels: \(spread > 0.02 ? "THREE (different)" : "ONE (all the same)")")
}

/// One decoded rendition against what it should be.
func compare(_ label: String, _ image: CIImage, _ e: Expected, _ file: TestFile?, hdr: Bool) {
    var read = Score()
    var original = Score()
    var sdr = Score()
    let p3 = file?.space == "p3"
    let space = p3 ? linearP3 : linear
    print("  \(label)\(p3 ? " (values in linear Display P3)" : ""):")
    for (i, p) in (file?.points ?? e.points).enumerated() {
        let got = sample(image, x: p.x, y: p.y, radius: 4, space: space)
        if hdr {
            let ours = file.map { $0.ourDecoder[i] }
            print("    \(p.name.padding(toLength: 16, withPad: " ", startingAt: 0)) got \(text(got))  render \(text(p.hdr))\(ours.map { "  our decoder \(text($0))" } ?? "")")
            original.add(near(got, p.hdr, originalAbs, originalRel), largest(got, p.hdr), p.name)
            if let ours = ours {
                read.add(near(got, ours, readAbs, readRel), largest(got, ours), p.name)
            }
        } else {
            let want = (file?.darkSdr ?? false) ? p.sdrDark : p.sdr
            let difference = (0..<3).map { abs(code(got[$0], unclipped: p3) - code(want[$0], unclipped: p3)) }.max()!
            sdr.add(difference <= sdrCodes, difference, p.name)
        }
    }
    if hdr {
        if file != nil { print("    VERDICT \(label), read as our decoder reads it: \(read.line)") }
        print("    VERDICT \(label), same as the HDR render: \(original.line)")
    } else {
        print("    VERDICT \(label), SDR picture (codes): \(sdr.line)")
    }
}

func readFile(_ path: String, _ e: Expected) {
    let url = URL(fileURLWithPath: path)
    let name = url.lastPathComponent
    let file = e.files.first { $0.file == name }
    print("")
    print("----- \(name)")
    guard let data = try? Data(contentsOf: url), let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
        print("  VERDICT could not open the file")
        return
    }
    for (i, p) in pictures(data).enumerated() {
        let jfif = p.jfif.isEmpty ? "none" : p.jfif
        print("  file, picture \(i + 1): \(p.width) x \(p.height), \(p.components) channel(s); JFIF \(jfif)")
        print("    Apple text \(yesNo(p.appleText)), hdrgm \(yesNo(p.hdrgm)), ISO 21496-1 \(yesNo(p.iso))")
    }
    if let f = file {
        print("  declared by us: \(f.channels) channel(s), headroom \(f.headroomStops) stops = \(pow(2, f.headroomStops)) x SDR white")
    }
    describeAuxiliary(source)
    describeMapPixels(url, e, file?.points ?? e.points)

    let toHDR = [kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR] as CFDictionary
    if let image = CGImageSourceCreateImageAtIndex(source, 0, toHDR) {
        let space = (image.colorSpace?.name).map { $0 as String } ?? "unnamed"
        print("  ImageIO HDR decode: headroom \(image.contentHeadroom), \(image.bitsPerComponent) bits, \(space)")
        print("  VERDICT ImageIO recognises HDR: \(image.contentHeadroom > 1 ? "YES" : "NO")")
        compare("ImageIO HDR", CIImage(cgImage: image), e, file, hdr: true)
    } else {
        print("  VERDICT ImageIO HDR decode: failed")
    }
    let toSDR = [kCGImageSourceDecodeRequest: kCGImageSourceDecodeToSDR] as CFDictionary
    if let image = CGImageSourceCreateImageAtIndex(source, 0, toSDR) {
        compare("ImageIO SDR", CIImage(cgImage: image), e, file, hdr: false)
    }
    if let image = CIImage(contentsOf: url, options: [.expandToHDR: true]) {
        print("  Core Image HDR decode: headroom \(image.contentHeadroom)")
        print("  VERDICT Core Image recognises HDR: \(image.contentHeadroom > 1 ? "YES" : "NO")")
        compare("Core Image HDR", image, e, file, hdr: true)
    } else {
        print("  VERDICT Core Image HDR decode: failed")
    }
    if let image = CIImage(contentsOf: url) {
        compare("Core Image SDR", image, e, file, hdr: false)
    }
}

// ---- the control: Apple writes -------------------------------------------------------------

/// The chart's sample areas as flat rectangles on its grey, linear sRGB.
func canvas(_ e: Expected, _ value: (Point) -> [Float]) -> CIImage {
    let grey = value(e.points.first { $0.name == "grey background" }!)
    var pixels = [Float](repeating: 1, count: e.width * e.height * 4)
    for i in 0..<(e.width * e.height) {
        for c in 0..<3 { pixels[i * 4 + c] = grey[c] }
    }
    for p in e.points where p.name != "grey background" {
        let (w, h) = p.name == "red spot" ? (30, 95) : (120, 120)
        let v = value(p)
        for y in (p.y - h / 2)..<(p.y + h / 2) {
            for x in (p.x - w / 2)..<(p.x + w / 2) {
                for c in 0..<3 { pixels[(y * e.width + x) * 4 + c] = v[c] }
            }
        }
    }
    let data = pixels.withUnsafeBufferPointer { Data(buffer: $0) }
    return CIImage(bitmapData: data, bytesPerRow: e.width * 16, size: CGSize(width: e.width, height: e.height), format: .RGBAf, colorSpace: linear)
}

func writeControl(_ e: Expected, _ directory: String) {
    let url = URL(fileURLWithPath: directory).appendingPathComponent("control-apple-rgb.jpg")
    let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
    do {
        try context.writeJPEGRepresentation(
            of: canvas(e) { $0.sdr }, to: url, colorSpace: srgb,
            options: [.hdrImage: canvas(e) { $0.hdr }, .hdrGainMapAsRGB: true, quality: 0.92])
        let size = (try? Data(contentsOf: url).count) ?? 0
        print("CONTROL written by Core Image: \(url.lastPathComponent), \(size) bytes")
    } catch {
        print("VERDICT CONTROL could not be written: \(error)")
    }
}

// ---- main ----------------------------------------------------------------------------------

setvbuf(stdout, nil, _IOLBF, 0)
let arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.count >= 3, let json = FileManager.default.contents(atPath: arguments[1]),
    let expected = try? JSONDecoder().decode(Expected.self, from: json)
else {
    print("usage: reader control|read expected.json OUTDIR|FILE...")
    exit(2)
}
print("system: \(ProcessInfo.processInfo.operatingSystemVersionString)")
switch arguments[0] {
case "control":
    writeControl(expected, arguments[2])
case "read":
    for path in arguments.dropFirst(2) { readFile(path, expected) }
default:
    exit(2)
}
