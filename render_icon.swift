import AppKit

// Quick Look renders SVG with an opaque white background. This script clips
// the result to the squircle so the PNG used in the UI has real transparency.
// Usage: swift render_icon.swift <input.png> <output.png>

let args = CommandLine.arguments
guard args.count >= 3 else {
    fputs("usage: render_icon.swift <input.png> <output.png>\n", stderr)
    exit(1)
}

guard let image = NSImage(contentsOfFile: args[1]),
      let rep = image.representations.first as? NSBitmapImageRep,
      let data = rep.bitmapData else {
    fputs("Could not read input image\n", stderr)
    exit(1)
}

let width = rep.pixelsWide
let height = rep.pixelsHigh
let bytesPerRow = rep.bytesPerRow
let samples = rep.samplesPerPixel
guard samples == 4 else {
    fputs("Expected 4 samples per pixel, got \(samples)\n", stderr)
    exit(1)
}

// Corner radius of the squircle in the 1024x1024 SVG.
let radius: CGFloat = 228

for y in 0..<height {
    for x in 0..<width {
        let cx = min(max(CGFloat(x), radius), CGFloat(width) - radius)
        let cy = min(max(CGFloat(y), radius), CGFloat(height) - radius)
        let dx = CGFloat(x) - cx
        let dy = CGFloat(y) - cy
        let inside = dx * dx + dy * dy <= radius * radius

        if !inside {
            let index = y * bytesPerRow + x * 4
            data[index] = 0
            data[index + 1] = 0
            data[index + 2] = 0
            data[index + 3] = 0
        }
    }
}

guard let png = rep.representation(using: .png, properties: [:]) else {
    fputs("Could not encode PNG\n", stderr)
    exit(1)
}

do {
    try png.write(to: URL(fileURLWithPath: args[2]))
} catch {
    fputs("Could not write output: \(error)\n", stderr)
    exit(1)
}
