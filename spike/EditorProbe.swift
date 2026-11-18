// EditorProbe — spike for the open-source editor time tracker.
// Prints, every 2 seconds, everything macOS exposes about running video editors
// (DaVinci Resolve, Premiere Pro, After Effects), so we can confirm which
// detection methods actually work on this Mac before building the real app.
//
// Build: swiftc -O EditorProbe.swift -o editor-probe
// Run:   ./editor-probe --seconds 30          (prompts for Accessibility once)
//        ./editor-probe --seconds 30 --no-prompt
//        ./editor-probe --seconds 30 --no-ae   (skip the After Effects AppleScript query)

import AppKit
import ApplicationServices
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)

// MARK: - Arguments

let args = CommandLine.arguments
var seconds = 30.0
if let i = args.firstIndex(of: "--seconds"), i + 1 < args.count, let s = Double(args[i + 1]) {
    seconds = s
}
let interval = 2.0
let noPrompt = args.contains("--no-prompt")
let skipAE = args.contains("--no-ae")

// MARK: - Editors

enum Editor: String {
    case resolve = "DaVinci Resolve"
    case premiere = "Premiere Pro"
    case afterEffects = "After Effects"
}

func editor(for app: NSRunningApplication) -> Editor? {
    // Match on bundle ID only: helper processes (AutoFill, Open/Save panels) borrow the editor's name.
    let bid = (app.bundleIdentifier ?? "").lowercased()
    if bid.hasPrefix("com.blackmagic-design.davinciresolve") { return .resolve }
    if bid.hasPrefix("com.adobe.premierepro") { return .premiere }
    if bid.hasPrefix("com.adobe.aftereffects") { return .afterEffects }
    return nil
}

// MARK: - Accessibility (window titles)

func axTrusted(prompt: Bool) -> Bool {
    let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
    return AXIsProcessTrustedWithOptions([key: prompt] as CFDictionary)
}

func axString(_ element: AXUIElement, _ attribute: String) -> String? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
          let value else { return nil }
    if let s = value as? String { return s }
    if let u = value as? URL { return u.path }
    return nil
}

struct WindowInfo {
    var focusedTitle: String?
    var focusedDocument: String?
    var mainTitle: String?
    var allTitles: [String] = []
    var error: String?
}

func axWindowInfo(pid: pid_t) -> WindowInfo {
    var info = WindowInfo()
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 1.0)

    var focused: CFTypeRef?
    let r = AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &focused)
    if r == .success, let focused {
        let w = focused as! AXUIElement
        info.focusedTitle = axString(w, kAXTitleAttribute as String)
        info.focusedDocument = axString(w, kAXDocumentAttribute as String)
    } else if r != .noValue {
        info.error = "focused window: AXError \(r.rawValue)"
    }

    var main: CFTypeRef?
    if AXUIElementCopyAttributeValue(app, kAXMainWindowAttribute as CFString, &main) == .success, let main {
        info.mainTitle = axString(main as! AXUIElement, kAXTitleAttribute as String)
    }

    var windows: CFTypeRef?
    if AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windows) == .success,
       let list = windows as? [AXUIElement] {
        for w in list {
            if let t = axString(w, kAXTitleAttribute as String), !t.isEmpty { info.allTitles.append(t) }
        }
    }
    return info
}

// MARK: - Open project files (what lsof sees; the real app will use proc_pidinfo)

func openProjectFiles(pid: pid_t) -> [String] {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
    p.arguments = ["-n", "-P", "-Fn", "-p", String(pid)]
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return ["<lsof failed: \(error.localizedDescription)>"] }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()

    let suffixes = [".prproj", ".aep", ".aepx", ".drp", "project.db"]
    var seen = Set<String>()
    var result: [String] = []
    for line in String(decoding: data, as: UTF8.self).split(separator: "\n") where line.hasPrefix("n") {
        let path = String(line.dropFirst())
        let lower = path.lowercased()
        if suffixes.contains(where: { lower.hasSuffix($0) }), !seen.contains(path) {
            seen.insert(path)
            result.append(path)
        }
    }
    return result
}

// MARK: - After Effects via AppleScript DoScript

func aeProject(bundleID: String) -> String {
    let source = """
    with timeout of 3 seconds
        tell application id "\(bundleID)" to DoScript "app.project.file ? app.project.file.fsName : 'UNSAVED'"
    end timeout
    """
    guard let script = NSAppleScript(source: source) else { return "<could not create script>" }
    var error: NSDictionary?
    let result = script.executeAndReturnError(&error)
    if let error {
        let number = error[NSAppleScript.errorNumber] ?? "?"
        let message = error[NSAppleScript.errorMessage] ?? ""
        return "<error \(number): \(message)>"
    }
    return result.stringValue ?? "<no string result>"
}

// MARK: - Resolve project library on disk

func newestResolveProjectDB() -> String? {
    let support = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Blackmagic Design/DaVinci Resolve")
    var best: (url: URL, date: Date)?
    for folder in ["Resolve Project Library", "Resolve Disk Database"] {
    guard let walker = FileManager.default.enumerator(
        at: support.appendingPathComponent(folder), includingPropertiesForKeys: [.contentModificationDateKey]) else { continue }
    for case let url as URL in walker where url.lastPathComponent == "Project.db" {
        let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        if best == nil || date > best!.date { best = (url, date) }
    }
    }
    guard let best else { return nil }
    let ago = Int(Date().timeIntervalSince(best.date))
    return "\(best.url.deletingLastPathComponent().lastPathComponent) — modified \(ago)s ago — \(best.url.path)"
}

// MARK: - Idle

func idleSeconds() -> Double {
    CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
}

// MARK: - Main loop

let clock = DateFormatter()
clock.dateFormat = "HH:mm:ss"

print("EditorProbe — macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
let trusted = axTrusted(prompt: !noPrompt)
print("Accessibility trusted: \(trusted)\(trusted ? "" : "  (grant it in System Settings > Privacy & Security > Accessibility, then rerun)")")
print("Running for \(Int(seconds))s, sampling every \(Int(interval))s\n")

let end = Date().addingTimeInterval(seconds)
while Date() < end {
    RunLoop.main.run(until: Date().addingTimeInterval(interval))

    let now = clock.string(from: Date())
    let front = NSWorkspace.shared.frontmostApplication
    let frontPID = front?.processIdentifier ?? -1
    print("[\(now)] front: \(front?.localizedName ?? "?") [\(front?.bundleIdentifier ?? "?")]  idle: \(String(format: "%.0f", idleSeconds()))s")

    let editors = NSWorkspace.shared.runningApplications.compactMap { app -> (NSRunningApplication, Editor)? in
        guard let e = editor(for: app) else { return nil }
        return (app, e)
    }
    if editors.isEmpty { print("  no editors running"); continue }

    for (app, kind) in editors {
        let pid = app.processIdentifier
        print("  \(kind.rawValue)\(pid == frontPID ? " (FRONT)" : "") — \(app.localizedName ?? "?") [\(app.bundleIdentifier ?? "?")] pid \(pid)")

        if trusted {
            let w = axWindowInfo(pid: pid)
            print("    AX focused title : \(w.focusedTitle ?? "nil")")
            print("    AX main title    : \(w.mainTitle ?? "nil")")
            print("    AX document      : \(w.focusedDocument ?? "nil")")
            print("    AX all titles    : \(w.allTitles.isEmpty ? "[]" : w.allTitles.joined(separator: " | "))")
            if let e = w.error { print("    AX error         : \(e)") }
        } else {
            print("    AX               : not trusted")
        }

        let files = openProjectFiles(pid: pid)
        print("    open project files: \(files.isEmpty ? "none" : files.joined(separator: " | "))")

        switch kind {
        case .afterEffects where !skipAE:
            print("    AE DoScript      : \(aeProject(bundleID: app.bundleIdentifier ?? "com.adobe.AfterEffects"))")
        case .resolve:
            print("    newest Project.db: \(newestResolveProjectDB() ?? "not found")")
        default:
            break
        }
    }
    print("")
}
print("Done.")
