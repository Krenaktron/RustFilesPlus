```
  ██████╗ ██╗   ██╗███████╗████████╗███████╗██╗██╗     ███████╗███████╗
  ██╔══██╗██║   ██║██╔════╝╚══██╔══╝██╔════╝██║██║     ██╔════╝██╔════╝  ██╗
  ██████╔╝██║   ██║███████╗   ██║   █████╗  ██║██║     █████╗  ███████╗██████╗
  ██╔══██╗██║   ██║╚════██║   ██║   ██╔══╝  ██║██║     ██╔══╝  ╚════██║╚═██╔═╝
  ██║  ██║╚██████╔╝███████║   ██║   ██║     ██║███████╗███████╗███████║  ╚═╝
  ╚═╝  ╚═╝ ╚═════╝ ╚══════╝   ╚═╝   ╚═╝     ╚═╝╚══════╝╚══════╝╚══════╝
```

### Don't walk the tree. Read the map.

![license](https://img.shields.io/badge/license-MIT-2b2b2b)
![platform](https://img.shields.io/badge/platform-macOS%2026%2B-2b2b2b)
![arch](https://img.shields.io/badge/Apple%20silicon-arm64-2b2b2b)
![version](https://img.shields.io/badge/version-1.4.0-2b2b2b)
![based on](https://img.shields.io/badge/based%20on-rustyfiles%201.2.1-2b2b2b)
![ntfs](https://img.shields.io/badge/NTFS-read--only-2b2b2b)
[![support](https://img.shields.io/badge/support-Patreon-2b2b2b)](https://www.patreon.com/krenaktron)

A file manager for macOS that finds anything on a whole **NTFS disk while you type**, by reading the
table where the disk already keeps every name: the **Master File Table (MFT)**. The way *Everything*
does it on Windows, now on a Mac, read-only.

RustFilesPlus is a **fork of [rustyfiles](https://github.com/gelenmedya/rustyfiles)** by Özer Güzel
(gelenmedya), MIT, taken at **rustyfiles 1.2.1, commit `0b490c3` (2026-12-13)**. It keeps all of that
fast Rust + Swift/AppKit file manager and adds what a designer who lives on big external drives
missed every single day.

> **Download:** [RustFilesPlus 1.4.0 for macOS](https://github.com/Krenaktron/RustFilesPlus/releases/latest) ·
> **For a Windows PC on your network:** RustFilesPlus Server, on the same page ([how](#search-the-disks-of-a-windows-pc-too)) ·
> **Português:** [docs/LEIA-ME.pt-BR.md](docs/LEIA-ME.pt-BR.md) ·
> **Read first:** [DISCLAIMER.md](DISCLAIMER.md) (provided as is, without warranty)

---

## The idea, in one paragraph

A disk already knows everything it holds. NTFS writes one record per file and per folder into a
single table, the MFT: name, parent, size, dates. Finder ignores that table and walks the disk folder
by folder, which over USB means minutes; Spotlight does not index NTFS at all. RustFilesPlus asks the
disk for its table once, **read-only**, turns it into an index kept on your Mac, and from then on a
search is a lookup, not a journey. The files are never opened, never moved, never written.

---

## Why

Because waiting is the most expensive thing in creative work. The whole idea comes from years of
using *Everything* (voidtools) on Windows, where two hard drives, an SSD and two NVMe drives are
indexed in about a minute because it reads the MFT. On the Mac, the same NTFS drives meant minutes
of waiting for every search. The original rustyfiles 1.2.1 already had an MFT reader in its Windows
code, but on the Mac it walked the folders, like Finder; RustFilesPlus brings that reader to the Mac
(see [Where the engine comes from](#where-the-engine-comes-from)).

Measured on a Mac mini (Apple M6, 12 cores, 32 GB, macOS 27.2.1) with an external 6 TB NTFS hard
drive over USB (about 112 MB/s), 5.6 TB in use, 1,868,346 files and 227,083 folders; the MFT, the table
that lists them all, takes up 2 GB of the 6 TB:

| Before and after | Time |
| --- | --- |
| Before: walking the folders (rustyfiles 1.2.1's method on the Mac, timed with `find`) | over 7 min 27 s, stopped at 1,063,995 items (about half) |
| After: reading the MFT (2 GB, not the whole 6 TB drive) and building the index | about 16 s |
| Opening the index kept on the Mac (next launches, disk reconnected) | about 0.1 s |
| A search (typical range) | 5 to 70 ms |
| A search (".psd" over two disks, 12,290 results) | 18 ms |
| Everything (`*`, 2,034,518 items, sorted) | 0.31 s |

More than 28 times faster to build, and then instant.

---

## Quick start

```bash
# 1) get it: download the DMG from Releases, or build it
git clone https://github.com/Krenaktron/RustFilesPlus.git
cd RustFilesPlus

# 2) build (Xcode Command Line Tools + Rust; no Xcode needed, about 2 minutes)
bash macos/build.sh release      # -> macos/build/RustFilesPlus.app

# 3) package and install
bash macos/install.sh            # -> macos/build/RustFilesPlus-<version>[-dev].dmg, installs in /Applications
```

Then open **Extras › System Access…**: it walks you through the permissions macOS asks for, one by
one, and installs the NTFS reading service with your password (once).

---

## How it works

```
  NTFS disk  ─ mounted read-only by macOS
      │
      │  raw device, opened read-only (/dev/rdiskNsM)
      ▼
  rf-mft-helper ─ LaunchDaemon, installed once with your password
      │            accepts only NTFS partitions · writes nothing · runs nothing · no network
      │
      │  only the bytes of the MFT, over a socket only your account can open (0600)
      ▼
  RustFilesPlus ─ your account, no privileges
      │            parses the MFT, rebuilds the paths, keeps the index in ~/Library/Caches
      ▼
  instant search, on Enter or while you type
```

The split is the point: the only part with privileges is small, dumb and read-only; everything
clever runs as you. Code: `crates/rf-mac/src/mft.rs`, `crates/rf-mac/src/ntfsindex.rs`,
`crates/rf-mac/src/bin/rf-mft-helper.rs`, `macos/ntfs-service/`.

## What it reads, and what it never touches

| It reads | It never touches |
| --- | --- |
| the MFT of NTFS partitions, read-only | the contents of your files |
| names, folders, sizes and dates, to build the index | the disk itself: nothing is ever written to it |
| the folders you open, like any file manager | macOS' thumbnail cache and privacy rules |
| | the network, in the reading service (it has no network code) |

macOS requires **Full Disk Access** for the reading service to read a raw disk. The System Access
window shows where to give it, and checks it live.

---

## What it adds

Every feature with the reason behind it: **[docs/FEATURES.md](docs/FEATURES.md)**.

![Instant search settings](docs/rustfilesplus/screenshots/instant-search-settings.jpg)

- **Instant search of NTFS disks** (the lightning button next to the search box): every NTFS disk
  connected, read from its MFT. Searchable a moment after it is plugged in, updated in the
  background, with your choice of disks, exclusions and hidden files. No result limit.
- **Two searches, the same three places**: ⚡ reads the disks' file table, the magnifier opens one folder after another; each looks in
  this folder, in its subfolders too, or in everything, network included. Capitals and accents do not count.
- **Instant search of a Windows PC's disks**, over your local network, in the same list (below). Its folders open at once.
- **Network computers in the sidebar**; the address and the search in two boxes; a layout per tab, remembered per folder.
- **Search on Enter or with a Search button** by default. Search as you type is an option, with a
  wait you choose (4 s by default): searching at every pause makes macOS build thumbnails of whole
  disks.
- **System Access**: a step-by-step window for every permission macOS asks for, each opening the
  right list in System Settings with the app already in it. Given once: updates keep them.

![System Access](docs/rustfilesplus/screenshots/system-access.jpg)

- **A command bar for the things Finder makes hard**: Copy path, Tags, New folder with selection,
  Bulk rename, Compress in one click, Extract, **Ungroup folder** and Scripts.

![Command bar](docs/rustfilesplus/screenshots/command-bar.jpg)

- **Ungroup folder**: what a folder holds comes out into the folder shown, subfolders whole, nothing
  replaced; the folder itself stays, empty; ⌘Z puts everything back.
- **Scripts from a folder** you own (`/Users/Shared/rustyfiles/Scripts`), as a menu that follows its
  subfolders. Samples: project structures for design, photography and motion design (After Effects),
  image copies, lists. Samples only create, never move or overwrite.
- **Android phones on the USB cable**, browsed and copied to and from as any folder (iPhone and iPad: not yet).
- **Thumbnails and previews of EPS, InDesign, PSB and CorelDRAW** files, which macOS does not make, from the picture saved inside them. What is
  on screen comes first.
- **Cut here, paste in the Finder**: ⌘V moves the files (Settings › Files and folders, off by default).
- **Columns**: a new folder and a paste go to the column you clicked.
- **Auto scroll**, to let macOS make the thumbnails (below).
- **Pinned with sections**, colours of their own, spacers and aliases; **Finder tag colours** in every
  view; **name truncation that keeps the extension**; **letter counters** in bulk rename (`{a}`,
  `{A}`); **Windows-style selection** as an option; **⌘ + wheel** one step per notch; column view
  handles; **settings backup** with bookmarks, Dock icon and scripts; **uninstall** from the Extras menu.

### Search the disks of a Windows PC too

```
  NTFS disks ─read-only─► RustFilesPlus Server ─names, sizes, dates (TLS, local network)─► RustFilesPlus
  in the PC                a Windows service                                                on the Mac
```

A network share gives files, never the raw disk, so the map has to be read where the disk is. **RustFilesPlus Server**
(Windows 10/11, 64-bit) does that and answers your Mac:

1. On the PC, open `RustFilesPlus-Server-1.4.0-windows-x64.exe` and choose **Install**.
2. On the Mac, connect to one of the PC's shared disks.
3. In RustFilesPlus, right-click it › **Include in Instant Search**. Nothing to type.

It never writes to your disks, never connects to the internet, and never sends a file the Mac can open by itself. Measured with four disks and
about 10 million files and folders: `.psd` in all of them, about 14,000 results received by the Mac in 0.28 s
and on screen in about 1.3 s; a folder of 2,500 items on
the PC went from 10.4 s to 37 ms to list. More: [docs/FEATURES.md](docs/FEATURES.md#instant-search-of-the-disks-of-a-windows-pc).

### Auto scroll: thumbnails, the way Apple intends

![Auto scroll](docs/rustfilesplus/screenshots/auto-scroll.jpg)

Thumbnails of files on external disks are made by macOS itself (Quick Look) when they are shown.
Auto scroll only **scrolls the list for you**, at the speed you choose, so every file passes on screen
and macOS makes its thumbnail its own way. RustFilesPlus never reads or writes the system's thumbnail
cache and never works around the privacy and security rules Apple imposes: it does exactly what your
hand on the trackpad would do, just patiently. The thumbnails stay in macOS' own cache (tested: still
there after a restart).

---

## Where the engine comes from

The MFT reader was not written from scratch. It is Özer Güzel's, from the original rustyfiles, and
RustFilesPlus adapted it to the Mac. Checked in the code of **rustyfiles 1.2.1, commit `0b490c3`**:

| | Original rustyfiles 1.2.1 (Windows code, `crates/rf-win`) | RustFilesPlus 1.0 (macOS, `crates/rf-mac`) |
| --- | --- | --- |
| **Who** | Özer Güzel (gelenmedya), MIT | Krenaktron, MIT, on top of his work |
| **For** | Windows only. On the Mac, rustyfiles 1.2.1 walks the folders | macOS, NTFS disks (internal or external) |
| **Parsing the MFT** | `mft.rs`, 846 lines: boot sector, record fixups, attributes, data runs; tested on records made by hand | The same parsing, **kept as it is** (`rf-mac/src/mft.rs`). Only the reading around it differs |
| **Using the MFT** | Builds the search name index and the disk usage tree from it (`nameindex.rs`, `diskusage.rs`); catches up with the USN journal (`usn.rs`) | New `ntfsindex.rs`: one in-memory index per disk, searched across all NTFS disks at once, saved on the Mac and reopened in 0.1 s. Since 1.2.0 it catches up from the USN journal, as his Windows code does |
| **Opening the raw disk** | Needs administrator rights. Its own comment says an optional "fast index helper" does it, but that helper **is not in the public code** at this commit, and nothing outside the tests calls the MFT reading. Whether the released Windows app searches through the MFT today was not checked | New **read-only service** (`rf-mft-helper`, LaunchDaemon, about 100 lines): accepts only `/dev/rdiskNsM`, checks the NTFS signature, sends only the MFT's bytes over a socket only your account can use. The app parses them with no privilege |
| **Interface** | GPUI app for Windows | Swift / AppKit: the lightning button, the instant search field, disk menu, System Access window |

In short: **the knowledge of the format is his. Making it real on a Mac is what RustFilesPlus did**:
reaching the raw disk safely with no privileges in the app, working with Apple's own NTFS mounts and
privacy rules, searching every NTFS drive at once, keeping an index per drive that opens in 0.1 s,
and measuring it all on real hardware: from a folder walk that had not finished after 7 min 27 s to
a full index in 16 s and searches in milliseconds. Credit to Özer Güzel for the foundation.

## Built with

- **Swift 6 / AppKit**, native macOS interface (Swift Package, built with `swift build`).
- **Rust** core shared with rustyfiles' Windows app, bound to Swift with **UniFFI** (`crates/rf-mac`).
  Rust for **universality and performance**: one engine that compiles for macOS, Windows and Linux,
  at native speed with memory safety. The MFT (2 GB on a 6 TB drive) becomes an index of 2 million entries in 0.36 s;
  the rest of the 16 s is the USB drive.
- **MFT reader** ported from rustyfiles' Windows reader (`rf-win/src/mft.rs`, by Özer Güzel), pure
  Rust; the parsing is unchanged, the reading is new.
- **RustFilesPlus Server** (`crates/rfp-server`): Rust, rustls for the encrypted connection, egui for its window (native, no web view),
  Google's Material Symbols for its icons. It shares the Mac app's MFT reader, the same source file.
- **LaunchDaemon** helper for raw-disk reading; **Security.framework** to check signatures.
- **Quick Look** (`QLThumbnailGenerator`) for thumbnails.

**Design system, inherited from rustyfiles:** its palette value for value (light, dark and black
themes, your accent colour), **Lucide** icons (no emoji, ever), cards with a 1 px border and small
radii. New screens are made of the same components (`SettingsCardView`, `PlainButton`, `IconButton`,
`Palette`).

**Languages:** all 48 of rustyfiles, including every text RustFilesPlus adds. Native speakers'
corrections are welcome (`macos/tools/fork-l10n/keys.json`).

**Keep your permissions across your own builds:** create once a code-signing certificate named
`rustyfiles local signing` in your login keychain (Keychain Access › Certificate Assistant › Create a
Certificate…, type *Code Signing*); `build.sh` uses it when it exists. With an ad hoc signature every
build is a new app to macOS, which asks for its permissions again.

---

## Next: Linux and Windows

The engine is Rust, so the map can travel. The plan, step by step, with what is already there and
what is not: **[docs/LINUX-WINDOWS.md](docs/LINUX-WINDOWS.md)**. The Windows service exists since 1.2.0 (RustFilesPlus Server); a
search window on Windows, and Linux, are planned, not started.

## Support the work

```
   more support  ──►  more time  ──►  more free tools
```

RustFilesPlus is free, open and MIT, and it stays that way. It exists because someone had the time
to build it. If it gives you minutes back, you can give some of that time back to the next tool:
**[patreon.com/krenaktron](https://www.patreon.com/krenaktron)**. Any amount, once or monthly, is welcome. Why, and what it turns
into: **[SUPPORT.md](SUPPORT.md)**.

## Build on it

- **Found a bug, or missing something?** [Open an issue](https://github.com/Krenaktron/RustFilesPlus/issues/new/choose).
- **Want to change it?** Fork it and send a pull request: see **[CONTRIBUTING.md](CONTRIBUTING.md)**.
- **Want to make your own thing from it?** Go ahead: it is MIT. Keep the notices, and tell us, so we
  can link to it.

## Credits

- **rustyfiles** by Özer Güzel (gelenmedya), MIT: <https://github.com/gelenmedya/rustyfiles>.
  If you like the file manager itself, support its author there.
- MFT format knowledge cross-checked with `omerbenamram/mft` (MIT/Apache-2.0) and The Sleuth Kit.
- RustFilesPlus by Krenaktron, built with Claude Code.

## Manifest

- English

I believe in a fairer world.

At the same time, I recognize that large language models are still accessible to relatively few
people. They are controversial technologies, and their adoption can contribute to the loss of jobs
held by many skilled and qualified professionals. Despite these concerns, I have chosen to embrace
them fully and dedicate myself to learning, building, and creating with them.

At this moment in my life, this is also about survival—being able to pay my bills and find a
sustainable professional path. Changing careers is neither simple nor something that happens
overnight. It requires time, effort, persistence, and the willingness to begin again.

I hope that, in the future, when I am more financially secure and able to dedicate more of my time
and work to nonprofit initiatives, I will have the opportunity to help others every day. That is not
merely an ambition; it is part of what I believe in.

Reducing inequality is something we can pursue through our actions at every level. It can mean
voting for representatives who are genuinely committed to building a fairer society. It can mean
sharing part of our knowledge, time, labor, or opportunities with others. It can also be present in
our simplest and most ordinary daily choices.

A fairer world is not created through a single grand gesture. It is built gradually, through the
decisions we make and the ways in which we choose to treat and support one another.

That is what I believe in.

- Portuguese

Eu acredito em um mundo mais justo.

Ao mesmo tempo, reconheço que os grandes modelos de linguagem ainda são tecnologias acessíveis a
relativamente poucas pessoas. São ferramentas controversas, e sua adoção pode contribuir para a perda
do trabalho de muitos profissionais capacitados e qualificados. Apesar dessas preocupações, decidi
abraçá-las por completo e me dedicar intensamente a aprender, construir e criar com elas.

Neste momento da minha vida, essa escolha também está relacionada à sobrevivência: à necessidade de
pagar minhas contas e encontrar um caminho profissional sustentável. Mudar de carreira não é simples
e tampouco acontece da noite para o dia. É um processo que exige tempo, esforço, persistência e
disposição para recomeçar.

Espero que, no futuro, quando estiver financeiramente mais tranquilo e puder dedicar uma parte maior
do meu tempo e do meu trabalho a iniciativas sem fins lucrativos, eu tenha a oportunidade de ajudar
outras pessoas todos os dias. Isso não é apenas uma ambição; faz parte daquilo em que acredito.

Reduzir a desigualdade é algo que podemos buscar por meio de nossas ações em todos os níveis. Pode
significar votar em representantes verdadeiramente comprometidos com a construção de uma sociedade
mais justa. Pode significar compartilhar parte do nosso conhecimento, do nosso tempo, do nosso
trabalho ou das oportunidades que recebemos. Também pode estar presente nas escolhas mais simples e
comuns do nosso cotidiano.

Um mundo mais justo não é construído por meio de um único grande gesto. Ele é construído
gradualmente, pelas decisões que tomamos e pela maneira como escolhemos tratar e apoiar uns aos
outros.

É nisso que eu acredito.

## License

[MIT](LICENSE) © Özer Güzel (rustyfiles) and Krenaktron (RustFilesPlus changes). Do what you want,
just keep the notices. Provided as is, without warranty: read the [disclaimer](DISCLAIMER.md).
