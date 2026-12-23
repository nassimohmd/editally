import AppKit

/// Trimtime's monochrome menu-bar icon: the app's glyph, drawn as a template image so macOS
/// tints it to match the menu bar. It looks the same whether or not time is being counted;
/// the menu itself shows what's being tracked.
///
/// To use your own icon, add a black-on-transparent `trimtime.pdf` or `trimtime.png` to
///   ~/Library/Application Support/Trimtime/Icons/   (no rebuild needed)
/// and reopen Trimtime. The bundled one is Resources/MenuBarIcons/trimtime.png.
enum MenuBarIcon {
    static let height: CGFloat = 18
    static let image: NSImage = render()

    static var userIconFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Trimtime/Icons", isDirectory: true)
    }

    private static func source() -> NSImage? {
        var candidates = ["pdf", "png"].map { userIconFolder.appendingPathComponent("trimtime.\($0)") }
        for ext in ["pdf", "png"] {
            if let url = Bundle.main.url(forResource: "trimtime", withExtension: ext, subdirectory: "MenuBarIcons") {
                candidates.append(url)
            }
        }
        guard let url = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }),
              let image = NSImage(contentsOf: url), image.size.height > 0 else { return nil }
        return image
    }

    private static func render() -> NSImage {
        guard let source = source() else {
            // Bundle without the glyph (e.g. a bare `swift run`): fall back to a system symbol.
            let symbol = NSImage(systemSymbolName: "timer",
                                 accessibilityDescription: "Trimtime") ?? NSImage()
            symbol.isTemplate = true
            return symbol
        }
        let size = NSSize(width: (source.size.width / source.size.height * height).rounded(), height: height)
        let scale: CGFloat = 2
        let image = NSImage(size: size)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                                         pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return image }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        context.cgContext.scaleBy(x: scale, y: scale)
        source.draw(in: CGRect(origin: .zero, size: size), from: .zero, operation: .sourceOver, fraction: 1)
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        rep.size = size
        image.addRepresentation(rep)
        image.isTemplate = true
        image.accessibilityDescription = "Trimtime"
        return image
    }
}
