// Draws the app icon: make_icon <output.iconset>
import Cocoa

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

func color(_ hex: Int) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
}

func draw(_ pixels: Int, to name: String) throws {
    let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                                 hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
    let scale = CGFloat(pixels) / 1024
    NSGraphicsContext.current!.cgContext.scaleBy(x: scale, y: scale)

    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    NSGradient(starting: color(0x2B3650), ending: color(0x161B26))!.draw(in: tile, angle: -90)

    // One bar per part, in the same colors as the mixer.
    let bars: [(CGFloat, Int)] = [(300, 0xF2799A), (520, 0xE8A548), (400, 0x7FA3F7), (220, 0x4FC4B2)]
    for (i, bar) in bars.enumerated() {
        color(bar.1).setFill()
        NSBezierPath(roundedRect: NSRect(x: 244 + CGFloat(i) * 148, y: 512 - bar.0 / 2, width: 92, height: bar.0), xRadius: 46, yRadius: 46).fill()
    }
    try image.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent(name))
}

for size in [16, 32, 128, 256, 512] {
    try draw(size, to: "icon_\(size)x\(size).png")
    try draw(size * 2, to: "icon_\(size)x\(size)@2x.png")
}
