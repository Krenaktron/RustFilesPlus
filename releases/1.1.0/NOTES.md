RustFilesPlus 1.1.0, based on rustyfiles 1.2.1 (`0b490c3`) by Özer Güzel.

The biggest update since 1.0: a preview pane that draws every file itself, a command bar you arrange
by hand, external disks that stay awake, file operations you can trust (and read in a log), drag and
drop that behaves like Finder's, and renaming the way Windows and Finder users expect. Everything
below was built in the fork; the full list, with every cause and test, is in
[CHANGELOG.md](https://github.com/Krenaktron/RustFilesPlus/blob/main/CHANGELOG.md).

*Em português: mais abaixo.*

## What's new

### Renaming, the way your hands expect
- **A slow double click renames in every view.** Click the name of the item already selected and its
  rename starts a moment later (Details had it; Tiles, Cards and List now too). A drag or a quick
  second click (open) cancels it. Where: Settings › Files › Rename with a slow second click (on).
- **A slow click in a selection of several opens Bulk rename** with all of them, the selection kept.
- **One rename after another, as in Explorer.** While renaming, **Tab** keeps the name and goes on to
  the next item, **Shift+Tab** to the previous one. Optional: a tap of **Option** alone does the same
  (**Shift+Option** goes back) and, outside a rename, moves the selection. Where: Settings › Files and
  folders › Tap Option to go to the next item (off by default).

### Drag and drop, as in Finder
- The dragged item **stays in its place, dimmed**; the drag picture keeps the **tile's size** (no jump).
- Dropped nowhere: the picture **slides back in 0.2 s** and **every item stays selected**.
- The folder that will take the drop is **outlined**, and only the folder really under the pointer
  takes it. Dropping on a folder's **icon** works again. The sidebar's **Folders tree** follows moves.

### A preview pane that draws every file itself
- Pictures, PDF, Illustrator, Word, RTF, text, **Markdown** (formatted), video and sound, centred, with
  **zoom** (pinch, ⌘/⌥ + wheel, double click), **pan**, a **fit** button and **page buttons**.
- **Word** shows whole A4 pages with header and fonts; its text can be selected and copied.
- A player under the picture with an **Autoplay** switch (rustyfiles never started playback).
  Where: Settings › Appearance › Play videos and sounds in the preview pane at once (off).
- A plain drag selects text; **Option + drag** (or the middle button) pans.
- Works with any interface scale (at 90 % Quick Look used to come out small, stuck in a corner, or
  freeze the window).

### A command bar you arrange by hand
- Right-click the bar › **Customize the command bar…**: × on each button, a floating palette with every
  button plus fixed and flexible spacers, drag in, along and out; **+ / −** add or remove rows; drag the
  bottom edge for the height. It **wraps** to new lines; in a very narrow window, arrows or a **»** menu.
- Spacers in Pinned are visible (a thin line).

### Disks
- **Keep disks awake** (Settings › **Disks**, new page; Extras › Keep Disks Awake; off by default):
  external disks no longer fall asleep. Every 15 s … 10 min the app reads 4 KB of each disk you choose,
  on NTFS one block of the MFT through the reading service (raw device, no cache, answers only "OK").
  **Only reads, never writes.** The Mac still sleeps when idle.

### Folders
- **Number of items under folders**, as Finder's item info ("3 items", very small, under the name).
  Where: Settings › Files and folders › Show the number of items in folders (off by default).

### Trust: file operations you can check
- **Operations log**: every file operation, undo and redo, with time and paths, in
  `~/Library/Logs/RustFilesPlus/operations.log`. Where: Extras › Show Operations Log (opens Console).
- **A notice says what ⌘Z undid** ("Undone: New Folder") for two seconds at the bottom of the window.
- **Undo never sends a folder with items in it to the Trash** (New Folder's undo now checks first).
- **File operations are all or nothing**: when a step fails, what was done is put back.

## Changed
- **Ungroup folder keeps the folder.** Its items come out into the open folder; the folder stays,
  empty, where it was; nothing goes to the Trash; ⌘Z puts everything back. The button (and the
  right-click item) is **dimmed** when there is nothing to take out (empty folder, link), with no
  message box, and follows the folder's contents live.
- **About** has a Krenaktron section (GitHub, Patreon, report a bug, release notes); the switches for
  self-updates and betas are gone (the fork never updates itself).

## Fixed
- Ungroup on a **link to a folder** emptied the real folder elsewhere; on a **locked file** it stopped
  halfway with no undo; on an **empty folder** it sent it to the Trash. All three are safe now.
- A folder let go **below the list** went into the **last folder** (the table asked again with the
  nearest row and the app said yes).
- Dropping on a folder's **icon** did nothing (the icon signed itself up as a drop target).
- Dragged tiles could **stay hidden**, **flash** back, or lose the 60 % look of hidden and cut files.
- The grid **opened a gap** under the pointer while dragging.
- The preview at an **interface scale** other than 100 %.

## Not tried
- The rename additions in Details, Columns, Cards and List (tried in Tiles); the item count in Cards.
- Keep disks awake for an hour or more, on a disk without a file of 8 MB, on APFS/exFAT, unplugged
  while running.
- Pinch and ⌘/⌥ + wheel on real hardware; the light theme; the preview in the second pane.

## Credits
RustFilesPlus is a fork of [rustyfiles](https://github.com/gelenmedya/rustyfiles) by Özer Güzel,
MIT license. Everything listed above was added on top of it; the rest is rustyfiles' work.

## Download
RustFilesPlus-1.1.0.dmg · SHA-256: `173601faaa0be1b50fa141507f341e189ed44e7ea95a9de2253bd3a975468d00`
Not notarized by Apple: the first time, right-click the app in Applications and choose Open.
macOS 26 or later, Apple silicon. Provided as is: see DISCLAIMER.md.
Updating from 1.0.x keeps every permission (same signature).

Free, MIT, made of time. If it helps you: [patreon.com/krenaktron](https://www.patreon.com/krenaktron).

---

## Em português

A maior atualização desde a 1.0.

- **Renomear como suas mãos esperam**: dois cliques lentos renomeiam em todas as vistas; com vários
  itens selecionados, abrem o renomear em lote; **Tab** / **Shift+Tab** passam à próxima / anterior
  durante a edição; opcional, um toque no **Option** faz o mesmo e move a seleção.
- **Arrastar como no Finder**: o item fica no lugar, esmaecido; a imagem não dá salto; soltar no vazio
  desliza de volta e mantém a seleção; a pasta de destino ganha contorno; soltar no ícone funciona.
- **Prévia própria**: zoom, mover, encaixar e páginas em imagens, PDF, Illustrator, Word (A4 inteiro,
  texto selecionável), texto, Markdown formatado, vídeo e som (reprodução automática opcional).
- **Barra de comandos sob medida**: arrastar botões, espaçadores, várias linhas, altura.
- **Manter discos acordados** (Ajustes › Discos): só leitura, nunca grava.
- **Número de itens embaixo das pastas** (opcional).
- **Confiança**: registro de operações, aviso do que o ⌘Z desfez, desfazer nunca joga no Lixo pasta com
  conteúdo, operações tudo ou nada, **Desagrupar mantém a pasta** e fica esmaecido quando não há o que tirar.

Atualizar da 1.0.x mantém todas as permissões. Gratuito, MIT. Apoio: patreon.com/krenaktron.
