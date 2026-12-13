# RustFilesPlus

### A Finder alternative for macOS with Everything-style instant search on NTFS disks.

![license](https://img.shields.io/badge/license-MIT-2b2b2b)
![platform](https://img.shields.io/badge/platform-macOS%2026%2B-2b2b2b)
![arch](https://img.shields.io/badge/Apple%20silicon-arm64-2b2b2b)
![version](https://img.shields.io/badge/version-1.0.0-2b2b2b)
![based on](https://img.shields.io/badge/based%20on-rustyfiles%201.2.1-2b2b2b)

RustFilesPlus is a **fork of [rustyfiles](https://github.com/gelenmedya/rustyfiles)** by Özer Güzel
(gelenmedya), MIT, taken at **rustyfiles 1.2.1, commit `0b490c3` (2026-12-13)**. rustyfiles is a fast
file manager written in Rust, with a native Swift/AppKit app on macOS. RustFilesPlus keeps all of it
and adds what a designer who lives on big external NTFS drives missed every day: **instant search of
whole NTFS disks by reading their Master File Table (MFT)**, the way *Everything* does on Windows,
plus a set of everyday conveniences.

> Português: veja [docs/LEIA-ME.pt-BR.md](docs/LEIA-ME.pt-BR.md).

**Please read the [disclaimer](DISCLAIMER.md) before using it.** RustFilesPlus is provided as is,
without warranty of any kind.

---

## Why

Finder cannot search an NTFS disk quickly: Spotlight does not index it, and walking millions of
folders over USB takes many minutes. On one 6 TB NTFS disk (1.87 million files, 227 thousand
folders) a folder walk (`find`) was still running after 7 min 27 s. Reading the disk's MFT instead
took about 16 s, and searching the index built from it takes milliseconds.

| Measured on a Mac mini (Apple silicon), 6 TB NTFS disk over USB | Time |
| --- | --- |
| Folder walk with `find` | over 7 min 27 s (stopped) |
| Reading the MFT (2 GB) and building the index | about 16 s |
| Opening the index kept on the Mac (next launches, disk reconnected) | about 0.1 s |
| A search (".psd" over two disks, 12,290 results) | 18 ms |
| Everything ("*", 2,034,518 items, sorted) | 0.31 s |

---

## What RustFilesPlus adds

Full list with the reasons behind each one: **[docs/FEATURES.md](docs/FEATURES.md)**.

![System Access](docs/rustfilesplus/screenshots/system-access.jpg)

- **Instant search of NTFS disks** (the lightning button next to the search box): every NTFS disk
  connected, from its MFT, read-only. The index is kept on the Mac, so a disk is searchable a moment
  after it is plugged in, and searchable while it is updated in the background.
- **A classic Search button** and search on Enter by default. Search as you type is an option, with a
  wait you choose (4 s by default), because searching at every pause makes macOS build thumbnails
  of whole disks.
- **System Access**: a step-by-step window for the permissions macOS asks for (Full Disk Access, the
  NTFS reading service, notifications, local network), each opening the right list in System
  Settings with the app already in it. Granted once: updates and rebuilds keep them.
- **New buttons in the command bar**: Copy path, Tags, New folder with selection, Bulk rename,
  Compress (one click), Extract (with its menu), **Ungroup folder** and Scripts.

![Command bar](docs/rustfilesplus/screenshots/command-bar.jpg)

- **Ungroup folder**: what a folder holds comes out into the folder shown, subfolders whole, nothing
  flattened, nothing replaced (a name already there gets " 2"); the empty folder goes to the Trash.
  ⌘Z puts everything back.
- **Scripts from a folder** (default `/Users/Shared/rustyfiles/Scripts`, the same for every account),
  shown as a menu that follows its subfolders, run on the folder shown and the selection.
  Samples included (project folder structures for design, photography and motion design; image
  copies; lists). Samples only create, never move or overwrite.
- **Auto scroll** to make thumbnails, see below.
- **Pinned with sections**, colours of their own, spacers, aliases, drag to reorder.
- **Finder tag colours** in every view, **name truncation** that keeps the extension.
- **Bulk rename with letter counters** (`{a}`, `{A}`: a, b … z, aa).
- **Windows-style selection** (optional): Shift-click selects a range from the last item clicked.
- **⌘ + mouse wheel**: one notch is one step (layout or size), with a sensitivity setting.
- **Column view**: drag handles the full height of each divider, double-click to fit the longest name.
- **Settings backup** carries everything: preferences, bookmarks bar, Dock icon and scripts.
- **Uninstall** from the Extras menu (removes the reading service; resetting permissions and
  deleting settings are options, off by default).

### Auto scroll: thumbnails without touching Apple's privacy rules

Thumbnails of files on external disks are made by macOS itself (Quick Look) when they are shown.
Auto scroll simply **scrolls the list for you**, at a speed you choose, so every file passes on
screen and macOS makes its thumbnail in its own way. RustFilesPlus never reads or writes the system's
thumbnail cache, never asks for anything beyond what it shows, and never works around the privacy
and security rules Apple imposes: it only does what you would do by scrolling. The thumbnails stay in
macOS' own cache (tested: still there after a restart), so the next visit is instant.

---

## How the NTFS search works, and why it is safe

```
  NTFS disk (mounted read-only by macOS)
        │  raw device, opened read-only
        ▼
  rf-mft-helper  (LaunchDaemon, root, installed once with your password)
        │  only the bytes of the MFT, over a socket only your account can open
        ▼
  RustFilesPlus  (your account, no privileges)
        │  parses the MFT, builds the paths, keeps an index in ~/Library/Caches
        ▼
  instant search
```

- The helper only accepts `/dev/rdiskNsM` partitions, checks the NTFS signature, opens the device
  **read-only** and sends the MFT. It writes nothing, runs nothing, has no network code.
- Its socket (`/var/run/com.krenaktron.rustyfiles.mft.sock`, mode 0600) belongs to your account only.
- macOS requires **Full Disk Access** for the helper to read a raw disk; the System Access window
  guides you.
- Parsing happens in the app, without privileges. Code: `crates/rf-mac/src/mft.rs`,
  `crates/rf-mac/src/ntfsindex.rs`, `crates/rf-mac/src/bin/rf-mft-helper.rs`,
  `macos/ntfs-service/`.

---

## Install

1. Download `RustFilesPlus-1.0.0.dmg` from [releases/](releases/) (each version keeps its own folder,
   with its SHA-256 and, when available, its VirusTotal report).
2. Open the DMG and drag RustFilesPlus to Applications.
3. The app is **not notarized by Apple** (it is signed with a local certificate). The first time,
   right-click it in Applications and choose **Open**, or allow it in System Settings › Privacy &
   Security › Open Anyway.
4. Follow **Extras › System Access…**.

Requirements: macOS 26 or later, Apple silicon.

## Build it yourself

You need the Xcode Command Line Tools (Swift 6) and Rust (`rustup`). No Xcode needed.

```bash
git clone https://github.com/Krenaktron/RustFilesPlus.git
cd RustFilesPlus
bash macos/build.sh release      # about 2 minutes: macos/build/RustFilesPlus.app
bash macos/install.sh            # makes macos/build/RustFilesPlus-<version>.dmg and installs it in /Applications
```

**Keep your permissions across builds**: with an ad hoc signature every build is a new app to macOS,
which then asks for its permissions again. Create once a code-signing certificate named
`rustyfiles local signing` in your login keychain (Keychain Access › Certificate Assistant › Create a
Certificate…, type *Code Signing*); `build.sh` uses it when it exists.

Translations: `macos/Localization/<language>.json`. The fork's own texts are listed in
`macos/tools/fork-l10n/keys.json`; `merge_tr.py` adds a language's translations to its file.

---

## Technologies

- **Swift 6 / AppKit**, native macOS interface (Swift Package, built with `swift build`).
- **Rust** core shared with the Windows app, bound to Swift with **UniFFI** (`crates/rf-mac`).
- **MFT reader** ported from rustyfiles' Windows reader (`rf-win`), pure Rust.
- **LaunchDaemon** helper for raw-disk reading; **Security.framework** to check signatures;
  **Network.framework** and **UserNotifications** for the optional permissions.
- **Quick Look** (`QLThumbnailGenerator`) for thumbnails.

## Design system (inherited from rustyfiles)

RustFilesPlus keeps rustyfiles' design system: the palette of its Windows app, value for value
(light, dark and black themes, your accent colour), **Lucide** icons (no emoji, ever), cards with a
1 px border and small radii, the Settings page layout and its controls. New screens are built from
the same components (`SettingsCardView`, `PlainButton`, `IconButton`, `Palette`).

## Languages

The interface follows rustyfiles' 48 languages. RustFilesPlus' own texts are translated in English,
British English, Portuguese (Brazil and Portugal), Spanish (Spain and Latin America), French, German,
Italian and Dutch; other languages show them in English until translated (contributions welcome).

---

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

[MIT](LICENSE). © 2026 Özer Güzel (gelenmedya) for rustyfiles; © 2026 Krenaktron for the
RustFilesPlus changes. Provided "as is", without warranty: see [DISCLAIMER.md](DISCLAIMER.md).
