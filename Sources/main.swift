import AppKit
import SwiftUI
import Carbon.HIToolbox

let releasesURL = URL(string: "https://github.com/biplav00/stashboard/releases/latest")!

/// Borderless panels refuse key status by default; we need it for typing in search.
final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// Keeps the whole panel inside the screen's visible area (clear of the menu bar and Dock).
func clamped(_ o: NSPoint, size: NSSize, in vf: NSRect) -> NSPoint {
    NSPoint(x: min(max(o.x, vf.minX), vf.maxX - size.width), y: min(max(o.y, vf.minY), vf.maxY - size.height))
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let store = Store()
    var statusItem: NSStatusItem!
    var panel: KeyPanel!
    var lastChange = NSPasteboard.general.changeCount
    var previousApp: NSRunningApplication?
    var hotKeyRef: EventHotKeyRef?

    func applicationDidFinishLaunching(_ n: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = menuBarGlyph()
        statusItem.button?.setAccessibilityLabel("Stashboard")
        let menu = NSMenu()
        func item(_ title: String, _ action: Selector, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command) {
            let i = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            i.target = self
        }
        item("Show History", #selector(show), "v", [.command, .shift])
        item("Clear History", #selector(clear))
        menu.addItem(.separator())
        item("About Stashboard", #selector(about))
        item("Check for Updates…", #selector(checkForUpdates))
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Stashboard", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu

        panel = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 380, height: 500),
                         styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.delegate = self

        // shortcut: polling is the only public way to watch NSPasteboard; 0.5s is cheap.
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.poll() }
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, self.panel.isKeyWindow else { return e }
            return self.handleKey(e) ? nil : e
        }
        // Dragging anywhere moves the panel; ⌥-drag is left to SwiftUI so a clip row can be dragged out.
        // Done by hand because AppKit's move-by-background loses to the rows' drag handler.
        var moveFrom: (mouse: NSPoint, origin: NSPoint, moving: Bool)?
        NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged]) { [weak self] e in
            guard let self, e.window === self.panel else { return e }
            if e.type == .leftMouseDown {
                // The right edge is left free for the overlay scroll bar, which hit-testing can't see.
                let free = e.modifierFlags.contains(.option) || e.locationInWindow.x > self.panel.frame.width - 16
                moveFrom = free ? nil : (NSEvent.mouseLocation, self.panel.frame.origin, false)
                return e
            }
            guard let m = moveFrom else { return e }
            let p = NSEvent.mouseLocation, dx = p.x - m.mouse.x, dy = p.y - m.mouse.y
            // A few points of slack so a shaky click stays a click instead of nudging the window.
            guard m.moving || hypot(dx, dy) > 4 else { return e }
            moveFrom?.moving = true
            let vf = self.panel.screen?.visibleFrame ?? NSScreen.main!.visibleFrame
            self.panel.setFrameOrigin(clamped(NSPoint(x: m.origin.x + dx, y: m.origin.y + dy), size: self.panel.frame.size, in: vf))
            return nil
        }
        registerHotKey()
        // Needed to auto-paste (simulated ⌘V). Without it items are only copied.
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }

    /// One-colour template icon, so macOS tints it for light/dark menu bars.
    func menuBarGlyph() -> NSImage {
        let img = NSImage(size: NSSize(width: 16, height: 16), flipped: true) { _ in
            NSColor.black.withAlphaComponent(0.55).setStroke()
            let back = NSBezierPath(roundedRect: NSRect(x: 5, y: 2, width: 9, height: 6.5), xRadius: 1.5, yRadius: 1.5)
            back.lineWidth = 1.2
            back.stroke()
            NSColor.black.setFill()
            NSBezierPath(roundedRect: NSRect(x: 2, y: 5.5, width: 9, height: 7), xRadius: 1.5, yRadius: 1.5).fill()
            return true
        }
        img.isTemplate = true
        return img
    }

    func poll() {
        let pb = NSPasteboard.general
        guard pb.changeCount != lastChange else { return }
        lastChange = pb.changeCount
        // Password managers mark secrets with these (nspasteboard.org convention): never store them.
        let skip = ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType"].map { NSPasteboard.PasteboardType($0) }
        if pb.types?.contains(where: skip.contains) == true { return }
        guard let s = pb.string(forType: .string), !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        store.add(s, app: NSWorkspace.shared.frontmostApplication?.localizedName)
    }

    func registerHotKey() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, ctx in
            Unmanaged<AppDelegate>.fromOpaque(ctx!).takeUnretainedValue().show()
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), nil)
        RegisterEventHotKey(UInt32(kVK_ANSI_V), UInt32(cmdKey | shiftKey),
                            EventHotKeyID(signature: 0x5354_4842, id: 1), GetApplicationEventTarget(), 0, &hotKeyRef)
    }

    func handleKey(_ e: NSEvent) -> Bool {
        let v = store.visible
        let i = v.firstIndex { $0.id == store.selection }
        let current = i.map { v[$0] }
        let code = Int(e.keyCode), cmd = e.modifierFlags.contains(.command)
        // Help covers the top rows: the first row key only closes it, so nothing hidden gets acted on.
        let rowKey = [kVK_DownArrow, kVK_UpArrow, kVK_Return, kVK_ANSI_KeypadEnter].contains(code)
            || (cmd && [kVK_Delete, kVK_ANSI_P].contains(code))
        if rowKey && store.showHelp { store.showHelp = false; return true }
        switch code {
        case kVK_DownArrow where !v.isEmpty: store.selection = v[min((i ?? -1) + 1, v.count - 1)].id
        case kVK_UpArrow where !v.isEmpty: store.selection = v[max((i ?? 1) - 1, 0)].id
        case kVK_Return, kVK_ANSI_KeypadEnter: if let current { paste(current) }
        case kVK_Escape:
            if store.showHelp { store.showHelp = false } else if store.confirmClear { store.confirmClear = false } else { dismiss() }
        // ⌘⌫ only, never on key repeat: a held key must not wipe several clips.
        // While searching it stays the field's "delete to line start".
        case kVK_Delete where cmd && store.query.isEmpty && !e.isARepeat: if let current { store.remove(current.id) }
        case kVK_ANSI_P where cmd: if let current { store.togglePin(current.id) }
        default: return false
        }
        return true
    }

    @objc func show() {
        if panel.isVisible { return dismiss() }
        let front = NSWorkspace.shared.frontmostApplication
        if front != NSRunningApplication.current { previousApp = front }
        store.query = ""
        store.showHelp = false
        store.selection = store.visible.first?.id
        // Fresh hosting view each time so the search field gets focus on appear.
        panel.contentView = NSHostingView(rootView: PanelView(
            store: store,
            act: { [weak self] clip, action in self?.perform(action, on: clip) },
            clearAll: { [weak self] in self?.store.clearUnpinned() }))

        let m = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(m, $0.frame, false) } ?? NSScreen.main!
        let size = panel.frame.size
        panel.setFrameOrigin(clamped(NSPoint(x: m.x, y: m.y - size.height), size: size, in: screen.visibleFrame))
        panel.makeKeyAndOrderFront(nil)
        panel.invalidateShadow()
    }

    func perform(_ action: Action, on clip: Clip) {
        switch action {
        case .select: store.selection = clip.id
        case .paste: paste(clip)
        case .pin: store.togglePin(clip.id)
        case .delete: store.remove(clip.id)
        }
    }

    func dismiss() {
        panel.orderOut(nil)
        previousApp?.activate()
    }

    func windowDidResignKey(_ n: Notification) { panel.orderOut(nil) }

    @objc func clear() { store.clearUnpinned() }

    @objc func about() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(nil)
    }

    @objc func checkForUpdates() { NSWorkspace.shared.open(releasesURL) }

    func paste(_ clip: Clip) {
        // shortcut: plain text only (formatting/images dropped); store NSPasteboardItems if rich content is needed.
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(clip.text, forType: .string)
        lastChange = pb.changeCount  // our own write: don't record it as a new copy
        store.add(clip.text, app: clip.app)
        dismiss()
        guard AXIsProcessTrusted() else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            let src = CGEventSource(stateID: .combinedSessionState)
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: down)
                e?.flags = .maskCommand
                e?.post(tap: .cghidEventTap)
            }
        }
    }
}

if CommandLine.arguments.contains("--selftest") {
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    var c = adding("a", app: "X", to: [], now: t0)
    c = adding("b", app: "Y", to: c, now: t0 + 1)
    assert(c.map(\.text) == ["b", "a"])
    c = adding("a", app: nil, to: c, now: t0 + 2)
    assert(c.map(\.text) == ["a", "b"] && c[0].app == "X", "re-copy moves to top, no duplicate")
    c[1].pinned = true
    assert(ordered(c).map(\.text) == ["b", "a"], "pinned first")
    var many = c
    for n in 0..<(maxRecent + 10) { many = adding("\(n)", app: nil, to: many, now: t0 + 10 + Double(n)) }
    assert(many.filter { !$0.pinned }.count == maxRecent && many[0].text == "b", "cap applies to unpinned only")

    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("stashboard-selftest-\(UUID()).json")
    let s1 = Store(url: tmp); s1.clips = c
    assert(Store(url: tmp).clips == c, "history persists")
    s1.clearUnpinned()
    assert(s1.clips.map(\.text) == ["b"], "clear keeps pinned")
    let vf = NSRect(x: 0, y: 0, width: 1000, height: 800), sz = NSSize(width: 380, height: 500)
    assert(clamped(NSPoint(x: 900, y: 700), size: sz, in: vf) == NSPoint(x: 620, y: 300), "panel kept on screen")
    assert(clamped(NSPoint(x: -50, y: -50), size: sz, in: vf) == .zero, "panel kept on screen")
    try? "garbage".write(to: tmp, atomically: true, encoding: .utf8)
    assert(Store(url: tmp).clips.isEmpty && FileManager.default.fileExists(atPath: tmp.path + ".bak"), "corrupt file kept aside")

    assert(kind(of: "https://x.com/a") == .url && kind(of: "#8B5CF6") == .color)
    assert(kind(of: "git status") == .code && kind(of: "Thanks! See you") == .text)
    assert(ago(t0, now: t0 + 30) == "Just now" && ago(t0, now: t0 + 240) == "4m ago" && ago(t0, now: t0 + 90000) == "1d ago")
    print("selftest ok")
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
