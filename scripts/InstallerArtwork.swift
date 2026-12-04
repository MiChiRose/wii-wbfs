import AppKit

private func color(_ rgb: UInt32) -> NSColor {
    NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: 1)
}

private func text(_ value: String, at y: CGFloat, width: CGFloat, font: NSFont, color: NSColor) {
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = .center
    NSString(string: value).draw(in: NSRect(x: 0, y: y, width: width, height: 40), withAttributes: [
        .font: font, .foregroundColor: color, .paragraphStyle: paragraph
    ])
}

let size = NSSize(width: 620, height: 438)
let scale = Int(CommandLine.arguments[2])!
let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale,
                              pixelsHigh: Int(size.height) * scale, bitsPerSample: 8,
                              samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                              bytesPerRow: 0, bitsPerPixel: 0)!
bitmap.size = size
let graphics = NSGraphicsContext(bitmapImageRep: bitmap)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = graphics

let background = NSRect(origin: .zero, size: size)
NSGradient(starting: color(0xF5FAFF), ending: color(0xD5E7F6))?.draw(in: background, angle: -90)
graphics.cgContext.translateBy(x: 0, y: 46)
let track = NSBezierPath(roundedRect: NSRect(x: 69, y: 105, width: 482, height: 172), xRadius: 28, yRadius: 28)
NSGradient(starting: color(0xF9FDFF), ending: color(0xEAF2FA))?.draw(in: track, angle: -90)
color(0xB9CCDC).setStroke()
track.lineWidth = 1
track.stroke()

let arrow = NSBezierPath()
arrow.move(to: CGPoint(x: 283, y: 189))
arrow.line(to: CGPoint(x: 335, y: 189))
arrow.move(to: CGPoint(x: 325, y: 199))
arrow.line(to: CGPoint(x: 335, y: 189))
arrow.line(to: CGPoint(x: 325, y: 179))
arrow.lineCapStyle = .round
arrow.lineJoinStyle = .round
arrow.lineWidth = 3
color(0x2A648F).setStroke()
arrow.stroke()

text("Wii WBFS", at: 302, width: size.width, font: .systemFont(ofSize: 32, weight: .semibold), color: color(0x142D48))
text("Перетащи приложение в папку «Программы».", at: 30, width: size.width,
     font: .systemFont(ofSize: 14, weight: .medium), color: color(0x233F5A))

NSGraphicsContext.restoreGraphicsState()
try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
