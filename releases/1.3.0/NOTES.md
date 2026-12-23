RustFilesPlus 1.3.0, based on rustyfiles 1.2.1 (`0b490c3`) by Özer Güzel.

**A version about searching: where it looks, what it finds, and how you leave it.** Everything below was built in the fork; the full list,
with causes and tests, is in [CHANGELOG.md](https://github.com/Krenaktron/RustFilesPlus/blob/main/CHANGELOG.md).

*Em português: mais abaixo.*

## Which file do I need?

| File | For |
| --- | --- |
| `RustFilesPlus-1.3.0.dmg` | Your Mac (macOS 26 or later, Apple silicon) |
| `RustFilesPlus-Server-1.3.0-windows-x64.exe` | Only if you search the disks of a Windows PC from the Mac (Windows 10/11, 64-bit) |

**RustFilesPlus Server changed: update it on the PC too.** Open the new `.exe` there and choose **Update**. The Macs already included stay
included. With the older one the search goes on working, without what is marked *(new server)*.

## What's new

- **Two searches, the same three places.** The button beside the magnifier, in the search box, chooses where to look. Also in Settings ›
  Instant search.

  | | ⚡ Instant search | Magnifier |
  | --- | --- | --- |
  | How | reads the disks' file table | opens one folder after another |
  | One place | This folder | This folder |
  | With what is below | This folder + subfolders | This folder + subfolders |
  | Everything | NTFS disks + network | This Mac + network |

  In a network folder with about 1,000 folders below it, both found the same 295 files: ⚡ in 0.1 s, the magnifier in 8 s.
- **Capitals and accents do not count**: "criacao" finds "Criação", and the other way round *(new server)*. Names in any language are found.
- **Typing selects the item in the five views**, as in the Finder. Where: Settings › Files and folders › Typing in a folder.
- **Deselect All, ⇧⌘A.** Where: the Edit menu.
- **Renaming with F2** is explained in Settings › Files and folders. If your F2 changes the brightness, press Fn+F2 or lock the function
  keys (Fn+Esc on many keyboards).

## Changed
- **× in the search box leaves the search** and goes back to the folder. Forward shows the results again.
- **The text you typed stays** when you change between ⚡ and the magnifier.
- **What is disconnected is not shown.** It comes back with your choices when you connect it. A computer that is on shows every share it
  offers, connected or not.
- **⇧⌘A no longer opens Applications**: that is ⌥⌘A now. Shortcuts you changed stay yours.

## Fixed
- **Files behind folders that lead elsewhere are found.** A share can hold folders that lead to another disk or folder of the PC. The
  searches left out what was in them: ⚡ finds it now *(new server)*, and so does the magnifier.
- **⚡ works inside a folder with an accent in its name.** It found nothing there.
- **The app opens at once** while macOS asks for the Keychain password.

## Not tried
- The magnifier on a NAS, another Mac, NFS or WebDAV. Turning a PC off to see it leave the app: only a share was ejected and connected.
- The server: a first install on a clean PC, two PCs at once, Windows on ARM.
- ⚡ inside a folder with an accent on an NTFS disk connected to the Mac: tried on a network PC; on the Mac, only by the automatic tests.

## Good to know
- macOS may ask for your login password once, for the Keychain: the app keeps there the key to your PC. The rest of the app works meanwhile.
- The server's program is not signed: if SmartScreen appears, **More info › Run anyway**. Microsoft Defender found no threat in it
  (checked on 2026-12-23).

## Credits
RustFilesPlus is a fork of [rustyfiles](https://github.com/gelenmedya/rustyfiles) by Özer Güzel, MIT license. Everything listed above was
added on top of it; the rest is rustyfiles' work.

## Download
RustFilesPlus-1.3.0.dmg · SHA-256: `650c5188e497c12e12c6a25864ac19f9d39557858a4ef74ee3276d5dec9c023d`
RustFilesPlus-Server-1.3.0-windows-x64.exe · SHA-256: `2561bb8a4a036571087b6091d4efca724e27854ac180b766252cd4120b064be5`

The DMG is not notarized by Apple: the first time, right-click the app in Applications and choose Open. Provided as is: see DISCLAIMER.md.
Updating from 1.x keeps every permission (same signature).

Free, MIT, made of time. If it helps you: [patreon.com/krenaktron](https://www.patreon.com/krenaktron).

---

## Em português

**Uma versão sobre busca: onde ela procura, o que ela acha e como sair dela.**

**Qual arquivo baixar?** O `.dmg` é para o Mac. O `.exe` é só para quem busca nos discos de um PC com Windows 10/11 (64 bits).

**O RustFilesPlus Server mudou: atualize no PC também.** Abra o `.exe` novo e escolha **Atualizar**. Os Macs já incluídos continuam.

**Novidades**
- **Duas buscas, os mesmos três lugares**: esta pasta, esta pasta + subpastas, ou tudo. O raio lê a tabela de arquivos dos discos e responde na
  hora; a lupa abre pasta por pasta e acha em qualquer lugar. As duas alcançam a rede.
- **Maiúsculas e acentos não contam**: "criacao" acha "Criação", e vice-versa.
- **Digitar seleciona o item** nas cinco vistas, como no Finder.
- **⇧⌘A desmarca tudo.** Aplicativos passou para ⌥⌘A.
- **F2 renomeia**, e os Ajustes explicam o que fazer quando essa tecla muda o brilho (Fn+F2).

**Mudou**
- O **×** da busca sai dela e volta à pasta. O texto digitado fica ao trocar entre o raio e a lupa.
- O que está desconectado não aparece, e volta com as suas escolhas quando você conecta.

**Corrigido**
- As buscas acham o que está em pastas do PC que levam a outro disco ou pasta.
- O raio funciona dentro de pastas com acento no nome.
- O app abre na hora, mesmo com o macOS pedindo a senha das Chaves.

Atualizar da 1.x mantém todas as permissões. Gratuito, MIT. Apoio: patreon.com/krenaktron.
