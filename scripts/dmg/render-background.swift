// Draws the DMG window's background: scripts/dmg/background.tiff (1x and 2x in one file).
//
//   swift scripts/dmg/render-background.swift
//
// The window is 660 × 420 points. The icons sit on top of this picture where dmg-settings.py puts them:
// VaultSpec Pass at (170, 236), Applications at (490, 236), so the arrows here go between those points.
// The picture is light on purpose: Finder draws icon labels dark over a background picture, in light and dark mode.
import AppKit

let width: CGFloat = 660, height: CGFloat = 420
let here = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let brand = here.appending(path: "../../../brand")

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}
let ember = rgb(0xFF5A36), magenta = rgb(0xFF2E7E)

/// Text centred on `x`, its baseline at `y` from the top.
func text(_ string: String, size: CGFloat, weight: NSFont.Weight, color: NSColor, centerX x: CGFloat? = nil,
          left: CGFloat? = nil, top y: CGFloat, kern: CGFloat = 0) {
    let font = NSFont.systemFont(ofSize: size, weight: weight)
    let attributed = NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color, .kern: kern])
    let w = attributed.size().width
    attributed.draw(at: NSPoint(x: left ?? (x! - w / 2), y: height - y))
}

func draw() {
    // A warm off-white page.
    NSGradient(colors: [rgb(0xFFFFFF), rgb(0xFFF4F1)])!.draw(in: NSRect(x: 0, y: 0, width: width, height: height), angle: -90)

    // Two soft glows behind the icons.
    for (center, color) in [(NSPoint(x: 170, y: height - 236), ember), (NSPoint(x: 490, y: height - 236), magenta)] {
        NSGradient(colors: [color.withAlphaComponent(0.13), color.withAlphaComponent(0)])!
            .draw(fromCenter: center, radius: 0, toCenter: center, radius: 150, options: [])
    }

    // The headline.
    text("Drag VaultSpec Pass to Applications", size: 21, weight: .semibold, color: rgb(0x1B1418), centerX: width / 2, top: 64, kern: -0.2)
    text("Then open it from Launchpad or Spotlight.", size: 13, weight: .regular, color: rgb(0x1B1418, 0.55), centerX: width / 2, top: 92)

    // Three chevrons between the icons, fading in towards Applications.
    let midY = height - 236, step: CGFloat = 22, start = width / 2 - step
    for i in 0..<3 {
        let x = start + CGFloat(i) * step
        let chevron = NSBezierPath()
        chevron.move(to: NSPoint(x: x - 7, y: midY + 15))
        chevron.line(to: NSPoint(x: x + 7, y: midY))
        chevron.line(to: NSPoint(x: x - 7, y: midY - 15))
        chevron.lineWidth = 4.5
        chevron.lineCapStyle = .round
        chevron.lineJoinStyle = .round
        let t = CGFloat(i) / 2
        ember.blended(withFraction: t, of: magenta)!.withAlphaComponent(0.3 + 0.7 * t).setStroke()
        chevron.stroke()
    }

    // The logo and name, bottom left.
    if let logo = NSImage(contentsOf: brand.appending(path: "vaultspec-pass-icon-rounded-1024.png")) {
        logo.draw(in: NSRect(x: 26, y: 22, width: 28, height: 28))
    }
    text("VaultSpec Pass", size: 14, weight: .semibold, color: rgb(0x1B1418, 0.85), left: 62, top: height - 30, kern: -0.1)
}

func render(scale: CGFloat) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width * scale), pixelsHigh: Int(height * scale),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: width, height: height)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    draw()
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let one = here.appending(path: "background.png"), two = here.appending(path: "background@2x.png")
try render(scale: 1).representation(using: .png, properties: [:])!.write(to: one)
try render(scale: 2).representation(using: .png, properties: [:])!.write(to: two)
let tiff = Process()
tiff.executableURL = URL(fileURLWithPath: "/usr/bin/tiffutil")
tiff.arguments = ["-cathidpicheck", one.path, two.path, "-out", here.appending(path: "background.tiff").path]
try tiff.run()
tiff.waitUntilExit()
print(here.appending(path: "background.tiff").path)
