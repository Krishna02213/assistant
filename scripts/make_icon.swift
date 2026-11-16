// Draws a 1024 px app icon to the path given as the first argument.
import AppKit

let size = NSSize(width: 1024, height: 1024)
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024, bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let inset = NSRect(origin: .zero, size: size).insetBy(dx: 100, dy: 100)
let shape = NSBezierPath(roundedRect: inset, xRadius: 185, yRadius: 185)
NSGradient(starting: NSColor(red: 0.05, green: 0.45, blue: 0.5, alpha: 1),
           ending: NSColor(red: 0.04, green: 0.13, blue: 0.25, alpha: 1))?.draw(in: shape, angle: -90)
NSColor.white.setFill()
let heights: [CGFloat] = [180, 360, 560, 300, 460, 220]
for (index, height) in heights.enumerated() {
    let x = 232 + CGFloat(index) * 100
    NSBezierPath(roundedRect: NSRect(x: x, y: 512 - height / 2, width: 60, height: height), xRadius: 30, yRadius: 30).fill()
}
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
