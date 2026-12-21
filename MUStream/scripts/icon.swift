// Малює Resources/AppIcon.icns без вікон: swift scripts/icon.swift. Значок власний, чужих зображень немає.
import AppKit

func color(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

func draw(_ pixels: Int) -> Data {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let c = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> CGPath {
        CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: r, cornerHeight: r, transform: nil)
    }
    func gradient(_ path: CGPath, _ top: Int, _ bottom: Int) {
        c.saveGState()
        c.addPath(path)
        c.clip()
        let b = path.boundingBox
        c.drawLinearGradient(CGGradient(colorsSpace: space, colors: [color(top), color(bottom)] as CFArray, locations: nil)!,
                             start: CGPoint(x: b.midX, y: b.maxY), end: CGPoint(x: b.midX, y: b.minY), options: [])
        c.restoreGState()
    }
    gradient(box(100, 100, 824, 824, 186), 0x3A414B, 0x14171A)
    // Монітор ПК.
    c.setFillColor(color(0xEDEFF2))
    c.addPath(box(462, 262, 100, 110, 0))
    c.addPath(box(372, 244, 280, 44, 22))
    c.fillPath()
    c.addPath(box(222, 350, 580, 400, 48))
    c.fillPath()
    gradient(box(254, 382, 516, 336, 22), 0x2F86F0, 0x17375E)
    // Вказівник: ПК під рукою.
    let arrow = CGMutablePath()
    arrow.addLines(between: [CGPoint(x: 446, y: 664), CGPoint(x: 446, y: 446), CGPoint(x: 497, y: 493), CGPoint(x: 530, y: 420),
                             CGPoint(x: 570, y: 438), CGPoint(x: 537, y: 510), CGPoint(x: 606, y: 514)])
    arrow.closeSubpath()
    c.setLineJoin(.round)
    c.setLineWidth(14)
    c.setStrokeColor(color(0xC8F05A))
    c.setFillColor(color(0xC8F05A))
    c.addPath(arrow)
    c.drawPath(using: .fillStroke)
    return NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!
}

let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let set = FileManager.default.temporaryDirectory.appending(path: "MUStream-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: set) }
for size in [16, 32, 128, 256, 512] {
    try draw(size).write(to: set.appending(path: "icon_\(size)x\(size).png"))
    try draw(size * 2).write(to: set.appending(path: "icon_\(size)x\(size)@2x.png"))
}
let tool = Process()
tool.executableURL = URL(filePath: "/usr/bin/iconutil")
tool.arguments = ["-c", "icns", set.path, "-o", root.appending(path: "Resources/AppIcon.icns").path]
try tool.run()
tool.waitUntilExit()
exit(tool.terminationStatus)
