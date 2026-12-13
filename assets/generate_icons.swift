import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

func renderIcon(size: Int) -> CGImage? {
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
    ) else { return nil }

    ctx.interpolationQuality = .high
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    // macOS App Icon Squircle inset (~8.5% padding for standard Apple icon grid)
    let pad = s * 0.082
    let rect = CGRect(x: pad, y: pad, width: s - pad * 2, height: s - pad * 2)
    let cornerRadius = rect.width * 0.225

    // Drop shadow behind squircle
    ctx.saveGState()
    let bgPath = CGPath(roundedRect: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.018), blur: s * 0.04, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.45))
    ctx.addPath(bgPath)
    ctx.setFillColor(CGColor(red: 0.08, green: 0.09, blue: 0.14, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // Clip to squircle for internal gradients and glow
    ctx.saveGState()
    ctx.addPath(bgPath)
    ctx.clip()

    // Deep slate-indigo vertical gradient
    let bgColors = [
        CGColor(red: 0.13, green: 0.16, blue: 0.26, alpha: 1.0),
        CGColor(red: 0.06, green: 0.07, blue: 0.12, alpha: 1.0)
    ] as CFArray
    if let grad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            grad,
            start: CGPoint(x: s * 0.5, y: rect.maxY),
            end: CGPoint(x: s * 0.5, y: rect.minY),
            options: []
        )
    }

    // Soft ambient radial glow: Indigo on left (Mac), Cyan on right (Win)
    let leftGlowColors = [
        CGColor(red: 0.48, green: 0.46, blue: 0.98, alpha: 0.34),
        CGColor(red: 0.48, green: 0.46, blue: 0.98, alpha: 0.0)
    ] as CFArray
    if let g1 = CGGradient(colorsSpace: colorSpace, colors: leftGlowColors, locations: [0.0, 1.0]) {
        ctx.drawRadialGradient(
            g1,
            startCenter: CGPoint(x: s * 0.28, y: s * 0.48),
            startRadius: 0,
            endCenter: CGPoint(x: s * 0.28, y: s * 0.48),
            endRadius: s * 0.36,
            options: []
        )
    }

    let rightGlowColors = [
        CGColor(red: 0.18, green: 0.78, blue: 0.98, alpha: 0.36),
        CGColor(red: 0.18, green: 0.78, blue: 0.98, alpha: 0.0)
    ] as CFArray
    if let g2 = CGGradient(colorsSpace: colorSpace, colors: rightGlowColors, locations: [0.0, 1.0]) {
        ctx.drawRadialGradient(
            g2,
            startCenter: CGPoint(x: s * 0.70, y: s * 0.54),
            startRadius: 0,
            endCenter: CGPoint(x: s * 0.70, y: s * 0.54),
            endRadius: s * 0.40,
            options: []
        )
    }

    // Left Display: MacBook (sleek open laptop)
    let macRect = CGRect(x: s * 0.17, y: s * 0.36, width: s * 0.25, height: s * 0.20)
    let macPath = CGPath(roundedRect: macRect, cornerWidth: s * 0.024, cornerHeight: s * 0.024, transform: nil)
    ctx.addPath(macPath)
    ctx.setFillColor(CGColor(red: 0.18, green: 0.20, blue: 0.35, alpha: 0.92))
    ctx.fillPath()
    ctx.addPath(macPath)
    ctx.setStrokeColor(CGColor(red: 0.62, green: 0.64, blue: 1.0, alpha: 0.95))
    ctx.setLineWidth(s * 0.018)
    ctx.strokePath()

    // MacBook base lip
    let baseRect = CGRect(x: s * 0.145, y: s * 0.325, width: s * 0.30, height: s * 0.022)
    let basePath = CGPath(roundedRect: baseRect, cornerWidth: s * 0.011, cornerHeight: s * 0.011, transform: nil)
    ctx.addPath(basePath)
    ctx.setFillColor(CGColor(red: 0.72, green: 0.75, blue: 0.95, alpha: 0.9))
    ctx.fillPath()

    // Right Display: External Monitor (larger, cyan glow)
    let extRect = CGRect(x: s * 0.48, y: s * 0.36, width: s * 0.36, height: s * 0.29)
    let extPath = CGPath(roundedRect: extRect, cornerWidth: s * 0.032, cornerHeight: s * 0.032, transform: nil)
    ctx.addPath(extPath)
    ctx.setFillColor(CGColor(red: 0.10, green: 0.22, blue: 0.34, alpha: 0.94))
    ctx.fillPath()
    ctx.addPath(extPath)
    ctx.setStrokeColor(CGColor(red: 0.28, green: 0.84, blue: 1.0, alpha: 0.98))
    ctx.setLineWidth(s * 0.020)
    ctx.strokePath()

    // Monitor inner subtle glass highlight
    let innerExt = extRect.insetBy(dx: s * 0.035, dy: s * 0.035)
    let innerPath = CGPath(roundedRect: innerExt, cornerWidth: s * 0.016, cornerHeight: s * 0.016, transform: nil)
    ctx.addPath(innerPath)
    ctx.setFillColor(CGColor(red: 0.22, green: 0.78, blue: 0.98, alpha: 0.16))
    ctx.fillPath()

    // Monitor stand
    let standNeck = CGRect(x: s * 0.635, y: s * 0.30, width: s * 0.05, height: s * 0.06)
    ctx.setFillColor(CGColor(red: 0.52, green: 0.84, blue: 0.98, alpha: 0.85))
    ctx.fill(standNeck)
    let standFoot = CGRect(x: s * 0.58, y: s * 0.285, width: s * 0.16, height: s * 0.024)
    let footPath = CGPath(roundedRect: standFoot, cornerWidth: s * 0.012, cornerHeight: s * 0.012, transform: nil)
    ctx.addPath(footPath)
    ctx.fillPath()

    // Center KVM Bridge Glowing Bidirectional Arrow Pill
    let pillRect = CGRect(x: s * 0.355, y: s * 0.435, width: s * 0.19, height: s * 0.09)
    let pillPath = CGPath(roundedRect: pillRect, cornerWidth: s * 0.045, cornerHeight: s * 0.045, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: s * 0.035, color: CGColor(red: 0.22, green: 0.82, blue: 1.0, alpha: 0.85))
    ctx.addPath(pillPath)
    ctx.setFillColor(CGColor(red: 0.22, green: 0.76, blue: 0.98, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // Draw crisp <-> arrows inside the bridge pill
    ctx.setStrokeColor(CGColor(red: 0.05, green: 0.08, blue: 0.14, alpha: 1.0))
    ctx.setLineWidth(s * 0.018)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    let midY = pillRect.midY
    ctx.move(to: CGPoint(x: pillRect.minX + s * 0.038, y: midY))
    ctx.addLine(to: CGPoint(x: pillRect.maxX - s * 0.038, y: midY))
    // Left arrowhead
    ctx.move(to: CGPoint(x: pillRect.minX + s * 0.062, y: midY + s * 0.022))
    ctx.addLine(to: CGPoint(x: pillRect.minX + s * 0.036, y: midY))
    ctx.addLine(to: CGPoint(x: pillRect.minX + s * 0.062, y: midY - s * 0.022))
    // Right arrowhead
    ctx.move(to: CGPoint(x: pillRect.maxX - s * 0.062, y: midY + s * 0.022))
    ctx.addLine(to: CGPoint(x: pillRect.maxX - s * 0.036, y: midY))
    ctx.addLine(to: CGPoint(x: pillRect.maxX - s * 0.062, y: midY - s * 0.022))
    ctx.strokePath()

    // Subtle 1px inner glass border around squircle
    ctx.addPath(bgPath)
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.16))
    ctx.setLineWidth(s * 0.012)
    ctx.strokePath()

    ctx.restoreGState()
    return ctx.makeImage()
}

func savePNG(_ image: CGImage, to url: URL) throws {
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw NSError(domain: "IconGen", code: 1)
    }
    CGImageDestinationAddImage(dest, image, nil)
    if !CGImageDestinationFinalize(dest) {
        throw NSError(domain: "IconGen", code: 2)
    }
}

func pngData(_ image: CGImage) -> Data? {
    let data = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { return nil }
    return data as Data
}

/// Builds a multi-resolution Windows .ico file containing PNG-encoded frames (16, 32, 48, 64, 128, 256).
func writeWindowsICO(to url: URL) throws {
    let sizes = [16, 32, 48, 64, 128, 256]
    var images: [(Int, Data)] = []
    for sz in sizes {
        if let img = renderIcon(size: sz), let d = pngData(img) {
            images.append((sz, d))
        }
    }

    var ico = Data()
    // ICONDIR header (6 bytes): reserved=0, type=1 (ICO), count
    var reserved: UInt16 = 0
    var type: UInt16 = 1
    var count: UInt16 = UInt16(images.count)
    ico.append(Data(bytes: &reserved, count: 2))
    ico.append(Data(bytes: &type, count: 2))
    ico.append(Data(bytes: &count, count: 2))

    var offset = UInt32(6 + images.count * 16)
    for (sz, data) in images {
        let dim: UInt8 = (sz >= 256) ? 0 : UInt8(sz)
        ico.append(dim)          // width
        ico.append(dim)          // height
        ico.append(UInt8(0))     // colorCount
        ico.append(UInt8(0))     // reserved
        var planes: UInt16 = 1
        var bpp: UInt16 = 32
        var bytesInRes = UInt32(data.count)
        var imgOffset = offset
        ico.append(Data(bytes: &planes, count: 2))
        ico.append(Data(bytes: &bpp, count: 2))
        ico.append(Data(bytes: &bytesInRes, count: 4))
        ico.append(Data(bytes: &imgOffset, count: 4))
        offset += bytesInRes
    }

    for (_, data) in images {
        ico.append(data)
    }
    try ico.write(to: url)
}

let root = URL(fileURLWithPath: CommandLine.arguments[1])
let iconsetDir = root.appendingPathComponent("assets/AppIcon.iconset", isDirectory: true)
try FileManager.default.createDirectory(at: iconsetDir, withIntermediateDirectories: true)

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
    ("icon_512x512@2x.png", 1024)
]

for (name, sz) in specs {
    if let img = renderIcon(size: sz) {
        try savePNG(img, to: iconsetDir.appendingPathComponent(name))
        if sz == 1024 {
            try savePNG(img, to: root.appendingPathComponent("assets/AppIcon-1024.png"))
        }
    }
}

try writeWindowsICO(to: root.appendingPathComponent("win/AppIcon.ico"))
print("Generated AppIcon.iconset, AppIcon-1024.png, and win/AppIcon.ico successfully.")
