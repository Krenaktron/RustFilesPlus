RustFilesPlus 1.2.0, based on rustyfiles 1.2.1 (`0b490c3`) by Özer Güzel.

**The instant search now reaches the disks of a Windows PC on your network.** A small read-only program, **RustFilesPlus Server**,
reads the disks' maps where the disks are and answers your Mac. The PC's files come in the same list as the Mac's, and its folders
open at once. Everything below was built in the fork; the full list, with causes and tests, is in
[CHANGELOG.md](https://github.com/Krenaktron/RustFilesPlus/blob/main/CHANGELOG.md).

*Em português: mais abaixo.*

## Which file do I need?

| File | For |
| --- | --- |
| `RustFilesPlus-1.2.0.dmg` | Your Mac (macOS 26 or later, Apple silicon) |
| `RustFilesPlus-Server-1.2.0-windows-x64.exe` | Only if you want to search the disks of a Windows PC from the Mac (Windows 10/11, 64-bit) |

## What's new

### The disks of a Windows PC, in your Mac's search
1. On the PC, open `RustFilesPlus-Server-1.2.0-windows-x64.exe` and choose **Install**.
2. On the Mac, connect to one of the PC's shared disks (the new **Network** section of the sidebar, or Finder).
3. In RustFilesPlus, right-click that disk › **Include in Instant Search**. No code to type.

- **One list**: the PC's results together with the Mac's, each one a file you can open, preview or drag. Measured with 4 disks and about
  10 million files and folders: `.psd` in all of them, about 14,000 results: received by the Mac in 0.28 s,
  listed on screen in about 1.3 s.
- **Folders open at once**: a network folder of about 2,500 items went from 10.4 s to 37 ms (its list). Clicking and opening no longer
  hold the window.
- **Always up to date**: the server follows Windows' own change journal; after a restart, 4 disks are ready in under 2 s.
- **Keeps the PC's disks awake**, if you want, disk by disk. Only reads.
- **Reads only.** It never writes to your disks, never sends a file's contents and never connects to the internet. It answers only with
  what the PC's shares show, over an encrypted connection, to computers you included, each with its own key you can take back.
  How it works: [SECURITY.md](https://github.com/Krenaktron/RustFilesPlus/blob/main/SECURITY.md).
- Its window is in 13 languages, in English for the others.

### Network
- **Network in the sidebar**: the computers that share files and their shares; a click connects and opens, with a spinner meanwhile.
- **Ejecting a share takes a fraction of a second** (it took 10 s), and when a program holds a file open, the message names it.
- **The search follows what is connected**: eject a share and it leaves the results, the disk list and the count at once.

### Search and tabs
- **Address and search in two boxes**: the path is always in view, also of the selected result. Where: Settings › Instant search ›
  Search box always open (on).
- **Each tab keeps its own layout, and each folder remembers its own.** Where: Settings › Layout.
- **Every tab follows an edit** made in another, search results included, without searching again.
- **Speed test of the instant search.** Where: Settings › Speed test.
- **An NTFS disk connected to the Mac again** reads only what changed, from its change journal (install the reading service again: Extras
  › Install NTFS Reading Service…).
- The folder tree shows the arrow only on folders with subfolders; Pinned section titles sit in a pill.

## Changed
- **Same layout and sort in every folder** is now off by default (Settings › Layout brings it back).

## Fixed
- A name being edited is never cut by a reload.
- A share whose computer went away shows the error, not an empty folder.
- The last column of the column view no longer runs over the preview pane.

## Not tried
- The server: a first install on a clean PC, the uninstall from its window, two PCs at once, Windows on ARM, its window on an 800 x 600
  screen and in languages other than English and Portuguese.
- The PC going away in the middle of a listing; tags in searches with thousands of results; NFS and WebDAV; another Mac or a NAS in
  Network; the change journal with an NTFS disk on the Mac; keep awake for an hour or more.

## Good to know
- The server's program is not signed: if SmartScreen appears, **More info › Run anyway**. Microsoft Defender found no threat in it
  (checked on 2026-12-20). Check its SHA-256 below before opening it.
- It keeps the index in the PC's memory: about 1 GB for 10 million files and folders.

## Credits
RustFilesPlus is a fork of [rustyfiles](https://github.com/gelenmedya/rustyfiles) by Özer Güzel, MIT license. The server's readers of
the file table and of the change journal come from his Windows code. Everything listed above was added on top of it; the rest is
rustyfiles' work.

## Download
RustFilesPlus-1.2.0.dmg · SHA-256: `0d8fddb7b0929d6c1ca45b8e33cca6913f5144c27eb650f47f5f1e47f025def3`
RustFilesPlus-Server-1.2.0-windows-x64.exe · SHA-256: `4d9614007179c6d1227b62021966ee2127cb7dd4e9631026a810ddcb78d71e7e`

The DMG is not notarized by Apple: the first time, right-click the app in Applications and choose Open.
Provided as is: see DISCLAIMER.md. Updating from 1.x keeps every permission (same signature).

Free, MIT, made of time. If it helps you: [patreon.com/krenaktron](https://www.patreon.com/krenaktron).

---

## Em português

**A busca instantânea agora alcança os discos de um PC com Windows na sua rede.** Um programa pequeno e só de leitura, o **RustFilesPlus
Server**, lê o mapa dos discos no próprio PC e responde ao Mac.

**Qual arquivo baixar?** O `.dmg` é para o Mac. O `.exe` é só para quem quer buscar nos discos de um PC com Windows 10/11 (64 bits).

1. No PC, abra o `RustFilesPlus-Server-1.2.0-windows-x64.exe` e escolha **Instalar**.
2. No Mac, conecte um disco compartilhado do PC (seção nova **Rede** da barra lateral, ou pelo Finder).
3. No RustFilesPlus, clique direito nesse disco › **Incluir na busca instantânea**. Nenhum código para digitar.

- **Uma lista só**, com os resultados do PC e do Mac: `.psd` em 4 discos e cerca de 10 milhões de itens, 14 mil resultados recebidos
  pelo Mac em 0,28 s e listados na tela em cerca de 1,3 s.
- **Pastas da rede abrem na hora**: uma de 2.500 itens foi de 10,4 s para 37 ms (a lista), e a janela não fica mais presa.
- **Só lê**: nunca grava nos discos, nunca envia o conteúdo de um arquivo, nunca se conecta à internet. Responde só com o que os
  compartilhamentos mostram, com conexão criptografada e uma chave por computador, que você tira quando quiser.
- **Rede na barra lateral**, ejetar em uma fração de segundo, e a busca acompanha o que está conectado.
- **Endereço e busca em duas caixas**, **um layout por aba** (e cada pasta lembra o dela), toda aba acompanha as edições, e um **teste de
  velocidade** da busca instantânea.

O programa do Windows não tem assinatura paga: se o SmartScreen aparecer, **Mais informações › Executar assim mesmo**. O Microsoft Defender
não achou ameaça nele (conferido em 20/12/2026).

Atualizar da 1.x mantém todas as permissões. Gratuito, MIT. Apoio: patreon.com/krenaktron.
