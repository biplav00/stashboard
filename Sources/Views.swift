import AppKit
import SwiftUI

enum Action { case select, paste, pin, delete }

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
    let key: String
    var body: some View {
        Text(key)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .frame(minWidth: 20, minHeight: 20)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: .controlColor))
                .shadow(color: .black.opacity(0.15), radius: 0, y: 1))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5))
    }
}

struct Shortcut: View {
    let keys: [String], label: String
    var body: some View {
        HStack(spacing: 5) {
            HStack(spacing: 2) { ForEach(keys, id: \.self, content: Keycap.init) }
            Text(label)
        }
        .font(.system(size: 11)).foregroundStyle(.secondary)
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
    let act: (Action) -> Void
    let onHover: (Bool) -> Void

    var body: some View {
        let t = clip.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let k = kind(of: t)
        HStack(alignment: .top, spacing: 10) {
            icon(k, t).frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: 3) {
                content(k, t).font(.system(size: 13)).lineLimit(2)
                if showSource {
                    Text([clip.app, ago(clip.date)].compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 2) {
                Menu { menuItems } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .opacity(hover || selected ? 1 : 0)
                    .accessibilityLabel("More actions")
                if clip.pinned {
                    Image(systemName: "pin.fill").font(.system(size: 10)).foregroundStyle(.secondary)
                        .accessibilityLabel("Pinned")
                }
            }
            .frame(height: 18)
        }
        .padding(.horizontal, 8).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(selected ? Color.accentColor.opacity(0.22) : Color.primary.opacity(hover ? 0.06 : 0)))
        .contentShape(Rectangle())
        .onHover(perform: onHover)
        // Simultaneous taps: a plain onTapGesture(count: 2) swallows the drag on macOS.
        .simultaneousGesture(TapGesture(count: 2).onEnded { act(.paste) })
        .simultaneousGesture(TapGesture().onEnded { act(.select) })
        .onDrag { NSItemProvider(object: clip.text as NSString) }  // ⌥-drag drops the clip into any app that accepts text
        .contextMenu { menuItems }
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    /// Leading type glyph: lets you scan for "the link" or "the command" without reading every row.
    @ViewBuilder private func icon(_ k: Kind, _ t: String) -> some View {
        switch k {
        case .color:
            RoundedRectangle(cornerRadius: 4).fill(hexColor(t)).padding(2)
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.primary.opacity(0.2), lineWidth: 0.5).padding(2))
        default:
            Image(systemName: k == .url ? "link" : k == .code ? "terminal" : "text.alignleft")
                .font(.system(size: 12)).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func content(_ k: Kind, _ t: String) -> some View {
        switch k {
        case .url: Text(t).foregroundStyle(Color.accentColor).truncationMode(.middle)
        case .code: Text(t).font(.system(size: 12, design: .monospaced))
        case .color, .text: Text(t)
        }
    }

    @ViewBuilder private var menuItems: some View {
        Button("Paste") { act(.paste) }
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
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search clipboard history", text: $store.query).textFieldStyle(.plain)
                    .font(.system(size: 15)).focused($searchFocused)
                clearButton
                Button { store.showHelp.toggle() } label: { Image(systemName: store.showHelp ? "info.circle.fill" : "info.circle") }
                    .buttonStyle(.borderless).foregroundStyle(store.showHelp ? Color.accentColor : .secondary)
                    .help("Keyboard shortcuts").accessibilityLabel("Keyboard shortcuts")
            }
            .padding(.horizontal, 14).frame(height: 46)
            Divider()

            list

        }
        .overlay(alignment: .topTrailing) { if store.showHelp { shortcuts } }
        .frame(width: 380, height: 500)
        .background(VisualEffect())
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
        .onAppear { searchFocused = true }
    }

    /// Clearing is destructive, so it takes two clicks: the first turns the button into a red confirmation.
    @ViewBuilder private var clearButton: some View {
        let n = store.clips.filter { !$0.pinned }.count
        if store.confirmClear {
            Button("Clear \(n) item\(n == 1 ? "" : "s")") { clearAll(); store.confirmClear = false }
                .buttonStyle(.borderless).font(.system(size: 12, weight: .medium)).foregroundStyle(.red)
        } else {
            Button { store.confirmClear = true } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless).foregroundStyle(.secondary)
                .disabled(n == 0).help("Clear history (keeps pinned)")
                .accessibilityLabel("Clear history")
        }
    }

    private var shortcuts: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Shortcuts").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            Shortcut(keys: ["⇧", "⌘", "V"], label: "Open from any app")
            Shortcut(keys: ["↑", "↓"], label: "Move selection")
            Shortcut(keys: ["↩"], label: "Paste")
            Shortcut(keys: ["⌘", "P"], label: "Pin / unpin")
            Shortcut(keys: ["⌘", "⌫"], label: "Delete")
            Shortcut(keys: ["⌥", "drag"], label: "Drag item out")
            Shortcut(keys: ["esc"], label: "Close")
            Divider()
            Toggle("Show where and when copied", isOn: $store.showSource)
                .toggleStyle(.switch).controlSize(.mini).font(.system(size: 11))
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.regularMaterial)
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
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                Text(store.clips.isEmpty ? "Copy something with ⌘C and it shows up here" : "Try a different word")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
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
                                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                                    .padding(EdgeInsets(top: i == 0 ? 2 : 10, leading: 8, bottom: 3, trailing: 0))
                                    .accessibilityAddTraits(.isHeader)
                            }
                            CardView(clip: c, selected: c.id == store.selection, hover: c.id == store.hover,
                                     showSource: store.showSource,
                                     act: { act(c, $0) },
                                     onHover: { store.hover = $0 ? c.id : (store.hover == c.id ? nil : store.hover) })
                                .id(c.id)
                        }
                    }
                    .padding(6)
                }
                .onChange(of: store.selection) { _, id in if let id { proxy.scrollTo(id) } }
            }
        }
    }
}
