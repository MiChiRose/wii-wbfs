import AppKit

let image = NSImage(size: NSSize(width: 1024, height: 1024), flipped: false) { _ in
    let canvas = NSRect(x: 65, y: 65, width: 894, height: 894)
    let silhouette = NSBezierPath(roundedRect: canvas, xRadius: 192, yRadius: 192)
    let dark = NSColor(srgbRed: 0.08, green: 0.25, blue: 0.21, alpha: 1)
    let light = NSColor(srgbRed: 0.26, green: 0.52, blue: 0.43, alpha: 1)
    let cream = NSColor(srgbRed: 0.95, green: 0.96, blue: 0.87, alpha: 1)

    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowBlurRadius = 48
    shadow.shadowOffset = NSSize(width: 0, height: -15)
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.27)
    shadow.set()
    dark.setFill()
    silhouette.fill()
    NSGraphicsContext.restoreGraphicsState()

    NSGradient(starting: light, ending: dark)?.draw(in: silhouette, angle: -50)
    cream.withAlphaComponent(0.32).setStroke()
    let inset = NSBezierPath(roundedRect: canvas.insetBy(dx: 13, dy: 13), xRadius: 180, yRadius: 180)
    inset.lineWidth = 4
    inset.stroke()

    let disc = NSBezierPath(ovalIn: NSRect(x: 223, y: 263, width: 498, height: 498))
    cream.setStroke()
    disc.lineWidth = 35
    disc.stroke()
    let ring = NSBezierPath(ovalIn: NSRect(x: 403, y: 443, width: 138, height: 138))
    ring.lineWidth = 23
    ring.stroke()

    let card = NSBezierPath()
    card.move(to: CGPoint(x: 521, y: 213))
    card.line(to: CGPoint(x: 521, y: 454))
    card.line(to: CGPoint(x: 589, y: 522))
    card.line(to: CGPoint(x: 790, y: 522))
    card.curve(to: CGPoint(x: 820, y: 492), controlPoint1: CGPoint(x: 806, y: 522), controlPoint2: CGPoint(x: 820, y: 508))
    card.line(to: CGPoint(x: 820, y: 213))
    card.curve(to: CGPoint(x: 790, y: 183), controlPoint1: CGPoint(x: 820, y: 197), controlPoint2: CGPoint(x: 806, y: 183))
    card.line(to: CGPoint(x: 551, y: 183))
    card.curve(to: CGPoint(x: 521, y: 213), controlPoint1: CGPoint(x: 535, y: 183), controlPoint2: CGPoint(x: 521, y: 197))
    card.close()

    dark.setStroke()
    card.lineWidth = 26
    card.stroke()
    cream.setFill()
    card.fill()
    dark.setFill()
    for x in [604, 652, 700, 748] {
        NSBezierPath(roundedRect: NSRect(x: x, y: 425, width: 22, height: 52), xRadius: 5, yRadius: 5).fill()
    }
    let badge = NSRect(x: 579, y: 237, width: 183, height: 113)
    light.setFill()
    NSBezierPath(roundedRect: badge, xRadius: 23, yRadius: 23).fill()
    return true
}
let rep = NSBitmapImageRep(data: image.tiffRepresentation!)!
try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
