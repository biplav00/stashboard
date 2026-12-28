<p align="center"><img src="Resources/AppIcon.png" width="128" alt="Stashboard icon"></p>

<h1 align="center">Stashboard</h1>

<p align="center">Clipboard history for macOS, like <kbd>Win</kbd>+<kbd>V</kbd> on Windows.<br>
Press <kbd>⇧</kbd><kbd>⌘</kbd><kbd>V</kbd> anywhere, pick something you copied earlier, and it's pasted.</p>

<p align="center"><img src="docs/screenshot.png" width="380" alt="Stashboard popup showing recent clipboard items"></p>

## Features

- **History of everything you copy**: text with its formatting, images and files. Newest first, no duplicates, any size, 50 to 500 items.
- **Files stay pasteable** after the original is moved or deleted. Copied image and video files show a preview.
- **Pin** items you reuse: pinned items stay at the top and survive clearing the history.
- **Search** text and file names as you type.
- Shows **where and when** each item was copied (switch it off under the ⓘ button), previews links, code and colours.
- Pastes straight into the app you were in, or ⌥-drag an item into any app.
- Drag the popup anywhere to move it.
- **Themes**: follows your Mac's light/dark mode and accent colour, or pick Light, Dark, Paper, Midnight or Forest.
- **Settings** for the shortcut, history size, how long to keep items (1, 2, 7 or 30 days, or forever), theme, opening at login and update checks.
- Lives in the menu bar; no Dock icon.

## Install

1. Download `Stashboard-x.y.z.dmg` from the [latest release](https://github.com/biplav00/stashboard/releases/latest).
2. Open it and drag **Stashboard** onto **Applications**.
3. **First launch:** right-click the app → **Open** → **Open**. The app isn't notarized by Apple, so a normal double-click shows *"Apple could not verify…"*.
4. Allow **Accessibility** when asked (System Settings › Privacy & Security › Accessibility). It's needed to paste for you; without it, picking an item only copies it and you press <kbd>⌘</kbd><kbd>V</kbd> yourself.

To start it at login: menu bar icon › **Settings…** › **Open at login**.

To update: menu bar icon › **Check for Updates…**, then install the new DMG over the old app. macOS asks you to allow Accessibility again after each update, because the app isn't signed with an Apple Developer ID.

Requires macOS 14 or later. Runs on Apple silicon and Intel.

## Shortcuts

| Keys | Action |
|---|---|
| <kbd>⇧</kbd><kbd>⌘</kbd><kbd>V</kbd> | Open from any app (change it in Settings) |
| <kbd>↑</kbd> <kbd>↓</kbd> | Move selection |
| <kbd>↩</kbd> or double-click | Paste |
| <kbd>⇧</kbd><kbd>↩</kbd> | Paste as plain text |
| <kbd>⌘</kbd><kbd>P</kbd> | Pin / unpin |
| <kbd>⌘</kbd><kbd>⌫</kbd> | Delete |
| <kbd>⌥</kbd> + drag an item | Drag it into another app |
| <kbd>esc</kbd> | Close |

## Privacy

- Everything stays on your Mac. The only network request is asking GitHub for the latest version, when you click **Check for Updates…** or if you turn on the daily check (off by default). Nothing about you or your clipboard is sent.
- History is saved to `~/Library/Application Support/Stashboard/`: `history.json`, plus a `blobs` folder for images, videos, formatting and copies of the files you copy. Both are readable only by your user account. **Settings… › Open Data Folder** shows it.
- Copied files are kept as copies. On the same disk a copy takes no extra space while the original exists, but **deleting the original doesn't free its space or remove its contents until the item leaves your history**. Files from other disks are copied in full.
- macOS may ask to let Stashboard read folders such as Downloads. If you say no, those files are remembered by location only. So are whole disks, and files from other disks that would leave less than 5 GB free.
- To delete old items automatically, set **Keep items for** in Settings. Age counts from the last time you copied or pasted the item. Pinned items are always kept.
- Items that password managers mark as secret ([nspasteboard.org](http://nspasteboard.org) concealed/transient types) are never recorded.
- The trash button (click twice to confirm) clears everything except pinned items. Quit the app and delete the folder above to remove those too.

## Build from source

Needs only the Xcode Command Line Tools (`xcode-select --install`).

```sh
./build.sh --test         # self-test, then build/Stashboard.app
./build.sh --test --dmg   # also build/Stashboard-<version>.dmg
open build/Stashboard.app
```

## Releasing

Versions are automatic. Write commits as [Conventional Commits](https://www.conventionalcommits.org) (`feat:`, `fix:`, `feat!:`). On every merge to `main`, [release-please](.github/workflows/release.yml) opens or updates a **release PR** that bumps the version in `version.txt` from those commits and writes `CHANGELOG.md`.

Merge the release PR to ship: it tags `vX.Y.Z`, creates the GitHub release, and the workflow runs the self-test, builds the DMG and attaches it. Versions follow [semver](https://semver.org). To build a test DMG without releasing, run the workflow by hand from the Actions tab.

If GitHub Actions is down, [`scripts/release-local.sh`](scripts/release-local.sh) does the same release from a Mac (`--dry-run` shows what it would release, `--build-only` only builds the DMG).

The original 0.1 design mock lives in [`docs/mock.html`](docs/mock.html).

## License

[MIT](LICENSE)
