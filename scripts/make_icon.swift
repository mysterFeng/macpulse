import AppKit
import CoreGraphics
import Foundation

guard CommandLine.arguments.count == 2 else {
    fputs("Usage: make_icon <output.icns>\n", stderr)
    exit(2)
}

let outputURL = URL(fileURLWithPath: CommandLine.arguments[1])
let tmpDir = URL(fileURLWithPath: "/tmp").appendingPathComponent("macpulse-iconset-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: tmpDir) }

func drawIcon(size: Int, to fileURL: URL) throws {
    let s = CGFloat(size)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        throw NSError(domain: "make_icon", code: 1)
    }

    // Rounded squircle background
    let inset = s * 0.08
    let rect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let radius = s * 0.22
    let bgPath = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    ctx.saveGState()
    ctx.addPath(bgPath)
    ctx.clip()

    let colors = [
        CGColor(red: 0.09, green: 0.14, blue: 0.22, alpha: 1.0),
        CGColor(red: 0.05, green: 0.08, blue: 0.14, alpha: 1.0),
    ] as CFArray
    if let grad = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(grad, start: CGPoint(x: s * 0.5, y: s), end: CGPoint(x: s * 0.5, y: 0), options: [])
    }

    // Subtle radial glow
    let glowColors = [
        CGColor(red: 0.18, green: 0.80, blue: 0.55, alpha: 0.28),
        CGColor(red: 0.18, green: 0.80, blue: 0.55, alpha: 0.0),
    ] as CFArray
    if let glow = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 1.0]) {
        let center = CGPoint(x: s * 0.5, y: s * 0.5)
        ctx.drawRadialGradient(glow, startCenter: center, startRadius: 0, endCenter: center, endRadius: s * 0.44, options: [])
    }
    ctx.restoreGState()

    // Inner subtle border
    ctx.addPath(bgPath)
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.14))
    ctx.setLineWidth(max(1.0, s * 0.015))
    ctx.strokePath()

    // Pulse ECG waveform
    let pulse = CGMutablePath()
    pulse.move(to: CGPoint(x: s * 0.18, y: s * 0.50))
    pulse.addLine(to: CGPoint(x: s * 0.31, y: s * 0.50))
    pulse.addLine(to: CGPoint(x: s * 0.38, y: s * 0.36))
    pulse.addLine(to: CGPoint(x: s * 0.47, y: s * 0.72))
    pulse.addLine(to: CGPoint(x: s * 0.56, y: s * 0.28))
    pulse.addLine(to: CGPoint(x: s * 0.63, y: s * 0.56))
    pulse.addLine(to: CGPoint(x: s * 0.69, y: s * 0.50))
    pulse.addLine(to: CGPoint(x: s * 0.82, y: s * 0.50))

    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: s * 0.05, color: CGColor(red: 0.20, green: 0.88, blue: 0.58, alpha: 0.75))
    ctx.addPath(pulse)
    ctx.setStrokeColor(CGColor(red: 0.26, green: 0.90, blue: 0.62, alpha: 1.0))
    ctx.setLineWidth(max(2.0, s * 0.068))
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.strokePath()
    ctx.restoreGState()

    guard let cgImage = ctx.makeImage() else {
        throw NSError(domain: "make_icon", code: 2)
    }
    let rep = NSBitmapImageRep(cgImage: cgImage)
    guard let png = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "make_icon", code: 3)
    }
    try png.write(to: fileURL)
}

let specs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

for (name, sz) in specs {
    try drawIcon(size: sz, to: tmpDir.appendingPathComponent(name))
}

let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", tmpDir.path, "-o", outputURL.path]
try proc.run()
proc.waitUntilExit()
guard proc.terminationStatus == 0 else {
    fputs("iconutil failed with status \(proc.terminationStatus)\n", stderr)
    exit(1)
}
