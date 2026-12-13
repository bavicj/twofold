# Twofold

**A small, fast, native dual-pane file manager for macOS.**

Twofold puts two folders side by side, each with its own tabs, and lets you copy and
move files between them with a single key. It is written in Swift (SwiftUI + AppKit),
has no third-party dependencies, and the whole app is under 2 MB.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshot-dark.png">
  <img src="docs/screenshot-light.png" alt="Twofold window with two panes, tabs, a favourites sidebar and a copy in progress">
</picture>

It is for people who like the two-pane way of working (ForkLift, Commander One,
Total Commander) and want only the essentials.

## Features

- **Two panes with tabs.** Each tab keeps its own back/forward history, sort order and selection.
- **Breadcrumb path bar.** Click any part of the path to jump there.
- **Sidebar.** Favourite folders (drag a folder in to add it, drag to reorder) and mounted volumes with eject.
- **Copy and move between panes.** F5 and F6, or drag and drop, with a progress card and cancel.
- **Safe name conflicts.** Choose Keep Both, Replace or Skip. Replace moves the old item to the Trash instead of deleting it.
- **Everyday file actions.** Rename, new folder, move to Trash, copy and paste files, copy path, reveal in Finder, open in Terminal.
- **Quick Look.** Press Space on any selection.
- **Keyboard first.** Type to select, Tab to switch panes, function keys for file actions.
- **Live refresh.** A pane updates when its folder changes on disk.
- **Session restore.** Open tabs, favourites and the split position are remembered.
- **Light and dark mode.**

## Requirements

- macOS 14 (Sonoma) or later
- Xcode 16 or later (Swift 6 toolchain) to build

## Build and run

```bash
git clone https://github.com/bavicj/twofold.git
cd twofold
./scripts/build-app.sh
open build/Twofold.app
```

The script makes a release build, wraps it in `build/Twofold.app` and signs it ad hoc.
To install it, drag `build/Twofold.app` into `/Applications`.

Run the tests with:

```bash
swift test
```

### Permissions

macOS asks for access the first time you open Desktop, Documents or Downloads.
Because the app is signed ad hoc, it asks again after each rebuild. Granting Twofold
**Full Disk Access** in System Settings › Privacy & Security stops the repeat prompts.

### Running a build from someone else

Builds are not notarized by Apple, so macOS blocks a copy downloaded from the internet
on first open. Allow it in System Settings › Privacy & Security › **Open Anyway**, or
remove the quarantine flag:

```bash
xattr -dr com.apple.quarantine /Applications/Twofold.app
```

## Keyboard shortcuts

| Key | Action |
| --- | --- |
| Tab | Switch pane |
| Return, ⌘↓ | Open |
| ⌫, ⌘↑ | Enclosing folder |
| ⌘[ / ⌘] | Back / forward |
| Space | Quick Look |
| F2 | Rename |
| F5 / F6 | Copy / move to the other pane |
| F7, ⇧⌘N | New folder |
| F8, ⌘⌫ | Move to Trash |
| ⌘T / ⌘W | New tab / close tab |
| ⌃Tab / ⌃⇧Tab | Next / previous tab |
| ⌘C / ⌘V | Copy / paste files |
| ⇧⌘H | Home folder |
| ⇧⌘G | Go to folder |
| ⇧⌘. | Show hidden files |
| ⌘R | Reload |

Dragging between panes moves on the same volume and copies across volumes. Hold ⌥ to copy.

## Not there yet

- Remote connections (SFTP, FTP) are in progress
- Undo
- Inline rename (rename uses a small dialog)
- Filter or search within a folder
- Byte-level progress (the progress card counts items)

## Project layout

| Path | Contents |
| --- | --- |
| `Sources/Twofold/Models` | File items, tab, pane and app state |
| `Sources/Twofold/Services` | Copy/move logic and dialogs |
| `Sources/Twofold/Views` | Sidebar, panes and the file table (an `NSTableView`) |
| `Sources/Twofold/Debug` | Debug-only window snapshot |
| `Tests/TwofoldTests` | Unit tests for file operations and navigation |
| `scripts/build-app.sh` | Builds and signs `build/Twofold.app` |
| `scripts/make-icon.swift` | Regenerates `Resources/AppIcon.icns` |

Debug builds can save a picture of the window and quit, which is handy for checking UI changes:

```bash
swift build && .build/debug/Twofold --snapshot out.png --demo --light
```

## Contributing

Issues and pull requests are welcome. Please run `swift test` before opening a pull request.

## License

[MIT](LICENSE)
