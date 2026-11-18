import AppKit

/// Monochrome menu-bar icons, one per app. macOS tints them to match the menu bar
/// (they're template images), so they're never coloured.
///
/// To use your own icon, add a black-on-transparent PNG or PDF named after the app
/// (see `Editor.iconName`) to either folder below and reopen Editally:
///   ~/Library/Application Support/Editally/Icons/   (no rebuild needed)
///   Resources/MenuBarIcons/                          (bundled into the app by build-app.command)
/// Without one, a small lettered badge is drawn.
enum MenuBarIcon {
    static let height: CGFloat = 16
    private static var cache: [String: NSImage] = [:]

    /// `active` is true while time is being counted: a solid badge, or a custom icon at
    /// full strength. Otherwise an outlined badge, or the custom icon dimmed.
    static func image(for editor: Editor, active: Bool) -> NSImage {
        let cacheKey = "\(editor.iconName)-\(active)"
        if let cached = cache[cacheKey] { return cached }
        let image = customImage(for: editor, active: active) ?? badge(for: editor, active: active)
        cache[cacheKey] = image
        return image
    }

    static var userIconFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Editally/Icons", isDirectory: true)
    }

    // MARK: Custom icons

    private static func customImage(for editor: Editor, active: Bool) -> NSImage? {
        var candidates: [URL] = []
        for ext in ["pdf", "png"] {
            candidates.append(userIconFolder.appendingPathComponent("\(editor.iconName).\(ext)"))
        }
        for ext in ["pdf", "png"] {
            if let url = Bundle.main.url(forResource: editor.iconName, withExtension: ext, subdirectory: "MenuBarIcons") {
                candidates.append(url)
            }
        }
        guard let url = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }),
              let source = NSImage(contentsOf: url), source.size.height > 0 else { return nil }

        let size = NSSize(width: (source.size.width / source.size.height * height).rounded(), height: height)
        return render(size: size) { rect in
            source.draw(in: rect, from: .zero, operation: .sourceOver, fraction: active ? 1 : 0.45)
        }
    }

    // MARK: Built-in badges

    private static func letters(for editor: Editor) -> String {
        switch editor {
        case .resolve: return "DR"
        case .premiere: return "Pr"
        case .afterEffects: return "Ae"
        case .photoshop: return "Ps"
        case .lightroomClassic: return "LrC"
        case .lightroom: return "Lr"
        }
    }

    private static func badge(for editor: Editor, active: Bool) -> NSImage {
        let text = NSAttributedString(string: letters(for: editor), attributes: [
            .font: NSFont.systemFont(ofSize: 9.5, weight: .bold),
            .foregroundColor: NSColor.black,
        ])
        let textSize = text.size()
        let size = NSSize(width: ceil(textSize.width) + 8, height: height)
        return render(size: size) { rect in
            let box = rect.insetBy(dx: 0.75, dy: 1.75)
            let path = NSBezierPath(roundedRect: box, xRadius: 3, yRadius: 3)
            let origin = NSPoint(x: rect.midX - textSize.width / 2, y: rect.midY - textSize.height / 2)
            NSColor.black.set()
            if active {
                path.fill()
                // Knock the letters out of the solid badge.
                NSGraphicsContext.current?.cgContext.setBlendMode(.destinationOut)
                text.draw(at: origin)
                NSGraphicsContext.current?.cgContext.setBlendMode(.normal)
            } else {
                path.lineWidth = 1.25
                path.stroke()
                text.draw(at: origin)
            }
        }
    }

    // MARK: Drawing

    /// Draws into a 2x bitmap so the icon is sharp on Retina displays.
    private static func render(size: NSSize, _ draw: (CGRect) -> Void) -> NSImage {
        let scale: CGFloat = 2
        let image = NSImage(size: size)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                                         pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return image }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.cgContext.scaleBy(x: scale, y: scale)
        draw(CGRect(origin: .zero, size: size))
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        rep.size = size
        image.addRepresentation(rep)
        image.isTemplate = true
        return image
    }
}
