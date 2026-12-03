import AppKit
import Foundation

// Builds the macOS icon set from `artwork/AppIcon.png`.
//
// macOS 26 shapes the icon itself. Where it finds transparency it treats the artwork as a
// foreground layer and composites it over a container of its own, which comes out dark; an
// image that is opaque edge to edge is simply masked to the rounded square and keeps its own
// colours. So the canvas is filled first and the subject drawn over it.
//
// The subject is measured, centred and scaled to a fixed share of the canvas, so swapping
// the artwork cannot change how large the icon reads. Artwork that already carries its own
// full-bleed background can be passed with a fraction of 1.

let arguments = CommandLine.arguments
guard arguments.count >= 3 else {
    FileHandle.standardError.write(Data("usage: generate-icon <artwork.png> <AppIcon.appiconset> [fraction]\n".utf8))
    exit(2)
}
let source = URL(fileURLWithPath: arguments[1])
let destination = URL(fileURLWithPath: arguments[2], isDirectory: true)
/// The share of the canvas the subject's longer side occupies.
let contentFraction = arguments.count > 3 ? (Double(arguments[3]) ?? 0.92) : 0.92

/// The background, sampled from the artwork so the icon keeps its own palette.
///
/// Averaging the opaque pixels of the lighter and darker halves gives a gradient that
/// belongs to the picture rather than one invented here.
func backgroundGradient(_ rep: NSBitmapImageRep) -> NSGradient {
    var light = (r: 0.0, g: 0.0, b: 0.0, n: 0.0)
    var dark = (r: 0.0, g: 0.0, b: 0.0, n: 0.0)
    let step = max(1, rep.pixelsWide / 160)
    for y in stride(from: 0, to: rep.pixelsHigh, by: step) {
        for x in stride(from: 0, to: rep.pixelsWide, by: step) {
            guard let raw = rep.colorAt(x: x, y: y), raw.alphaComponent > 0.9,
                  let colour = raw.usingColorSpace(.deviceRGB) else { continue }
            let brightness = colour.brightnessComponent
            // Ignore near-white highlights and near-black lines; they are not the body colour.
            guard colour.saturationComponent > 0.25, brightness > 0.15 else { continue }
            if brightness > 0.6 {
                light = (light.r + colour.redComponent, light.g + colour.greenComponent,
                         light.b + colour.blueComponent, light.n + 1)
            } else {
                dark = (dark.r + colour.redComponent, dark.g + colour.greenComponent,
                        dark.b + colour.blueComponent, dark.n + 1)
            }
        }
    }
    func colour(_ total: (r: Double, g: Double, b: Double, n: Double), fallback: NSColor) -> NSColor {
        guard total.n > 0 else { return fallback }
        return NSColor(srgbRed: total.r / total.n, green: total.g / total.n, blue: total.b / total.n, alpha: 1)
    }
    return NSGradient(colors: [
        colour(light, fallback: NSColor(srgbRed: 0.24, green: 0.80, blue: 0.99, alpha: 1)),
        colour(dark, fallback: NSColor(srgbRed: 0.07, green: 0.35, blue: 0.79, alpha: 1)),
    ])!
}

/// The tight bounds of everything visible, ignoring fully transparent margins.
func subjectBounds(_ rep: NSBitmapImageRep) -> NSRect {
    let width = rep.pixelsWide, height = rep.pixelsHigh
    var minX = width, minY = height, maxX = -1, maxY = -1
    for y in 0..<height {
        for x in 0..<width {
            guard let colour = rep.colorAt(x: x, y: y), colour.alphaComponent > 0.02 else { continue }
            minX = min(minX, x); maxX = max(maxX, x)
            minY = min(minY, y); maxY = max(maxY, y)
        }
    }
    guard maxX >= minX else { return NSRect(x: 0, y: 0, width: width, height: height) }
    // `colorAt` counts rows from the top; NSImage draws from the bottom.
    return NSRect(x: CGFloat(minX), y: CGFloat(height - 1 - maxY),
                  width: CGFloat(maxX - minX + 1), height: CGFloat(maxY - minY + 1))
}

guard let data = try? Data(contentsOf: source), let rep = NSBitmapImageRep(data: data) else {
    FileHandle.standardError.write(Data("cannot read \(source.path)\n".utf8))
    exit(1)
}
let bounds = subjectBounds(rep)
let scale = (1024 * contentFraction) / max(bounds.width, bounds.height)
// Where the whole source canvas must land for its subject to sit centred at that scale.
let drawn = NSSize(width: CGFloat(rep.pixelsWide) * scale, height: CGFloat(rep.pixelsHigh) * scale)
let origin = CGPoint(x: 512 - (bounds.midX * scale), y: 512 - (bounds.midY * scale))
print(String(format: "subject %.0f×%.0f in %d canvas → %.1f%% of icon, drawn at (%.1f, %.1f) size %.1f×%.1f",
             bounds.width, bounds.height, rep.pixelsWide, contentFraction * 100,
             origin.x, origin.y, drawn.width, drawn.height))

let artwork = NSImage(size: NSSize(width: rep.pixelsWide, height: rep.pixelsHigh))
artwork.addRepresentation(rep)

try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
var images: [[String: String]] = []
for size in [16, 32, 128, 256, 512] {
    for scaleFactor in [1, 2] {
        let pixels = size * scaleFactor
        // Drawn into a bitmap of exactly this many pixels. `NSImage.lockFocus` would adopt
        // the display's backing scale and silently emit images at twice the asked-for size.
        guard let output = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else {
            FileHandle.standardError.write(Data("cannot allocate \(pixels)px bitmap\n".utf8))
            exit(1)
        }
        output.size = NSSize(width: pixels, height: pixels)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: output)
        NSGraphicsContext.current?.imageInterpolation = .high
        let points = CGFloat(pixels) / 1024
        artwork.draw(in: NSRect(x: origin.x * points, y: origin.y * points,
                                width: drawn.width * points, height: drawn.height * points),
                     from: .zero, operation: .sourceOver, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon-\(size)@\(scaleFactor)x.png"
        try output.representation(using: .png, properties: [:])!
            .write(to: destination.appendingPathComponent(name))
        images.append(["filename": name, "idiom": "mac",
                       "scale": "\(scaleFactor)x", "size": "\(size)x\(size)"])
    }
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
    .write(to: destination.appendingPathComponent("Contents.json"))
print("wrote \(images.count) images to \(destination.path)")
