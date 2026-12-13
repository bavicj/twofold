# Twofold

**A small, fast, native dual-pane file manager for macOS.**

**[Website](https://bavicj.github.io/twofold/)** · **[Download the latest version](https://github.com/bavicj/twofold/releases/latest)** · **[Support Twofold](https://ko-fi.com/twofoldapp)**

Twofold puts two folders side by side, each with its own tabs, and lets you copy and
move files between them with a single key. The folders can be on your Mac or on an SFTP
or FTP server. It is written in Swift (SwiftUI + AppKit), has no third-party
dependencies, and the whole app is under 4 MB.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshot-dark.png">
  <img src="docs/screenshot-light.png" alt="Twofold window: a folder on this Mac in the left pane, the same site on an SFTP server in the right pane, a sidebar with favourites and saved servers, and a copy in progress">
</picture>

It is for people who like the two-pane way of working (ForkLift, Commander One,
Total Commander) and want only the essentials.

## Features

**Browsing**

- **Two panes with tabs.** Each tab keeps its own back/forward history, sort order and selection. ⌘1 to ⌘9 jump to a tab; hold ⌘ and the tabs show their numbers.
- **Breadcrumb path bar.** Click any part of the path to jump there.
- **Sidebar.** Favourite folders, on this Mac or on a server (drag a folder in or right-click it to add it, drag to reorder), mounted volumes with eject, and saved servers.
- **Filter by name.** ⌘F narrows the folder to the names that contain what you type.
- **Quick Look.** Press Space on any selection.
- **Live refresh.** A pane updates when its folder changes on disk.

**Working with files**

- **Copy and move between panes.** F5 and F6, or drag and drop. The progress card shows bytes, speed and time left, and can cancel.
- **Safe name conflicts.** Choose Keep Both, Replace or Skip. Replace moves the old item to the Trash instead of deleting it.
- **Rename in place, or many at once.** F2 edits the name in the list. With several items selected it opens a sheet to replace text, add text or number them, with a preview.
- **Compare folders.** Lists what differs between the two panes, through all subfolders, and copies the differences one way or both. See [Comparing two folders](#comparing-two-folders).
- **Archives.** Compress a selection to a zip; unpack zip, tar, tar.gz, tar.bz2, tar.xz and 7z archives next to themselves or into the other pane.
- **Undo.** ⌘Z takes back the last rename, move, copy or move to the Trash. See [Undo](#undo).
- **Info and permissions.** ⌘I shows size, dates, owner and group, and lets you change permissions with checkboxes or as a number (755), also for everything inside a folder.
- **Edit in your editor.** F4 opens the selected files in the editor you chose in Settings.
- **Everyday actions.** New folder, move to Trash, copy and paste files, copy path, reveal in Finder, open in Terminal or iTerm.

**Servers**

- **SFTP and FTP.** Save a server, click it, and its folders open in a pane like any other. Copy and move in both directions, between two servers, rename, delete and make folders. See [Servers](#servers-sftp-and-ftp).
- **Edit files on a server.** Open a file from a server in your usual editor; every save is sent back.
- **Permissions on a server.** The Info window changes them over SFTP, and over FTP where the server allows it.
- **Terminal on the server.** Open in Terminal works in an SFTP pane too: Terminal or iTerm logs in and goes to the folder.

**The rest**

- **Keyboard first.** Type to select, Tab to switch panes, function keys for file actions. See [Keyboard shortcuts](#keyboard-shortcuts).
- **Session restore.** Open tabs (those on servers included), favourites and the split position are remembered.
- **Updates in one click.** Once a day at launch, and on request, Twofold asks GitHub whether a newer version exists. Install and Relaunch downloads it, checks it, replaces the app and starts it again. See [Updates](#updates).
- **Light and dark mode.**

## Install

Download `Twofold-<version>.zip` from the [Releases](https://github.com/bavicj/twofold/releases)
page, unzip it and drag Twofold into your Applications folder. Released builds are signed
and notarized, so they open without a warning. They are built for Apple silicon Macs.

To build it yourself instead, see below.

## Requirements

- macOS 14 (Sonoma) or later
- To build: Xcode 16 or later (Swift 6 toolchain)

## Build and run

```bash
git clone https://github.com/bavicj/twofold.git
cd twofold
./scripts/build-app.sh
open build/Twofold.app
```

The script makes a release build, wraps it in `build/Twofold.app` and signs it: with a
Developer ID certificate if the keychain has one, otherwise ad hoc (enough for this Mac).
To install it, drag `build/Twofold.app` into `/Applications`.

The script replaces `build/Twofold.app`. To keep the copy that is there, for example
because it is running, build into another folder; `notarize.sh` and `release.sh` take the
same setting:

```bash
TWOFOLD_BUILD_DIR=build/next ./scripts/build-app.sh
```

Run the tests with:

```bash
swift test
```

The server tests run against this Mac only: the system's own SFTP server program and a
small FTP server in `Tests/TwofoldTests/Support` (needs `python3`; skipped without it).
One more test starts a throwaway ssh server on 127.0.0.1 to check logins for real. It is
opt-in:

```bash
swift build && TWOFOLD_SSH_TESTS=1 swift test --filter SSHIntegrationTests
```

The tests for installing an update check signatures against a Developer ID signed Twofold
in `build/` or `/Applications`, and are skipped when there is none. One of them downloads
the latest release from GitHub and installs it over a stand-in app; it is opt-in too:

```bash
TWOFOLD_NETWORK_TESTS=1 swift test --filter SelfUpdateTests
```

### Permissions

macOS asks for access the first time you open Desktop, Documents or Downloads.
A build signed ad hoc asks again after each rebuild, because macOS takes every such build
for a new app; a build signed with a Developer ID keeps its answers. Granting Twofold
**Full Disk Access** in System Settings › Privacy & Security stops the prompts altogether.

### Signing a build for other people

A build opens on other Macs without a warning once it is signed with a Developer ID
certificate and notarized by Apple. That needs a paid Apple Developer account. Set it up
once:

1. Install a **Developer ID Application** certificate in your keychain. The account holder
   creates it in Xcode › Settings › Accounts › Manage Certificates. Anyone else in the team
   makes a signing request in Keychain Access (Certificate Assistant › Request a Certificate
   From a Certificate Authority, saved to disk), has the account holder issue the
   certificate from it at developer.apple.com, and adds the `.cer` they get back to the
   login keychain.
2. Save notary credentials under the profile name the script expects. It asks for an
   app-specific password from account.apple.com:

   ```bash
   xcrun notarytool store-credentials twofold-notary --apple-id <your Apple ID> --team-id <TEAMID>
   ```

`build-app.sh` then signs with the certificate by itself, with the hardened runtime and the
one entitlement in `Resources/Twofold.entitlements` (sending Apple events, which is how
iTerm is asked to open a window).

### Releasing a version

1. Raise `CFBundleShortVersionString` and `CFBundleVersion` in `Resources/Info.plist`.
2. Build and notarize. `notarize.sh` uploads the app to Apple, staples the result to it
   and leaves `build/Twofold-<version>.zip`:

   ```bash
   ./scripts/build-app.sh
   ./scripts/notarize.sh
   ```

3. Commit and push, then publish the zip as a GitHub release. This makes the version
   public, and it is where copies of Twofold that people already have look for updates:

   ```bash
   ./scripts/release.sh "What changed in this version"
   ```

`release.sh` refuses to publish unless the zip holds the version in `Resources/Info.plist`,
is notarized, and the code it was built from is committed and on GitHub. The text you pass
is shown in the update dialog; without it GitHub writes the notes from the commits.

### Running a build that is not notarized

macOS blocks an ad-hoc signed copy downloaded from the internet on first open. Allow it
in System Settings › Privacy & Security › **Open Anyway**, or remove the quarantine flag:

```bash
xattr -dr com.apple.quarantine /Applications/Twofold.app
```

## Servers (SFTP and FTP)

Choose **New Connection** at the bottom of the sidebar (or press ⌘K), pick SFTP, FTP or
FTP with TLS, and fill in the server and user. The connection then sits in the sidebar;
click it to log in and browse. Right-click it to open it in a new tab or the other pane,
edit it, disconnect or remove it.

- **Passwords** are kept in your macOS Keychain, never in Twofold's settings. Leave the
  field empty to be asked when connecting.
- **SFTP uses the ssh that comes with macOS**, so your SSH keys, the ssh agent and
  `~/.ssh/config` (host aliases, ports, jump hosts) work as they do in Terminal.
  The server field accepts an alias from that file.
- **The first time you connect to an SFTP server**, Twofold shows the server's key
  fingerprint and asks whether to trust it, like `ssh` does. After that it warns you
  if the server's key ever changes.
- **Deleting on a server is permanent.** Servers have no Trash, so Twofold asks first.
  The same goes for Replace when a name already exists on the server.
- **Opening a file** on a server downloads a copy and opens it in the app you normally
  use. Each time you save, Twofold sends the copy back to the server, replacing the file
  there, for as long as Twofold stays open. If a save cannot be sent, Twofold says so
  and the copy stays on your Mac.
- **Favourites and tabs** can be folders on a server. A tab on a server that comes back
  at launch logs in when you first look at it, not before.
- **Open in Terminal** (right-click in an SFTP pane, or ⌥⌘T) starts an ssh session in
  Terminal or iTerm, whichever is chosen in Settings, in the folder you are looking at.
  The terminal asks for the password itself. The first time with iTerm, macOS asks whether
  Twofold may control iTerm; it has to, to open the window.
- **Permissions** (⌘I) are read from the server's folder listing and changed with `chmod`
  over SFTP, or `SITE CHMOD` over FTP. Not every FTP server accepts that. Owner and group
  appear by name when the server tells the names, otherwise as numbers.
- **Plain FTP is not encrypted.** Prefer SFTP or FTP with TLS when the server offers it.

Limits: no Quick Look, clipboard copy or dragging to other apps from a server pane;
archives are made and unpacked on this Mac only; server folders refresh after each action
rather than live; inside a folder being transferred, links are skipped; and transfers
are not resumable.

## Settings

**Twofold › Settings…** (⌘,) holds three choices:

- **Terminal:** Terminal or iTerm, for Open in Terminal.
- **Editor:** the app F4 opens files in. Left at "Each file's usual app", F4 does the same
  as Open. A file from a server opened this way is sent back on every save, like any other.
- **Check for updates automatically.**

## Undo

⌘Z takes back the latest of these, one at a time, up to 30 steps back:

- **Rename**, of one item or of many at once: the old names come back.
- **Move**, between folders, panes, this Mac and servers: the items go back where they were.
- **Copy:** the copies are removed. On this Mac they go to the Trash; on a server they are
  deleted for good, so Twofold asks first.
- **Move to Trash:** the items come back out of the Trash. If macOS does not let Twofold
  reach into the Trash, give it Full Disk Access, or use Put Back in Finder.

Undo never overwrites anything: when something else has taken an item's old place, that
item stays where it is and Twofold says so. What a move or copy *replaced* is not brought
back by Undo; on this Mac it is in the Trash. Deleting on a server, new folders, archives
and folder comparison cannot be undone, and there is no Redo for file actions. While you
are typing a name or a filter, ⌘Z undoes the typing instead.

## Updates

Twofold looks for a newer version once a day when it starts, and whenever you choose
**Twofold › Check for Updates…**. Turn the daily check off with
**Check for Updates Automatically** in the same menu.

- The check is one request to GitHub for the newest release of this repository. Nothing
  about you or your Mac is sent, and nothing is kept on disk.
- When a newer version exists, a dialog shows what changed. **Install and Relaunch**
  downloads the new version, checks it, puts it in the place of the one you are running
  and starts it again. Versions before 1.0.0 only offer the download.
- Nothing is replaced unless the download passes every check: it must be Twofold, newer
  than the version you have, signed with a Developer ID certificate of the same developer
  team as the copy you are running, unchanged since it was signed, and notarized by Apple.
  If a check fails, or the swap cannot be finished, the app you have stays as it is.
- A copy that cannot replace itself offers **Download** instead, which opens the zip in
  your browser. That is the case for a build without a Developer ID signature, a copy in a
  folder you may not change, and a copy macOS runs from a temporary place because it was
  never moved out of the Downloads folder.
- An update waits for running transfers: finish or cancel them first.
- **Skip This Version** stops the daily check from mentioning that version again.
- A fork that publishes its own releases changes `repository` in `Services/UpdateCheck.swift`.
  Its copies then update only to builds signed by the fork's own team.

## Comparing two folders

Show one folder in each pane, on this Mac or on a server, and choose **Compare Folders…**
(⇧⌘D). Twofold reads both, through every subfolder they share, and lists what differs:
items that exist on one side only, and files that are newer on one side. Pick a direction
(left → right, right → left, or both ways) and the listed items are copied across.

- Nothing is ever deleted, and a newer file is never replaced by an older one.
- A file that gets replaced goes to the Trash on this Mac. On a server it is overwritten.
- Between two folders on this Mac, a file counts as changed when its size or date differs.
  With a server only the size counts, because a server stamps a file with the time it was
  uploaded. A change that leaves the size exactly the same is therefore not noticed there.
- Hidden files take part only while **Show Hidden Files** is on. Links are left out.

## Keyboard shortcuts

| Key | Action |
| --- | --- |
| Tab | Switch pane |
| Return, ⌘↓ | Open |
| ⌫, ⌘↑ | Enclosing folder |
| ⌘[ / ⌘] | Back / forward |
| Space | Quick Look |
| F2 | Rename in the list; with several items selected, rename them together |
| F4 | Edit in the editor chosen in Settings |
| ⌘I | Info and permissions |
| ⌘Z | Undo the last rename, move, copy or move to the Trash |
| F5 / F6 | Copy / move to the other pane |
| F7, ⇧⌘N | New folder |
| F8, ⌘⌫ | Move to Trash (on a server: delete, after asking) |
| ⌘T / ⌘W | New tab / close tab |
| ⌘1 … ⌘9 | Show tab 1 … 9 of the active pane (hold ⌘ to see the numbers) |
| ⌃Tab / ⌃⇧Tab, ⇧⌘] / ⇧⌘[ | Next / previous tab |
| ⌘F | Filter by name (Esc shows everything again) |
| ⇧⌘D | Compare the folders of the two panes |
| ⌥⌘T | Open in Terminal |
| ⌘C / ⌘V | Copy / paste files |
| ⇧⌘H | Home folder |
| ⇧⌘G | Go to folder |
| ⌘K | New connection |
| ⇧⌘. | Show hidden files |
| ⌘R | Reload |
| ⌘, | Settings |

Dragging between panes moves on the same volume or the same server and copies everywhere else. Hold ⌥ to copy.

## Not there yet

- More kinds of servers (S3, WebDAV, SMB shares that are not already mounted)
- Searching through subfolders (the filter looks at the open folder only)
- Resuming a transfer that was cut off

## Project layout

| Path | Contents |
| --- | --- |
| `Sources/Twofold/Models` | File items, saved connections, tab, pane and app state, server files being edited, the updater |
| `Sources/Twofold/Services` | Copy/move logic, undo, permissions, folder comparison, batch rename, archives, the update check, terminal and editor apps, dialogs, the SFTP and FTP clients, Keychain |
| `Sources/Twofold/Views` | Sidebar, panes, the file table (an `NSTableView`), the sheets (connection, compare, rename, info) and Settings |
| `Sources/Twofold/Debug` | Debug-only window snapshot |
| `docs` | The website (`index.html`, served by GitHub Pages) and the screenshots |
| `Tests/TwofoldTests` | Tests for file operations, undo, permissions, navigation, the server clients, comparing, renaming, archives, the update check and installing an update |
| `scripts/build-app.sh` | Builds and signs `build/Twofold.app` |
| `scripts/notarize.sh` | Notarizes a Developer ID build and zips it for sending |
| `scripts/release.sh` | Publishes the notarized zip as a GitHub release |
| `scripts/make-icon.swift` | Regenerates `Resources/AppIcon.icns` |

Debug builds can save a picture of the window and quit, which is handy for checking UI changes:

```bash
swift build && .build/debug/Twofold --snapshot out.png --demo --light
```

Give every flag that takes a value its value right after it, and put flags without one
last or in pairs: macOS reads `-flag value` pairs off the command line itself, and a path
left over after such a pair is taken for a file to open.

Twofold does not implement the SFTP and FTP protocols itself: SFTP runs through `/usr/bin/sftp`
and FTP through `/usr/bin/curl`, both part of macOS. `SFTPClient` and `FTPClient` turn each
action into one short run of those programs. ssh's questions (password, key passphrase,
"trust this server?") reach the app's windows through a small helper mode of the app
itself, described at the top of `Services/Askpass.swift`.

## Contributing

Issues and pull requests are welcome. Please run `swift test` before opening a pull request.

## Support

Twofold is free. If it saves you time and you would like to say thanks, you can
[buy me a coffee on Ko-fi](https://ko-fi.com/twofoldapp). The same link is in the app under
**Help › Support Twofold…**; Twofold never asks by itself.

## License

[MIT](LICENSE)
