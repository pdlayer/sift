import AppKit

let size = 1024
let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: size,
    pixelsHigh: size,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
)!

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

let canvas = NSRect(x: 0, y: 0, width: size, height: size)
NSColor.clear.setFill()
canvas.fill()

let inset: CGFloat = 84
let plate = NSRect(x: inset, y: inset, width: CGFloat(size) - inset * 2, height: CGFloat(size) - inset * 2)
let platePath = NSBezierPath(roundedRect: plate, xRadius: 196, yRadius: 196)

NSGraphicsContext.saveGraphicsState()
let shadow = NSShadow()
shadow.shadowColor = NSColor.black.withAlphaComponent(0.28)
shadow.shadowBlurRadius = 36
shadow.shadowOffset = NSSize(width: 0, height: -16)
shadow.set()
NSColor(calibratedRed: 0.16, green: 0.36, blue: 0.86, alpha: 1).setFill()
platePath.fill()
NSGraphicsContext.restoreGraphicsState()

let gradient = NSGradient(colors: [
    NSColor(calibratedRed: 0.36, green: 0.85, blue: 0.98, alpha: 1),
    NSColor(calibratedRed: 0.18, green: 0.48, blue: 0.95, alpha: 1),
    NSColor(calibratedRed: 0.24, green: 0.22, blue: 0.78, alpha: 1),
])
gradient?.draw(in: platePath, angle: -90)

NSGraphicsContext.saveGraphicsState()
platePath.addClip()
let glow = NSBezierPath(ovalIn: NSRect(x: inset + 70, y: CGFloat(size) - inset - 250, width: plate.width - 140, height: 360))
NSGradient(
    starting: NSColor.white.withAlphaComponent(0.34),
    ending: NSColor.white.withAlphaComponent(0.0)
)?.draw(in: glow, angle: -90)
NSGraphicsContext.restoreGraphicsState()

NSColor.white.withAlphaComponent(0.22).setStroke()
platePath.lineWidth = 5
platePath.stroke()

func arrowPath() -> NSBezierPath {
    let path = NSBezierPath()
    let cx: CGFloat = 512
    let shaftTop: CGFloat = 668
    let shaftBottom: CGFloat = 468
    let halfShaft: CGFloat = 40
    path.move(to: NSPoint(x: cx - halfShaft, y: shaftTop))
    path.line(to: NSPoint(x: cx - halfShaft, y: shaftBottom))
    path.line(to: NSPoint(x: cx - 150, y: shaftBottom))
    path.line(to: NSPoint(x: cx, y: 318))
    path.line(to: NSPoint(x: cx + 150, y: shaftBottom))
    path.line(to: NSPoint(x: cx + halfShaft, y: shaftBottom))
    path.line(to: NSPoint(x: cx + halfShaft, y: shaftTop))
    path.close()
    path.lineJoinStyle = .round
    path.lineCapStyle = .round
    return path
}

let arrow = arrowPath()
NSGraphicsContext.saveGraphicsState()
let arrowShadow = NSShadow()
arrowShadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
arrowShadow.shadowBlurRadius = 22
arrowShadow.shadowOffset = NSSize(width: 0, height: -10)
arrowShadow.set()
NSColor.white.setFill()
arrow.fill()
NSGraphicsContext.restoreGraphicsState()

let tray = NSBezierPath()
tray.move(to: NSPoint(x: 300, y: 356))
tray.line(to: NSPoint(x: 300, y: 262))
tray.line(to: NSPoint(x: 724, y: 262))
tray.line(to: NSPoint(x: 724, y: 356))
tray.lineWidth = 46
tray.lineCapStyle = .round
tray.lineJoinStyle = .round
NSGraphicsContext.saveGraphicsState()
let trayShadow = NSShadow()
trayShadow.shadowColor = NSColor.black.withAlphaComponent(0.22)
trayShadow.shadowBlurRadius = 16
trayShadow.shadowOffset = NSSize(width: 0, height: -8)
trayShadow.set()
NSColor.white.withAlphaComponent(0.95).setStroke()
tray.stroke()
NSGraphicsContext.restoreGraphicsState()

NSGraphicsContext.restoreGraphicsState()

let outURL = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon-1024.png")
try rep.representation(using: .png, properties: [:])!.write(to: outURL)
print("wrote \(outURL.path)")
