import AppKit
import SwiftUI
import Carbon.HIToolbox
import UniformTypeIdentifiers

/// Borderless panels refuse key status by default; we need it for typing in search.
final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// Keeps the whole panel inside the screen's visible area (clear of the menu bar and Dock).
func clamped(_ o: NSPoint, size: NSSize, in vf: NSRect) -> NSPoint {
    NSPoint(x: min(max(o.x, vf.minX), vf.maxX - size.width), y: min(max(o.y, vf.minY), vf.maxY - size.height))
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation, NSDraggingSource {
    let store: Store
    var statusItem: NSStatusItem!
    var panel: KeyPanel!
    var lastChange = NSPasteboard.general.changeCount
    var previousApp: NSRunningApplication?
    var hotKeyRef: EventHotKeyRef?
    var showItem: NSMenuItem!, updateItem: NSMenuItem!
    var settingsWindow: NSWindow?
    var lastUpdateCheck = Date.distantPast
    var checkingForUpdates = false

    init(store: Store = Store()) { self.store = store }

    func applicationDidFinishLaunching(_ n: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = menuBarGlyph()
        statusItem.button?.setAccessibilityLabel("Stashboard")
        let menu = NSMenu()
        @discardableResult func item(_ title: String, _ action: Selector, _ key: String = "") -> NSMenuItem {
            let i = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            i.target = self
            return i
        }
        showItem = item("Show History", #selector(show))
        item("Clear History…", #selector(clear))
        menu.addItem(.separator())
        item("Settings…", #selector(showSettings), ",")
        item("About Stashboard", #selector(about))
        updateItem = item("Check for Updates…", #selector(checkForUpdates))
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
        let timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.poll() }
        timer.tolerance = 0.1  // lets macOS batch our wake-ups with others to save power
        store.prune()
        Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in self?.store.prune() }.tolerance = 60
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self else { return e }
            if self.panel.isKeyWindow { return self.handleKey(e) ? nil : e }
            if self.settingsWindow?.isKeyWindow == true { return self.handleSettingsKey(e) ? nil : e }
            return e
        }
        // Dragging anywhere moves the panel; ⌥-drag is left to SwiftUI so a clip row can be dragged out.
        // Done by hand because AppKit's move-by-background loses to the rows' drag handler.
        var moveFrom: (mouse: NSPoint, origin: NSPoint, moving: Bool)?
        var filesFrom: (mouse: NSPoint, clip: Clip)?
        NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged]) { [weak self] e in
            guard let self, e.window === self.panel else { return e }
            if e.type == .leftMouseDown {
                filesFrom = nil
                if e.modifierFlags.contains(.option),
                   let clip = self.store.visible.first(where: { $0.id == self.store.hover }), clip.files?.count ?? 0 > 1 {
                    // Kept from SwiftUI, which can only drag one file and would start its own drag.
                    (filesFrom, moveFrom) = ((NSEvent.mouseLocation, clip), nil)
                    self.store.selection = clip.id
                    return nil
                }
                // The right edge is left free for the overlay scroll bar, which hit-testing can't see.
                let free = e.modifierFlags.contains(.option) || e.locationInWindow.x > self.panel.frame.width - 16
                moveFrom = free ? nil : (NSEvent.mouseLocation, self.panel.frame.origin, false)
                return e
            }
            if let f = filesFrom {
                let p = NSEvent.mouseLocation
                if hypot(p.x - f.mouse.x, p.y - f.mouse.y) > 4 { filesFrom = nil; self.dragFiles(f.clip, e) }
                return nil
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
        installHotKeyHandler()
        _ = registerHotKey(store.hotKey)
        showHotKeyInMenu()
        if store.dailyCheck { checkQuietly() }
        // Needed to auto-paste (simulated ⌘V). Without it items are only copied.
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }

    /// Drags all of a clip's files at once.
    func dragFiles(_ clip: Clip, _ e: NSEvent) {
        guard let view = panel.contentView else { return }
        let at = view.convert(e.locationInWindow, from: nil)
        let items = store.fileURLs(clip).compactMap { $0 }.enumerated().map { i, url in
            let item = NSDraggingItem(pasteboardWriter: url as NSURL), off = Double(min(i, 4)) * 4
            item.setDraggingFrame(NSRect(x: at.x - 16 + off, y: at.y - 16 + off, width: 32, height: 32),
                                  contents: NSWorkspace.shared.icon(forFile: url.path))
            return item
        }
        if !items.isEmpty { view.beginDraggingSession(with: items, event: e, source: self) }
    }

    /// Copy only: Finder would otherwise move the files, out of our own folder too.
    func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor c: NSDraggingContext) -> NSDragOperation { .copy }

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
        record(pb, app: NSWorkspace.shared.frontmostApplication?.localizedName)
    }

    func record(_ pb: NSPasteboard, app: String?) {
        // Password managers mark secrets with these (nspasteboard.org convention): never store them.
        let skip = ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType"].map { NSPasteboard.PasteboardType($0) }
        if pb.types?.contains(where: skip.contains) == true { return }
        let types = Set(pb.types ?? [])
        // Files first: Finder also offers their names as text. Text before image: spreadsheets also offer a picture of the cells.
        if types.contains(.fileURL),
           let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            store.add(files: urls.map(\.path), app: app)
        } else if let s = pb.string(forType: .string), s.contains(where: { !$0.isWhitespace }) {
            var rich: [String: Data] = [:]
            for (type, ext) in [(NSPasteboard.PasteboardType.rtf, "rtf"), (.html, "html")] where types.contains(type) {
                if let d = pb.data(forType: type), !d.isEmpty { rich[ext] = d }
            }
            store.add(s, rich: rich, app: app)
        } else if let (type, movie) = pb.types?.lazy.compactMap({ t in UTType(t.rawValue).map { (t, $0) } }).first(where: { $0.1.conforms(to: .movie) }),
                  let d = pb.data(forType: type), !d.isEmpty {
            store.add(videoData: d, ext: movie.preferredFilenameExtension ?? "mov", app: app)
        } else if let type = [NSPasteboard.PasteboardType.png, .tiff].first(where: types.contains), let d = pb.data(forType: type) {
            store.add(imageData: d, isPNG: type == .png, app: app)
        }
    }

    func installHotKeyHandler() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, ctx in
            Unmanaged<AppDelegate>.fromOpaque(ctx!).takeUnretainedValue().show()
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), nil)
    }

    func registerHotKey(_ k: HotKey) -> Bool {
        unregisterHotKey()
        return RegisterEventHotKey(k.code, k.mods, EventHotKeyID(signature: 0x5354_4842, id: 1),
                                   GetApplicationEventTarget(), 0, &hotKeyRef) == noErr
    }

    func unregisterHotKey() {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        hotKeyRef = nil
    }

    func showHotKeyInMenu() {
        showItem.keyEquivalent = store.hotKey.character?.lowercased() ?? ""
        showItem.keyEquivalentModifierMask = store.hotKey.modifierFlags
    }

    // MARK: Settings

    @objc func showSettings() {
        if settingsWindow == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(store: store, act: SettingsActions(
                record: { [weak self] in self?.toggleRecording() },
                resetHotKey: { [weak self] in self?.setHotKey(.standard) },
                setCap: { [weak self] in self?.setCap($0) },
                setKeep: { [weak self] in self?.setKeep($0) },
                setLogin: { [weak self] in self?.store.login = .set($0) },
                setDaily: { [weak self] on in
                    self?.store.dailyCheck = on
                    if on { self?.checkQuietly() }
                }))))
            w.title = "Stashboard Settings"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.center()
            settingsWindow = w
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    func toggleRecording() {
        if store.recording != .off { return stopRecording() }
        store.recording = .on
        unregisterHotKey()  // so pressing the current shortcut records it instead of opening the popup
    }

    func stopRecording() {
        guard store.recording != .off else { return }
        store.recording = .off
        _ = registerHotKey(store.hotKey)
    }

    func setHotKey(_ k: HotKey) {
        if let why = k.problem { store.recording = .rejected(why); return }
        guard registerHotKey(k) else { store.recording = .rejected("macOS won’t allow that one"); return }
        store.hotKey = k
        store.recording = .off
        showHotKeyInMenu()
    }

    func handleSettingsKey(_ e: NSEvent) -> Bool {
        let k = HotKey(e)
        if store.recording != .off {
            if k.code == UInt32(kVK_Escape) { stopRecording() } else if !e.isARepeat { setHotKey(k) }
            return true
        }
        // A menu bar app has no File menu to provide ⌘W.
        if k.mods == UInt32(cmdKey) && k.character == "w" { settingsWindow?.close(); return true }
        return false
    }

    func setCap(_ n: Int) {
        let extra = store.unpinnedCount - n
        if extra > 0 && !confirmDelete("Delete the \(extra) oldest item\(extra == 1 ? "" : "s")?",
                                       "Keeping \(n) items removes the rest. Pinned items are kept.", button: "Delete") {
            store.objectWillChange.send()  // puts the picker back
            return
        }
        store.cap = n
    }

    func setKeep(_ days: Int) {
        let n = store.expired(days: days).count
        if n > 0 && !confirmDelete("Delete \(n) item\(n == 1 ? "" : "s") older than \(keepTitle(days))?",
                                   "Pinned items are kept. You can’t undo this.", button: "Delete") {
            store.objectWillChange.send()  // puts the picker back
            return
        }
        store.keepDays = days
    }

    func confirmDelete(_ title: String, _ text: String, button: String) -> Bool {
        alert(title, text, ["Cancel", button], destructive: 1) == 1
    }

    /// Shows a message and returns the index of the button chosen. The first button is the default.
    func alert(_ title: String, _ text: String, _ buttons: [String], destructive: Int? = nil) -> Int {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        for (i, b) in buttons.enumerated() { a.addButton(withTitle: b).hasDestructiveAction = i == destructive }
        NSApp.activate(ignoringOtherApps: true)
        return a.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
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
        case kVK_Return, kVK_ANSI_KeypadEnter: if let current { paste(current, plain: e.modifierFlags.contains(.shift)) }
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
        store.prune()
        store.query = ""
        store.showHelp = false
        store.selection = store.visible.first?.id
        store.checkFiles()
        if store.dailyCheck && Date().timeIntervalSince(lastUpdateCheck) > 86400 { checkQuietly() }
        panel.appearance = store.theme.appearance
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
        case .pastePlain: paste(clip, plain: true)
        case .pin: store.togglePin(clip.id)
        case .delete: store.remove(clip.id)
        }
    }

    func dismiss() {
        panel.orderOut(nil)
        previousApp?.activate()
    }

    func windowDidResignKey(_ n: Notification) {
        guard n.object as? NSWindow === panel else { return stopRecording() }
        panel.orderOut(nil)
        if store.thumbs.count > 100 { store.thumbs = [:] }  // after a long scroll, give the memory back
    }

    func windowDidBecomeKey(_ n: Notification) {
        // It may have been changed in System Settings meanwhile.
        if n.object as? NSWindow === settingsWindow { store.login = .current }
    }

    func applicationWillTerminate(_ n: Notification) { store.flush() }

    func validateMenuItem(_ i: NSMenuItem) -> Bool { i.action != #selector(clear) || store.unpinnedCount > 0 }

    @objc func clear() {
        let n = store.unpinnedCount
        if confirmDelete("Clear \(n) item\(n == 1 ? "" : "s")?", "Pinned items are kept. You can’t undo this.", button: "Clear") {
            store.clearUnpinned()
        }
    }

    @objc func about() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(nil)
    }

    // MARK: Updates

    var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    /// The daily check: no message, it only renames the menu item. Runs at launch and when the popup opens, so no timer.
    func checkQuietly() {
        lastUpdateCheck = Date()
        Release.fetchLatest { [weak self] in if let r = $0 { self?.showInMenu(r) } }
    }

    func showInMenu(_ r: Release) {
        updateItem.title = isNewer(r.version, than: version) ? "Update to \(r.version)…" : "Check for Updates…"
    }

    @objc func checkForUpdates() {
        guard !checkingForUpdates else { return }
        checkingForUpdates = true
        Release.fetchLatest { [weak self] release in
            guard let self else { return }
            self.checkingForUpdates = false
            guard let release else {
                if self.alert("Couldn’t check for updates", "Check your internet connection and try again.", ["OK", "Open Releases Page"]) == 1 {
                    NSWorkspace.shared.open(releasesURL)
                }
                return
            }
            self.showInMenu(release)
            guard isNewer(release.version, than: self.version) else {
                _ = self.alert("You’re up to date", "Stashboard \(self.version) is the latest version.", ["OK"])
                return
            }
            switch self.alert("Stashboard \(release.version) is available",
                              "You have \(self.version). After installing, macOS will ask you to allow Accessibility again.",
                              ["Download", "What’s New", "Later"]) {
            case 0: NSWorkspace.shared.open(release.download)
            case 1: NSWorkspace.shared.open(releasesURL)
            default: break
            }
        }
    }

    // MARK: Paste

    /// Puts the clip on the pasteboard; false if there is nothing left to paste (its files or image are gone).
    func write(_ clip: Clip, plain: Bool, to pb: NSPasteboard) -> Bool {
        if clip.files != nil {
            let urls = store.fileURLs(clip).compactMap { $0 as NSURL? }
            guard !urls.isEmpty else { return false }
            pb.clearContents()
            return pb.writeObjects(urls)
        }
        if clip.image != nil {
            guard let png = store.blob(clip, "png") else { return false }
            pb.clearContents()
            return pb.setData(png, forType: .png)
        }
        let rich = plain ? [] : (clip.rich ?? []).compactMap { ext in store.blob(clip, ext).map { (ext, $0) } }
        pb.clearContents()
        for (ext, data) in rich { pb.setData(data, forType: ext == "rtf" ? .rtf : .html) }
        return pb.setString(clip.text, forType: .string)
    }

    func paste(_ clip: Clip, plain: Bool = false) {
        guard write(clip, plain: plain, to: .general) else { return store.checkFiles() }
        lastChange = NSPasteboard.general.changeCount  // our own write: don't record it as a new copy
        store.touch(clip.id)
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

if CommandLine.arguments.contains("--selftest") { selfTest() }

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
