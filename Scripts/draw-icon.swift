import AppKit
import Foundation

// 布洛图形。两个相对的会话气泡共用中间的一道桌沿。
let destination = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

func makeImage(_ px: Int) -> Data {
    let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                                samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    let context = NSGraphicsContext(bitmapImageRep: image)!
    NSGraphicsContext.current = context
    context.cgContext.scaleBy(x: CGFloat(px)/1024, y: CGFloat(px)/1024)
    func color(_ v: Int) -> NSColor {
        NSColor(srgbRed: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255,
                blue: CGFloat(v & 255) / 255, alpha: 1)
    }
    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowOffset = NSSize(width: 0, height: -16)
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.26)
    shadow.shadowBlurRadius = 23
    shadow.set()
    color(0x252645).setFill()
    tile.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(starting: color(0x353657), ending: color(0x171823))!.draw(in: tile, angle: -80)
    NSColor.white.withAlphaComponent(0.14).setStroke()
    tile.lineWidth = 4
    tile.stroke()
    func seat(_ top: Bool) {
        NSGraphicsContext.saveGraphicsState()
        if !top {
            context.cgContext.translateBy(x: 1024, y: 1024)
            context.cgContext.rotate(by: .pi)
        }
        let p = NSBezierPath()
        p.move(to: NSPoint(x: 266, y: 553))
        p.line(to: NSPoint(x: 266, y: 649))
        p.curve(to: NSPoint(x: 382, y: 765), controlPoint1: NSPoint(x: 266, y: 728), controlPoint2: NSPoint(x: 303, y: 765))
        p.line(to: NSPoint(x: 642, y: 765))
        p.curve(to: NSPoint(x: 758, y: 649), controlPoint1: NSPoint(x: 721, y: 765), controlPoint2: NSPoint(x: 758, y: 728))
        p.line(to: NSPoint(x: 758, y: 558))
        p.curve(to: NSPoint(x: 726, y: 542), controlPoint1: NSPoint(x: 758, y: 536), controlPoint2: NSPoint(x: 744, y: 532))
        p.line(to: NSPoint(x: 657, y: 599))
        p.line(to: NSPoint(x: 383, y: 599))
        p.curve(to: NSPoint(x: 333, y: 553), controlPoint1: NSPoint(x: 344, y: 599), controlPoint2: NSPoint(x: 333, y: 583))
        p.close()
        (top ? color(0xf4f2ff) : color(0xb6bbff)).setFill()
        p.fill()
        NSGraphicsContext.restoreGraphicsState()
    }
    seat(true)
    seat(false)
    let desk = NSBezierPath(roundedRect: NSRect(x: 233, y: 480, width: 558, height: 64), xRadius: 32, yRadius: 32)
    color(0x90e5d0).setFill()
    desk.fill()
    return image.representation(using: .png, properties: [:])!
}

for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(points)x\(points)" + (scale == 2 ? "@2x" : "") + ".png"
        try makeImage(points*scale).write(to: destination.appendingPathComponent(name))
    }
}
