import AppKit
import Carbon.HIToolbox

/// `build.sh --test`. Uses temp folders and private pasteboards only; never touches real history or settings.
func selfTest() -> Never {
    let t0 = Date(timeIntervalSince1970: 1_000_000), cap = 50
    func put(_ t: String, _ app: String?, _ c: [Clip], _ now: Date) -> [Clip] { adding(Clip(text: t, app: app, date: now), to: c, cap: cap) }
    var c = put("b", "Y", put("a", "X", [], t0), t0 + 1)
    assert(c.map(\.text) == ["b", "a"])
    c = put("a", nil, c, t0 + 2)
    assert(c.map(\.text) == ["a", "b"] && c[0].app == "X", "re-copy moves to top, no duplicate")
    c[1].pinned = true
    assert(ordered(c, cap: cap).map(\.text) == ["b", "a"], "pinned first")
    var many = c
    for n in 0..<(cap + 10) { many = put("\(n)", nil, many, t0 + 10 + Double(n)) }
    assert(many.filter { !$0.pinned }.count == cap && many[0].text == "b", "cap applies to unpinned only")
    let named = adding(Clip(text: "a", files: ["/x/a"]), to: c, cap: cap)
    assert(named.count == 3, "a file called a is not the text a")

    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent("stashboard-selftest-\(UUID())"), url = dir.appendingPathComponent("history.json")
    let suite = "stashboard-selftest-\(UUID())", defaults = UserDefaults(suiteName: suite)!
    func open() -> Store { Store(url: url, defaults: defaults) }
    func blobs() -> [String] { (try? fm.contentsOfDirectory(atPath: dir.appendingPathComponent("blobs").path)) ?? [] }
    func mode(_ p: String) -> Int { (try? fm.attributesOfItem(atPath: dir.appendingPathComponent(p).path))?[.posixPermissions] as? Int ?? 0 }
    /// Lets an image finish: it is prepared on the disk queue, then added on the main one.
    func settle(_ s: Store) { s.flush(); RunLoop.main.run(until: Date() + 0.05); s.flush() }

    let s = open()
    s.clips = c; s.flush()
    assert(open().clips == c, "history persists")
    assert(mode("history.json") == 0o600)
    s.clearUnpinned()
    assert(s.clips.map(\.text) == ["b"] && s.visible == s.clips, "clear keeps pinned")

    // Formatting
    s.add("hi", rich: ["rtf": Data("R".utf8), "html": Data("H".utf8)], app: nil); s.flush()
    let hi = s.clips.first { $0.text == "hi" }!
    assert(hi.rich == ["rtf", "html"] && blobs().count == 2 && mode("blobs") == 0o700 && mode("blobs/\(hi.id).rtf") == 0o600)
    s.add("hi", app: nil); s.flush()
    assert(s.clips.count == 2 && blobs().isEmpty, "plain re-copy drops old formatting")

    // Images: TIFF becomes PNG, repeats are merged, blobs go with their clip
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 20, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    for _ in 0..<2 { s.add(imageData: rep.tiffRepresentation!, isPNG: false, app: nil); settle(s) }
    let img = s.clips.filter { $0.image != nil }
    assert(img.count == 1 && img[0].image!.width == 40 && blobs() == img[0].blobNames, "same image kept once")
    s.add(imageData: Data("nope".utf8), isPNG: true, app: nil); settle(s)
    assert(s.clips.count == 3, "junk is not an image")

    // What lands on the pasteboard
    let d = AppDelegate(store: s), pb = NSPasteboard.withUniqueName()
    s.add("rich", rich: ["html": Data("<b>rich</b>".utf8)], app: nil)
    let rich = s.clips.first { $0.text == "rich" }!
    assert(d.write(rich, plain: false, to: pb) && pb.data(forType: .html) != nil && pb.string(forType: .string) == "rich")
    assert(d.write(rich, plain: true, to: pb) && pb.data(forType: .html) == nil && pb.string(forType: .string) == "rich")
    assert(d.write(img[0], plain: false, to: pb) && pb.data(forType: .png) != nil)
    assert(d.write(Clip(text: "h", files: [url.path, "/no/such"]), plain: false, to: pb))
    assert((pb.readObjects(forClasses: [NSURL.self]) as? [URL])?.map(\.lastPathComponent) == ["history.json"], "pastes the files that exist")
    assert(!d.write(Clip(text: "x", files: ["/no/such"]), plain: false, to: pb) && pb.types?.contains(.fileURL) == true, "missing file leaves the pasteboard alone")

    // What gets recorded from the pasteboard
    func copied(_ fill: (NSPasteboard) -> Void) -> Clip? {
        s.clips = []; pb.clearContents(); fill(pb); d.record(pb, app: nil); settle(s)
        return s.clips.first
    }
    let tiff = rep.tiffRepresentation!
    assert(copied { $0.writeObjects([url as NSURL]); $0.setString("history.json", forType: .string) }?.files?.count == 1, "files beat their names")
    assert(copied { $0.setString("1\t2", forType: .string); $0.setData(tiff, forType: .tiff) }?.image == nil, "text beats a picture of it")
    assert(copied { $0.setData(tiff, forType: .tiff) }?.image?.height == 20)
    assert(copied { $0.setString("pw", forType: .string); $0.setString("", forType: .init("org.nspasteboard.ConcealedType")) } == nil, "secrets skipped")
    assert(copied { $0.setString(" \n", forType: .string) } == nil)
    pb.releaseGlobally()

    // Search, typed forward, back and changed
    s.clips = ["Apple pie", "apple", "Plum"].map { Clip(text: $0) }
    func found(_ q: String) -> [String] { s.query = q; return s.visible.map(\.text) }
    assert(found("ap").count == 2 && found("apple p") == ["Apple pie"] && found("ap").count == 2 && found("pl").count == 3)
    s.add("PLAY", app: nil); assert(s.visible.count == 4 && found("").count == 4, "new copies join the results")

    // Settings
    s.clips = many; s.cap = 100
    for n in 0..<80 { s.add("n\(n)", app: nil) }
    assert(s.unpinnedCount == 100 && open().cap == 100, "size is remembered")
    s.cap = 50; assert(s.unpinnedCount == 50, "lowering trims")
    let k = HotKey(code: UInt32(kVK_Space), mods: UInt32(controlKey | optionKey))
    s.hotKey = k; s.theme = .forest
    assert(open().hotKey == k && k.keys == ["⌃", "⌥", "Space"] && open().theme == .forest)
    assert(HotKey(code: 0, mods: UInt32(shiftKey)).problem != nil && HotKey(code: UInt32(kVK_ANSI_V), mods: UInt32(cmdKey)).problem != nil)
    assert(HotKey.standard.problem == nil && k.problem == nil)

    // Launch: stray blobs are swept, old files load, unreadable ones are kept aside
    s.flush()
    try? Data().write(to: dir.appendingPathComponent("blobs/stray.png"))
    open().flush(); assert(!blobs().contains("stray.png"))
    try? #"[{"id":"5C6B1F0E-0000-4000-8000-000000000001","text":"old","date":0,"pinned":false}]"#.write(to: url, atomically: true, encoding: .utf8)
    assert(open().clips.map(\.text) == ["old"], "0.2 history loads")
    try? "garbage".write(to: url, atomically: true, encoding: .utf8)
    assert(open().clips.isEmpty && fm.fileExists(atPath: url.path + ".bak"), "corrupt file kept aside")
    UserDefaults.standard.removePersistentDomain(forName: suite)
    try? fm.removeItem(at: dir)

    // Updates
    assert(isNewer("0.10.0", than: "0.9.1") && isNewer("1.0", than: "0.9.9") && !isNewer("0.2.0", than: "0.2.0") && !isNewer("0.2", than: "0.2.0-3-gabc"))
    func release(_ tag: String, _ link: String) -> Release? {
        Release(json: Data(#"{"tag_name":"\#(tag)","assets":[{"name":"S.dmg","browser_download_url":"\#(link)"}]}"#.utf8))
    }
    assert(release("v0.4.0", "https://github.com/x.dmg")?.version == "0.4.0")
    assert(release("v0.4.0", "https://evil.example/x.dmg")?.download == releasesURL && release("latest", "https://github.com/x.dmg") == nil)

    let vf = NSRect(x: 0, y: 0, width: 1000, height: 800), sz = NSSize(width: 380, height: 500)
    assert(clamped(NSPoint(x: 900, y: 700), size: sz, in: vf) == NSPoint(x: 620, y: 300), "panel kept on screen")
    assert(clamped(NSPoint(x: -50, y: -50), size: sz, in: vf) == .zero, "panel kept on screen")
    assert(kind(of: "https://x.com/a") == .url && kind(of: "#8B5CF6") == .color)
    assert(kind(of: "git status") == .code && kind(of: "Thanks! See you") == .text)
    assert(preview("  \n hey ") == "hey" && preview(String(repeating: "x", count: 9999)).count == 400)
    assert(fileTitle(["/a/x", "/a/y"]) == "x and y" && fileTitle(["/a/x", "/a/y", "/a/z"]) == "x, y and 1 more")
    assert(ago(t0, now: t0 + 30) == "Just now" && ago(t0, now: t0 + 240) == "4m ago" && ago(t0, now: t0 + 90000) == "1d ago")
    print("selftest ok")
    exit(0)
}
