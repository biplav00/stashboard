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

    // No size limits
    let noise = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 3000, pixelsHigh: 2500, bitsPerSample: 8, samplesPerPixel: 4,
                                 hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    arc4random_buf(noise.bitmapData!, noise.bytesPerRow * 2500)
    s.clips = []; s.add(imageData: noise.tiffRepresentation!, isPNG: false, app: nil); settle(s)
    assert(s.blob(s.clips[0], "png")!.count > 20_000_000, "big image kept")
    pb.clearContents(); pb.setString("t", forType: .string); pb.setData(Data(count: 6_000_000), forType: .rtf)
    d.record(pb, app: nil)
    assert(s.blob(s.clips[0], "rtf")?.count == 6_000_000, "big formatting kept")

    // Copied files outlive their originals
    func wait(_ what: String, _ done: () -> Bool) {
        let end = Date() + 10
        while !done() { assert(Date() < end, "timed out: \(what)"); RunLoop.main.run(until: Date() + 0.01); s.flush() }
    }
    let src = dir.appendingPathComponent("src")
    func make(_ p: String, _ text: String) -> String {
        let u = src.appendingPathComponent(p)
        try! fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! Data(text.utf8).write(to: u)
        return u.path
    }
    func kept(_ c: Clip) -> [String] { (try? fm.subpathsOfDirectory(atPath: dir.appendingPathComponent("blobs/\(c.id).files").path))?.sorted() ?? [] }
    let a1 = make("1/a.txt", "one"), a2 = make("2/a.txt", "two"), inner = make("folder/in.txt", "in"), locked = make("locked/l.txt", "l")
    let target = make("target.txt", "mine")
    try! fm.createSymbolicLink(atPath: src.path + "/locked/link", withDestinationPath: target)
    chmod(target, 0o644)
    s.clips = []
    let group = [a1, a2, (inner as NSString).deletingLastPathComponent, (locked as NSString).deletingLastPathComponent]
    chflags(locked, UInt32(UF_IMMUTABLE)); chmod(group[3], 0o500)
    // Folders like Desktop carry a "deny delete" rule, which is copied along.
    let acl = try! Process.run(URL(fileURLWithPath: "/bin/chmod"), arguments: ["+a", "everyone deny delete", group[2]]); acl.waitUntilExit()
    s.add(files: group, app: nil)
    let f = s.clips[0]
    wait("files copied") { kept(f).contains("3/locked/l.txt") && !blobs().contains("\(f.id).partial") }
    chmod(group[3], 0o700); chflags(locked, 0); try! fm.removeItem(at: src.appendingPathComponent("1")); try! fm.removeItem(at: src.appendingPathComponent("2"))
    discard(URL(fileURLWithPath: group[2])); try! fm.removeItem(atPath: group[3])
    assert(d.write(f, plain: false, to: pb))
    let back = pb.readObjects(forClasses: [NSURL.self]) as! [URL]
    assert(back.map(\.lastPathComponent) == ["a.txt", "a.txt", "folder", "locked"], "original names")
    assert(back.prefix(2).map { try! String(contentsOf: $0, encoding: .utf8) } == ["one", "two"], "same names stay apart")
    s.checkFiles(); RunLoop.main.run(until: Date() + 0.1); assert(s.missing.isEmpty)
    s.remove(f.id); s.flush()
    assert(!blobs().contains { $0.hasPrefix("\(f.id)") }, "copies go with the clip, locked or not")
    assert(try! fm.attributesOfItem(atPath: target)[.posixPermissions] as! Int == 0o644, "a link's target is left alone")
    let quick = make("q.txt", "q")
    s.add(files: [quick], app: nil); s.clips = []
    RunLoop.main.run(until: Date() + 0.5); s.flush()
    assert(blobs().isEmpty, "deleted while copying leaves nothing")
    s.add(files: [dir.path], app: nil); RunLoop.main.run(until: Date() + 0.3)
    assert(kept(s.clips[0]).isEmpty, "never copies itself")

    // Entries with nothing left to paste go, pinned or not
    let shut = make("shut/s.txt", "s"), shutDir = (shut as NSString).deletingLastPathComponent
    chmod(shutDir, 0)
    s.clips = [Clip(text: "dead", files: ["/no/such"]), Clip(text: "pinned dead", pinned: true, files: ["/no/a", "/no/b"]), Clip(text: "text"),
               Clip(text: "partly", files: [quick, "/no/such"]), Clip(text: "unplugged", files: ["/Volumes/\(UUID())/x"]), Clip(text: "no access", files: [shut])]
    s.add(imageData: rep.tiffRepresentation!, isPNG: false, app: nil); settle(s)
    let lost = make("lost.txt", "kept"); s.add(files: [lost], app: nil)
    let keptClip = s.clips.first { $0.text == "lost.txt" }!
    wait("copy") { !kept(keptClip).isEmpty && !blobs().contains("\(keptClip.id).partial") }
    try! fm.removeItem(atPath: lost)
    s.selection = s.clips.first { $0.text == "pinned dead" }!.id
    s.checkFiles(); wait("dead entries") { s.clips.count == 6 }
    assert(Set(s.clips.map(\.text)) == ["text", "partly", "unplugged", "no access", "", "lost.txt"] && s.selection == s.clips[0].id)
    assert(s.missing[s.clips.first { $0.text == "partly" }!.id] == 1)
    try! fm.removeItem(at: s.blobURL(s.clips.first { $0.image != nil }!, "png"))
    try! fm.removeItem(at: s.blobURL(keptClip, "files"))
    s.checkFiles(); wait("lost data") { s.clips.count == 4 }
    assert(!s.clips.contains { $0.image != nil || $0.id == keptClip.id }, "gone once our copy is gone too")
    assert(!isUnplugged("/Users/x") && !isUnplugged("/Volumes/" + (try! fm.contentsOfDirectory(atPath: "/Volumes").first ?? "") + "/x"))
    chmod(shutDir, 0o700)

    // Raw video data
    let mp4 = NSPasteboard.PasteboardType("public.mpeg-4")
    let v1 = copied { $0.setData(Data("movie".utf8), forType: mp4) }!
    d.record(pb, app: nil); settle(s)
    assert(s.clips.count == 1 && v1.media != nil && d.write(v1, plain: false, to: pb), "same video kept once")
    assert(try! Data(contentsOf: (pb.readObjects(forClasses: [NSURL.self]) as! [URL])[0]) == Data("movie".utf8))
    assert(copied { $0.setString("x", forType: .string); $0.setData(Data("movie".utf8), forType: mp4) }?.files == nil, "text beats video")

    // Previews
    let pic = src.appendingPathComponent("p.png"), fake = make("fake.png", "not a picture")
    try! rep.representation(using: .png, properties: [:])!.write(to: pic)
    s.clips = []; s.add(files: [pic.path], app: nil); s.add(files: [fake], app: nil); s.clips.forEach(s.loadThumb)
    wait("previews") { s.thumbs[s.clips[1].id] != nil && s.noPreview.contains(s.clips[0].id) }

    // Clean-up by age
    let now = Date(), old = now - 3 * 86400
    s.clips = [Clip(text: "new", date: now), Clip(text: "pin", date: old, pinned: true)]
    s.add(files: [quick], app: nil)
    let aged = s.clips.first { $0.files != nil }!.id
    wait("copy") { blobs().contains("\(aged).files") && !blobs().contains("\(aged).partial") }
    s.clips = s.clips.map { var c = $0; if c.id == aged { c.date = old }; return c }
    s.prune(); s.keepDays = 7; assert(s.clips.count == 3, "forever and 7 days keep it")
    s.keepDays = 2; s.flush()
    assert(Set(s.clips.map(\.text)) == ["new", "pin"] && blobs().isEmpty && open().keepDays == 2, "old items and their files go")
    s.keepDays = 0; defaults.set(5, forKey: "keepDays"); assert(open().keepDays == 0, "unknown age is forever")
    pb.releaseGlobally()

    // Search, typed forward, back and changed
    s.clips = ["Apple pie", "apple", "Plum"].map { Clip(text: $0) }
    func found(_ q: String) -> [String] { s.query = q; return s.visible.map(\.text) }
    assert(found("ap").count == 2 && found("apple p") == ["Apple pie"] && found("ap").count == 2 && found("pl").count == 3)
    s.add("PLAY", app: nil); assert(s.visible.count == 4 && found("").count == 4, "new copies join the results")

    for (t, q, hit) in [("Hello World", "O w", true), ("aab", "AB", true), ("ab", "abc", false), ("[x]", "{", false), ("Café", "CAFÉ", true),
                        ("cafe", "é", false), ("Café", "caf", true), ("नमस्ते", "नम", true), ("I", "ı", "I".localizedCaseInsensitiveContains("ı")),
                        ("STRASSE", "straß", true), ("abc", "Ａ", "abc".localizedCaseInsensitiveContains("Ａ"))] {
        assert(matches(t, q) == hit, "search \(q) in \(t)")
    }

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
    let press = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift, .option, .control], timestamp: 0, windowNumber: 0,
                                 context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(kVK_Space))!
    let all = HotKey(press)
    assert(all.mods == UInt32(cmdKey | shiftKey | optionKey | controlKey) && all.keys == ["⌃", "⌥", "⇧", "⌘", "Space"])
    assert(all.modifierFlags == [.command, .shift, .option, .control] && k.modifierFlags == [.control, .option])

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
