import AppKit
import CryptoKit
import ImageIO
import QuickLookThumbnailing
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
    /// "<id>.files" is a folder with our own copies of the copied files.
    var blobNames: [String] { (blobs + (files == nil ? [] : ["files"])).map { "\(id).\($0)" } }
    /// The type of a single copied image or video file, which gets a preview.
    var media: UTType? {
        guard let files, files.count == 1, let t = UTType(filenameExtension: (files[0] as NSString).pathExtension),
              t.conforms(to: .image) || t.conforms(to: .movie) else { return nil }
        return t
    }
    func sameContent(as c: Clip) -> Bool { files == c.files && image?.hash == c.image?.hash && text == c.text }
}

let capChoices = [50, 100, 200, 500]
let keepChoices = [1, 2, 7, 30, 0]  // days; 0 is forever

func keepTitle(_ days: Int) -> String { days == 0 ? "Forever" : days == 1 ? "1 day" : "\(days) days" }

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

/// Case-insensitive search. Plain ASCII is compared byte by byte: the system search takes long enough on megabytes of text to stall typing.
func matches(_ text: String, _ query: String) -> Bool {
    func isASCII(_ b: UnsafeBufferPointer<UInt8>) -> Bool { b.reduce(0, |) < 128 }
    func lower(_ b: UInt8) -> UInt8 { b &- 65 < 26 ? b | 32 : b }
    var t = text, q = query.lowercased()
    let found = t.withUTF8 { t -> Bool? in
        guard isASCII(t) else { return nil }
        return q.withUTF8 { q -> Bool? in
            guard isASCII(q), query.utf8.count == q.count else {
                // "न" is never in ASCII text, but "ß", "İ" and "Ａ" can match "ss", "i" and "a": leave those to the system.
                var plain = query.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil).uppercased()
                return plain.withUTF8(isASCII) ? nil : false
            }
            guard let first = q.first, t.count >= q.count else { return q.isEmpty }
            for i in 0...(t.count - q.count) where lower(t[i]) == first {
                var j = 1
                while j < q.count && lower(t[i + j]) == q[j] { j += 1 }
                if j == q.count { return true }
            }
            return false
        }
    }
    return found ?? text.localizedCaseInsensitiveContains(query)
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

/// PNG bytes plus size and hash, or nil if it isn't an image.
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
    let hash = SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined()
    return (png, ImageInfo(hash: hash, width: w, height: h))
}

/// Deletes a file or folder of ours. Copies keep their original's locks, which would otherwise make them undeletable.
func discard(_ url: URL) {
    let fm = FileManager.default
    func unlock(_ path: String) {
        guard let type = (try? fm.attributesOfItem(atPath: path))?[.type] as? FileAttributeType else { return }
        lchflags(path, 0)
        guard type != .typeSymbolicLink else { return }  // the calls below would change the file it points to
        if let none = acl_init(0) { acl_set_file(path, ACL_TYPE_EXTENDED, none); acl_free(UnsafeMutableRawPointer(none)) }
        guard type == .typeDirectory else { return }
        chmod(path, 0o700)
        for f in (try? fm.contentsOfDirectory(atPath: path)) ?? [] { unlock(path + "/" + f) }
    }
    if (try? fm.removeItem(at: url)) != nil || (try? fm.attributesOfItem(atPath: url.path)) == nil { return }
    unlock(url.path)
    do { try fm.removeItem(at: url) } catch { NSLog("Stashboard: could not delete \(url.lastPathComponent): \(error)") }
}

/// True only if there is certainly nothing there; a folder we may not look into doesn't count.
func isGone(_ path: String) -> Bool {
    var s = stat()
    return stat(path, &s) != 0 && (errno == ENOENT || errno == ENOTDIR)
}

/// The path is on a disk or network share that isn't connected now.
func isUnplugged(_ path: String) -> Bool {
    let parts = path.split(separator: "/")
    guard parts.count > 1, parts[0] == "Volumes" else { return false }
    let disk = URL(fileURLWithPath: "/Volumes/\(parts[1])").resolvingSymlinksInPath()
    return (try? disk.resourceValues(forKeys: [.isVolumeKey]))?.isVolume != true
}

/// Readable by you only.
func makePrivateFolder(_ url: URL) throws {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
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
                io.async { [blobDir] in gone.forEach { discard(blobDir.appendingPathComponent($0)) } }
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
    @Published var noPreview: Set<UUID> = []  // image or video files macOS can't draw
    @Published var missing: [UUID: Int] = [:]  // how many of a clip's files are gone

    // Settings
    @Published var showSource: Bool { didSet { defaults.set(showSource, forKey: "showSource") } }
    @Published var cap: Int { didSet { defaults.set(cap, forKey: "historySize"); clips = ordered(clips, cap: cap) } }
    @Published var keepDays: Int { didSet { defaults.set(keepDays, forKey: "keepDays"); prune() } }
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
    /// Copying files gets its own queue: the main thread waits on `io`, and a slow disk must not freeze the app.
    private let copying = DispatchQueue(label: "stashboard.copy", qos: .utility)
    private var pendingSave: DispatchWorkItem?

    init(url: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Stashboard/history.json"), defaults: UserDefaults = .standard) {
        self.url = url
        self.defaults = defaults
        blobDir = url.deletingLastPathComponent().appendingPathComponent("blobs")
        showSource = defaults.object(forKey: "showSource") as? Bool ?? true
        let size = defaults.integer(forKey: "historySize")
        cap = capChoices.contains(size) ? size : capChoices[0]
        let days = defaults.integer(forKey: "keepDays")
        keepDays = keepChoices.contains(days) ? days : 0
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
                        discard(blobDir.appendingPathComponent(f))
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
        visible = query.isEmpty ? clips : pool.filter { matches($0.text, query) }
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

    var dataDir: URL { url.deletingLastPathComponent() }

    private func keptURL(_ id: UUID, _ index: Int, _ path: String) -> URL {
        blobDir.appendingPathComponent("\(id).files/\(index)/\((path as NSString).lastPathComponent)")
    }

    /// Where each file of a clip is now: the original if it's still there, else our copy, else nil.
    func fileURLs(_ clip: Clip) -> [URL?] {
        (clip.files ?? []).enumerated().map { i, path in
            [URL(fileURLWithPath: path), keptURL(clip.id, i, path)].first { FileManager.default.fileExists(atPath: $0.path) }
        }
    }

    /// Copies files into the data folder: instant on the same disk (APFS shares the data), a real copy from another one.
    /// A file that can't be copied is still remembered by location.
    private func keep(_ files: [String], _ id: UUID) {
        copying.async { [self] in
            let fm = FileManager.default, partial = blobDir.appendingPathComponent("\(id).partial")
            for (i, path) in files.enumerated() where canKeep(path) {
                // Moved into place when complete, so a half-finished copy is never pasted.
                let kept = keptURL(id, i, path), dir = kept.deletingLastPathComponent()
                do {
                    discard(partial)
                    try makePrivateFolder(partial)
                    try fm.copyItem(at: URL(fileURLWithPath: path), to: partial.appendingPathComponent(kept.lastPathComponent))
                    try makePrivateFolder(dir.deletingLastPathComponent())
                    discard(dir)
                    try fm.moveItem(at: partial, to: dir)
                } catch {
                    NSLog("Stashboard: could not keep a copy of a file: \(error)")
                }
            }
            discard(partial)
            DispatchQueue.main.async { self.dropIfGone(id, "files") }
        }
    }

    /// Not whole disks, folders that contain our own data, or anything that would fill the startup disk.
    private func canKeep(_ path: String) -> Bool {
        let src = URL(fileURLWithPath: path).resolvingSymlinksInPath(), fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isVolumeKey, .volumeIdentifierKey, .isDirectoryKey, .totalFileSizeKey, .fileSizeKey]
        guard let v = try? src.resourceValues(forKeys: keys), v.isVolume != true,
              !(blobDir.resolvingSymlinksInPath().path + "/").hasPrefix(src.path + "/") else { return false }
        guard let here = try? dataDir.resourceValues(forKeys: [.volumeIdentifierKey, .volumeAvailableCapacityForImportantUsageKey]) else { return true }
        if let a = v.volumeIdentifier, let b = here.volumeIdentifier, a.isEqual(b) { return true }
        var room = Int(here.volumeAvailableCapacityForImportantUsage ?? 0) - 5_000_000_000 - (v.totalFileSize ?? v.fileSize ?? 0)
        if v.isDirectory == true, let all = fm.enumerator(at: src, includingPropertiesForKeys: [.fileSizeKey]) {
            for case let f as URL in all where room >= 0 { room -= (try? f.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0 }
        }
        return room >= 0
    }

    /// Data that finished saving after its clip was deleted, pushed out or merged isn't needed.
    private func dropIfGone(_ id: UUID, _ ext: String) {
        guard !clips.contains(where: { $0.id == id }) else { return }
        io.async { [blobDir] in discard(blobDir.appendingPathComponent("\(id).\(ext)")) }
    }

    func blobURL(_ clip: Clip, _ ext: String) -> URL { blobDir.appendingPathComponent("\(clip.id).\(ext)") }

    /// Goes through the queue so a blob that is still being written is complete.
    func blob(_ clip: Clip, _ ext: String) -> Data? { io.sync { try? Data(contentsOf: blobURL(clip, ext)) } }

    /// Runs on `io`.
    private func writeBlob(_ data: Data, _ clip: Clip, _ ext: String) -> Bool {
        do {
            try makePrivateFolder(blobDir)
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
        let clip = Clip(text: names, app: app, files: files)
        clips = adding(clip, to: clips, cap: cap)
        guard let stored = clips.first(where: { $0.sameContent(as: clip) }) else { return }
        thumbs[stored.id] = nil  // the file may have changed since the last copy
        noPreview.remove(stored.id)
        keep(files, stored.id)
    }

    /// A video copied as data rather than as a file becomes a file of ours.
    /// Its id comes from its content, so copying it again finds the same clip.
    func add(videoData: Data, ext: String, app: String?, now: Date = Date()) {
        io.async { [self] in
            let id = SHA256.hash(data: videoData).withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
            let name = "Copied video.\(ext)", file = keptURL(id, 0, name)
            do {
                try makePrivateFolder(file.deletingLastPathComponent())
                try videoData.write(to: file, options: .atomic)
            } catch {
                return NSLog("Stashboard: could not save a video: \(error)")
            }
            DispatchQueue.main.async {
                self.clips = adding(Clip(id: id, text: name, app: app, date: now, files: [file.path]), to: self.clips, cap: self.cap)
                self.dropIfGone(id, "files")
            }
        }
    }

    /// Converting and hashing a big image takes a while, so it happens on `io`; the clip appears when it's ready.
    func add(imageData: Data, isPNG: Bool, app: String?, now: Date = Date()) {
        io.async {
            guard let (png, info) = normalizedImage(imageData, isPNG: isPNG) else { return }
            let clip = Clip(text: "", app: app, date: now, image: info)
            guard self.writeBlob(png, clip, "png") else { return }
            DispatchQueue.main.async {
                self.clips = adding(clip, to: self.clips, cap: self.cap)
                self.dropIfGone(clip.id, "png")
            }
        }
    }

    // MARK: Popup data

    func loadThumb(_ clip: Clip) {
        guard thumbs[clip.id] == nil else { return }
        if clip.media != nil { return loadFileThumb(clip) }
        guard clip.image != nil else { return }
        let url = blobURL(clip, "png")
        DispatchQueue.global(qos: .userInitiated).async {
            // Decodes a small version straight from disk; the full image never sits in memory.
            let opts = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 600] as CFDictionary
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts) else { return }
            DispatchQueue.main.async { self.thumbs[clip.id] = NSImage(cgImage: cg, size: .zero) }
        }
    }

    private func loadFileThumb(_ clip: Clip) {
        DispatchQueue.global(qos: .userInitiated).async {
            guard let url = self.fileURLs(clip)[0] else { return }
            let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 290, height: 64), scale: 2, representationTypes: .thumbnail)
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { thumb, _ in
                DispatchQueue.main.async {
                    if let thumb { self.thumbs[clip.id] = thumb.nsImage } else { self.noPreview.insert(clip.id) }
                }
            }
        }
    }

    /// Neither the original nor our copy of anything in the clip exists any more.
    private func nothingLeft(_ clip: Clip) -> Bool {
        if clip.image != nil { return isGone(blobURL(clip, "png").path) }
        guard let files = clip.files, isGone(blobURL(clip, "partial").path) else { return false }  // still being copied
        return files.enumerated().allSatisfy { i, path in isGone(path) && isGone(keptURL(clip.id, i, path).path) && !isUnplugged(path) }
    }

    /// Counts missing files and removes clips with nothing left to paste.
    /// Off the main thread: a path on a sleeping disk or a lost network share can take seconds to answer.
    func checkFiles() {
        let withFiles = clips.filter { $0.files != nil || $0.image != nil }
        guard !withFiles.isEmpty else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            var gone: [UUID: Int] = [:], dead: [Clip] = []
            for c in withFiles {
                if self.nothingLeft(c) { dead.append(c); continue }
                let n = self.fileURLs(c).filter { $0 == nil }.count
                if n > 0 { gone[c.id] = n }
            }
            DispatchQueue.main.async {
                if self.missing != gone { self.missing = gone }
                // Compared whole, so a clip copied again meanwhile (newer date) stays.
                self.drop(Set(self.clips.filter(dead.contains).map(\.id)))
            }
        }
    }

    /// What ⌥-drag carries into another app.
    func dragItem(_ clip: Clip) -> NSItemProvider {
        if clip.image != nil { return NSItemProvider(contentsOf: blobURL(clip, "png")) ?? NSItemProvider() }
        if clip.files != nil {
            // SwiftUI drags one item per row; AppDelegate handles rows with several files.
            let urls = fileURLs(clip)
            guard urls.count == 1, let url = urls[0] else { return NSItemProvider() }
            return NSItemProvider(contentsOf: url) ?? NSItemProvider()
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

    private func change(_ id: UUID, _ edit: (inout Clip) -> Void) {
        guard let i = clips.firstIndex(where: { $0.id == id }) else { return }
        var c = clips
        edit(&c[i])
        clips = ordered(c, cap: cap)
    }

    /// Pasting an item moves it to the top.
    func touch(_ id: UUID) { change(id) { $0.date = Date() } }

    func togglePin(_ id: UUID) { change(id) { $0.pinned.toggle() } }

    func remove(_ id: UUID) {
        guard let i = visible.firstIndex(where: { $0.id == id }) else { return }
        clips.removeAll { $0.id == id }
        selection = visible.isEmpty ? nil : visible[min(i, visible.count - 1)].id
    }

    /// Unpinned clips last copied or pasted more than `days` ago.
    func expired(days: Int, now: Date = Date()) -> [Clip] {
        days == 0 ? [] : clips.filter { !$0.pinned && now.timeIntervalSince($0.date) > Double(days) * 86400 }
    }

    func prune(now: Date = Date()) {
        drop(Set(expired(days: keepDays, now: now).map(\.id)))
    }

    private func drop(_ old: Set<UUID>) {
        guard !old.isEmpty else { return }
        clips.removeAll { old.contains($0.id) }
        if let s = selection, old.contains(s) { selection = visible.first?.id }
    }

    var unpinnedCount: Int { clips.filter { !$0.pinned }.count }

    func clearUnpinned() {
        clips = clips.filter(\.pinned)
        selection = visible.first?.id
    }
}
