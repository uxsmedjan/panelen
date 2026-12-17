import AppKit

/// The menu bar glyph: a display whose left half is filled, two sources sharing one screen.
/// It is drawn in code as a template image, so macOS tints it for light and dark menu bars,
/// tinted wallpapers and the selected state, the same way it treats system symbols.
enum Glyph {
    static let menuBar: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.set()
            let screen = NSBezierPath(
                roundedRect: NSRect(x: 1.75, y: 5.25, width: 14.5, height: 10.25), xRadius: 2.2, yRadius: 2.2
            )
            screen.lineWidth = 1.5
            screen.stroke()

            let stand = NSBezierPath()
            stand.move(to: NSPoint(x: 9, y: 5.25))
            stand.line(to: NSPoint(x: 9, y: 3))
            stand.move(to: NSPoint(x: 5.75, y: 2.5))
            stand.line(to: NSPoint(x: 12.25, y: 2.5))
            stand.lineWidth = 1.5
            stand.lineCapStyle = .round
            stand.stroke()

            NSBezierPath(roundedRect: NSRect(x: 3.5, y: 7, width: 5.5, height: 6.75), xRadius: 0.9, yRadius: 0.9).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Panelen"
        return image
    }()
}
