import AppKit

let folder = URL(fileURLWithPath: ".build/Lens.iconset")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
  for scale in [1, 2] {
    let n = size * scale
    let bitmap = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8, samplesPerPixel: 4,
      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    NSGraphicsContext.current!.cgContext.scaleBy(x: CGFloat(n) / 100, y: CGFloat(n) / 100)
    let tile = NSBezierPath(
      roundedRect: NSRect(x: 8, y: 8, width: 84, height: 84), xRadius: 20, yRadius: 20)
    NSGradient(
      starting: NSColor(calibratedRed: 0.05, green: 0.09, blue: 0.17, alpha: 1),
      ending: NSColor(calibratedRed: 0.1, green: 0.28, blue: 0.36, alpha: 1))!.draw(
        in: tile, angle: 60)
    let line = NSBezierPath()
    line.move(to: NSPoint(x: 23, y: 37))
    for (x, y) in [(40, 54), (52, 42), (75, 65)] { line.line(to: NSPoint(x: x, y: y)) }
    line.lineJoinStyle = .round
    line.lineCapStyle = .round
    line.lineWidth = 7
    NSColor(calibratedRed: 0.33, green: 0.95, blue: 0.8, alpha: 1).setStroke()
    line.stroke()
    NSColor.white.setFill()
    NSBezierPath(ovalIn: NSRect(x: 69, y: 59, width: 12, height: 12)).fill()
    NSGraphicsContext.restoreGraphicsState()
    let name = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
    try bitmap.representation(using: .png, properties: [:])!.write(
      to: folder.appendingPathComponent(name))
  }
}
