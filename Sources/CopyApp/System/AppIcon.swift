import AppKit

@MainActor enum AppIcon {
    static func image(size: CGFloat = 512) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size))
        image.lockFocus()
        let scale = size / 512
        let transform = NSAffineTransform(); transform.scale(by: scale); transform.concat()
        let background = NSBezierPath(roundedRect: NSRect(x: 28, y: 28, width: 456, height: 456), xRadius: 102, yRadius: 102)
        NSGradient(starting: NSColor(calibratedRed: 0.17, green: 0.52, blue: 0.94, alpha: 1), ending: NSColor(calibratedRed: 0.1, green: 0.3, blue: 0.7, alpha: 1))?.draw(in: background, angle: 90)
        NSColor.white.withAlphaComponent(0.22).setFill()
        NSBezierPath(roundedRect: NSRect(x: 117, y: 116, width: 224, height: 298), xRadius: 25, yRadius: 25).fill()
        NSColor.white.setFill()
        NSBezierPath(roundedRect: NSRect(x: 145, y: 95, width: 224, height: 298), xRadius: 25, yRadius: 25).fill()
        NSColor(calibratedRed: 0.17, green: 0.46, blue: 0.8, alpha: 1).setFill()
        NSBezierPath(roundedRect: NSRect(x: 177, y: 275, width: 160, height: 79), xRadius: 10, yRadius: 10).fill()
        NSColor(calibratedRed: 0.2, green: 0.64, blue: 0.43, alpha: 1).setFill()
        NSBezierPath(ovalIn: NSRect(x: 201, y: 130, width: 114, height: 114)).fill()
        NSColor.white.setStroke()
        let check = NSBezierPath(); check.lineWidth = 13; check.lineCapStyle = .round; check.lineJoinStyle = .round
        check.move(to: NSPoint(x: 229, y: 186)); check.line(to: NSPoint(x: 250, y: 163)); check.line(to: NSPoint(x: 287, y: 210)); check.stroke()
        image.unlockFocus(); return image
    }
}

@MainActor final class CopyDockView: NSView {
    var fraction: Double = 0
    override func draw(_ dirtyRect: NSRect) {
        AppIcon.image(size: bounds.width).draw(in: bounds)
        let track = NSRect(x: bounds.width * 0.13, y: bounds.height * 0.05, width: bounds.width * 0.74, height: bounds.height * 0.065)
        NSColor.black.withAlphaComponent(0.45).setFill(); NSBezierPath(roundedRect: track, xRadius: 4, yRadius: 4).fill()
        var fill = track; fill.size.width *= min(1, max(0, fraction))
        NSColor.white.setFill(); NSBezierPath(roundedRect: fill, xRadius: 4, yRadius: 4).fill()
    }
}
