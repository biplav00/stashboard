import AppKit
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

struct ImageInfo: Codable, Equatable { var hash: String, width: Int, height: Int }

/// Fields added after 0.2 are optional so older history files still load.
struct Clip: Codable, Identifiable, Equatable {
    var id = UUID()
    var text: String  // plain text, or file names; empty for images
    var app: String?
    var date = Date()
    var pinned = false
    var files: [String]?
    var image: ImageInfo?
    var rich: [String]?  // formatted versions kept as blobs, by file extension: "rtf", "html"

    var blobs: [String] { (image == nil ? [] : ["png"]) + (rich ?? []) }
    var blobNames: [String] { blobs.map { "\(id).\($0)" } }
    func sameContent(as c: Clip) -> Bool { files == c.files && image?.hash == c.image?.hash && text == c.text }
}

let capChoices = [50, 100, 200, 500]
let maxImageBytes = 20_000_000, maxRichBytes = 5_000_000

/// Pinned first, then newest; unpinned items are capped.
func ordered(_ clips: [Clip], cap: Int) -> [Clip] {
    let byDate = clips.sorted { $0.date > $1.date }
    return byDate.filter(\.pinned) + byDate.filter { !$0.pinned }.prefix(cap)
}

/// Copying something already stored moves it to the top instead of duplicating it.
/// The new copy's formatting wins; id and pin are kept.
func adding(_ new: Clip, to clips: [Clip], cap: Int) -> [Clip] {
    var clip = new
    let old = clips.first { $0.sameContent(as: new) }
    if let old { clip.id = old.id; clip.pinned = old.pinned; clip.app = new.app ?? old.app }
    return ordered([clip] + clips.filter { $0.id != old?.id }, cap: cap)
}

enum Kind { case url, color, code, text }

func kind(of t: String) -> Kind {
    func has(_ re: String) -> Bool { t.range(of: re, options: .regularExpression) != nil }
    if has(#"^https?://\S+$"#) { return .url }
    if has(#"^#[0-9A-Fa-f]{6}$"#) { return .color }
    if has(#"^(git|ssh|brew|npm|npx|cd|sudo|curl|func|let|var|const|import|def|class)\b|[{};]|->"#) { return .code }
    return .text
}

/// The part of a text a two-line row can show. Rows never lay out or scan a whole multi-megabyte copy.
func preview(_ t: String) -> String {
    String(t.drop { $0.isWhitespace }.prefix(400)).trimmingCharacters(in: .whitespacesAndNewlines)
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

func fileTitle(_ paths: [String]) -> String {
    let names = paths.prefix(2).map { ($0 as NSString).lastPathComponent }
    switch paths.count {
    case ...1: return names.first ?? ""
    case 2: return names.joined(separator: " and ")
    default: return names.joined(separator: ", ") + " and \(paths.count - 2) more"
    }
}

/// PNG bytes plus size and hash, or nil if it isn't an image or is too big to keep.
func normalizedImage(_ data: Data, isPNG: Bool) -> (png: Data, info: ImageInfo)? {
    guard let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
          let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
          let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int else { return nil }
    var png = data
    if !isPNG {
        let out = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImageFromSource(dst, src, 0, nil)
        guard CGImageDestinationFinalize(dst) else { return nil }
        png = out as Data
    }
    guard png.count <= maxImageBytes else { return nil }
    let hash = SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined()
    return (png, ImageInfo(hash: hash, width: w, height: h))
}

enum Recording: Equatable { case off, on, rejected(String) }

final class Store: ObservableObject {
    // The armed "Clear N items" button disarms on anything else the user does, so a stray click can't wipe history.
    @Published var clips: [Clip] {
        didSet {
            refreshVisible(in: clips)
            confirmClear = false
            save()
            let gone = Set(oldValue.flatMap(\.blobNames)).subtracting(clips.flatMap(\.blobNames))
            if !gone.isEmpty {
                gone.forEach { thumbs[UUID(uuidString: String($0.prefix(36))) ?? UUID()] = nil }
                io.async { [blobDir] in gone.forEach { try? FileManager.default.removeItem(at: blobDir.appendingPathComponent($0)) } }
            }
        }
    }
    @Published var query = "" {
        didSet {
            // Typing on can only narrow the matches, so search those instead of every clip again.
            refreshVisible(in: !oldValue.isEmpty && query.hasPrefix(oldValue) ? visible : clips)
            selection = visible.first?.id
            confirmClear = false
        }
    }
    @Published var confirmClear = false
    @Published var showHelp = false
    @Published var selection: UUID? { didSet { confirmClear = false } }
    @Published var hover: UUID?  // lives here: CLT-only toolchains lack SwiftUI's @State macro plugin
    @Published var thumbs: [UUID: NSImage] = [:]
    @Published var missing: [UUID: Int] = [:]  // how many of a clip's files are gone

    // Settings
    @Published var showSource: Bool { didSet { defaults.set(showSource, forKey: "showSource") } }
    @Published var cap: Int { didSet { defaults.set(cap, forKey: "historySize"); clips = ordered(clips, cap: cap) } }
    @Published var theme: Theme { didSet { defaults.set(theme.rawValue, forKey: "theme") } }
    @Published var dailyCheck: Bool { didSet { defaults.set(dailyCheck, forKey: "dailyUpdateCheck") } }
    @Published var hotKey: HotKey {
        didSet { defaults.set(Int(hotKey.code), forKey: "hotKeyCode"); defaults.set(Int(hotKey.mods), forKey: "hotKeyMods") }
    }
    @Published var recording = Recording.off
    @Published var login = LoginState.off

    /// Cached: the list, the key handler and selection all read it, and filtering scans every clip.
    private(set) var visible: [Clip] = []

    private let url: URL, blobDir: URL, defaults: UserDefaults
    /// All disk work, in order and off the main thread.
    private let io = DispatchQueue(label: "stashboard.io", qos: .utility)
    private var pendingSave: DispatchWorkItem?

    init(url: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Stashboard/history.json"), defaults: UserDefaults = .standard) {
        self.url = url
        self.defaults = defaults
        blobDir = url.deletingLastPathComponent().appendingPathComponent("blobs")
        showSource = defaults.object(forKey: "showSource") as? Bool ?? true
        let size = defaults.integer(forKey: "historySize")
        cap = capChoices.contains(size) ? size : capChoices[0]
        theme = Theme(rawValue: defaults.string(forKey: "theme") ?? "") ?? .system
        dailyCheck = defaults.bool(forKey: "dailyUpdateCheck")
        let key = (defaults.object(forKey: "hotKeyCode") as? Int).flatMap(UInt32.init(exactly:))
        let mods = (defaults.object(forKey: "hotKeyMods") as? Int).flatMap(UInt32.init(exactly:))
        if let key, let mods, HotKey(code: key, mods: mods).problem == nil { hotKey = HotKey(code: key, mods: mods) } else { hotKey = .standard }

        let fm = FileManager.default
        if let data = try? Data(contentsOf: url) {
            if let saved = try? JSONDecoder().decode([Clip].self, from: data) {
                clips = saved
                // Blobs left behind by a crash or a quit mid-copy. Only when history was read, or we'd delete live ones.
                let live = Set(saved.flatMap(\.blobNames))
                io.async { [blobDir] in
                    for f in (try? fm.contentsOfDirectory(atPath: blobDir.path)) ?? [] where !live.contains(f) {
                        try? fm.removeItem(at: blobDir.appendingPathComponent(f))
                    }
                }
            } else {
                // Unreadable file: keep it (and its blobs) aside rather than overwrite it on the next save.
                try? fm.moveItem(at: url, to: url.appendingPathExtension("bak"))
                try? fm.moveItem(at: blobDir, to: blobDir.appendingPathExtension("bak"))
                clips = []
            }
        } else {
            clips = []
        }
        refreshVisible(in: clips)
    }

    private func refreshVisible(in pool: [Clip]) {
        visible = query.isEmpty ? clips : pool.filter { $0.text.localizedCaseInsensitiveContains(query) }
    }

    private func save() {
        pendingSave?.cancel()  // a newer snapshot replaces one that hasn't started
        let item = DispatchWorkItem { [url, clips] in
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(clips).write(to: url, options: .atomic)
                // History can hold anything you copied: readable by you only.
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            } catch {
                NSLog("Stashboard: could not save history: \(error)")
            }
        }
        pendingSave = item
        io.async(execute: item)
    }

    /// Waits for pending disk work; call before quitting.
    func flush() { io.sync {} }

    // MARK: Blobs

    func blobURL(_ clip: Clip, _ ext: String) -> URL { blobDir.appendingPathComponent("\(clip.id).\(ext)") }

    /// Goes through the queue so a blob that is still being written is complete.
    func blob(_ clip: Clip, _ ext: String) -> Data? { io.sync { try? Data(contentsOf: blobURL(clip, ext)) } }

    /// Runs on `io`.
    private func writeBlob(_ data: Data, _ clip: Clip, _ ext: String) -> Bool {
        do {
            try FileManager.default.createDirectory(at: blobDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try data.write(to: blobURL(clip, ext), options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: blobURL(clip, ext).path)
            return true
        } catch {
            NSLog("Stashboard: could not save \(ext) data: \(error)")
            return false
        }
    }

    // MARK: Adding

    func add(_ text: String, rich: [String: Data] = [:], app: String?) {
        var clip = Clip(text: text, app: app)
        if !rich.isEmpty { clip.rich = rich.keys.sorted().reversed() }  // rtf before html
        clips = adding(clip, to: clips, cap: cap)
        guard let stored = clips.first(where: { $0.sameContent(as: clip) }) else { return }
        io.async { for (ext, data) in rich { _ = self.writeBlob(data, stored, ext) } }
    }

    func add(files: [String], app: String?) {
        let names = files.map { ($0 as NSString).lastPathComponent }.joined(separator: "\n")
        clips = adding(Clip(text: names, app: app, files: files), to: clips, cap: cap)
    }

    /// Converting and hashing a big image takes a while, so it happens on `io`; the clip appears when it's ready.
    func add(imageData: Data, isPNG: Bool, app: String?, now: Date = Date()) {
        io.async {
            guard let (png, info) = normalizedImage(imageData, isPNG: isPNG) else { return }
            let clip = Clip(text: "", app: app, date: now, image: info)
            guard self.writeBlob(png, clip, "png") else { return }
            DispatchQueue.main.async {
                self.clips = adding(clip, to: self.clips, cap: self.cap)
                // Already stored, or already pushed out: the copy we just wrote isn't needed.
                if !self.clips.contains(where: { $0.id == clip.id }) {
                    self.io.async { try? FileManager.default.removeItem(at: self.blobURL(clip, "png")) }
                }
            }
        }
    }

    // MARK: Popup data

    func loadThumb(_ clip: Clip) {
        guard clip.image != nil, thumbs[clip.id] == nil else { return }
        let url = blobURL(clip, "png")
        DispatchQueue.global(qos: .userInitiated).async {
            // Decodes a small version straight from disk; the full image never sits in memory.
            let opts = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 600] as CFDictionary
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts) else { return }
            DispatchQueue.main.async { self.thumbs[clip.id] = NSImage(cgImage: cg, size: .zero) }
        }
    }

    /// Off the main thread: a path on a sleeping disk or a lost network share can take seconds to answer.
    func checkFiles() {
        let withFiles = clips.filter { $0.files != nil }
        guard !withFiles.isEmpty else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            var gone: [UUID: Int] = [:]
            for c in withFiles {
                let n = c.files!.filter { !FileManager.default.fileExists(atPath: $0) }.count
                if n > 0 { gone[c.id] = n }
            }
            DispatchQueue.main.async { if self.missing != gone { self.missing = gone } }
        }
    }

    func allMissing(_ c: Clip) -> Bool { c.files.map { missing[c.id] == $0.count } ?? false }

    /// What ⌥-drag carries into another app.
    func dragItem(_ clip: Clip) -> NSItemProvider {
        if clip.image != nil { return NSItemProvider(contentsOf: blobURL(clip, "png")) ?? NSItemProvider() }
        if let files = clip.files {
            // shortcut: SwiftUI drags one item per row, so several files can only be pasted; needs an AppKit drag session.
            guard files.count == 1 else { return NSItemProvider() }
            return NSItemProvider(contentsOf: URL(fileURLWithPath: files[0])) ?? NSItemProvider()
        }
        let p = NSItemProvider()
        for ext in clip.rich ?? [] {
            let url = blobURL(clip, ext)
            p.registerDataRepresentation(forTypeIdentifier: (ext == "rtf" ? UTType.rtf : .html).identifier, visibility: .all) {
                $0(try? Data(contentsOf: url), nil)
                return nil
            }
        }
        p.registerObject(clip.text as NSString, visibility: .all)
        return p
    }

    // MARK: Changes

    /// Pasting an item moves it to the top.
    func touch(_ id: UUID) {
        guard let i = clips.firstIndex(where: { $0.id == id }) else { return }
        var c = clips
        c[i].date = Date()
        clips = ordered(c, cap: cap)
    }

    func togglePin(_ id: UUID) {
        guard let i = clips.firstIndex(where: { $0.id == id }) else { return }
        var c = clips
        c[i].pinned.toggle()
        clips = ordered(c, cap: cap)
    }

    func remove(_ id: UUID) {
        guard let i = visible.firstIndex(where: { $0.id == id }) else { return }
        clips.removeAll { $0.id == id }
        selection = visible.isEmpty ? nil : visible[min(i, visible.count - 1)].id
    }

    var unpinnedCount: Int { clips.filter { !$0.pinned }.count }

    func clearUnpinned() {
        clips = clips.filter(\.pinned)
        selection = visible.first?.id
    }
}
