RustFilesPlus 1.4.0, based on rustyfiles 1.2.1 (`0b490c3`) by Özer Güzel.

**A version about your phone and your artwork.** Everything below was built in the fork; the full list, with causes and tests, is in
[CHANGELOG.md](https://github.com/Krenaktron/RustFilesPlus/blob/main/CHANGELOG.md).

*Em português: mais abaixo.*

## Which file do I need?

| File | For |
| --- | --- |
| `RustFilesPlus-1.4.0.dmg` | Your Mac (macOS 26 or later, Apple silicon) |
| `RustFilesPlus-Server-1.4.0-windows-x64.exe` | Only if you search the disks of a Windows PC from the Mac (Windows 10/11, 64-bit) |

**RustFilesPlus Server changed: update it on the PC too.** Open the new `.exe` there and choose **Update**. The Macs already included stay
included. With the older one everything goes on working, without what is marked *(new server)*.

## What's new

- **Android phones on the USB cable.** Unlock the phone and choose *File transfer* in its USB notification: it appears in Drives. Browse it,
  copy both ways, rename, delete, search. **Android only: iPhone and iPad are not shown yet.**
- **Thumbnails and previews of EPS, InDesign, PSB and CorelDRAW files.** macOS makes none; the picture the program saved inside the file is
  shown. A file saved without one keeps its icon.
- **Cut here, paste in the Finder**: ⌘V moves the files. Off by default, needs the Accessibility permission for the Finder. Where: Settings ›
  Files and folders › *Pasting in the Finder moves what was cut here*.
- **Files macOS cannot open on a Windows share**, because of how an accent was saved in their names, have a thumbnail and a preview
  *(new server)*. Opening and copying them still need the PC.
- **Trash, Recents and AirDrop in the sidebar**, and the Finder's keys for them in the Go menu.

## Changed
- **Files cut here stop looking cut** once another program pastes them, and cutting keeps the selection.
- **The server writes far less to the PC's disk** *(new server)*: its lists every four hours, not every few minutes.
- **Emptying the Trash** takes the connected disks' too, and says so when it asks.

## Fixed
- **Thumbnails: what is on screen comes first.** After forty heavy files scrolled past on a share, the first picture of the next folder took
  27 seconds; now half a second.
- **Columns: a new folder and a paste go to the column you clicked**, its empty part included. A thin line shows which one it is.
- **The name of a new folder stays open** while you type it, in Details and Columns.
- **The tags in the sidebar are the ones your files have**, in the language they were made in.

## Not tried
- EPS, InDesign and CorelDRAW pictures were read by the same code outside the app's window. Columns in a network folder and in the dual pane.
- Android: one phone only; the cable pulled in the middle of a copy; files over 4 GB; preview and search on it after the last changes.
- The thumbnails of files macOS cannot open: the server sends them (compared with the originals); not seen in the app.
- The server: a first install on a clean PC, two PCs at once, Windows on ARM.

## Good to know
- macOS may ask for your login password once, for the Keychain: the app keeps there the key to your PC. The rest of the app works meanwhile.
- The server's program is not signed: if SmartScreen appears, **More info › Run anyway**. A development build was wrongly blocked by Microsoft
  Defender; Microsoft examined this very file and found no threat in it (answer seen on 2026-12-26).

## Credits
RustFilesPlus is a fork of [rustyfiles](https://github.com/gelenmedya/rustyfiles) by Özer Güzel, MIT license. Everything listed above was
added on top of it; the rest is rustyfiles' work. Android phones are read with [mtp-rs](https://github.com/vdavid/mtp-rs) by David Veszelovszki.

## Download
RustFilesPlus-1.4.0.dmg · SHA-256: `e90b8941bd58a5bf5cc81e48a8b316216086cede477b05566374c283b4ec7249`
RustFilesPlus-Server-1.4.0-windows-x64.exe · SHA-256: `ab3dfcbc9911d015321fe4c13fdc7788caef41e1b9386974ddb4ac73c680514c`

The DMG is not notarized by Apple: the first time, right-click the app in Applications and choose Open. Provided as is: see DISCLAIMER.md.
Updating from 1.x keeps every permission (same signature).

Free, MIT, made of time. If it helps you: [patreon.com/krenaktron](https://www.patreon.com/krenaktron).

---

## Em português

**Uma versão sobre o seu celular e as suas artes.**

**Qual arquivo baixar?** O `.dmg` é para o Mac. O `.exe` é só para quem busca nos discos de um PC com Windows 10/11 (64 bits).

**O RustFilesPlus Server mudou: atualize no PC também.** Abra o `.exe` novo e escolha **Atualizar**. Os Macs já incluídos continuam.

**Novidades**
- **Celular Android no cabo USB**: desbloqueie, escolha *Transferência de arquivos* e ele aparece em Drives. **Só Android: iPhone e iPad ainda não.**
- **Miniatura e prévia de EPS, InDesign, PSB e CorelDRAW**, com a imagem guardada dentro do arquivo.
- **Recortar aqui e colar no Finder**: o ⌘V move os arquivos (desligado por padrão; Settings › Files and folders).
- **Lixeira, Recentes e AirDrop** na barra lateral.
- Arquivos de um PC que o macOS não abre por causa do acento no nome têm miniatura e prévia (servidor novo).

**Corrigido**
- Miniaturas: o que está na tela vem primeiro (27 segundos viraram meio segundo no caso medido).
- Colunas: pasta nova e colar vão para a coluna clicada.
- O nome da pasta nova continua aberto enquanto você digita.
- O servidor grava muito menos no disco do PC.

Atualizar da 1.x mantém todas as permissões. Gratuito, MIT. Apoio: patreon.com/krenaktron.
