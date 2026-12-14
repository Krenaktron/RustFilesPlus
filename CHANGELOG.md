# Changelog (RustFilesPlus)

RustFilesPlus is a fork of [rustyfiles](https://github.com/gelenmedya/rustyfiles) by Özer Güzel (MIT).
Each entry names the rustyfiles version it is based on and lists only what RustFilesPlus adds or
changes; how a version is put together is in [docs/RELEASING.md](docs/RELEASING.md).

## Unreleased

Based on rustyfiles 1.2.1 (`0b490c3`).

### Fixed
- **Only one RustFilesPlus in Spotlight and Launchpad.** `macos/install.sh` deletes the copy that
  `build.sh` leaves in `macos/build/` once the app is installed in /Applications (the DMG holds the
  same app). With `--dmg-only` the copy is kept. Tried: Spotlight lists only /Applications/RustFilesPlus.app.

### Docs
- **Where each addition lives.** A table of every menu and Settings page RustFilesPlus changes, in
  [docs/FEATURES.md](docs/FEATURES.md#menus-and-settings-at-a-glance) and, in Portuguese, in
  [docs/LEIA-ME.pt-BR.md](docs/LEIA-ME.pt-BR.md#onde-fica-cada-coisa-menus-e-ajustes).
- **How a version is released**: [docs/RELEASING.md](docs/RELEASING.md), the same checklist every
  time, in English and Portuguese, linked from CONTRIBUTING.md.

### Not tried
- Nothing in the app changed: no new build was published for these items.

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
