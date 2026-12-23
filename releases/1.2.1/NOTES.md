RustFilesPlus 1.2.1, based on rustyfiles 1.2.1 (`0b490c3`) by Özer Güzel. (The two numbers are the same by chance: this one is
RustFilesPlus' own.)

**A small version with corrections in the Mac app.** If pictures of a folder ever stayed on your screen over the next folders, this is
the version to install. The full list, with causes and tests, is in
[CHANGELOG.md](https://github.com/Krenaktron/RustFilesPlus/blob/main/CHANGELOG.md).

*Em português: mais abaixo.*

## Which file do I need?

| File | For |
| --- | --- |
| `RustFilesPlus-1.2.1.dmg` | Your Mac (macOS 26 or later, Apple silicon) |
| `RustFilesPlus-Server-1.2.0-windows-x64.exe` | Only if you want to search the disks of a Windows PC from the Mac (Windows 10/11, 64-bit) |

**RustFilesPlus Server did not change.** It is the same file as in 1.2.0 (same SHA-256), attached here so everything is on one page. A PC
that already has it needs nothing, and Macs that were already included stay included.

## Fixed
- **Pictures of a folder no longer stay on screen over the next ones.** Where: Tiles, Cards and List. macOS' grid sometimes lets go of a
  file's item and leaves its picture behind; now the picture goes with it.
- **The columns of the grid are evenly spaced again**, at every width and also with the fixed scroll bar macOS shows when a mouse is used.
- After a drag, only the dragged files are shown again, not every tile the grid keeps aside.
- The programs no longer carry the path of the folder they were built in.

## How it was tried
- A new automatic test opens, scrolls, drags and goes back and forward through folders, with the floating and the fixed scroll bar: no
  picture left behind in any part. The core's and the server's own tests pass.
- In the installed app: back and forward over a folder of 125 pictures, none left behind.

## Not tried
- What makes macOS' grid leave a picture behind was never reproduced: the correction was tried by causing the same state on purpose. If it
  happens to you, the app cleans it by itself and writes a line starting with `GRID` in **Extras › Show Operations Log**: an
  [issue](https://github.com/Krenaktron/RustFilesPlus/issues) with that line helps a lot (check it for file names first: issues are public).
- Dragging by hand after the change to the end of a drag: tried only by the test.

## Credits
RustFilesPlus is a fork of [rustyfiles](https://github.com/gelenmedya/rustyfiles) by Özer Güzel, MIT license. Everything listed above was
changed on top of it; the rest is rustyfiles' work.

## Download
RustFilesPlus-1.2.1.dmg · SHA-256: `da3891fda7f8ae262be8f6fab9c70a41170d41833f6790be8f895bbc7b2d1bea`
RustFilesPlus-Server-1.2.0-windows-x64.exe · SHA-256: `4d9614007179c6d1227b62021966ee2127cb7dd4e9631026a810ddcb78d71e7e`

The DMG is not notarized by Apple: the first time, right-click the app in Applications and choose Open. The server's program is not
signed: if SmartScreen appears, **More info › Run anyway**. Provided as is: see DISCLAIMER.md. Updating from 1.x keeps every permission
(same signature).

New to the Windows part? How it works and how to install it: the
[1.2.0 notes](https://github.com/Krenaktron/RustFilesPlus/releases/tag/v1.2.0).

Free, MIT, made of time. If it helps you: [patreon.com/krenaktron](https://www.patreon.com/krenaktron).

---

## Em português

**Uma versão pequena, com correções no app do Mac.** Se imagens de uma pasta já ficaram presas na sua tela por cima das outras pastas, esta é
a versão para instalar.

**Qual arquivo baixar?** O `.dmg` é para o Mac. O `.exe` é só para quem quer buscar nos discos de um PC com Windows 10/11 (64 bits).

**O RustFilesPlus Server não mudou.** É o mesmo arquivo da 1.2.0. Quem já instalou no PC não precisa fazer nada.

**Corrigido**
- **As imagens de uma pasta não ficam mais presas na tela** por cima das seguintes (Blocos, Cartões e Lista).
- **As colunas da grade voltaram a ter espaços iguais**, em qualquer largura e também com a barra de rolagem fixa do mouse.
- Depois de arrastar, só os arquivos arrastados são mostrados de novo.
- Os programas não levam mais o caminho da pasta onde foram compilados.

**Não testado:** a causa que faz a grade do macOS deixar uma imagem para trás nunca se repetiu nos testes; a correção foi testada provocando
o mesmo estado de propósito. Se acontecer com você, o app limpa sozinho e escreve uma linha com `GRID` no registro (menu Extras, registro de operações).

Atualizar da 1.x mantém todas as permissões. Gratuito, MIT. Apoio: patreon.com/krenaktron.
