import Foundation

struct Clip: Codable, Identifiable, Equatable {
    var id = UUID()
    var text: String
    var app: String?
    var date = Date()
    var pinned = false
}

let maxRecent = 50

/// Pinned first, then newest; unpinned items are capped.
func ordered(_ clips: [Clip]) -> [Clip] {
    let byDate = clips.sorted { $0.date > $1.date }
    return byDate.filter(\.pinned) + byDate.filter { !$0.pinned }.prefix(maxRecent)
}

/// Copying text that is already stored moves it to the top instead of duplicating it.
func adding(_ text: String, app: String?, to clips: [Clip], now: Date = Date()) -> [Clip] {
    var clip = clips.first { $0.text == text } ?? Clip(text: text)
    clip.date = now
    clip.app = app ?? clip.app
    return ordered([clip] + clips.filter { $0.text != text })
}

enum Kind { case url, color, code, text }

func kind(of t: String) -> Kind {
    func has(_ re: String) -> Bool { t.range(of: re, options: .regularExpression) != nil }
    if has(#"^https?://\S+$"#) { return .url }
    if has(#"^#[0-9A-Fa-f]{6}$"#) { return .color }
    if has(#"^(git|ssh|brew|npm|npx|cd|sudo|curl|func|let|var|const|import|def|class)\b|[{};]|->"#) { return .code }
    return .text
}

func ago(_ d: Date, now: Date = Date()) -> String {
    let s = Int(now.timeIntervalSince(d))
    switch s {
    case ..<60: return "Just now"
    case ..<3600: return "\(s / 60)m ago"
    case ..<86400: return "\(s / 3600)h ago"
    default: return "\(s / 86400)d ago"
    }
}

final class Store: ObservableObject {
    // The armed "Clear N items" button disarms on anything else the user does, so a stray click can't wipe history.
    @Published var clips: [Clip] { didSet { save(); confirmClear = false } }
    @Published var query = "" { didSet { selection = visible.first?.id; confirmClear = false } }
    @Published var confirmClear = false
    @Published var showHelp = false
    @Published var showSource = UserDefaults.standard.object(forKey: "showSource") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showSource, forKey: "showSource") }
    }
    @Published var selection: UUID? { didSet { confirmClear = false } }
    @Published var hover: UUID?  // lives here: CLT-only toolchains lack SwiftUI's @State macro plugin

    var visible: [Clip] {
        query.isEmpty ? clips : clips.filter { $0.text.localizedCaseInsensitiveContains(query) }
    }

    private let url: URL

    init(url: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Stashboard/history.json")) {
        self.url = url
        if let data = try? Data(contentsOf: url) {
            if let saved = try? JSONDecoder().decode([Clip].self, from: data) {
                clips = saved
            } else {
                // Unreadable file: keep it aside rather than overwrite it on the next save.
                try? FileManager.default.moveItem(at: url, to: url.appendingPathExtension("bak"))
                clips = []
            }
        } else {
            clips = []
        }
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(clips).write(to: url, options: .atomic)
            // History can hold anything you copied: readable by you only.
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            NSLog("Stashboard: could not save history: \(error)")
        }
    }

    func add(_ text: String, app: String?) { clips = adding(text, app: app, to: clips) }

    func togglePin(_ id: UUID) {
        guard let i = clips.firstIndex(where: { $0.id == id }) else { return }
        clips[i].pinned.toggle()
        clips = ordered(clips)
    }

    func remove(_ id: UUID) {
        let v = visible
        guard let i = v.firstIndex(where: { $0.id == id }) else { return }
        clips.removeAll { $0.id == id }
        let rest = visible
        selection = rest.isEmpty ? nil : rest[min(i, rest.count - 1)].id
    }

    func clearUnpinned() {
        clips = clips.filter(\.pinned)
        selection = visible.first?.id
    }
}
