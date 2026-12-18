import AppKit

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
for size in [16, 32, 128, 256, 512] {
  for density in [1, 2] {
    let pixels = size * density
    let image = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: image)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.cgContext.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    let tile = NSBezierPath(
      roundedRect: NSRect(x: 91, y: 91, width: 842, height: 842), xRadius: 192, yRadius: 192)
    NSGradient(
      starting: NSColor(srgbRed: 0.06, green: 0.09, blue: 0.16, alpha: 1),
      ending: NSColor(srgbRed: 0.13, green: 0.24, blue: 0.33, alpha: 1))!.draw(in: tile, angle: 66)
    NSColor.white.withAlphaComponent(0.12).setStroke()
    tile.lineWidth = 5
    tile.stroke()
    for (i, h) in [128.0, 270, 470, 218, 356, 192, 96].enumerated() {
      let x = 512 + CGFloat(i - 3) * 92
      let bar = NSBezierPath(
        roundedRect: NSRect(x: x - 31, y: 512 - h / 2, width: 62, height: h), xRadius: 31,
        yRadius: 31)
      let mint = NSColor(srgbRed: 0.42, green: 0.94, blue: 0.77, alpha: 1)
      let sky = NSColor(srgbRed: 0.43, green: 0.67, blue: 1, alpha: 1)
      (i == 2 || i == 3 ? mint : sky).setFill()
      bar.fill()
    }
    NSGraphicsContext.restoreGraphicsState()
    let name = "icon_\(size)x\(size)" + (density == 2 ? "@2x" : "") + ".png"
    try image.representation(using: .png, properties: [:])!.write(
      to: folder.appendingPathComponent(name))
  }
}
