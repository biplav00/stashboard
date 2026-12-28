import AppKit
import SwiftUI
import Carbon.HIToolbox
import ServiceManagement

// MARK: Shortcut

/// A global shortcut in Carbon's terms (virtual key code + modifier mask).
struct HotKey: Equatable {
    var code: UInt32, mods: UInt32
    static let standard = HotKey(code: UInt32(kVK_ANSI_V), mods: UInt32(cmdKey | shiftKey))

    init(code: UInt32, mods: UInt32) { self.code = code; self.mods = mods }

    init(_ e: NSEvent) {
        code = UInt32(e.keyCode)
        let pairs: [(NSEvent.ModifierFlags, Int)] = [(.command, cmdKey), (.shift, shiftKey), (.option, optionKey), (.control, controlKey)]
        mods = pairs.reduce(0) { e.modifierFlags.contains($1.0) ? $0 | UInt32($1.1) : $0 }
    }

    /// Why this can't be the shortcut, or nil if it can.
    var problem: String? {
        if mods & UInt32(cmdKey | controlKey | optionKey) == 0 { return "Include ⌘, ⌃ or ⌥" }
        // Stashboard pastes by sending ⌘V; taking it over would reopen the popup instead.
        if code == UInt32(kVK_ANSI_V) && mods == UInt32(cmdKey) { return "⌘V is needed for pasting" }
        return nil
    }

    var modifierFlags: NSEvent.ModifierFlags {
        var f: NSEvent.ModifierFlags = []
        if mods & UInt32(controlKey) != 0 { f.insert(.control) }
        if mods & UInt32(optionKey) != 0 { f.insert(.option) }
        if mods & UInt32(shiftKey) != 0 { f.insert(.shift) }
        if mods & UInt32(cmdKey) != 0 { f.insert(.command) }
        return f
    }

    /// Keycaps in the order macOS shows them.
    var keys: [String] {
        let f = modifierFlags
        return [(NSEvent.ModifierFlags.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
            .filter { f.contains($0.0) }.map(\.1) + [keyName]
    }

    private static let named: [Int: String] = [
        kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_ANSI_KeypadEnter: "⌤",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8",
        kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
    ]

    /// The character on the key in the current keyboard layout; nil for named keys.
    var character: String? {
        guard Self.named[Int(code)] == nil,
              let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        var dead: UInt32 = 0, chars = [UniChar](repeating: 0, count: 4), n = 0
        let status = data.withUnsafeBytes {
            UCKeyTranslate($0.bindMemory(to: UCKeyboardLayout.self).baseAddress!, UInt16(code), UInt16(kUCKeyActionDisplay), 0,
                           UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, chars.count, &n, &chars)
        }
        return status == noErr && n > 0 ? String(utf16CodeUnits: chars, count: n) : nil
    }

    var keyName: String { Self.named[Int(code)] ?? character?.uppercased() ?? "Key \(code)" }
}

// MARK: Open at login

enum LoginState: Equatable {
    case off, on, needsApproval, failed

    /// macOS owns this setting, so always ask it rather than remember our own copy.
    static var current: LoginState {
        switch SMAppService.mainApp.status {
        case .enabled: return .on
        case .requiresApproval: return .needsApproval
        default: return .off
        }
    }

    static func set(_ on: Bool) -> LoginState {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            NSLog("Stashboard: could not change open at login: \(error)")
            // Waiting for approval also throws; that isn't a failure.
            return current == .needsApproval ? .needsApproval : .failed
        }
        return current
    }
}

// MARK: Updates

let releasesURL = URL(string: "https://github.com/biplav00/stashboard/releases/latest")!

struct Release: Equatable {
    var version: String, download: URL

    /// Reads GitHub's "latest release" answer. The link is opened in the browser, so only a github.com one is accepted.
    init?(json: Data) {
        struct Answer: Decodable {
            struct Asset: Decodable { var name: String, browser_download_url: URL }
            var tag_name: String, assets: [Asset]
        }
        guard let a = try? JSONDecoder().decode(Answer.self, from: json) else { return nil }
        version = a.tag_name.hasPrefix("v") ? String(a.tag_name.dropFirst()) : a.tag_name
        guard version.range(of: #"^\d+(\.\d+)*$"#, options: .regularExpression) != nil else { return nil }
        let dmg = a.assets.first { $0.name.hasSuffix(".dmg") }?.browser_download_url
        // The DMG is attached a few minutes after the release appears; until then use the release page.
        download = dmg.flatMap { $0.scheme == "https" && $0.host == "github.com" ? $0 : nil } ?? releasesURL
    }

    static func fetchLatest(_ done: @escaping (Release?) -> Void) {
        var r = URLRequest(url: URL(string: "https://api.github.com/repos/biplav00/stashboard/releases/latest")!, timeoutInterval: 15)
        r.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        r.setValue("Stashboard", forHTTPHeaderField: "User-Agent")
        let session = URLSession(configuration: .ephemeral)
        session.dataTask(with: r) { data, response, _ in
            let ok = (response as? HTTPURLResponse)?.statusCode == 200
            let release = ok ? data.flatMap(Release.init(json:)) : nil
            DispatchQueue.main.async { done(release) }
        }.resume()
        session.finishTasksAndInvalidate()
    }
}

/// "0.10.0" is newer than "0.9.1". Local builds look like "0.2.0-3-gabc123" and count as 0.2.0.
func isNewer(_ a: String, than b: String) -> Bool {
    func parts(_ v: String) -> [Int] { v.prefix { $0 != "-" }.split(separator: ".").map { Int($0) ?? 0 } }
    var x = parts(a), y = parts(b)
    while x.count < y.count { x.append(0) }
    while y.count < x.count { y.append(0) }
    return y.lexicographicallyPrecedes(x)
}

// MARK: Window

struct SettingsActions {
    var record: () -> Void, resetHotKey: () -> Void, setCap: (Int) -> Void, setKeep: (Int) -> Void, setLogin: (Bool) -> Void, setDaily: (Bool) -> Void
}

struct SettingsView: View {
    @ObservedObject var store: Store
    let act: SettingsActions

    var body: some View {
        Form {
            Section {
                LabeledContent {
                    HStack {
                        if store.hotKey != .standard && store.recording == .off {
                            Button("Reset", action: act.resetHotKey).buttonStyle(.link)
                        }
                        Button(action: act.record) {
                            Text(store.recording == .off ? store.hotKey.keys.joined() : "Press keys…").frame(minWidth: 84)
                        }
                        .accessibilityLabel(store.recording == .off ? "Change shortcut, now \(store.hotKey.keys.joined(separator: " "))" : "Press the new shortcut")
                    }
                } label: {
                    Text("Open Stashboard with")
                    switch store.recording {
                    case .off: EmptyView()
                    case .on: Text("Esc to cancel")
                    case .rejected(let why): Text(why).foregroundStyle(.red)
                    }
                }
                Picker(selection: Binding(get: { store.cap }, set: act.setCap)) {
                    ForEach(capChoices, id: \.self) { Text("\($0) items").tag($0) }
                } label: {
                    Text("Keep in history")
                }
                Picker(selection: Binding(get: { store.keepDays }, set: act.setKeep)) {
                    ForEach(keepChoices, id: \.self) { Text(keepTitle($0)).tag($0) }
                } label: {
                    Text("Keep items for")
                    Text("Older items and their saved files are deleted. Pinned items are always kept.")
                }
                LabeledContent("Saved on this Mac") {
                    Button("Open Data Folder") { NSWorkspace.shared.open(store.dataDir) }
                }
            }
            Section("Theme") {
                HStack(spacing: 8) { ForEach(Theme.allCases, id: \.self, content: tile) }
            }
            Section {
                LabeledContent {
                    HStack {
                        if store.login == .needsApproval {
                            Button("Open…") { SMAppService.openSystemSettingsLoginItems() }.buttonStyle(.link)
                        }
                        Toggle("Open at login", isOn: Binding(get: { store.login == .on || store.login == .needsApproval }, set: act.setLogin))
                            .labelsHidden()
                    }
                } label: {
                    Text("Open at login")
                    if store.login == .needsApproval { Text("Needs your approval in System Settings").foregroundStyle(.red) }
                    if store.login == .failed { Text("Couldn’t change this. Move Stashboard to Applications and try again.").foregroundStyle(.red) }
                }
            }
            Section {
                Toggle(isOn: Binding(get: { store.dailyCheck }, set: act.setDaily)) {
                    Text("Check for updates daily")
                    Text("Asks GitHub for the latest version. Nothing about you or your clipboard is sent.")
                }
            }
        }
        .formStyle(.grouped)
        .toggleStyle(.switch)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func tile(_ t: Theme) -> some View {
        let on = store.theme == t, shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return Button { store.theme = t } label: {
            VStack(spacing: 5) {
                VStack(alignment: .leading, spacing: 5) {
                    Capsule().fill(t.accent).frame(height: 5)
                    Capsule().fill(t.swatchText).frame(width: 24, height: 5)
                }
                .padding(8)
                .frame(maxWidth: .infinity, minHeight: 38, maxHeight: 38, alignment: .top)
                .background(LinearGradient(stops: t.swatch, startPoint: .leading, endPoint: .trailing))
                .clipShape(shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5))
                .padding(3)
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(on ? Color.accentColor : .clear, lineWidth: 2))
                Text(t.name).font(.system(size: 11, weight: on ? .semibold : .regular)).fixedSize()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(t.name)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
