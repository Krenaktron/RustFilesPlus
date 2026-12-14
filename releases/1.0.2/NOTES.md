RustFilesPlus 1.0.2, based on rustyfiles 1.2.1 (`0b490c3`) by Özer Güzel.

## What's new
- **The preview picture's height can be changed.** A handle under the picture drags it taller or
  shorter (120 to 3000 points), so portrait pictures get room. A double click makes the picture as
  large as the pane's width allows; a second double click goes back to the usual height. Kept between
  sessions. Where: the preview pane at the side of the list. Tried with portrait and landscape pictures.

## Changed
- **A new build never replaces a published DMG.** `macos/install.sh` names a build of an already
  published version `RustFilesPlus-<version>-dev.dmg`; `--release` is for publishing.

## Fixed
- **Columns and Details: the arrows keep the selection.** After →, ← or opening a folder, the item
  lost its highlight and the next arrow started over. Cause, in this fork: the list was reloaded once
  the tag colours were read. Tried in Columns.
- **Every tag colour shows, not only the first.** Tags set by name are stored by macOS without a
  colour; now, like Finder, they take the colour their name has on this Mac. Up to three dots.
- **Tag colours on a tag's page and in search results.** A tag's page in the sidebar showed its files
  without dots. Each item is now read by its full path. Tried on a tag's page in Details, Tiles,
  Cards, List and Columns, and in a plain folder in the same five views.
- **Only one RustFilesPlus in Spotlight and Launchpad.** The copy left in the build folder is deleted
  once the app is installed.

## Docs
- **Where each addition lives**: a table of every menu and Settings page RustFilesPlus changes, in
  docs/FEATURES.md and docs/LEIA-ME.pt-BR.md.
- **How a version is released**: docs/RELEASING.md, the same checklist every time.

## Not tried
- The arrows in Details (same code as Columns).
- Tag colours in the instant search and in smart folders (same code as the tag pages, not opened).
- The preview handle with the pane under the list: there the picture stays square and the handle is hidden.

## Credits
RustFilesPlus is a fork of [rustyfiles](https://github.com/gelenmedya/rustyfiles) by Özer Güzel,
MIT license. Everything listed above was added on top of it; the rest is rustyfiles' work.

## Download
RustFilesPlus-1.0.2.dmg · SHA-256: `798f9019219d2ef30ff0b3c0372b168ed31c77cbf6758cc4f4298fde41543038`
Not notarized by Apple: the first time, right-click the app in Applications and choose Open.
macOS 26 or later, Apple silicon. Provided as is: see DISCLAIMER.md.

If RustFilesPlus saves you time, you can support the work at [patreon.com/krenaktron](https://www.patreon.com/krenaktron).
