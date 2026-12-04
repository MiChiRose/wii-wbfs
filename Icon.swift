import AppKit

private func ink(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

private func gradient(_ shape: NSBezierPath, _ top: UInt32, _ bottom: UInt32, angle: CGFloat = -90) {
    NSGradient(starting: ink(top), ending: ink(bottom))?.draw(in: shape, angle: angle)
}

private func rounded(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, radius: CGFloat) -> NSBezierPath {
    NSBezierPath(roundedRect: NSRect(x: x, y: y, width: width, height: height), xRadius: radius, yRadius: radius)
}

private func stroke(_ shape: NSBezierPath, _ color: NSColor, width: CGFloat) {
    color.setStroke()
    shape.lineWidth = width
    shape.stroke()
}

private func shadow(blur: CGFloat, offset: CGFloat, opacity: CGFloat, draw: () -> Void) {
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowBlurRadius = blur
    shadow.shadowOffset = NSSize(width: 0, height: offset)
    shadow.shadowColor = ink(0x102339, alpha: opacity)
    shadow.set()
    draw()
    NSGraphicsContext.restoreGraphicsState()
}

let image = NSImage(size: NSSize(width: 1024, height: 1024), flipped: false) { _ in
    let shell = rounded(72, 72, 880, 880, radius: 198)
    shadow(blur: 50, offset: -23, opacity: 0.39) {
        ink(0x163655).setFill()
        shell.fill()
    }
    gradient(shell, 0xD6EFFC, 0x125387)
    stroke(rounded(80, 80, 864, 864, radius: 190), ink(0x0A284A, alpha: 0.47), width: 6)
    stroke(rounded(93, 93, 838, 838, radius: 180), ink(0xEDFAFF, alpha: 0.73), width: 6)

    let well = rounded(143, 147, 738, 730, radius: 145)
    gradient(well, 0x255482, 0x111C37)
    stroke(well, ink(0x0C1A35, alpha: 0.68), width: 10)
    stroke(rounded(153, 157, 718, 710, radius: 135), ink(0xDAF4FF, alpha: 0.27), width: 4)
    NSGraphicsContext.saveGraphicsState()
    well.addClip()
    for y in stride(from: 180, through: 860, by: 12) {
        let line = NSBezierPath()
        line.move(to: CGPoint(x: 143, y: y))
        line.line(to: CGPoint(x: 881, y: y))
        stroke(line, ink(0xA1DFFF, alpha: 0.09), width: 1.5)
    }
    NSGraphicsContext.restoreGraphicsState()

    NSGraphicsContext.saveGraphicsState()
    let tilt = NSAffineTransform()
    tilt.translateX(by: 512, yBy: 515)
    tilt.rotate(byDegrees: -10)
    tilt.translateX(by: -512, yBy: -515)
    tilt.concat()

    func cardPath() -> NSBezierPath {
        let path = NSBezierPath()
        path.move(to: CGPoint(x: 293, y: 286))
        path.curve(to: CGPoint(x: 331, y: 249), controlPoint1: CGPoint(x: 293, y: 262), controlPoint2: CGPoint(x: 307, y: 249))
        path.line(to: CGPoint(x: 684, y: 249))
        path.curve(to: CGPoint(x: 725, y: 286), controlPoint1: CGPoint(x: 711, y: 249), controlPoint2: CGPoint(x: 725, y: 264))
        path.line(to: CGPoint(x: 725, y: 685))
        path.line(to: CGPoint(x: 634, y: 778))
        path.line(to: CGPoint(x: 331, y: 778))
        path.curve(to: CGPoint(x: 293, y: 741), controlPoint1: CGPoint(x: 306, y: 778), controlPoint2: CGPoint(x: 293, y: 763))
        path.close()
        return path
    }

    let card = cardPath()
    shadow(blur: 41, offset: -19, opacity: 0.7) {
        ink(0x19253A).setFill()
        card.fill()
    }
    gradient(card, 0xFEFFFF, 0xA6B7C9)
    stroke(card, ink(0xF6FFFF, alpha: 0.94), width: 6)

    let contactBed = rounded(332, 632, 323, 98, radius: 20)
    gradient(contactBed, 0x182B42, 0x405773)
    for x in [352.0, 412, 472, 532, 592] {
        gradient(rounded(x, 642, 37, 77, radius: 10), 0xFFF4B6, 0xBE741E)
    }

    let inset = rounded(332, 292, 350, 303, radius: 42)
    gradient(inset, 0x3A8FCB, 0x153861)
    stroke(inset, ink(0x132B47, alpha: 0.65), width: 5)
    for (x, y, light, dark) in [(382.0, 468.0, UInt32(0xD6F5FF), UInt32(0x84C9E6)),
                                (518, 468, 0xC6B9FA, 0x826FC4),
                                (382, 343, 0x8BEAD7, 0x41AFAB),
                                (518, 343, 0xB9E5FF, 0x6CA9D7)] {
        let tile = rounded(x, y, 108, 89, radius: 19)
        gradient(tile, light, dark)
        stroke(tile, ink(0xF8FFFF, alpha: 0.72), width: 3)
    }
    NSGraphicsContext.restoreGraphicsState()
    return true
}

let rep = NSBitmapImageRep(data: image.tiffRepresentation!)!
try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
