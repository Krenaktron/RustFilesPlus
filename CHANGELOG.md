# Changelog (RustFilesPlus)

RustFilesPlus is a fork of [rustyfiles](https://github.com/gelenmedya/rustyfiles) by Özer Güzel (MIT).
Each entry names the rustyfiles version it is based on and lists only what RustFilesPlus adds or
changes; how a version is put together is in [docs/RELEASING.md](docs/RELEASING.md).

## Unreleased

## 1.4.0 (2026-12-28)

Based on rustyfiles 1.2.1 (`0b490c3`) by Özer Güzel. A version about your phone and your artwork.
**RustFilesPlus Server changed and is 1.4.0 too.** A PC with 1.3.0 goes on working; the new one writes far less to the PC's disk and sends the
thumbnails of files macOS cannot open. To update it, open the new `.exe` on the PC and choose Update: the Macs already included stay included.

### Added
- **Thumbnail and preview of EPS, InDesign, Photoshop's large documents (PSB) and CorelDRAW files.** macOS makes no picture of them; the
  program that wrote them usually left one inside, and that is shown, read from its place in the file (about 0.1 s on a share, whatever the
  file's size). A PSB shows its whole flattened picture in the preview pane: a small one
  at once, the sharp one when it is read (15 s for a poster of 50,000 points a side and 730 MB on a share). Also photos named HEIC that are JPEG, and PDFs named EPS.
  An EPS or a document saved without a preview keeps its icon, as do After Effects projects, ZIP, RAR and MKV.
- **Files cut here can be moved with ⌘V in the Finder** (Settings › Files and folders › *Pasting in the Finder moves what was cut here*, off by
  default; needs the Accessibility permission). The Finder does the move, so it asks about names taken and undoes it. Once they left their
  folder the files are no longer shown as cut.
- **Thumbnail and preview of files macOS cannot open on a Windows share.** Names kept there with an accent apart from its letter (files copied
  from an old Mac) are listed, but macOS asks for them in the other form and Windows finds nothing. RustFilesPlus Server now sends such a
  file, of any size, to the paired Mac, to be looked at only (a large one is given up when another item is chosen); opening and copying it still need the PC. It refuses every file the Mac can
  open by itself. Needs the new server.
- **Android phones on the USB cable** (also tablets and other MTP devices; not iPhone or iPad yet), which the Finder does not show and of which macOS has only
  the photos, in Image Capture. The phone appears in Drives and on Home when it is plugged in with *File transfer* chosen on it, and is
  browsed as any folder: its storages, their folders, thumbnails of photos and videos, the preview pane (files up to 100 MB are fetched
  for it; a larger one shows the phone's own small picture) and the magnifier, which searches the phone too. Copy, drag and *Copy to…* bring files to the
  Mac; paste, a drop and *Add files…* send them, folders whole; New folder, Rename and Delete work. A copy that takes long has a card with how
  far it is, and can be stopped. It can still be browsed between two files of a copy. A phone that stops answering is said to, after some
  seconds, with what to do. Nothing in the phone is replaced (a name taken becomes "name (2)"), its storages themselves cannot be
  touched (a memory card is marked "(SD)"), a copy that is stopped leaves no half file on either side, and deleting asks first, since a phone has no Trash. The engine is [mtp-rs](https://github.com/vdavid/mtp-rs) by David Veszelovszki
  (MIT/Apache-2.0), `crates/rf-mac/src/phone.rs`.
- **Recents** and **AirDrop** in the sidebar, under Home, as in the Finder. Recents lists the documents opened in the last year (Spotlight,
  at most 1000), the last one first, in any view, with a column *Last opened*. AirDrop opens macOS' own window; files dropped on it are
  sent. Right-click › *Hide this place* takes either away (Settings › Appearance › Hidden places brings it back).
- **The Trash has a menu** (right-click): open it here, in a tab or a window, **Empty Trash…**, and the Trash of each connected disk that
  holds something (a disk keeps the Trash of its own files).
- Go menu: Recents (⇧⌘F), AirDrop (⇧⌘R), iCloud Drive (⇧⌘I), Utilities (⇧⌘U) and Trash. File menu: Empty Trash… (⇧⌘⌫). The Finder's keys.

### Changed
- **Files cut here stop being shown as cut once another program pastes them**, wherever, and their folder is looked at again: they stayed
  faded for ever. No setting nor permission: while a cut waits, the app listens to macOS' own notices of new files (`CutWatch.swift`).
- **Cutting keeps the selection** in Tiles, Cards and List.
- **The server on the PC writes and works much less.** It wrote its whole list of each disk again every five minutes when anything had
  changed (measured: 1.7 GB in 20 minutes with four busy disks); now every four hours. It looks at what changed every minute, not every
  three seconds, and at once before each search, so a search is as up to date as before.
- **The Trash is always in sight**, at the bottom of the sidebar over Settings. It was the last row of the list, after the tags, and
  showed only by scrolling to the end.
- **Emptying the Trash takes the connected disks' too**, as the Finder does; the question says how many items go.

### Fixed
- **A new folder's name stays in edition** in Details and Columns: when the folder's tag colours arrived, a moment later, the field was
  closed and what was typed went to the list.
- **Columns: a new folder and a paste go to the column clicked**, not to the folder above it. As in the Finder, a folder clicked is the one
  worked in (its contents stand at the right), and a click on the empty part of any column goes to that column; before, it did nothing. A
  thin line over a column shows which one it is. What the app marks by itself (the first row of a folder just opened) doesn't count, and
  a folder copied and pasted while still selected is copied beside itself. A right click on the empty part of a side column has *New
  folder* and *Paste*, and the side columns follow what is made, moved or undone in them.
- **Thumbnails: what is on screen comes first.** Every tile scrolled past asked macOS for its picture and was never taken back, so heavy files
  left behind held up the next folder or search (measured on a share with forty layered files ahead: 27 seconds to the first picture, 0.5 when
  they are cancelled). Six are now made at a time, those on screen first, and one no tile waits for any more is cancelled (Auto scroll still
  gets the thumbnail of every file that passes).
- In Columns, a folder selected inside an archive said "Empty" at its right; what is in it is shown.
- **The tags are the ones the files have.** macOS names its tags in the language they were made in, so a Mac could have files tagged
  "Verde" and "Azul" while the sidebar, Home and the menus offered only "Green" and "Blue", with 0 items. The tags in use now take the
  place of the ones with the same colour, and any other tag found on the files is listed after them.

### Not tried
- Thumbnails: EPS, InDesign and CorelDRAW files were read outside the app, by the same code, not seen in its window. An EPS without a preview
  inside keeps its icon.
- Files macOS cannot open on a share: the server sends them (compared with the originals); their thumbnails were not seen in the app.
- Columns: a network folder, the dual pane. In a phone or an archive a new folder still goes to the open folder. A paste was tried by the
  automatic test only.
- Cutting here and pasting elsewhere: a destination in a network folder; ⌘V while a name is edited in the Finder.
- Android: the preview pane and the search on a real phone, after the last changes.
- Android: tried on one phone (its memory and its card). Not yet: other makers, the cable pulled in the middle of a copy,
  dragging by hand, files over 4 GB.

### Tests
- `RF_COLUMNS=1`: where a new folder and a paste go in Columns, both selection modes (`ColumnsTest.swift`).
- `RF_THUMBS=1`: what is on screen first, nothing left waiting, pictures inside files (`ThumbnailTest.swift`; `RF_THUMBS_HEAVY` and `RF_THUMBS_LIGHT`: real folders).
- `PhoneTest.swift` (`RF_PHONE_TEST=1`, with a core built with `RF_CORE_FEATURES=virtual-phone`) and the tests of `phone.rs`: a phone
  browsed, files copied both ways (on a phone over USB 2: 33 to 40 MB/s to the Mac, 27 MB/s to the phone), folders made, renamed and deleted, names with accents, names that are taken.
- `PlacesTest.swift` (`RF_PLACES=1`): the places, the Trash in sight, the order of Recents, the tags in use. Nothing is emptied or sent.

## 1.3.0 (2026-12-23)

Based on rustyfiles 1.2.1 (`0b490c3`) by Özer Güzel. A version about searching: where it looks, what it finds and how it is left.
**RustFilesPlus Server changed and is 1.3.0 too.** A PC with 1.2.0 goes on working; what needs the new one is marked. To update it, open the
new `.exe` on the PC and choose Update: the Macs already included stay included.

### Added
- **Typing selects the item, in the five views.** rustyfiles had this in Details and Columns only; Tiles, Cards and List ignored the
  letters. One way for all of them now (`crates/rf-mac/src/typeselect.rs`), as the Finder does it, measured on macOS 27 with keys
  sent to it: letters typed one after the other add up ("a", "an", "ana"…); about 1.1 s after the last one the next letter starts
  afresh; capitals and accents do not count; when no name starts so, the next one in alphabetical order is selected. The order is
  the names', whatever the list is sorted by. A space in the middle of a name belongs to it when some name goes on so, else it is
  Quick Look. Kept from the Mac's own lists: the same letter again after the pause goes to the next name that starts with it.
  Settings › Files and folders › **Typing in a folder** (rustyfiles') still chooses between this, the default, and filtering.

- **Where a search looks: the same three places for both searches.** A small button in the search box, beside the magnifier, shows
  it and changes it: **This folder**, **This folder + subfolders**, or everything it can reach: **This Mac + network** for the
  magnifier, **NTFS disks + network** for ⚡. Each search remembers its own choice, also in Settings › Instant search (**The
  magnifier looks in**, **Instant search looks in**), where each now says how it works. By default the magnifier looks in this folder
  and its subfolders, ⚡ everywhere. Results on screen are searched again at once in the new place; Up goes to the folder searched.
  - *The magnifier* opens one folder after another, on the Mac and on the network, so it finds everything and takes longer. *This Mac
    + network* (`SearchJob::everywhere`) goes through the startup disk (85,000 folders in 0.6 s on the Mac it was made on), the disks
    connected and then the network shares connected. What ⚡ has read, a disk here or a computer with RustFilesPlus Server, answers from
    its file table and is not walked. Left out: Time Machine backups, cloud folders not downloaded and, unless hidden items are
    shown, what macOS hides (~/Library, /usr…).
  - *⚡* asks the file tables. When the folder is not on a disk ⚡ reads, the box says so. The list of disks stays at hand beside it.
- **Edit › Deselect All, ⇧⌘A** (as in Illustrator and InDesign). There was only a button for it.
- **Settings › Files and folders › Renaming with F2** says what F2 does, and what to press on a keyboard whose F2 changes the
  brightness. F2 already renamed (Edit › Rename, in both selection modes and the five views); it now has a test.

### Changed
- **⇧⌘A no longer opens Applications**, now on ⌥⌘A: the keys were taken from Deselect All, which the Finder has on ⌥⌘A. A shortcut
  changed by hand stays as it was.
- **Accents do not count in a search or a filter.** "criacao" finds "Criação" and the other way round, for ⚡, the magnifier and the
  filter of a folder, in Latin and Greek letters (also ł, ø, đ, ß = ss, æ = ae) and the Russian ё. Where a mark makes another letter
  (Japanese, Hindi, Thai, й) it still counts. On a network computer it **needs the new server**.
- **× in the search box leaves the search.** With results on screen it goes back to the folder as it was, past every search made from
  it, instead of only emptying the box; Forward shows the results again. On a text not searched yet it only clears it.
- **The text typed goes along from one search to the other** (⚡ and the magnifier), and the box shows the text of the results on
  screen for both.
- **Nothing of what is disconnected is shown.** A disk, a share or a computer appears when it is there, with everything the app does
  for it, and leaves no row behind when it goes: Settings › Instant search and Disks, the Network section, the list of disks. A
  computer that is on shows in Network every share it offers, connected or not. What you chose for it, its index and the pairing are
  kept, unseen, for its return.

### Fixed
- **The magnifier finds what is in a share's folders that lead elsewhere** (another disk or folder of the same computer). macOS
  connects each as a volume of its own, and the walk, which stays on one volume, left them out: a share made of such folders came
  out empty. Volumes of the same computer are walked now, each place once (`search.rs`, `Shares`), with no server needed.
- A search over the network asks for 8 folders at a time in threads of its own; it no longer holds back the other lists.
- **A folder with an accent in its name is searched like any other.** macOS writes "ç" as two characters and Windows as one: ⚡ in such
  a folder found nothing, on a network computer and on a disk connected to the Mac, and an exclusion with an accent could be missed.
- **⚡ finds the files of every folder a share shows.** A folder of a share may lead to another folder or disk of the computer (a
  junction, a disk mounted in a folder). The Mac opens it as any other, but the search left its files out, because the file table
  has them at their real address. RustFilesPlus Server now says, when asked, where such folders lead (`links.rs`, request `LINKS`), for
  any share and any folder, with nothing kept about them. A file reached two ways comes once. **Needs the new server** on the
  computer; with an older one the search works as before.
- A folder searched inside a share that another connected share also shows no longer comes out empty.
- A search in the startup disk itself (/) now goes into Users and Applications, which macOS keeps on a second volume.
- With many results, the list of a running search is refreshed one time after the other, not several at once.
- **The app opens at once while macOS asks for the Keychain password** (it does after each new build, for the pairing code of a
  network computer). It had no window at all until the password was given; now only the network part of the instant search waits
  for it, and the search box says "Connecting to …".
- The ⚡ in a text of Settings was drawn as a colour emoji.
- List fills column by column and scrolls sideways: an item selected by the app out of sight is now scrolled to.
- A development copy run outside its app no longer ends by asking about notifications.

### Tests
- `TypingTest.swift` (`RF_TYPING=details|columns|tiles|cards|list|groups-…`): real key events in each view, plain and in groups with
  one folded; F2 in both selection modes, Deselect All, and no keys on two commands.
- `search.rs`: `a_real_share_is_walked` (`RF_SHARE=/Volumes/Data`), for a share at hand.
- `ScopeTest.swift` (`RF_SCOPE=1`): the places of the magnifier and ⚡, in a real window.
- `SearchBoxTest.swift` (`RF_BOX=1`): × and the text kept from one search to the other, box always open or not, live or on Enter.
- The core: names of 18 languages found with either form of their accents and in capitals; the server: folders that lead elsewhere.

### Docs
- FEATURES and LEIA-ME: the two searches side by side, F2, Deselect All, accents. SECURITY: a share's folders that lead elsewhere.

### Not tried
- The magnifier on a network without RustFilesPlus Server: a NAS, another Mac, NFS or WebDAV. It was tried on a Windows PC, through the
  shares alone, without asking the server.
- Turning a computer off to see it leave the app: only a share was ejected and connected again.
- ⚡ inside a folder with an accent on an NTFS disk connected to the Mac: tried on a network computer; on the Mac, by the core's tests.
- The server: a first install on a clean PC, two PCs at once, Windows on ARM.
- Refusing the Keychain password when macOS asks for it.

## 1.2.1 (2026-12-22)

Based on rustyfiles 1.2.1 (`0b490c3`) by Özer Güzel (the two numbers are the same by chance: this one is RustFilesPlus' own).
Corrections in the Mac app only. **RustFilesPlus Server did not change**: it stays at 1.2.0, the same file is attached to this
release, and a PC that has it needs nothing.

### Fixed
- **Tiles of a folder no longer stay on screen over the next ones.** In Tiles, Cards and List some pictures could stay in place
  whatever folder was opened after, drawn over its files. macOS' grid sometimes lets go of a tile's item and leaves its picture
  behind; seen inside a running app: 167 of them in a folder of one item. A tile now goes with its item (`TileItem.deinit`). What
  makes the grid do it was not found: 16 situations tried by a new test (`GhostTest.swift`) never did. If it happens again it cleans
  itself, and the operations log says what came before ("GRID … tiles without an item taken away").
- **The grid's columns are evenly spaced again.** At some widths, and with the fixed scroll bar macOS shows when a mouse is used,
  the grid counted one column too many (a quarter of a point was enough), fell back to one less and spread them out; the columns
  then changed while scrolling.
- After a drag, only the dragged tiles are shown again, not every tile the grid keeps aside.
- The programs no longer carry the path of the folder they were built in (`macos/build.sh`).

### Docs
- `docs/RELEASING.md`: a version that does not touch the server keeps the server's number and attaches the same file.

### Not tried
- What makes macOS' grid leave a picture behind never happened in the tests, so the correction was tried by causing the same state
  on purpose (5 pictures without an item, all taken away), not by the original trigger.
- Dragging with the mouse after the change to the end of a drag: tried by the test, not by hand.

## 1.2.0 (2026-12-20)

Based on rustyfiles 1.2.1 (`0b490c3`) by Özer Güzel. Everything below was built in the fork. Its Windows parts use rustyfiles'
own Windows code as their base: the MFT reader (`rf-win/src/mft.rs`) and the change journal (`rf-win/src/usn.rs`).

The instant search reaches the disks of a Windows PC on the local network, through a small read-only program for Windows,
**RustFilesPlus Server**, published for the first time with this version. Mac app and server go together: update both.

### Added
- **Instant search on the disks of network computers** (step 6 of the network search). A Windows PC running RustFilesPlus
  Server is added with a right click on one of its shares mounted on the Mac (sidebar, a folder in it or the list's
  background): **Include “share” in Instant Search**. Nothing to type: the Mac pairs by proving it opens that share (the
  server picks a file of the share and asks for the SHA-256 of a piece of it, mixed with a random number and the certificate
  the Mac sees; the Mac reads the piece through the share, the server on its disk; nothing is written, the piece never
  travels). The server's token and certificate fingerprint are kept in the Keychain. Hits come with this Mac's own, sorted
  together, each as the path of the file under the mounted share (`D:\Projects\logo.psd` → `/Volumes/Data/Projects/
  logo.psd`), so opening, Quick Look and dragging work; what is outside every share is left out. The disk button of the
  search box shows **This Mac** and **Network** apart, only what is connected, a box per share; Settings › Instant search ›
  Network computers lists each computer (Ask again, Remove) and a switch per share. A computer that does not answer is
  given up after 3 s; one still reading its disks is asked again every 15 s while pairing. Tried with the PC: pairing through Data, Archive and Work in
  0.4–0.5 s, refused for a share that does not exist and for a share whose files were read from another share; ".psd" on the
  PC through the app's core in 0.29 s (about 13,000 hits); the search and the menu seen working by the author. Not tried yet: two
  network computers, a share mounted by the computer's name, a server reinstalled under a paired Mac.
- **Folders of a computer with RustFilesPlus Server open at once.** Over a network share macOS asks for every item apart: a
  folder of 2,500 items took 3 to 10 s. The server now reads the folder on its own disk when asked and sends the whole list
  (names, sizes, dates, attributes); the number of items under each folder and the Finder tags come the same way. Opening,
  copying and renaming go through the share as before. The Mac takes the list only when the
  share's root was made at the same moment on both sides; with an older server, or one that does not answer, macOS lists the
  folder as before. Update the server too. Where: every view, search results (tags).
- **Network computers in the sidebar.** A Network section, after Drives, lists the computers that share files on the local
  network: Windows computers (WS-Discovery, with their NetBIOS name) and the ones announced by Bonjour (Macs, NAS, Linux).
  A computer opens to its shares: the mounted ones, and all of them when it has RustFilesPlus Server; a share not mounted
  is drawn quieter, and a click mounts and opens it. A computer whose shares are not known yet is connected to, and macOS
  asks which share. Right-click: Connect, Copy path, Refresh. Shown, hidden or moved in Settings › Appearance › Sidebar
  sections. Tested with a Windows computer; not tested: another Mac, a NAS, a computer with no saved password.
- **RustFilesPlus Server has its own window** (drawn natively with egui, no web view), in Windows' light or dark theme and
  accent colour, with Segoe UI and Google's Material Symbols. Installing: a rail of steps (Welcome, Install, Disks, On the Mac)
  and cards. Installed, the Start menu entry opens the manager: **Overview** (the server's state, disks ready, files and
  folders found, disks kept awake; Maintenance with Update and Uninstall), **Disks** (each disk with its state, its count,
  how it is shared and a Keep awake switch) and **On the Mac** (the address with Copy, the two steps, and the computers with
  access, each with a key of its own and its own Disconnect, or all at once). The numbers are asked again every 3 seconds, so a server still starting
  fills in by itself; text is not selectable and buttons show the hand cursor. Texts in 13 languages (English, Portuguese, Spanish, French, German, Italian, Dutch, Polish, Russian, Ukrainian and Turkish, with their variants); English in the others.
- **RustFilesPlus Server has the RustFilesPlus icon, name and version** in Explorer, the Start menu, Installed apps, the title
  bar and the administrator prompt (`windows/rfp-server.rc`, compiled once into `windows/rfp-server.res` by
  `windows/make-res.sh`; `build.rs` links it, so building needs no resource compiler).
- **RustFilesPlus Server installs itself for people.** A double click (no terminal) asks Windows for administrator permission
  and opens an installer (its own window; on a PC without graphics, Windows' own dialogs) in the language Windows is shown in (English
  otherwise), with buttons that say what they do: Install, Continue, Finish, Copy address; installed already, Update or
  repair and Uninstall (with a confirmation). It copies the program to `C:\Program Files\RustFilesPlus Server`, makes the
  service, one Windows Firewall rule (that program, TCP 47800, private networks, local subnet), an entry in Settings › Apps ›
  Installed apps (Windows' own Uninstall opens its uninstall page) and a Start menu entry; the Mac's address comes on the last
  page, after the install, with Copy. Uninstalling removes the service, the rule, the entry, the shortcut and the
  program's folder (once it has closed); the settings, pairings and index stay for a later install unless its switch says to
  erase them too. The same steps as commands: `install-all`, `uninstall-all`, `status`. Tried through
  SSH on a Windows PC (install, update, Installed apps entry, Start menu, the Mac still paired); the windows seen by the author.
  Not tried yet: a first install on a clean PC, an uninstall.
- **RustFilesPlus Server answers `SYNC [D: F: …]`**: those disks read their change journal at once (3 s at most) and the
  answer comes after. The Mac sends it before each network search, for the disks it searches only (the system disk, changing
  all the time, is not waited for): a search right after a rename through the share finds the new name (measured: right
  every time; about 0.9 s on a 3.5-million-item disk when something changed, 0.37 s when nothing did).
- **How RustFilesPlus Server was built, step 1** (`crates/rfp-server`): the index and the search. It runs on
  the computer the disks are plugged into (Windows first) and answer RustFilesPlus' instant search over the local network,
  because a network share gives files, never the raw disk, so the MFT can only be read where the disk is. This step is the
  index and the search, sharing the Mac app's own MFT reader and search words (the same source files). The MFT reader now
  reads raw volumes on Windows too (`\\.\D:`). Tried on the Mac with the real MFT of a 6 TB disk: about 1.9 million files and
  about 230,000 folders (the same as the app and `mft_dump`), index in 0.35 s, a search for ".psd" in 8 ms; it also checks
  (compiles) for Windows.
- **RustFilesPlus Server, steps 2 and 3: Windows and the network.** Step 2, Windows: the NTFS volumes (fixed and USB), the disk shares on them
  (`NetShareEnum`: share name → folder), and reading a volume's MFT (`\\.\D:`, read only, into sector-aligned memory as
  rustyfiles' own Windows reader does). Step 3, the network: TLS (rustls with ring) on port 47800, local addresses only, a
  certificate of the server's own pinned by the client at pairing (`rfp1:<token>:<certificate SHA-256>`) and a token checked in
  constant time; requests `HELLO`, `VOLUMES`, `SEARCH` (JSON, pages). Only names, sizes and dates leave the server. Commands:
  `volumes`, `test-volume D:`, `serve` (Windows), `serve-file`, `pairing`, `client` (tests). Tried on the Mac with the 6 TB
  disk's MFT served over TLS: connected in 3 ms, ".psd" about 11,600 hits received in 17–21 ms, "*" all about 2 million in 0.6 s; a wrong
  token and a wrong certificate are refused.
- **RustFilesPlus Server on Windows, tried; step 5, the Windows service.** The `.exe` is built on the Mac with Zig and
  cargo-zigbuild (only Windows' own DLLs, nothing to install on the PC). On a Windows PC with 4 NTFS disks: `test-volume` read
  D: (about 1.9 million files, the same count as on the Mac), E:, F: and C: in 12–32 s each; the Mac searched all four over TLS on the
  local network, ".psd" about 14,000 hits in 0.28 s. Step 5: `install` / `uninstall` (through `sc.exe`): service
  `RustFilesPlusServer`, starts with Windows, Local System, restarted 10/30/60 s after a failure; what it prints goes to
  `server.log` in the data folder (starts over past 1 MB). Tried: install, stop, start, and a killed process came back by
  itself. (The installer makes the Windows Firewall rule.)
- **RustFilesPlus Server keeps each disk's index** (`index\<letter>-<serial>.idx` in its data folder, written whole or not
  at all): after Windows starts or the service restarts, each disk is searchable from its kept index at once while its MFT is
  read again in the background, and the new index replaces it and is kept. Measured on the PC: the four disks loaded in
  0.3–0.8 s (reading them takes 15–57 s); a search 4 s after a restart found all the ".psd" hits. A disk that cannot be
  read again keeps its kept index searchable. `test-file` also keeps an index and loads it back (6 TB disk: 134 MB, written in
  0.03 s, loaded in 0.04 s, the same counts and hits).
- **RustFilesPlus Server follows each disk's change journal** (USN journal; based on rustyfiles' `rf-win/src/usn.rs`). Every
  3 s it reads what Windows wrote in the journal and asks the file system for those records as they are now
  (`FSCTL_GET_NTFS_FILE_RECORD`); the table takes them (`Table::refresh` in the shared `mft.rs`) and a new index is made beside
  the one being searched, which it then replaces. With the kept index the server also keeps where it stopped in the journal:
  at start it applies only what changed while it was off, and the whole MFT is read only when there is no kept index, the
  journal was reset or wrapped, or more than a million files changed (at most once in 10 minutes; a volume without a journal
  is read once). Tried on the PC, only in the server's own folder on C:: a file created was found 4 s later, renamed it was
  found under its new name only, deleted it was gone; after a restart the four disks were up to date in under 2 s (96 changes
  on C:) without reading any MFT. Cost measured over a minute: 3.8 s of CPU (6% of one CPU core), about 1 GB of
  memory. Not tried: a folder renamed with files in it (covered by the table's test), a journal that wrapped.
- **RustFilesPlus Server keeps disks awake** (the Mac app's Keep Disks Awake, for the disks of the server's computer; some USB
  cases stop their disks after 20 minutes without reads). For each chosen volume it reads one block of 4 KB of the MFT from the
  disk itself (`FILE_FLAG_NO_BUFFERING`, never Windows' cache), at a new place each time; nothing is written. Works with the Mac
  off or the app closed. Off until a disk is chosen: `rfp-server keep-awake D: F: --every 60` on the PC, or from a paired Mac
  with the request `KEEPAWAKE {json}` (`client-keep-awake` to try it); the choice is `keep-awake.json` in the data folder,
  applied within seconds, 15 s to 10 min. Measured on the PC with Windows' disk counters: 12 reads in 60 s on the idle 6 TB disk
  at 15 s (3 reads of 4 KB each time), no error in the log. Not tried yet: a whole hour to see the case no longer stop the disks.
- **An NTFS disk connected again to the Mac is brought up to date from its change journal.** The reading service learned two
  requests: `JOURNAL` (where `$Extend\$UsnJrnl` stands: its id from `$Max`, the end of `$J`) and `CHANGES` (the MFT records of
  the files changed since a position, as they are on the disk; `LOST` when the journal cannot say). It reads the journal like
  any file of the raw disk (`RawVolume` in `mft.rs`), `$J` split over several records through the attribute list included.
  With the index kept on the Mac the app keeps where the journal stood (`<uuid>.idx.usn`); a disk connected again gets only
  what Windows changed while it was away (`NtfsIndex.update`), and the whole MFT is read only without a kept position, with
  another journal or when records were dropped since. Still only MFT records leave the service, never a file's contents; it
  writes nothing. Checked on the PC against Windows' own journal (`rfp-server test-journal`): the same journal position on
  D:, E: and F:, and the same files changed (C: from the journal's start: tens of thousands, identical lists; E:, whose `$J` is split: 1,
  identical). Not tried on the Mac (no NTFS disk connected to it now); a service installed before this answers `ERR` to the
  new requests and the app then reads the whole MFT as before: install the service again (Extras) to get the catch-up.
- **A speed test of the instant search**, in Settings › Speed test, under the folder listing one. On each NTFS disk connected
  now, on this Mac or on a network computer, it looks for `*.jpg` with the instant search (the middle of three runs) and with
  the standard search, which walks the folders and is stopped after 20 seconds. Read only. Tested with two network disks; not
  tested with an NTFS disk on the Mac.
- **The folder tree shows the ">" only on folders it can open** (author's request, 2026-12-18). rustyfiles took every closed
  folder for one with subfolders (no disk read per row), so empty folders had the arrow too. Each closed folder shown is
  now looked at off the main thread (read until its first subfolder, hidden ones and packages left out as the tree does) and
  loses the arrow when it has none; the answer is kept, and looked at again when the app or the folder watch sees that
  folder change. Seen working by the author.
- **The pinned sections' titles in a pill** (author's request, 2026-12-18), as the address and search boxes: a faint fill and
  a finer edge in the section's colour (neutral without one), so the sections stand apart. The search box's hint is its own
  label: about two thirds of the text's size, the text colour at 32%, in the middle of the box (the field's placeholder sat at
  its top and took no transparency). Seen and approved by the author. Known, not fixed: right after start the pills can be cut
  at the right until the sidebar is scrolled or resized (macOS gives the scroller room of its own when a mouse is connected,
  after the first layout); three fixes were tried and taken back, each changed the drag of the sidebar's edge.
- **The address and the search are two boxes** (author's design, 2026-12-18). The address box at the left takes the width
  left over and always shows the breadcrumb, so a result's full path stays in view (a path typed has a field of its own in it);
  the search box at the right is about 35 characters wide. ⚡ (instant search of the NTFS disks) and the magnifier (this folder
  and its subfolders) sit inside the search box, at its left, and choose what it searches. Each box is a pill with a pill
  inside, as high as it, where the text is written (the tone the box had); its buttons sit in the rest, a step towards the text
  colour; every button is round, the Search button a pill, all at the same gap from the edge. The hint in the box is half the
  text's size and faint. The search box keeps all it did: ×, recent searches (their list now opens under it), disks, Search,
  Enter, Esc, ↑↓, the filter of ⌘F and of typing in a folder. New setting, Settings › Instant search › **Search box always
  open**, on by default (the author's choice): off, the box shows only while a search is typed. Seen and approved by the author.
- **Each tab keeps its own layout, and each folder remembers its own, as in Finder** (author's decision, 2026-12-18). Layout ›
  Same layout and sort in every folder is now off by default (rustyfiles had it on: changing to Columns in one tab changed
  every tab). A folder without a layout of its own opens in the tab's; the tab remembers the layout it shows (the folder's,
  the default or one chosen in it), and a search started in it, any kind, opens in that layout, so searches in different tabs
  keep different layouts side by side; changing the layout of results changes only that tab and is not kept as a folder's.
  Seen working by the author.
- **Every tab follows an edit, each in the cheapest way** (author's decisions, 2026-12-18). Every operation that can be undone
  (rename, move, new, delete, compress, ungroup…) now tells all windows what it touched and what moved where; before, a rename
  in the list told only its own pane. A folder tab the operation touched is listed again (the hidden ones when shown again);
  the others are left alone. Results (a search, the instant search, a tag) are never searched again for an edit: the items
  renamed or moved take their new name and place, the ones deleted or sent to the Trash leave, and a folder moved carries its
  results with it (`Folder.patched`, with a test). Seen working by the author on the PC's share.

### Changed
- **RustFilesPlus Server answers a search only with what its shares show.** Until now it left that to the Mac app, which dropped the
  rest; nothing from a disk that is not shared leaves the PC any more, whoever asks.
- **The server's window fits small screens** (800 x 600, or a big Windows scale): never larger than the screen, its side rail shrinks to
  icons and the cards go one under the other.
- **The programs no longer carry the builder's folder names.** Compilers write source paths into error messages; `macos/build.sh`
  now writes the home folder as `~`, and the server is built in a neutral folder.

### Fixed
- **Ejecting a network share no longer waits 10 seconds.** macOS asks every running program before it disconnects a disk and
  waits 10 s for one that does not answer; the first share ejected after a while took 10 to 11 s. A network share is now
  disconnected straight away (0.1 to 0.3 s measured). One kept open only by
  macOS's thumbnail maker (it holds the last big pictures long after their thumbnails are done) is freed first. One with a file
  open in another program is still refused, and the message now names the program instead of "OSStatus error -47".
  Disks plugged into the Mac are ejected as before. Where: the eject button and menu of Drives (`Mounts.disconnect`).
- **A network share being connected to shows it.** The first connection to a computer takes macOS up to 3.5 s, and the row
  clicked gave no sign of it. It now has a spinner until the share is connected, and more clicks on it are ignored meanwhile.
  Where: sidebar › Network.
- **Clicking and opening folders on a network share no longer holds the window.** The Ungroup button, the tab's name, the path at
  the top, the preview, the thumbnails and the tip under the pointer asked the computer with the window waiting: 4 s at a click
  on a folder of 5,000 items, and 4 s more to open it. They now use what the list says, or ask in the background.
- **Searches and lists over the network answer sooner**: small messages were held back by the network (about 40 ms each).
- **A power cut no longer makes RustFilesPlus Server forget the Macs with access.** Its files are now written down to the disk
  before they replace the old ones, and the list of Macs has a copy. The server also uses eight processor cores at most.
- **A share whose computer went away is not shown as an empty folder** any more, but with the error.
- **No more wait cursor when a computer's shares are connected.** The window asked every connected share for its free space, name and address several times for each share connected (and every 20 seconds), and waited for the computer at the other end. It now reads the list macOS already keeps, which waits for nobody (`Mounts.swift`); pinned places and tree folders on a share are read in the background, and several shares connected in a row draw the sidebar and Home once. Measured with one share reconnected: 190 ms of volume queries on the window's thread before, none after. Where: sidebar, Home, instant search.
- **Disks that wake after RustFilesPlus Server are served.** The server looked for disks only when it started: a USB case
  still waking when Windows started the service was never listed nor searched. Disks and shares are now looked for every
  5 seconds. A disk that arrives is read, one that leaves is no longer listed nor searched, and one that comes back goes on
  from its kept index and the change journal. Tested on Windows with a virtual disk: arriving, leaving, coming back, and
  taken out and put back at once.
- **The search box's disk list has the same margin on every side** (its text touched the left edge).
- **A search over the network brings only what is asked for.** The server sent the hits of every disk of the computer, and the
  Mac threw away the ones outside the connected shares. The Mac now names the shares it searches, and the server looks in and
  sends only those. Measured over Wi-Fi with `*.jpg`: from 8.0 s to 0.6 s, with the same hits. An older server still works,
  as slowly as before: update it too.
- **The instant search follows the shares connected on this Mac.** A network computer's shares were listed and searched even
  when they were not connected, so an ejected one stayed in the disk list and its files in the results. The results, the
  disk list, the box's count and Settings now follow what is connected, at once, also while a search or the list is open.
  The list shows the computer's name instead of its address; Settings says which shares are not connected.
- **A PC that disconnected this Mac says so.** After Disconnect every Mac on the PC (or a server installed again), the
  search box said "no NTFS disk connected" and the share's menu still showed Include in Instant Search checked. Now the box
  says that computer no longer lets this Mac search, and how to come back (the whole text on hover); the menu item is
  unchecked, and choosing it pairs again through that share.
- **A name being edited is never cut by a reload.** The list reloaded at every update of a network computer's counts (they
  change with every file saved on the PC, so every 20 s): an unknown setting key made the file lists reload. Those updates now
  have their own notice (`rfNetServersChanged`: the search box's hint and Settings only). And as a fallback, while a name is
  being typed (its field has the keyboard) any reload waits and runs once the edit ends, read again from the disk.

- **Column view: the last column no longer runs over the preview pane** when the open folder's column was made wider than 250 points
  (since 1.1.0).

### Not tried
- RustFilesPlus Server: a first install on a clean PC, the uninstall from its window, two PCs at once, Windows on ARM, its window
  on a real 800 x 600 screen and in the languages other than English and Portuguese.
- The PC going away in the middle of a folder's listing; Finder tags in searches with thousands of results; NFS and WebDAV
  shares; another Mac or a NAS in the Network section.
- The catch-up from the change journal with an NTFS disk connected to the Mac (checked on Windows against Windows' own journal).
- Keep awake for an hour or more on a case that puts its disks to sleep.

### Known
- Names written on an NTFS disk with separate accents (by a Mac, years ago) cannot be opened by macOS through a Windows share,
  in any program; the folder shows "0 items". Nothing is lost: renaming it in Windows solves it.
- RustFilesPlus Server keeps the index in memory: about 1 GB for 10 million files and folders.
- The server's program is not signed: Windows SmartScreen asks before its first start (More info › Run anyway). Microsoft Defender found no threat in this version's program (checked on
  2026-12-20); while testing, a build made with another compiler option was reported as `Bearfoos.A!ml`, a guess of its automatic
  classifier, and was not published.

## 1.1.0 (2026-12-15)

Based on rustyfiles 1.2.1 (`0b490c3`) by Özer Güzel. Everything below was built in the fork.

### Added
- **Rename one item after another, as in Explorer.** While renaming, **Tab** keeps the name typed and
  goes on renaming the next item, **Shift+Tab** the previous one. With Settings › Files › **Tap Option to
  go to the next item** (off by default), a tap of **Option** alone does the same, **Shift+Option** goes
  back, and outside a rename the tap moves the selection to the next (or previous) item. Tried in Tiles:
  three folders renamed in a row with Tab, Option and Shift+Option; the selection moved with Option and
  Shift+Option. Not tried in Details, Columns, Cards, List.
- **A slow click on a name in a selection of several opens Bulk rename** for them all (the owner's
  request), in every view. The click narrows the selection to one item (AppKit), so the selection is put
  back first. A second quick click, a key or a drag cancels it. Tried in Tiles: three folders selected,
  a slow click on one name opened Bulk rename with the three; not tried in Details, Columns, Cards, List.
- **Slow double click renames in Tiles, Cards and List** (Settings › Files › slow click rename, on by
  default, as in Details already): a click on the name of the item that is already selected, alone,
  starts its rename a moment later; a drag or a second quick click (open) cancels it. Measured: the
  grid returns from the click before the button is up, so the rename is set on the click and only
  starts once the button is released. Tried in Tiles with a test folder.
- **Number of items under folders** (Settings › Files and folders › Show the number of items in folders,
  off by default), as Finder's item info: "3 items" in very small text right under the folder's name in
  Tiles, and with its details in Cards. Counted off the main thread, remembered per folder and
  modification time; names starting with a dot are not counted, as in Finder. Tried: 1, 3 (a hidden
  file left out) and 0 items, and a name on three lines.
- **Operations log**: every file operation the app records for undo, and every undo and redo with its
  result, with time and full paths, in `~/Library/Logs/RustFilesPlus/operations.log`; Extras › Show
  Operations Log opens it live in Console.app. Local only, under 5 MB.
- **About shows who makes RustFilesPlus**: a Krenaktron section with GitHub and Patreon buttons, and
  Report a bug and Release notes now open RustFilesPlus' repository (they opened the original's). The
  original keeps its own section, "rustyfiles, the original" (star it, buy its developer a coffee).
  The "Download updates by themselves" and "Beta versions" switches are gone: the fork never updates
  itself (Check for updates opens RustFilesPlus' Releases page), so they did nothing.
- **Keep disks awake** (`KeepAwake.swift`): Settings › **Disks** (new page) and Extras › Keep Disks
  Awake. External hard disks no longer go to sleep: the app reads 4 KB of a file on each disk turned
  on in the list, every 15 s, 30 s, 1, 2, 5 or 10 min (1 min by default; off by default). On an NTFS
  disk with the reading service installed, the service reads one 4 KB block of the disk's MFT from
  the raw device (no cache, no file needed, no permission of the app) at a different place each time,
  and answers only "OK" (new request `TOUCH /dev/rdiskNsM` in `rf-mft-helper`, `mft::touch_mft`,
  `ntfs_touch`; the service has to be installed again once, from Extras). Other disks, or an older
  service, get the file read below; each disk's line says which way it was read. Every
  connected disk but the startup disk is listed, with its kind, format, size and the time of its last
  read; a disk chosen earlier and not connected stays listed. Only reads, never writes: the read
  skips the Mac's cache (`F_NOCACHE`) at a random place of a big file (8 MB or more, found once per
  disk by a short walk of at most 5 000 items), so it reaches the disk; with no big file, the disk's
  top folder is listed instead. Runs off the main thread; App Nap is held off while it is on, and
  the Mac still sleeps when idle. Turned on from the menu with no disk chosen, it opens the page.
- **The preview pane draws files itself, with zoom, pan and a fit button** (`PreviewViewer.swift`),
  for every kind it shows: pictures, PDF and Illustrator files, Word, RTF and text files, videos and
  sounds. The content sits centred in the box. Zoom: pinch, or ⌘ or ⌥ with the scroll wheel (around
  the pointer); move: drag; double click: zoom in, or fit again. The fit button (bottom right) shows
  the whole page or picture, at full width or full height depending on its proportions. PDF,
  Illustrator and Word files get page buttons (‹ 1 / 4 ›). Text is drawn again at each zoom, so it
  stays sharp. The scroll wheel without ⌘/⌥ still scrolls the pane when nothing overflows.
  Wherever it can be dragged (zoomed past the box) the pointer is an open hand, and a closed hand
  while dragging.
- **Word files show whole A4 pages, with their header and fonts.** The text is read through Quick
  Look's own converter (`qlmanage -p`, the same HTML Quick Look shows) and laid out on A4 pages by the
  app. Line breaks are the Mac's text layout, not Word's, so a line may break at another word.
  Their text can be selected and copied (⌘C), like a text file's; dragging on the page's margins
  still moves the page.
- **Markdown files show formatted** (`Markdown.swift`): headings, bold, italic, strikethrough,
  inline code and code blocks, lists (bullets and numbers, nested), quotes, tables (each column as
  wide as its widest cell), links you can click, the horizontal rule; without the `#`, `*` and the
  other marks. Read with macOS's own Markdown reader (no new dependency); .md, .markdown, .mdown,
  .mkd, .mkdn, .mdwn. Images inside show their description, not the picture.
- **Autoplay for videos and sounds** (did not exist: rustyfiles 1.2.1 never started playback).
  Settings › Appearance › "Play videos and sounds in the preview pane at once" (off by default,
  `previewAutoplay`), and the same switch on the preview pane's player, next to the play button, time
  bar and clock. The player's controls sit under the picture, inside the box, in the theme's colours
  (accent on the time bar), not over the video.

- **The command bar can be arranged by hand** (`CommandBarEdit.swift`). Right-click the bar ›
  "Customize the command bar…" (also Settings › Appearance › "Customize…"): each button gets an ×
  that takes it away, a floating palette lists every button and two organizers (fixed spacer, shown
  as a thin line; flexible spacer, which takes the room left and shows only while editing), and they
  are dragged onto the bar, along it, or back to the palette. The palette is compact (organizers
  first, small tiles and names, one margin all round, the hint small in the footer, Default and
  Done small at the right), follows the app's theme, icon style and window material (Liquid Glass,
  translucent or solid), and can be resized from any side or corner (it remembers its size).
  Buttons already on the bar are clearly faded. Rows: + and − in
  the corner of the bar's last line add a row under it or take the last one away (its buttons go up
  to the row above); taking away the only row asks first and hides the bar, keeping its rows,
  buttons and height, which come back from "Show the command bar" at the end of any right-click
  menu or from Settings. Height: while editing, drag the bar's bottom edge, the buttons grow with
  it; double click goes back to the default. Outside editing the edge does nothing. The fixed
  spacer is a 2-point line. Saved in `commandBarRows`, `commandBarRowHeight`.
- **The command bar wraps**: what does not fit goes down to another line, with a thin line between
  lines. Only when the window is very narrow (under 420 points) one line remains, and Settings ›
  Appearance › "When the window is too narrow for the command bar" chooses what then: scroll
  sideways with the arrows (default; also Shift + scroll wheel, or sideways on a trackpad), or the
  rest in a menu under a » arrow, as Directory Opus does (`commandBarOverflow`).
- **Spacers in Pinned are visible**: a thin line in the colour of the sidebar's dividers (before,
  they were empty room, seen only under the pointer).

- **A notice says what ⌘Z undid** (and ⇧⌘Z redid): "Undone: New Folder", at the bottom of the window,
  for two seconds. The owner saw empty folders go to the Trash and took it for Ungroup; measured, it
  was ⌘Z undoing "New Folder" (which sends the new folder to the Trash, as in Finder and in the
  original rustyfiles). Texts in the 48 languages.

### Changed
- **Preview: a plain drag selects, Option + drag or the middle button pans.** On text and Word
  pages a drag from anywhere, the margins included, selects text. Pressing Option changes the
  pointer to a hand at once and puts a sheet over the preview that takes the drag, so the page moves
  and no text is selected (the text views were hit before the box, so a hitTest on the box was not
  enough); letting go of Option gives the text back. The scroll-wheel button pans too.

### Fixed
- **A dragged folder stays in its place, dimmed, as in Finder** (Tiles, Cards, List). The grid hid it
  while dragging and it sometimes stayed hidden: the folder seemed gone. The end of a drag also set
  every visible tile to full opacity, which erased the 60 % of hidden and cut (⌘X) files; now only the
  dragged tiles are touched, and they are configured again (their own look comes back).
- **The grid no longer opens a gap while dragging.** Over the grid's own background, the drop was
  proposed "before" a tile, and the grid pushed the tiles aside (a jump; an empty slot could stay on
  screen). From the rustyfiles original, made more frequent by the pointer check above. A drag from the
  grid over its own background is now refused (it would move nothing). A first try that stopped the
  grid hiding tiles during a drag left moved folders on screen as ghosts; it was taken out.
- **The drag picture keeps the tile's size.** The grid's own picture (icon and name drawn at 100 %)
  grew as the drag started, with the interface at 90 %. It is now drawn by the app from the tile's icon
  and name and fitted to the tile's place and size. Two tries that failed first: a snapshot of the tile
  (never used: the frames differ in the last decimals and were compared exactly; once matched, it came
  out blank) and no "pile" formation for one item (measured, but the picture still grew). Checked by the
  owner: better.
- **A drop that moves nothing slides the picture back in 0.2 s.** The system's own slide back was slow
  (more so since a drop on the grid's own background is refused); now the picture slides from where it
  was dropped onto its tile, easing out and fading, and the dimmed tile fades back (a hidden or cut file
  to its own 60 %). Tried by the owner: the system's slide back off was too abrupt; this one is right.
- **Items dragged and dropped nowhere stay selected**, as in Finder. The end of the drag reloaded the
  dragged tiles (to give back their own look) and a reload drops the selection (measured: 1 selected
  before, 0 after); only the clicked one came back. The selection is now put back. Checked by the owner
  with several folders.
- **Ungroup folder keeps the folder** (the owner: it "killed the container"). What it held comes out;
  the folder stays, empty, where it was, and nothing goes to the Trash. ⌘Z puts everything back in it.
- **Undo never sends a folder with items in it to the Trash.** Undoing New Folder (and New folder with
  selection) used `.trash`, which took the folder with whatever had been put in it since: a folder was
  found in the Trash with another folder inside. Now `FileOp.discard` trashes it only while it holds
  nothing but Finder's files; otherwise nothing is undone and a notice says why.
- **Ungroup folder is safe in every case.** Measured on a test folder, the old one:
  - on a **link to a folder**, took the items out of the real folder elsewhere and brought them here;
  - on a folder with a **locked file**, stopped halfway (the first items out, the rest inside) with
    no undo;
  - on an **empty folder**, sent it to the Trash: it seemed to vanish;
  - on a folder holding **one with its own name**, named that one "name 2" although the outer folder
    goes away.
  Now a link and an empty folder are left alone, and the button and the right-click item are dimmed
  for them (no message box; the state follows the selection and the folder's contents); an item with the folder's
  own name comes out as "name 2" (the folder stays, see above); a folder
  inside another one picked comes out whole with it. File operations and their undo are **all or
  nothing** (`FileOp.perform`): when a step fails, what was done is put back before the error shows.
- **The Folders tree in the sidebar follows moves.** It was built once and never read the disk again:
  a folder moved into another (or ungrouped, renamed, sent to the Trash) stayed where it was in the
  tree, which then disagreed with the list. A folder that changes and is open in the tree now lists
  its subfolders again, after the app's own file operations (and their undo) and after a change seen
  by the window's folder watch (`SidebarView.treeChanged`).
- **A moved tile no longer flashes back in the grid.** Since the fix for tiles left hidden after a
  drag, the moved tiles were shown again as soon as the drag ended, a moment before the list was read
  again without them: they flashed in their old place. After a move they come back only if they are
  still there one second later (a move refused); after a drag that did nothing they come back at once.
- **The preview works under an interface scale other than 100 %.** With Settings › Appearance ›
  Interface scale at 90 %, what Quick Look drew in the preview pane came out at 81 % of its box in
  the bottom-left corner, a Word file stuck to the box's top (Quick Look shows only the top of a
  Word page, cropped), and a text file stayed blank for a long time or froze the window until the
  app quit ("needs another layout pass" in AppKit). Cause: Quick Look draws in a process of its own
  and does not take the scale of the window's root view, which every view inside it inherits
  (rustyfiles 1.2.1 behaviour). The preview pane no longer embeds Quick Look: the app's own viewer
  (above) draws inside the scaled view like everything else, so it follows the scale.
- **The height handle's double click knows a PDF's and an Illustrator file's proportions** (read
  from their first page), so it fits them to the pane's width too.
- **A folder dragged onto another folder goes into it again.** Dropping on a folder did nothing
  when the pointer was over the folder's icon, in every layout (Tiles, Cards, List, Details,
  Columns) and in both selection modes. Cause: the icon is an `NSImageView`, which signs itself up
  as a drop target for pictures and file promises; a drag that passed over it was handed to the icon
  (which takes nothing) instead of the list, and the drop was refused. Seen in a temporary log: the
  list's drop checks said "move", then "exited" over the icon, and the drop never reached the list
  (rustyfiles 1.2.1 code). The icons in the lists are now `ListIconView` (`Extras.swift`), which
  never signs up, so the drop goes to the list under them.
- **A folder let go on empty space no longer goes into the last folder of the list, and a dragged
  tile no longer stays hidden.** Two causes, seen in a temporary log. (1) Details and Columns: when
  the list refused the drop where the pointer was (empty space under the rows, or between rows), the
  macOS table asked again with the nearest row as "into it", and the list said yes: a folder let go
  below the list went into the last folder (or into the neighbour), and seemed to vanish. Now a
  folder takes a drop only when the pointer is really on it (`pointerOn`, also for the grids).
  (2) Tiles, Cards and List: the grid hides the tiles being dragged; when the drop went nowhere, the
  tile stayed hidden, so the folder seemed gone until the folder was listed again. Each tile is shown
  again when the drag ends.
- **The folder that will take a drop is outlined** in Tiles, Cards and List (accent border), as the
  rows already were in Details: the grid showed nothing before.

### How it was tried
- Drag in Tiles: A onto C (A went into C, B and C at full opacity) and B dropped on empty space (nothing
  moved, B back to full opacity). Not seen: the dimmed look during the drag (the test tool cannot take
  a picture in the middle of a drag).
- Ungroup on "Caixa" holding "Dentro", "a.txt" and "Caixa": the three came out (the last as "Caixa 2"),
  Caixa stayed, empty; ⌘Z put them back. The log showed the plan, the operation and the undo.
- ⌘Z after New Folder: the folder goes to the Trash and "Undone: New Folder" shows at the bottom;
  ⇧⌘Z brings it back with "Redone: New Folder" (Tiles, 90 %). Ungroup button: dimmed on an empty
  folder and on a link, lit on a folder with a file; with the empty folder selected, a file put into it
  from outside the app lit the button, and taking it out dimmed it again. Right-click item: not seen
  on screen (the test tool could not capture the menu); it uses the same `enabled:` as Put Back.
- Ungroup, on a test folder, before and after the fix (Tiles, 90 %): a link to a folder elsewhere (now
  a message, the folder it points to untouched), a folder with a locked file (now an error and every
  item back inside), a folder holding one of its own name, an empty folder with only `.DS_Store` and a
  plain folder. (These ran before Ungroup stopped sending the folder to the Trash and before its
  messages were replaced by the dimmed button; both changes were tried again afterwards, above.) About page looked at; the GitHub and
  Patreon buttons were not clicked (they open the browser).
- Folders tree and grid, test folder on the Desktop open in the tree (Tiles, Windows selection, 90 %):
  "Pasta A" dragged onto "Pasta D": on disk it went into D, and the tree showed D, C, B with A gone
  from the top (before the fix it stayed there). Ungroup on D: A and "sub D-1" came out, D went to
  the Trash, the tree followed; ⌘Z put everything back, the tree too. A tile let go on empty space
  stayed in its place. A temporary log of each drag and drop (the row dragged, the folder under the
  pointer, the name drawn on that tile and the one in the list) agreed in every case: the drops went
  where the pointer was.
- At 90 % and 100 %, with a Word file of 2 pages, a PDF of 4 pages, a 7.5 KB text file, a PNG, an
  Illustrator file, a video and an AIFF sound: each centred; page buttons, double-click zoom and fit,
  drag, the fit button, play/pause, the Autoplay switch (it changes the setting, and the setting
  shows in Settings). Every new text translated into the 48 languages.
- The hand: open over a zoomed picture, closed while dragging it, the arrow again once fitted (read
  from the system's cursor and a temporary log). Word: text selected by dragging and copied with ⌘C,
  accents kept. A Markdown sample with every element above. The player at its start and end.

- Command bar, at 90 %: the right-click menu; editing (×, palette, drag from the palette onto the
  bar, between rows, back to the palette); + and − in the last line's corner (a row added, the last
  row taken away with its buttons moved up, the warning when only one row is left, Cancel); hiding
  the bar and bringing it back from the list's right-click menu; the wrap in a dual pane with the
  lines between them; a narrow window with the arrows, and with the » menu (its buttons work); the
  height handle. Pinned spacers seen in the sidebar. Preview: a plain drag selected text; Option +
  drag on a zoomed Word page moved it without selecting (tried by the owner, with a log of the
  Option key and the presses), the middle button too. Every new
  text translated into the 48 languages (the build reports none missing).

- Dropping a folder on another folder (pointer on the icon), at 90 %: Tiles, Cards, List, Details,
  Columns in Windows selection mode, and Tiles in Mac mode; each folder went in; a name clash asked
  and "Keep both" kept both.
- Letting go of a folder on empty space (after passing over other folders, below the last item,
  between two tiles): Details, Columns, Tiles; nothing moved and the folder stayed in sight. The
  same drag in Cards and List: the tile came back, the folder under the pointer outlined. Dropping
  on a folder still moves it in (Details on the last row, Tiles). Files checked on disk each time.

- Keep disks awake through the service: installed again (the owner typed the password); its Full Disk
  Access still held. `TOUCH` answered OK on both disks; `iostat` showed three 4 KB reads on each disk
  every 15 s; the instant search's `MFT` request still sends the table. An older service answers
  `TOUCH` with an error and the app reads a file instead. The page says "from the MFT, through the
  service". `touch_place` has a test (pieces, sparse pieces, clusters of 512 bytes).
- Keep disks awake by files, on the two NTFS disks over USB, 15 s: `iostat` showed one 16 KB read on each
  disk every 15 s, nothing else; after quitting and opening the app it started again by itself
  ("Last read 2 seconds ago" on the page). The menu item's check mark and the page's switches,
  the list (both disks: "External · Windows NT File System (NTFS) · 4 TB / 6 TB"). The new texts
  translated into the 48 languages (the build reports none missing).

### Not tried
- Slow-click rename, slow click into Bulk rename, Tab / Option to the next item: tried in Tiles only,
  not in Details, Columns, Cards and List; the item count in Cards.
- Keep disks awake: an hour or more without touching the disks (to see a disk that would have
  slept stay awake), a disk without any file of 8 MB, a disk unplugged while it runs, APFS/exFAT
  disks, the texts in other languages on screen.
- Command bar: Shift + scroll wheel (the test tool sends the scroll without Shift), resizing the
  palette from its edges (the tool cannot press on a window's border), the Settings cards, the light
  theme.
- Pinch and ⌘/⌥ + wheel with a real trackpad and mouse (the test tool cannot send them); dragging
  the time bar; the light theme; Markdown with images, task lists or very long files; the preview at the bottom of the list and in the second pane of the dual view; very
  large Word files (pages are capped at 2000).

## 1.0.2 (2026-12-13)

Based on rustyfiles 1.2.1 (`0b490c3`) by Özer Güzel. Three fixes in the app, all to code this fork
added, and one addition to the preview pane; the rest is about building and documenting.

### Added
- **Preview pane: the picture's height can be changed.** A handle under the picture (a short grip;
  the accent line while the pointer is on it) drags the picture taller or shorter, from 120 to 3000
  points, so portrait pictures get room. A double click makes the picture as large as the pane's
  width allows (its height from the picture's own proportions, EXIF rotation and videos included);
  a second double click goes back to the usual 232. Kept in `previewPictureHeight` (so it goes with
  Settings › Export). The handle's tooltip is in all 48 languages. Where: the preview pane, at the
  side of the list (`PreviewPane.swift`, `PreviewHeightHandle`). Tried with a 700 × 1600 picture
  (a mouse connected, so the pane's scroll bar takes room): double click filled the pane's width
  with the picture's proportion, the same height whether the scroll bar was there or not; a second
  double click went back to 232; dragging up made it shorter; a 1600 × 700 picture filled the width too.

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
- **Tag colours on a tag's page and in search results.** Opening a tag in the sidebar (Roxo, for
  instance) showed its files without any dot in Tiles, Cards and List, and without colours in the
  Tags column. Cause: the colours were read from the folder shown, and a list gathered from many
  folders has none. Now each item of such a list is read by its full path (up to 20,000 of them,
  off the main thread). Tried on the Roxo page with files from two folders, pictures and videos
  among them: the dots show in Details (and its Tags column), Tiles, Cards, List and Columns; in a
  plain folder, the same five views were checked again.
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
- Tag colours in the instant search and in smart folders: they use the same path as the tag pages
  and search results, but were not opened for this version.
- The preview's handle with the pane under the list (Appearance › Preview pane position): there the
  picture keeps its square, and the handle is hidden.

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
