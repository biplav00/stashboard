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
    let act: (Action) -> Void
    let onHover: (Bool) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                content.font(.system(size: 13)).lineLimit(3)
                Text([clip.app, ago(clip.date)].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 11)).foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(spacing: 4) {
                Menu { menuItems } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .opacity(hover || selected ? 1 : 0)
                    .accessibilityLabel("More actions")
                if clip.pinned {
                    Image(systemName: "pin.fill").font(.system(size: 10)).foregroundStyle(Color.accentColor)
                        .accessibilityLabel("Pinned")
                }
            }
        }
        .padding(EdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 8))
        .background(RoundedRectangle(cornerRadius: 8)
            .fill(Color.primary.opacity(selected ? 0.09 : hover ? 0.075 : 0.045)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2))
        .contentShape(Rectangle())
        .onHover(perform: onHover)
        .onTapGesture(count: 2) { act(.paste) }
        .onTapGesture { act(.select) }
        .contextMenu { menuItems }
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder private var content: some View {
        let t = clip.text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind(of: t) {
        case .url: Text(t).foregroundStyle(Color.accentColor)
        case .code: Text(t).font(.system(size: 12, design: .monospaced))
        case .color:
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 3).fill(hexColor(t)).frame(width: 12, height: 12)
                    .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(.black.opacity(0.2), lineWidth: 0.5))
                Text(t)
            }
        case .text: Text(t)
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
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 18, height: 18)
                    Text("Stashboard").font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Button("Clear All", action: clearAll)
                        .buttonStyle(.borderless).font(.system(size: 12)).foregroundStyle(Color.accentColor)
                }
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search", text: $store.query).textFieldStyle(.plain).focused($searchFocused)
                }
                .padding(.horizontal, 8).frame(height: 28)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.045)))
                .overlay(RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(searchFocused ? Color.accentColor : Color.primary.opacity(0.1), lineWidth: searchFocused ? 1 : 0.5))
            }
            .padding(EdgeInsets(top: 12, leading: 12, bottom: 10, trailing: 12))

            list

            Divider()
            HStack {
                Shortcut(keys: ["↩"], label: "Paste"); Spacer()
                Shortcut(keys: ["⌘", "P"], label: "Pin"); Spacer()
                Shortcut(keys: ["⌫"], label: "Delete"); Spacer()
                Shortcut(keys: ["esc"], label: "Close")
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
        }
        .frame(width: 380, height: 500)
        .background(VisualEffect())
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
        .onAppear { searchFocused = true }
    }

    @ViewBuilder private var list: some View {
        let v = store.visible
        if v.isEmpty {
            VStack(spacing: 4) {
                Text(store.clips.isEmpty ? "Nothing copied yet" : "No results for “\(store.query)”").foregroundStyle(.secondary)
                if store.clips.isEmpty {
                    Text("Copy something and it will appear here").font(.system(size: 11)).foregroundStyle(.tertiary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let hasPinned = v.contains(where: \.pinned)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(v.enumerated()), id: \.element.id) { i, c in
                            if hasPinned && (i == 0 || v[i - 1].pinned != c.pinned) {
                                Text(c.pinned ? "Pinned" : "Recent")
                                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                                    .padding(EdgeInsets(top: i == 0 ? 0 : 8, leading: 4, bottom: 2, trailing: 0))
                                    .accessibilityAddTraits(.isHeader)
                            }
                            CardView(clip: c, selected: c.id == store.selection, hover: c.id == store.hover,
                                     act: { act(c, $0) },
                                     onHover: { store.hover = $0 ? c.id : (store.hover == c.id ? nil : store.hover) })
                                .id(c.id)
                        }
                    }
                    .padding(.horizontal, 12).padding(.bottom, 10)
                }
                .onChange(of: store.selection) { _, id in if let id { proxy.scrollTo(id) } }
            }
        }
    }
}
