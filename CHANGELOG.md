# Changelog (RustFilesPlus)

RustFilesPlus is a fork of [rustyfiles](https://github.com/gelenmedya/rustyfiles) by Özer Güzel (MIT).
Each entry names the rustyfiles version it is based on and lists only what RustFilesPlus adds or
changes; how a version is put together is in [docs/RELEASING.md](docs/RELEASING.md).

## Unreleased

Based on rustyfiles 1.2.1 (`0b490c3`).

### Fixed
- **Columns and Details: the arrows no longer lose the selection.** After → (into a folder), ← (back
  out) or opening a folder, the item chosen lost its highlight and the next arrow started over from
  the first item. Cause, in this fork: once a folder's Finder tag colours were read, the whole list
  was reloaded (`reloadData`), which dropped the selection silently; with tag colours on by default
  it happened on every folder. Now the cells are drawn again in place and the selection is kept
  (`FileListController.redrawCellsKeepingSelection`). Tried in Columns with a test folder: → selects
  the first item, ↓ moves on from it, ← marks the folder left, a tagged file still shows its dot.
  Rustyfiles 1.2.1 reloaded the list there only in Details with extra columns shown.
- **Every tag colour shows, not only the first.** A file with Verde, Roxo, Azul and Amarelo showed
  only the green dot. Cause: tags set by name (the Tags panel, `setResourceValue(.tagNamesKey)`,
  other apps) are stored by macOS as "Name\n0", 0 meaning no colour, and the reader took the 0 at
  its word. Now, like Finder, a tag stored without a colour takes the colour its name has on this
  Mac (`TagColors.read`). Tried on the Desktop: those files show three overlapping dots (Finder's
  limit, kept here).
- **Only one RustFilesPlus in Spotlight and Launchpad.** `macos/install.sh` deletes the copy that
  `build.sh` leaves in `macos/build/` once the app is installed in /Applications (the DMG holds the
  same app). With `--dmg-only` the copy is kept. Tried: Spotlight lists only /Applications/RustFilesPlus.app.

### Changed
- **A new build never replaces a published DMG.** Once a version has been published
  (`releases/<version>/SHA256.txt` exists), `macos/install.sh` names the DMG
  `RustFilesPlus-<version>-dev.dmg`; `--release` names it for the version being published, as
  docs/RELEASING.md now says. Unknown options are refused. Tried with `--dmg-only`: the DMG came out
  as `RustFilesPlus-1.0.1-dev.dmg`.

### Docs
- **Where each addition lives.** A table of every menu and Settings page RustFilesPlus changes, in
  [docs/FEATURES.md](docs/FEATURES.md#menus-and-settings-at-a-glance) and, in Portuguese, in
  [docs/LEIA-ME.pt-BR.md](docs/LEIA-ME.pt-BR.md#onde-fica-cada-coisa-menus-e-ajustes).
- **How a version is released**: [docs/RELEASING.md](docs/RELEASING.md), the same checklist every
  time, in English and Portuguese, linked from CONTRIBUTING.md.

### Not tried
- The arrows were tried in Columns only; Details shares the same code (its tag dots and Tags column were checked).
- No new version was published yet for these items.

## 1.0.1 (2026-12-13)

- RustFilesPlus has its own icon: the rustyfiles folder and bolt, with a **+** next to the bolt.
  Nothing else changed in the app; settings and permissions carry over.

## 1.0.0 (2026-12-13)

First version of RustFilesPlus, a fork of rustyfiles 1.2.1 (commit `0b490c3`). See
[docs/FEATURES.md](docs/FEATURES.md) for the details.

- Instant search of NTFS disks from their MFT, through a read-only helper installed once; index kept
  on the Mac; no result limit; settings for disks, exclusions, hidden files and the wait.
- Search on Enter or with a Search button by default; search as you type optional (4 s wait).
- System Access window for the macOS permissions; stable signing, so updates never ask again.
- Command bar: Copy path, Tags, New folder with selection, Bulk rename, Compress, Extract, Ungroup
  folder, Scripts.
- Ungroup folder, with undo.
- Scripts from a shared folder, with samples (motion design for After Effects among them).
- Auto scroll to let macOS make the thumbnails.
- Pinned with sections; Finder tag colours; name truncation keeping the extension; letter counters in
  bulk rename; Windows-style selection; ⌘+wheel one step per notch; column view handles.
- Settings backup with bookmarks, Dock icon and scripts; DMG and install script; uninstall from the
  Extras menu.
- Automatic updates from rustyfiles turned off.
- Own bundle id, `com.krenaktron.rustfilesplus` (it can live next to rustyfiles). Settings and NTFS
  indexes kept under rustyfiles' id by earlier builds of the fork come over on the first launch.
