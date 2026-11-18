import AppKit
import ApplicationServices
import Darwin

/// The editors we track. Matching is by bundle ID prefix, because helper
/// processes (AutoFill, Open/Save panels) borrow the editor's display name.
enum Editor: String, CaseIterable {
    case resolve = "DaVinci Resolve"
    case premiere = "Premiere Pro"
    case afterEffects = "After Effects"

    static func match(_ app: NSRunningApplication) -> Editor? {
        let bid = (app.bundleIdentifier ?? "").lowercased()
        if bid.hasPrefix("com.blackmagic-design.davinciresolve") { return .resolve }
        if bid.hasPrefix("com.adobe.premierepro") { return .premiere }
        if bid.hasPrefix("com.adobe.aftereffects") { return .afterEffects }
        return nil
    }

    var shortName: String {
        switch self {
        case .resolve: return "Resolve"
        case .premiere: return "Premiere"
        case .afterEffects: return "After Effects"
        }
    }

    static func shortName(for raw: String) -> String { Editor(rawValue: raw)?.shortName ?? raw }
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
        case .resolve: return Detection(editor: editor, project: resolveProject(pid: pid))
        case .premiere: return Detection(editor: editor, project: adobeProject(pid: pid, ext: "prproj"))
        case .afterEffects: return Detection(editor: editor, project: adobeProject(pid: pid, ext: "aep"))
        }
    }

    // MARK: Resolve

    /// Window titles Resolve shows when no project is in front.
    private static let resolveNonProjectTitles: Set<String> = [
        "", "DaVinci Resolve", "DaVinci Resolve Studio", "Project Manager", "Preferences",
    ]

    /// Resolve keeps the open project's Project.db open; its folder name is the project name.
    /// The window title is checked first: when it says "Project Manager", no project counts as open.
    static func resolveProject(pid: pid_t) -> DetectedProject? {
        let titles = windowTitles(pid: pid)
        let focused = focusedWindowTitle(pid: pid)
        if let focused, focused == "Project Manager" { return nil }

        for path in openFilePaths(pid: pid) where path.hasSuffix("/Project.db") && path.contains("/Projects/") {
            let folder = (path as NSString).deletingLastPathComponent
            return DetectedProject(key: "resolve:" + folder, name: (folder as NSString).lastPathComponent, nameOnly: false)
        }
        let candidates = [focused].compactMap { $0 } + titles
        if let title = candidates.first(where: { !resolveNonProjectTitles.contains($0) }) {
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
