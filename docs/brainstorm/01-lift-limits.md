# Lift the 0.2 limits

**Moment:** you copied a screenshot, some Finder files or a formatted paragraph an hour ago and want it back. Today it is gone or flattened to plain text.
**Goal:** bring back whatever was copied, and set the app up without leaving it.

## 1. Images, files and formatting

| Approach | Good | Bad |
|---|---|---|
| A. Save every pasteboard type as is | Perfect fidelity | Huge history, private app formats, hard to preview |
| **B. Save four known kinds** | Predictable size, clear previews | App-private formats (e.g. Figma layers) are lost |
| C. Images only | Smallest | Leaves two of the limits in place |

**Recommend B.** The first match wins:

1. **Files:** store the paths, not the contents. A moved or deleted file shows as missing and can't be pasted.
2. **Text:** plain text, plus RTF/HTML when present. Plain text stays the search key.
3. **Image:** PNG or TIFF, saved as PNG. Skipped above 20 MB.

- Files come first because Finder also puts the file name on the clipboard as text. Text beats image because spreadsheets also offer a picture of the cells (guess: check with Excel/Numbers).
- **Paste:** ↩ keeps formatting, ⇧↩ pastes plain text. This changes ↩, which always pastes plain today.
- **Search** covers text and file names. No text recognition inside images.

## 2. Shortcut and history size

- New **Settings…** window (⌘, in the menu). The ⓘ popover stays a shortcut list plus its existing switch.
- **Shortcut:** click, press the new keys. Needs ⌘, ⌃ or ⌥. Reset returns to ⇧⌘V. The menu and ⓘ show the current one.
- **History size:** 50, 100, 200 or 500. Lowering it deletes the oldest unpinned items, so it asks first when that would happen.

## 3. Updates

| Approach | Good | Bad |
|---|---|---|
| **A. Check GitHub, then download the DMG in the browser** | Small, no dependency | You still drag the app over |
| B. Sparkle, installs itself | Smoothest | First dependency, signing keys, appcast; see below |

**Recommend A.** Releases are signed ad-hoc, so macOS sees each version as a different app and the Accessibility permission has to be granted again. A silent self-update would therefore break auto-paste every time. B makes sense once releases are signed with a Developer ID (paid Apple membership).

- Check when the menu item is clicked. An automatic daily check is a Settings switch, **off by default**, because the readme promises no network requests. The readme gets updated.

## 4. Open at login

A switch in Settings using `SMAppService.mainApp`. It reads the real system state, so a change made in System Settings shows correctly. Off by default.

## 5. Clear History in the menu bar

Not on the original limits list, but it wipes everything unpinned in one click. Add a confirmation.

## 6. Themes (added during the mock)

- One picker in Settings: System (default, as today), Light, Dark, Paper, Midnight, Forest.
- Light and Dark keep the frosted background and the Mac's accent colour. The other three use their own solid background, text and accent.
- Themes colour the popup only. Settings, menus and messages stay standard macOS.
- No custom colour editor. Each theme is a small set of colours, so adding one later is cheap.

## Impact

- **Saved data:** `Clip` gains optional fields, so existing history loads unchanged. Images and RTF/HTML go in a `blobs/` folder beside `history.json`, readable only by you, and are deleted with their item.
- **Going back to 0.2:** text still loads; image items would show as blank rows.
- **Code:** all three source files, plus a new one for Settings. Self-tests for type priority, duplicates, blob clean-up, size change and version comparison.
- **Permissions:** none new. **Dependencies:** none.
- Password-manager items are still skipped before anything is read.

## Facts

- `SMAppService.mainApp` needs macOS 13+ (we require 14) and a signed app: SDK header.
- Carbon only reports a shortcut clash when both apps register it as exclusive, so we can't reliably warn that one is taken: SDK header.
- The GitHub releases API works without a login, 60 requests an hour per address: checked 2026-12-28.
- Releases are ad-hoc signed: `build.sh`, and `codesign` on the installed 0.2 app.
- Guess: open at login works with ad-hoc signing. Test before release.

## Decisions (2026-12-28)

1. ↩ keeps formatting, ⇧↩ pastes plain text.
2. Updates: A, check in the app and download the DMG.
3. Daily check is a switch, off by default.

## Built differently from the mock

- Item menus have no shortcut hints. SwiftUI would make them live, and ⌘⌫ would delete a clip while you edit the search.
- If only some of several files are gone, the row says how many and pasting gives you the rest.
- ⌥-drag works for one file at a time; several files can only be pasted.
- ⌘V alone is rejected as the shortcut, because Stashboard pastes by sending ⌘V.
