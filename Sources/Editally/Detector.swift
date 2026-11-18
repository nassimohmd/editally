import AppKit
import ApplicationServices
import Darwin

/// The apps we track. Matching is by bundle ID prefix, because Adobe stamps the release
/// year into theirs (`com.adobe.PremierePro.26`) and helper processes (AutoFill,
/// Open/Save panels) borrow the app's display name.
/// `rawValue` is stored in the database; never rename one.
enum Editor: String, CaseIterable, Identifiable {
    case resolve = "DaVinci Resolve"
    case premiere = "Premiere Pro"
    case afterEffects = "After Effects"
    case photoshop = "Photoshop"
    case lightroomClassic = "Lightroom Classic"
    case lightroom = "Lightroom"

    var id: String { rawValue }

    var bundleIDPrefix: String {
        switch self {
        case .resolve: return "com.blackmagic-design.davinciresolve"
        case .premiere: return "com.adobe.premierepro"
        case .afterEffects: return "com.adobe.aftereffects"
        case .photoshop: return "com.adobe.photoshop"
        case .lightroomClassic: return "com.adobe.lightroomclassic"
        case .lightroom: return "com.adobe.lightroomcc"
        }
    }

    /// Background companions Adobe installs next to the real apps. They share the
    /// bundle ID prefix but are never the app you're working in.
    private static let companionMarkers = ["renderengine", "helper", "crashreporter"]

    static func match(_ app: NSRunningApplication) -> Editor? { match(bundleID: app.bundleIdentifier) }

    static func match(bundleID: String?) -> Editor? {
        let bid = (bundleID ?? "").lowercased()
        guard !bid.isEmpty, !companionMarkers.contains(where: { bid.contains($0) }) else { return nil }
        return allCases.first { bid.hasPrefix($0.bundleIDPrefix) }
    }

    var shortName: String {
        switch self {
        case .resolve: return "Resolve"
        case .premiere: return "Premiere"
        case .afterEffects: return "After Effects"
        case .photoshop: return "Photoshop"
        case .lightroomClassic: return "Lightroom Classic"
        case .lightroom: return "Lightroom"
        }
    }

    /// Premiere and After Effects projects are read through the Accessibility API.
    var needsAccessibility: Bool { self == .premiere || self == .afterEffects }

    /// Photoshop and Lightroom are tracked as time in the app, not per document.
    var tracksAppOnly: Bool { self == .photoshop || self == .lightroomClassic || self == .lightroom }

    /// File-name stem for a custom menu-bar icon (see Resources/MenuBarIcons/README.md).
    var iconName: String {
        switch self {
        case .resolve: return "resolve"
        case .premiere: return "premiere"
        case .afterEffects: return "aftereffects"
        case .photoshop: return "photoshop"
        case .lightroomClassic: return "lightroom-classic"
        case .lightroom: return "lightroom"
        }
    }

    static func shortName(for raw: String) -> String { Editor(rawValue: raw)?.shortName ?? raw }

    // MARK: Installed apps

    private static var installedCache: Set<Editor>?

    /// Whether the app is in /Applications or ~/Applications, or one folder below
    /// (Adobe nests its apps: /Applications/Adobe Premiere Pro 2026/…). Scanned once.
    var isInstalled: Bool { Editor.installed().contains(self) }

    static func installed() -> Set<Editor> {
        if let installedCache { return installedCache }
        let fm = FileManager.default
        var bundles: [String] = []
        for root in ["/Applications", ("~/Applications" as NSString).expandingTildeInPath] {
            guard let entries = try? fm.contentsOfDirectory(atPath: root) else { continue }
            for entry in entries {
                let path = (root as NSString).appendingPathComponent(entry)
                if entry.hasSuffix(".app") {
                    bundles.append(path)
                } else if let nested = try? fm.contentsOfDirectory(atPath: path) {
                    bundles += nested.filter { $0.hasSuffix(".app") }.map { (path as NSString).appendingPathComponent($0) }
                }
            }
        }
        var found = Set<Editor>()
        for path in bundles {
            guard let plist = NSDictionary(contentsOfFile: path + "/Contents/Info.plist"),
                  let editor = match(bundleID: plist["CFBundleIdentifier"] as? String) else { continue }
            found.insert(editor)
        }
        // A running app counts even if it lives somewhere unusual.
        for app in NSWorkspace.shared.runningApplications { if let e = match(app) { found.insert(e) } }
        installedCache = found
        return found
    }
}

struct DetectedProject: Equatable {
    /// Stable identity: a file path, or the Resolve project folder.
    var key: String
    var name: String
    /// True when only a name was available (no path). The tracker then reuses an
    /// existing project with the same name so one project doesn't split in two.
    var nameOnly: Bool
}

/// What the tracker learned about the editor in front. `project` is nil when the
/// editor is open but no project is (Resolve's Project Manager, Premiere's home screen).
struct Detection: Equatable {
    var editor: Editor
    var project: DetectedProject?
    /// Why the project couldn't be read, when we know. Shown as one quiet line in the menu.
    var problem: String?
}

enum Detector {
    // MARK: Permissions

    static func accessibilityTrusted(prompt: Bool) -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([key: prompt] as CFDictionary)
    }

    // MARK: Idle

    /// Seconds since the last keyboard, mouse or trackpad event. Needs no permission.
    static func idleSeconds() -> TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }

    // MARK: Detection

    static func detectFrontmost() -> Detection? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              let editor = Editor.match(app) else { return nil }
        let pid = app.processIdentifier
        switch editor {
        case .resolve:
            return resolveDetection(pid: pid)
        case .premiere, .afterEffects:
            let project = adobeProject(pid: pid, ext: editor == .premiere ? "prproj" : "aep")
            let problem = project == nil && !accessibilityTrusted(prompt: false)
                ? "Accessibility is off, so \(editor.shortName)'s project can't be read" : nil
            return Detection(editor: editor, project: project, problem: problem)
        case .photoshop, .lightroomClassic, .lightroom:
            return Detection(editor: editor, project: appProject(editor))
        }
    }

    /// Photoshop and Lightroom: one project per app.
    static func appProject(_ editor: Editor) -> DetectedProject {
        DetectedProject(key: "app:" + editor.iconName, name: editor.rawValue, nameOnly: false)
    }

    // MARK: Resolve

    /// Window titles Resolve shows when no project is in front.
    private static let resolveNonProjectTitles: Set<String> = [
        "", "DaVinci Resolve", "DaVinci Resolve Studio", "Project Manager", "Preferences",
    ]

    /// Resolve's placeholder project. It appears briefly while another project loads or a
    /// modal task runs, and after a project is closed, so it never counts as a project.
    static func isUntitledResolveProject(_ name: String) -> Bool {
        name.range(of: #"^Untitled Project( \d+)?$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func resolveDetection(pid: pid_t) -> Detection {
        let files = openFilePaths(pid: pid)
        let project = resolveProject(pid: pid, openFiles: files)
        var problem: String?
        if project == nil && files.isEmpty && !accessibilityTrusted(prompt: false) {
            problem = "Can't read Resolve's open project. Allowing Accessibility may help"
        }
        return Detection(editor: .resolve, project: project, problem: problem)
    }

    /// Resolve keeps the open project's Project.db open; its folder name is the project name.
    /// The window title is checked first: when it says "Project Manager", no project counts as open.
    static func resolveProject(pid: pid_t, openFiles: [String]) -> DetectedProject? {
        let titles = windowTitles(pid: pid)
        let focused = focusedWindowTitle(pid: pid)
        if let focused, focused == "Project Manager" { return nil }

        let folders = openFiles.filter { $0.hasSuffix("/Project.db") && $0.contains("/Projects/") }
            .map { ($0 as NSString).deletingLastPathComponent }
        if !folders.isEmpty {
            // While a project loads, Resolve can have the placeholder open as well; skip it.
            guard let folder = folders.first(where: { !isUntitledResolveProject(($0 as NSString).lastPathComponent) })
            else { return nil }
            return DetectedProject(key: "resolve:" + folder, name: (folder as NSString).lastPathComponent, nameOnly: false)
        }
        let candidates = [focused].compactMap { $0 } + titles
        if let title = candidates.first(where: { !resolveNonProjectTitles.contains($0) }) {
            if isUntitledResolveProject(title) { return nil }
            return DetectedProject(key: "resolve-title:" + title, name: title, nameOnly: true)
        }
        return nil
    }

    // MARK: Premiere / After Effects

    /// Premiere's window title is the full .prproj path; After Effects exposes the .aep path
    /// as the window's AXDocument and its file name as the title.
    static func adobeProject(pid: pid_t, ext: String) -> DetectedProject? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1.0)
        var candidates: [String] = []
        for window in [axElement(app, kAXFocusedWindowAttribute), axElement(app, kAXMainWindowAttribute)].compactMap({ $0 }) {
            if let doc = axString(window, kAXDocumentAttribute) { candidates.append(doc) }
            if let title = axString(window, kAXTitleAttribute) { candidates.append(title) }
        }
        candidates += windowTitles(pid: pid)

        var nameOnlyMatch: DetectedProject?
        for raw in candidates {
            var s = raw.trimmingCharacters(in: .whitespaces)
            if s.hasPrefix("file://"), let url = URL(string: s) { s = url.path }
            s = s.trimmingCharacters(in: CharacterSet(charactersIn: "* "))   // unsaved markers
            guard s.lowercased().hasSuffix("." + ext) else { continue }
            let file = (s as NSString).lastPathComponent
            let name = (file as NSString).deletingPathExtension
            if s.hasPrefix("/") { return DetectedProject(key: s, name: name, nameOnly: false) }
            if nameOnlyMatch == nil { nameOnlyMatch = DetectedProject(key: "\(ext):\(file)", name: name, nameOnly: true) }
        }
        return nameOnlyMatch
    }

    // MARK: Accessibility helpers

    static func axElement(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    static func axString(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let value else { return nil }
        if let s = value as? String { return s }
        if let u = value as? URL { return u.path }
        return nil
    }

    static func focusedWindowTitle(pid: pid_t) -> String? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1.0)
        guard let window = axElement(app, kAXFocusedWindowAttribute) else { return nil }
        return axString(window, kAXTitleAttribute)
    }

    static func windowTitles(pid: pid_t) -> [String] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1.0)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return [] }
        return windows.compactMap { axString($0, kAXTitleAttribute) }
    }

    // MARK: Open files (same data lsof shows, without spawning lsof)

    static func openFilePaths(pid: pid_t) -> [String] {
        let bufferSize = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard bufferSize > 0 else { return [] }
        let stride = MemoryLayout<proc_fdinfo>.stride
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(bufferSize) / stride)
        let used = fds.withUnsafeMutableBytes { buf in
            proc_pidinfo(pid, PROC_PIDLISTFDS, 0, buf.baseAddress, Int32(buf.count))
        }
        guard used > 0 else { return [] }

        var paths: [String] = []
        for fd in fds.prefix(Int(used) / stride) where fd.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) {
            var info = vnode_fdinfowithpath()
            let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEPATHINFO, &info, size) == size else { continue }
            let path = withUnsafeBytes(of: &info.pvip.vip_path) { raw in
                String(cString: raw.bindMemory(to: CChar.self).baseAddress!)
            }
            if !path.isEmpty { paths.append(path) }
        }
        return paths
    }
}

/// A short hint telling same-named projects apart: the folder they live in.
func locationHint(forKey key: String) -> String? {
    if key.hasPrefix("resolve:") {
        let folder = String(key.dropFirst("resolve:".count))
        let parent = ((folder as NSString).deletingLastPathComponent as NSString).lastPathComponent
        return parent == "Projects" ? nil : parent   // Resolve project-library folder, if any
    }
    guard key.hasPrefix("/") else { return nil }
    return ((key as NSString).deletingLastPathComponent as NSString).lastPathComponent
}
