import AppKit

@main struct RenderIcon {
    @MainActor static func main() throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for size in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let pixels = size * scale
                let image = AppIcon.image(size: CGFloat(pixels))
                let bitmap = NSBitmapImageRep(data: image.tiffRepresentation!)!
                let data = bitmap.representation(using: .png, properties: [:])!
                let name = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
                try data.write(to: directory.appendingPathComponent(name))
            }
        }
    }
}
