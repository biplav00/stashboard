import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum Action { case select, paste, pastePlain, pin, delete }

/// Frosted window background that follows light/dark mode.
struct VisualEffect: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .popover
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

struct Keycap: View {
    let key: String, theme: Theme
    var body: some View {
        Text(key)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(theme.secondary)
            .padding(.horizontal, 5)
            .frame(minWidth: 20, minHeight: 20)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: .controlColor))
                .shadow(color: .black.opacity(0.15), radius: 0, y: 1))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5))
    }
}

struct Shortcut: View {
    let keys: [String], label: String, theme: Theme
    var body: some View {
        HStack(spacing: 5) {
            HStack(spacing: 2) { ForEach(keys, id: \.self) { Keycap(key: $0, theme: theme) } }
            Text(label)
        }
        .font(.system(size: 11)).foregroundStyle(theme.secondary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label): \(keys.joined(separator: " "))")
    }
}

func hexColor(_ s: String) -> Color {
    let v = UInt32(s.dropFirst(), radix: 16) ?? 0
    return Color(red: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255)
}

struct CardView: View {
    let clip: Clip
    let selected: Bool
    let hover: Bool
    let showSource: Bool
    let theme: Theme
    let thumb: NSImage?
    let noPreview: Bool
    let missing: Int
    let drag: () -> NSItemProvider
    let act: (Action) -> Void
    let onHover: (Bool) -> Void

    var body: some View {
        let t = clip.files.map(fileTitle) ?? preview(clip.text)
        let k = clip.files == nil ? kind(of: t) : .text
        HStack(alignment: .top, spacing: 10) {
            icon(k, t).frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: 3) {
                content(k, t).font(.system(size: 13)).lineLimit(2)
                if showSource || missing > 0 { meta.font(.system(size: 11)).foregroundStyle(theme.secondary).lineLimit(1).truncationMode(.middle) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 2) {
                Menu { menuItems } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .opacity(hover || selected ? 1 : 0)
                    .accessibilityLabel("More actions")
                if clip.pinned {
                    Image(systemName: "pin.fill").font(.system(size: 10)).foregroundStyle(theme.secondary)
                        .accessibilityLabel("Pinned")
                }
            }
            .frame(height: 18)
        }
        .padding(.horizontal, 8).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(selected ? theme.accent.opacity(0.22) : Color.primary.opacity(hover ? 0.06 : 0)))
        .contentShape(Rectangle())
        .onHover(perform: onHover)
        // Simultaneous taps: a plain onTapGesture(count: 2) swallows the drag on macOS.
        .simultaneousGesture(TapGesture(count: 2).onEnded { act(.paste) })
        .simultaneousGesture(TapGesture().onEnded { act(.select) })
        .onDrag(drag)  // ⌥-drag drops the clip into any app that accepts it
        .contextMenu { menuItems }
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    private var allMissing: Bool { missing > 0 && missing == clip.files?.count }

    private var meta: Text {
        var parts: [String] = []
        if showSource {
            parts = [clip.app, ago(clip.date)].compactMap { $0 }
            if let i = clip.image { parts.append("\(i.width) × \(i.height)") }
            if let f = clip.files?.first, missing == 0, !f.contains("/\(clip.id).files/") {
                parts.append((((f as NSString).deletingLastPathComponent) as NSString).abbreviatingWithTildeInPath)
            }
        }
        let start = Text(parts.joined(separator: " · "))
        guard missing > 0, let total = clip.files?.count else { return start }
        let what = total == 1 ? "File not found" : allMissing ? "Files not found" : "\(missing) of \(total) files not found"
        return Text("\(start)\(parts.isEmpty ? "" : " · ")\(Text(what).foregroundStyle(theme.red))")
    }

    private func symbol(_ k: Kind) -> String {
        if let f = clip.files { return f.count == 1 ? "doc" : "doc.on.doc" }
        if clip.image != nil { return "photo" }
        switch k {
        case .url: return "link"
        case .code: return "terminal"
        default: return clip.rich == nil ? "text.alignleft" : "textformat"
        }
    }

    /// Leading type glyph: lets you scan for "the link" or "the command" without reading every row.
    @ViewBuilder private func icon(_ k: Kind, _ t: String) -> some View {
        switch k {
        case .color:
            RoundedRectangle(cornerRadius: 4).fill(hexColor(t)).padding(2)
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.primary.opacity(0.2), lineWidth: 0.5).padding(2))
        default:
            Image(systemName: symbol(k))
                .font(.system(size: 12)).foregroundStyle(theme.secondary)
        }
    }

    @ViewBuilder private func content(_ k: Kind, _ t: String) -> some View {
        if let i = clip.image {
            // Sized from the stored dimensions, so rows don't jump when the thumbnail arrives.
            let w = Double(max(i.width, 1)), h = Double(max(i.height, 1)), scale = min(1, 64 / h, 290 / w)
            picture(w * scale, h * scale)
                .accessibilityElement().accessibilityLabel("Image, \(i.width) by \(i.height)")
        } else if let media = clip.media, !noPreview, !allMissing {
            let size = thumb?.size ?? NSSize(width: 114, height: 64), scale = min(64 / max(size.height, 1), 290 / max(size.width, 1))
            VStack(alignment: .leading, spacing: 4) {
                Text(t)
                // Always 64 high, so rows don't jump when the picture arrives.
                picture(size.width * scale, size.height * scale)
                    .overlay {
                        if thumb != nil && media.conforms(to: .movie) {
                            Image(systemName: "play.fill").font(.system(size: 10)).foregroundStyle(.white)
                                .frame(width: 24, height: 24).background(Circle().fill(.black.opacity(0.55)))
                        }
                    }
                    .frame(height: 64)
                    .accessibilityHidden(true)
            }
        } else {
            switch k {
            case .url: Text(t).foregroundStyle(theme.accent).truncationMode(.middle)
            case .code: Text(t).font(.system(size: 12, design: .monospaced))
            case .color, .text: Text(t).foregroundStyle(allMissing ? theme.secondary : AnyShapeStyle(.primary))
            }
        }
    }

    private func picture(_ width: Double, _ height: Double) -> some View {
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        return ZStack {
            shape.fill(Color.primary.opacity(0.08))
            if let thumb { Image(nsImage: thumb).resizable() }
        }
        .frame(width: max(width, 8), height: max(height, 8))
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5))
    }

    @ViewBuilder private var menuItems: some View {
        // No shortcut hints here: SwiftUI would make them live and ⌘⌫ would delete a clip while you edit the search.
        Button("Paste") { act(.paste) }.disabled(allMissing)
        if clip.rich != nil { Button("Paste as Plain Text") { act(.pastePlain) } }
        Button(clip.pinned ? "Unpin" : "Pin") { act(.pin) }
        Divider()
        Button("Delete", role: .destructive) { act(.delete) }
    }
}

struct PanelView: View {
    @ObservedObject var store: Store
    let act: (Clip, Action) -> Void
    let clearAll: () -> Void
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(store.theme.secondary)
                TextField("Search clipboard history", text: $store.query, prompt: Text("Search clipboard history").foregroundStyle(store.theme.secondary)).textFieldStyle(.plain)
                    .font(.system(size: 15)).focused($searchFocused)
                clearButton
                Button { store.showHelp.toggle() } label: { Image(systemName: store.showHelp ? "info.circle.fill" : "info.circle") }
                    .buttonStyle(.borderless).foregroundStyle(store.showHelp ? AnyShapeStyle(store.theme.accent) : store.theme.secondary)
                    .help("Keyboard shortcuts").accessibilityLabel("Keyboard shortcuts")
            }
            .padding(.horizontal, 14).frame(height: 46)
            line

            list

        }
        .overlay(alignment: .topTrailing) { if store.showHelp { shortcuts } }
        .frame(width: 380, height: 500)
        .background { if let c = store.theme.panel { c } else { VisualEffect() } }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
        .themed(store.theme)
        .onAppear { searchFocused = true }
    }

    /// Divider() takes the theme's text colour, which is far too strong for a hairline.
    private var line: some View { Color.primary.opacity(0.12).frame(height: 1) }

    /// Clearing is destructive, so it takes two clicks: the first turns the button into a red confirmation.
    @ViewBuilder private var clearButton: some View {
        let n = store.unpinnedCount
        if store.confirmClear {
            Button("Clear \(n) item\(n == 1 ? "" : "s")") { clearAll(); store.confirmClear = false }
                .buttonStyle(.borderless).font(.system(size: 12, weight: .medium)).foregroundStyle(store.theme.red)
        } else {
            Button { store.confirmClear = true } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless).foregroundStyle(store.theme.secondary)
                .disabled(n == 0).help("Clear history (keeps pinned)")
                .accessibilityLabel("Clear history")
        }
    }

    private var shortcuts: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Shortcuts").font(.system(size: 11, weight: .semibold)).foregroundStyle(store.theme.secondary)
            Shortcut(keys: store.hotKey.keys, label: "Open from any app", theme: store.theme)
            Shortcut(keys: ["↑", "↓"], label: "Move selection", theme: store.theme)
            Shortcut(keys: ["↩"], label: "Paste", theme: store.theme)
            Shortcut(keys: ["⇧", "↩"], label: "Paste as plain text", theme: store.theme)
            Shortcut(keys: ["⌘", "P"], label: "Pin / unpin", theme: store.theme)
            Shortcut(keys: ["⌘", "⌫"], label: "Delete", theme: store.theme)
            Shortcut(keys: ["⌥", "drag"], label: "Drag item out", theme: store.theme)
            Shortcut(keys: ["esc"], label: "Close", theme: store.theme)
            line
            Toggle("Show where and when copied", isOn: $store.showSource)
                .toggleStyle(.switch).controlSize(.mini).font(.system(size: 11))
        }
        .fixedSize()  // or the line would stretch the card across the popup
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(store.theme.panel.map(AnyShapeStyle.init) ?? AnyShapeStyle(.regularMaterial))
            .shadow(color: .black.opacity(0.2), radius: 8, y: 2))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
        .padding(.top, 44).padding(.trailing, 8)
    }

    @ViewBuilder private var list: some View {
        let v = store.visible
        if v.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: store.clips.isEmpty ? "doc.on.clipboard" : "magnifyingglass")
                    .font(.system(size: 28, weight: .light)).foregroundStyle(.tertiary).padding(.bottom, 4)
                Text(store.clips.isEmpty ? "Nothing copied yet" : "No results for “\(store.query)”")
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(store.theme.secondary)
                Text(store.clips.isEmpty ? "Copy something with ⌘C and it shows up here" : "Try a different word")
                    .font(.system(size: 11)).foregroundStyle(store.theme.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let hasPinned = v.contains(where: \.pinned)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(v.enumerated()), id: \.element.id) { i, c in
                            if hasPinned && (i == 0 || v[i - 1].pinned != c.pinned) {
                                Text(c.pinned ? "Pinned" : "Recent")
                                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(store.theme.secondary)
                                    .padding(EdgeInsets(top: i == 0 ? 2 : 10, leading: 8, bottom: 3, trailing: 0))
                                    .accessibilityAddTraits(.isHeader)
                            }
                            CardView(clip: c, selected: c.id == store.selection, hover: c.id == store.hover,
                                     showSource: store.showSource, theme: store.theme,
                                     thumb: store.thumbs[c.id], noPreview: store.noPreview.contains(c.id), missing: store.missing[c.id] ?? 0,
                                     drag: { store.dragItem(c) },
                                     act: { act(c, $0) },
                                     onHover: { store.hover = $0 ? c.id : (store.hover == c.id ? nil : store.hover) })
                                .id(c.id)
                                .onAppear { store.loadThumb(c) }
                        }
                    }
                    .padding(6)
                }
                .onChange(of: store.selection) { _, id in if let id { proxy.scrollTo(id) } }
            }
        }
    }
}
