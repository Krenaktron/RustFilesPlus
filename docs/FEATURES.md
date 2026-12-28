# What RustFilesPlus adds to rustyfiles

RustFilesPlus 1.3.0 is based on **rustyfiles 1.2.1** (commit `0b490c3`, 2026-12-13) by Özer Güzel
(gelenmedya), MIT. Everything below is new in RustFilesPlus; everything else is rustyfiles.
Code written for the fork is marked with the comment `Krenaktron fork`.

> Português: [LEIA-ME.pt-BR.md](LEIA-ME.pt-BR.md).

## Instant search of NTFS disks

- **Lightning button** in the search box: the box turns into a search of every NTFS disk
  connected, read from each disk's **Master File Table (MFT)** instead of walking its folders.
- **Read-only, from start to end.** A small helper (`rf-mft-helper`, a LaunchDaemon installed once
  with your password) opens the raw partition read-only, checks the NTFS signature and sends only the
  MFT bytes over a socket that only your account can open. Parsing, paths and the index are made in
  the app, without privileges.
- **Index kept on the Mac** (`~/Library/Caches/com.krenaktron.rustfilesplus/ntfs-index/<volume UUID>.idx`): a
  disk is searchable about 0.1 s after it is connected. Then only what changed since is asked from the disk's
  change journal (USN); without a journal to go by, the MFT is read again in the background ("updating…" in the box).
- **Capitals and accents do not count**: "criacao" finds "Criação", and the other way round. Names in any language are found.
- **No result limit**: everything that matches is listed, sorted (2 million items in 0.3 s).
- **Where each search looks**, with the button beside the magnifier in the search box. Both have the same three places:

  | | ⚡ Instant search | Magnifier |
  | --- | --- | --- |
  | How | reads the disks' file table: at once | opens one folder after another: finds everything, longer in big places |
  | **This folder** | yes | yes |
  | **This folder + subfolders** | yes | yes, on the Mac or in a network folder |
  | Everything | **NTFS disks + network** (computers with RustFilesPlus Server) | **This Mac + network** (any disk, any connected share) |

- **×** in the box leaves the search and goes back to the folder; changing between ⚡ and the magnifier keeps the text typed.
- **Settings › Instant search**: search as you type or on Enter, the wait after typing, the disks
  searched, system and hidden files, exclusions (a folder, a file, or a name with `*` and `?`), and the
  reading service.
- **Recent searches** under the box as you type (↑ ↓ Enter Esc) and in the clock menu; **disks menu**
  in the box.
- The **address bar** shows "Search: …" followed by the selected result's path, each part clickable.

| Mac mini (Apple M6, 32 GB, macOS 27.2.1), 6 TB NTFS hard drive over USB, 1.87 million files | Time |
| --- | --- |
| Folder walk (`find`, the original rustyfiles 1.2.1 method on the Mac) | over 7 min 27 s (stopped at 1,063,995 items) |
| MFT read + index | about 16 s |
| Index from the Mac's cache | about 0.1 s |
| A search | 5 to 70 ms |

## Instant search of the disks of a Windows PC

A network share gives files, never the raw disk, so a Mac cannot read the MFT of a disk that is plugged into another
computer. **RustFilesPlus Server** is a small program for that computer (Windows 10/11, 64-bit): it reads the file tables there
and answers the Mac over the local network.

**Setting it up**

1. On the PC: download `RustFilesPlus-Server-<version>-windows-x64.exe` from the
   [Releases page](https://github.com/Krenaktron/RustFilesPlus/releases/latest), open it and choose **Install**. It becomes a
   Windows service that starts with the PC. The program is not signed: if SmartScreen appears, More info › Run anyway.
2. On the PC: share the disks you want to open from the Mac (right-click the disk › Properties › Sharing › Advanced Sharing).
3. On the Mac: connect to one of those shares (the sidebar's **Network** section, or Finder › Go › Connect to Server).
4. On the Mac, in RustFilesPlus: right-click that share › **Include in Instant Search**. No code to type.

**What it gives**

- The PC's disks are searched **together with the Mac's**, in one list; each result is the file in the connected share, so
  opening, Quick Look, dragging and renaming work as with any file.
- **Only what is connected**: eject a share and it leaves the results, the disk list and the count at once.
- **Folders open at once.** macOS asks for every item of a network folder apart; the server sends the whole list, live from the
  disk. A folder of about 2,500 items: from 10.4 s to 37 ms for the list. Item counts and Finder tags come the same way.
- **Always up to date**: the server follows each disk's change journal every minute, and reads it at once before a search.
- **Keeps the PC's disks awake**, if you turn it on per disk in its window: a 4 KB read now and then, nothing written.
- Its **window on the PC** (Start menu › RustFilesPlus Server): state, disks, the Mac's address with Copy, the computers with
  access, each with its own Disconnect, update and uninstall.

**What it never does**: write to your disks (its own files live in its program and data folders), connect to the
internet, or send a file the Mac can open by itself. The exception: macOS lists but cannot open a file whose name is kept on the Windows
disk with an accent apart from its letter (files copied there from an old Mac). The server sends such a file to the paired Mac, of any
size, for its thumbnail and the preview pane only. Details: [SECURITY.md](../SECURITY.md#rustfilesplus-server-windows).

| A Windows PC with 4 NTFS disks, about 10 million files and folders; Mac on the same network | Time |
| --- | --- |
| Reading each disk's MFT the first time | 12 to 32 s |
| The four disks searchable again after Windows restarts (kept index + journal) | under 2 s |
| `.psd` in every disk, about 14,000 results | 0.28 s to receive, about 1.3 s on screen |
| Opening a folder of about 5,000 items on screen | 0.2 s (0.9 s right after the PC starts) |

## The Finder's places in the sidebar

- **Recents**, under Home: the documents opened last, the last one first, with a column *Last opened*. Also Go › Recents (⇧⌘F).
- **AirDrop**: opens macOS' window; files dropped on it are sent. Also Go › AirDrop (⇧⌘R).
- **Trash**, always in sight over Settings. Right-click: open, Empty Trash…, and the Trash of each connected disk. Also File › Empty
  Trash… (⇧⌘⌫), which takes the connected disks' too and says how many items go.
- **Tags**: the ones your files have, in the language they were made in.
- Go also has iCloud Drive (⇧⌘I) and Utilities (⇧⌘U).

## Android phones on the USB cable

**Android only: an iPhone or iPad on the cable is not shown yet.** They don't speak the same language (MTP). For those, AirDrop and iCloud Drive
are in the sidebar.

1. Plug the phone in and unlock it.
2. In its USB notification choose **File transfer** (some say *Transferring files* or *MTP*).
3. It appears in **Drives** and on Home. Click it.

Files go both ways by copy and paste, by dragging, and with *Copy to…* and *Add files…* in the right-click menu; New folder, Rename and
Delete work too. A phone has no Trash: Delete asks first and is for good. Nothing is replaced. If it says another app is using the phone,
close that app (Android File Transfer, OpenMTP, Photos).

The **preview pane** shows the phone's files (up to 100 MB; larger ones show the phone's own small picture), and the **magnifier** searches the
folder shown or everything below it. ⚡ does not read phones.

If it says the phone **stopped answering**: unplug it, plug it in again and choose *File transfer*. Android's own service stops when an
exchange is cut half way (the app killed, a bad cable), and only the cable starts it again. When you quit RustFilesPlus, it ends the
exchange first.

macOS' camera service (`ptpcamerad`, for Photos and Image Capture) takes every phone that is plugged in and lets no other app use it. When
you click the phone, RustFilesPlus ends that service, which is your account's own process, and takes the phone; macOS starts it again
when Photos needs it. It is not turned off.

## Network computers in the sidebar

The **Network** section, after Drives, lists the computers that share files on the local network (Windows, and the ones announced
by Bonjour). A computer that is on opens to its shares: the connected ones and, quieter, the others it offers when it has RustFilesPlus Server; a click on one connects and opens it. Ejecting a share
takes a fraction of a second, and when a program holds a file of it open, the message names the program.

## Two boxes: address and search

The **address** is at the left and always shows the path, also of the selected result; the **search box** is at the right, with the
instant search and the folder search as two buttons inside it. Settings › Instant search › Search box always open (on) keeps it
in view; off, it shows only while a search is typed.

## Tabs and layouts

- **Each tab keeps its own layout, and each folder remembers its own**, as in Finder. To have one layout everywhere: Settings ›
  Layout › Same layout and sort in every folder.
- **Every tab follows an edit**: rename or move a file in one tab and the others, search results included, show it at once, without
  searching again.
- The **folder tree** shows the arrow only on folders that have subfolders; **Pinned** section titles sit in a pill.

## Speed test of the instant search

Settings › Speed test measures, on each NTFS disk connected now (the Mac's or a network computer's), the instant search against the
standard one, which walks the folders and is stopped after 20 s. Read only.

## Search on Enter, with a classic Search button

Searching at every pause in typing made macOS build the thumbnails of whole disks while you were
still typing. By default the results now come only with **Enter** or the **Search** button inside the
box (instant search and the folder search). Search as you type stays available, with a wait you
choose: **4 s** by default, from 0 to 5 s.

## System Access

**Extras › System Access…** (also in Settings › Advanced) opens a step-by-step window for what macOS
asks: Full Disk Access for the app, the NTFS reading service, Full Disk Access for the service,
notifications and local network (the last two optional, for Ferry). Each step shows its state live,
opens the right list in System Settings with the app already in it, and offers its icon to drag into
the list. "Step by step" moves on by itself. It opens at launch while something needed is missing
(can be turned off).

**Permissions survive updates**: builds are signed with a stable local certificate, so macOS sees the
same app every time and never asks again. Installing never resets anything.

## Command bar

New buttons, each can be hidden in Settings › Appearance › command bar:

- **Copy path** (with the file name; several items, one per line).
- **Tags**: a panel with checkboxes for several at once; a dash when only part of the selection has it.
- **New folder with selection** (⌘Z undoes it).
- **Bulk rename** (2 items or more).
- **Compress**: one click compresses at once in the quick format from Settings (ZIP by default);
  Option-click or right-click lists the formats and "Create archive…".
- **Extract**: a menu with the ways rustyfiles already extracts (here, to a folder, choose where).
- **Ungroup folder** (below).
- **Scripts** (below).

**Arranging the bar**: right-click the bar › "Customize the command bar…" (or Settings › Appearance ›
"Customize…"). Each button gets an × to take it away; a floating palette (resizable, in the app's
theme and icons) lists every button and two organizers: the fixed spacer (a thin line) and the
flexible spacer (takes the room left; seen only while editing). Drag them onto the bar, along it or
back to the palette. **+ and −** in the corner of the last line add a row or take the last one away;
taking away the only row hides the bar (after asking) and keeps it saved: "Show the command bar" at
the end of any right-click menu, or Settings, brings it back. While editing, drag the bar's bottom
edge for its height (buttons grow with it; double click resets).

**Wrapping**: what does not fit goes down to another line, with a thin line between lines. Only in a
very narrow window one line remains: it scrolls with arrows (also Shift + wheel), or shows the rest in
a » menu, as chosen in Settings › Appearance.

## Ungroup folder

Takes what one or more folders hold out into the folder shown. **The folder itself stays**, empty,
where it was: nothing goes to the Trash. **Subfolders come out whole**: their insides keep the same
structure, nothing is flattened. Nothing is replaced: a name already there (the folder's own
included) becomes "name 2". `.DS_Store` and Finder's other files of the folder are left behind.
**All or nothing**: if one item cannot move (locked, no permission), everything is put back and the
error is shown. **⌘Z puts everything back** exactly as it was. The button (and the right-click item)
is **dimmed** when there is nothing to take out: an empty folder, or a link (alias) to a folder, whose
items live elsewhere. No message box: the dimmed icon says it. It lights up or dims as the selection
changes and as things go into the folder or leave it, from this app or another. Also in the
right-click menu.

## Operations log

Every file operation the app can undo, and every undo and redo with its result, is written with the
time and the full paths to `~/Library/Logs/RustFilesPlus/operations.log` (Extras › Show Operations Log
opens it live in Console.app). Local only, never sent anywhere, kept under 5 MB.

**Undo never sends a folder with items in it to the Trash.** Undoing New Folder or New folder with
selection trashes the folder only while it is empty; if something was put in it since, nothing is
undone and a notice says so.

## What ⌘Z did

After an undo or a redo (⌘Z, ⇧⌘Z, the Edit menu or the command bar), a short notice at the bottom of
the window says what was undone or redone, for example "Undone: New Folder", and fades after two
seconds. Undoing "New Folder" sends that folder to the Trash (as in Finder and in the original
rustyfiles); without a notice it looked as if folders vanished by themselves.

## Scripts

- A **Scripts** button and a Scripts submenu in the right-click menu show the tree of the scripts
  folder (default `/Users/Shared/rustyfiles/Scripts`, the same for every account on the Mac;
  changeable in Settings › Advanced › Scripts). Subfolders become headings.
- A script runs in the folder shown (in a search, the first result's folder) with the selection as
  arguments, plus `RF_FOLDER`, `RF_SELECTION` and `RF_SCRIPTS`. Its output appears in a window, and the
  folder reloads.
- Accepts `.sh .zsh .command .py .rb .pl .applescript .js` or any executable; a `# Description:` line
  becomes the tooltip.
- **Samples** (they only create, never move or overwrite): folder structures for a design project, a
  dated folder, photography, one folder per file, and **motion design (After Effects)**, which asks
  for client and project and builds `YYYYMMDD_CLIENT_PROJECT` with admin docs, references, assets,
  project files, pre-renders, dated WIP renders and final deliverables; JPG copies and 1920 px copies
  with `sips`; lists. "Restore sample scripts" brings back only the missing ones.

## Thumbnails

macOS makes them (Quick Look). A few are asked for at a time, **what is on screen first**; what you scrolled past is cancelled, so heavy files
left behind don't hold up the next folder or search.

**EPS, InDesign, PSB and CorelDRAW**: macOS makes no picture of these. The program that wrote the file usually left one inside; it is read
from its place in the file and shown in the tile and in the preview pane (a PSB with its whole flattened picture). A file saved without one
keeps its icon; so do After Effects projects, ZIP, RAR and MKV.

## Auto scroll (thumbnails, the natural way)

The double-chevron button opens a panel: direction (↑ ↓ ← →), speed from 0.5 to 4000 points per
second on a logarithmic scale ("Very slow" … "Fast"), Start and Stop.

**Why it exists.** On big external disks, thumbnails only exist once macOS has made them, and it
makes them when files are shown. Auto scroll scrolls the view for you so every file passes on screen
and **macOS makes the thumbnails itself, through Quick Look, the way it always does**. RustFilesPlus
does not read, write or work around the system's thumbnail cache, does not ask for extra permissions
and does not bypass any of the privacy and security protections Apple imposes. It only automates the
scrolling you would do by hand. Tested: the thumbnails made this way are still there after a restart
of the Mac (40 PSD/JPG files: 22.5 s the first time, 0.17 s after the restart).

## Keep disks awake

Settings › **Disks** (also Extras › Keep Disks Awake). External hard disks go to sleep after a few
idle minutes, and the next folder opened on them waits seconds while the disk spins up again. With
this on, the app reads a small piece (4 KB) of a file on each disk you turn on in the list, every
15 s to 10 min (1 min by default), so the disk never stays idle long enough to sleep. Every
connected disk is listed (the startup disk is not); one chosen earlier is read again as soon as it
is back.

**It only reads, nothing is written**, and the read really reaches the disk:

- **NTFS disks, with the reading service installed:** the service reads one block of 4 KB of the
  disk's MFT, at a different place each time, straight from the raw device (which has no cache), and
  throws it away; it answers only "OK". It needs no file on the disk and no permission of the app.
  Measured with `iostat`: three reads of 4 KB on each disk at each interval (the boot sector, the
  MFT's first record and the block).
- **Other disks, or without the service:** a piece of 4 KB of a big file (8 MB or more, found once
  per disk), with the Mac's cache turned off for that file, at a random place.

Each disk's line says when it was last read and how ("from the MFT, through the service" or "from a
file"). The Mac itself still sleeps when idle.

## Pinned, with sections

Pin folders **and files**; organize them in sections with titles and colours of their own (not the
tag colours), spacers, aliases shown only in the sidebar, collapsible sections, drag to reorder (a
section moves with its items), and menus on the "Pinned" title, each section, spacer and item.

## Names, tags and views

- **Name truncation** in every view and in the sidebar: at the end, in the middle, or **keeping the
  extension** (default), with a minimum number of characters kept before the "…".
- **Finder tag colours** in every view (Details, Tiles, Cards, List, Columns), updated at once, also in
  lists gathered from many folders (a tag's page in the sidebar, search results).
- **Preview pane: the picture's height.** A handle under the picture drags its height (portrait
  pictures get more room); a double click makes the picture as large as the pane's width allows, and
  a second one goes back to the usual height. Kept between sessions.
- **Preview pane: zoom, pan, fit and pages.** Every preview (pictures, PDF, Illustrator, Word, text,
  video, sound) is drawn by the app, centred: pinch or ⌘/⌥ + wheel to zoom, drag to move, double
  click to zoom in or fit, a fit button, page buttons for PDF and Word. Word files show whole A4
  pages with their header and fonts, and their text can be selected and copied. Markdown files
  show formatted, without their marks. Videos and sounds have a player under the picture with an
  Autoplay switch. An open hand where the picture can be dragged, a closed one while dragging.
- **Number of items under folders** (Settings › Files and folders, off by default), as Finder's item
  info: "3 items" in very small text under the name in Tiles, and with the details in Cards.
- **Kind column**: a file without a real extension shows "-".
- **Column view**: a drag handle the full height of each divider; Option drags all; double-click fits
  the longest name (Option: all).
- **⌘ + mouse wheel**: one notch is one step; on a trackpad the gesture distance counts, not the
  inertia. Sensitivity in Settings › Layout.

## Selection and rename

- **Selection mode Windows/Mac** (Settings › Files and folders): in Windows mode Shift-click selects
  from the anchor, ⌘⇧ adds a range, ⌘-click toggles and moves the anchor.
- **F2 renames** the selected item, in both selection modes and the five views; with several selected it opens Bulk rename. It is
  Edit › Rename, and can be changed in Settings › Keyboard shortcuts. On a keyboard whose F2 changes the brightness, press Fn+F2 or
  lock its function keys (Fn+Esc on many): the Mac gets no F2 otherwise.
- **⇧⌘A deselects all** (Edit › Deselect All), as in Illustrator and InDesign. Go › Applications, which had these keys, is on ⌥⌘A.
- **Duplicate shortcuts** card at the top of the Shortcuts page.
- **Bulk rename with letter counters**: `{a}` (a, b … z, aa, ab) and `{A}`; Start accepts a number or a
  letter ("c" = 3, "aa" = 27).
- **Columns: what you click is where things go.** A folder clicked is the one worked in, as in the Finder: *New folder* and *Paste* go into
  it. A click on the empty part of a column goes to that column's folder, and a right click there has *New folder* and *Paste*. A thin
  line over a column shows which one it is.
- **Typing selects the item, as in the Finder, in the five views** (rustyfiles had it in Details and Columns): "a" selects the
  first name in alphabetical order that starts with a, the next letters narrow it down, and about 1.1 s after the last one the
  next letter starts afresh. Capitals and accents do not count. Settings › Files and folders › **Typing in a folder** chooses
  between this (the default) and filtering the folder.
- **Slow double click renames in every view** (Details had it; now Tiles, Cards and List too): a click
  on the name of the item already selected starts its rename a moment later. A drag or a quick
  second click (open) cancels it. Settings › Files › Rename with a slow second click.
- **Cut here, paste in the Finder: moved.** The Finder has no Cut: its ⌘V always copies and its ⌥⌘V moves. With Settings › Files and folders ›
  **Pasting in the Finder moves what was cut here** (off by default), ⌘V in the Finder moves the files cut in RustFilesPlus. The Finder does the
  move: it asks about names already taken, and its ⌘Z undoes it. macOS asks once for the **Accessibility** permission; choose **the Finder only**,
  with *Always Allow*: RustFilesPlus just chooses *Move Item Here* in the Finder's menu, and sees no key. *Paste* in the menu still copies.
- **Slow click in a selection of several opens Bulk rename** for all of them (the selection is kept).
- **Rename one item after another, as in Explorer**: while renaming, **Tab** keeps the name and goes
  on renaming the next item, **Shift+Tab** the previous one. With Settings › Files › **Tap Option to go
  to the next item** (off by default), a tap of **Option** alone does the same (**Shift+Option** goes
  back), and outside a rename the tap moves the selection.

## Drag and drop, as in Finder

- A dragged item **stays in its place, dimmed**, while it is dragged (the grid used to hide it, and
  sometimes it did not come back). Hidden and cut items keep their own 60 %.
- The drag picture keeps the **tile's size** (no jump at the start); one item is not drawn as a pile.
- A drop that moves nothing **slides the picture back in 0.2 s** and the tile fades back in.
- Items dropped nowhere **stay selected**, all of them.
- The folder that will take the drop is **outlined**; only the folder really under the pointer takes
  it (before, a folder let go below the list went into the **last** folder of the list).
- Dropping on a folder's **icon** works again (the icon took the drop and refused it).
- The **Folders tree** in the sidebar follows moves, ungroups and undos.

## Backup, install, uninstall

- **Settings › Advanced › Export/Import** carries every preference plus the bookmarks bar, the Dock
  icon and the scripts (up to 1 MB each, 20 MB in all). Import only recreates missing scripts.
- **`macos/install.sh`** makes `RustFilesPlus-<version>.dmg` and installs the app in /Applications.
  Once a version is published, a later build is named `RustFilesPlus-<version>-dev.dmg`, so it never
  replaces the published DMG; `--release` names it for the version being published.
- **Extras › Uninstall RustFilesPlus…** removes the reading service and moves the app to the Trash.
  Two options, off by default: reset the permissions (for tests), and delete settings, bookmarks and
  NTFS indexes. The scripts folder is never deleted.
- **Automatic updates of rustyfiles are off** (they would replace this app with upstream's).
  Help › RustFilesPlus Releases opens this repository's releases.

## Menus and Settings at a glance

Where each addition lives, for anyone looking for it.

**Menus**

| Menu | What RustFilesPlus adds |
| --- | --- |
| **Extras** (new, after Go) | Name Truncation (at the end, in the middle, keeping the extension; "Keep at least N characters"), Show Tag Colors, Keep Disks Awake, System Access…, Install NTFS Reading Service…, Read NTFS Disks Again, Remove NTFS Reading Service…, Show Operations Log, Uninstall RustFilesPlus… |
| **Help** | RustFilesPlus Guide, What RustFilesPlus Adds, RustFilesPlus Releases (opens the releases page; nothing is downloaded by itself) |
| **Right-click** on files and on the folder background | Scripts (the tree of the scripts folder), Ungroup folder, and the colours, sections and spacers of Pinned |
| **Preview pane** | A handle under the picture: drag for its height, double-click to fit the pane's width. Zoom (pinch, ⌘/⌥ + wheel, double click), drag to move (on text and Word pages a drag selects; holding Option shows the hand and the drag moves; the middle button moves too), fit button, page buttons, player with an Autoplay switch |
| **Right-click on a network share** (sidebar, a folder in it, the list's background) | Include in Instant Search |
| **Network** in the sidebar (new section) | The computers of the local network and their shares: Connect, Copy path, Refresh |
| **Pinned** in the sidebar | Menus on the "Pinned" title, on each section, spacer and item: name in the sidebar, colour, spacing, collapse, unpin. Spacers show as a thin line |
| **Command bar** (right-click on it) | Customize the command bar… / Done, Default, Hide the command bar. Any right-click menu ends with "Show the command bar" while it is hidden |
| **App menu** | About, Hide and Quit say RustFilesPlus |

**Settings**

| Page | What RustFilesPlus adds |
| --- | --- |
| **Instant search** (new page) | Search box always open, The magnifier looks in, Instant search looks in, network computers (Ask again, Remove, a switch per share), search as you type (off: Enter or the Search button), wait after typing, recent searches, the disks searched, system and hidden files, exclusions, the reading service |
| **Speed test** | Instant search against the standard search, on each NTFS disk connected now |
| **Disks** (new page) | Keep disks awake (off by default), read every 15 s … 10 min (1 min by default), and the list of connected disks, each with its own switch and the time of its last read |
| **Files and folders** | Selecting with the mouse (Windows or Mac), Renaming with F2 (what to press when F2 changes the brightness), Name Truncation and Keep at least N characters, Show the number of items in folders (off by default), Tap Option to go to the next item (off by default) |
| **Layout** | ⌘+wheel sensitivity; Same layout and sort in every folder is off by default |
| **Appearance** | Play videos and sounds in the preview pane at once (Autoplay). Customize the command bar… (Customize…, Default). When the window is too narrow for the command bar: scroll sideways or the rest in a menu. Command bar buttons: copy path, tags, new folder with the selection, bulk rename, compress, extract, ungroup folder, scripts (auto scroll is a button of the top bar) |
| **Keyboard shortcuts** | "Duplicate shortcuts" card at the top |
| **Advanced** | System Access, the scripts folder, Export/Import that also carries the bookmarks bar, the Dock icon and the scripts |
| **About** | RustFilesPlus' version and the rustyfiles version it is based on. Krenaktron: GitHub and Patreon, report a bug, release notes. rustyfiles, the original: star it, buy its developer a coffee |

## Translations

Every text the fork adds is translated into all 48 languages of rustyfiles. The list of the fork's
texts is `macos/tools/fork-l10n/keys.json`; RustFilesPlus Server's window is in 13 of them, in English for the others; `merge_tr.py` adds a language's translations to its file.
