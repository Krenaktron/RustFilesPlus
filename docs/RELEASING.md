# Releasing a new version of RustFilesPlus

*Em português: [mais abaixo](#em-português).*

The same steps, in the same order, every time. Two promises stand behind them:

- **Honour the original.** RustFilesPlus exists because [rustyfiles](https://github.com/gelenmedya/rustyfiles),
  by Özer Güzel ([gelenmedya](https://github.com/gelenmedya)), is open under the MIT license. Every
  version says which rustyfiles it is based on (version and commit), what came from it and what was
  built here, and credits it by name.
- **Be clear and detailed.** Every change is listed with what it does, where it lives (menu, button,
  Settings page) and how it was tried. What was not tried is said, not hidden.

## Checklist

1. **Code.** Every change is a commit on `krenaktron` whose title says what changed for the person
   using the app ("The Extras menu has Show Tag Colors", not "fix stuff"). New code is marked with a
   `Krenaktron fork` comment, so upstream code and ours stay easy to tell apart.
2. **CHANGELOG.md.** Move the items of *Unreleased* into a new entry: version, date, and the
   rustyfiles base (version and commit). Group them under **Added**, **Changed**, **Fixed**,
   **Docs**, and **Not tried** (what could not be tried, and why). Each item says what, where, and why.
3. **docs/FEATURES.md and docs/LEIA-ME.pt-BR.md.** Describe every new feature in both languages and
   update both tables of *Menus and Settings at a glance* / *Onde fica cada coisa*.
4. **Translations.** Every new text in all 48 languages (`macos/tools/fork-l10n/`); the build prints
   no "no translation".
5. **Version.** `macos/VERSION`, RustFilesPlus Server's (`crates/rfp-server/Cargo.toml` and `.lock`, `windows/rfp-server.rc` and
   `make-res.sh`; the same number as the app), the README and LEIA-ME badges and download names. If nothing under `crates/` that the
   server uses changed since its last version, the server is not rebuilt: it keeps its number, the same `.exe` (same SHA-256) is
   attached to the new release, and the notes say so.
6. **Build and try.** `bash macos/build.sh release && bash macos/install.sh --release` (without
   `--release`, a build of a version already published is named `RustFilesPlus-<version>-dev.dmg`). Check that the installed
   app shows the new version, that `codesign -d -r-` still prints the same designated requirement
   (so macOS keeps every permission), and try each change in the real app, NTFS disks included.
7. **Checksum.** `shasum -a 256` of the DMG into `releases/<version>/SHA256.txt`, and a row in
   `releases/README.md` with the date and the rustyfiles base.
8. **Nothing local.** Everything public is generic: no account, computer, disk, share, folder or client names, no
   addresses of a real network. Look for them in the diff, in **every commit** about to be pushed, in the pictures and, with
   `strings`, in the app and the server's `.exe`. Use names like `Data`, `Archive`, `192.168.1.20`.
9. **Publish.** Push `krenaktron` to `main`. Create the tag on GitHub only, with the release (never
   `git push --tags`: the local `v1.0.0` tag is rustyfiles' own). Attach the DMG and the server's `.exe` and use the release
   notes template below. Download the DMG as a visitor and check its SHA-256.
10. **Tell people.** A short post on Patreon, in English and Portuguese, with the same list and a link
   to the release.
11. **Notes.** Record the release (commit, tag, size, SHA-256) in the project notes.

## When rustyfiles moves forward

To bring a newer rustyfiles into the fork: name the version and commit merged, list what came from
upstream separately from what was built here (in the CHANGELOG and the release notes), and update
"Based on" everywhere it appears (Settings › About, `RFBaseVersion` in Info.plist, README, LEIA-ME,
`releases/README.md`).

## Release notes template

```markdown
RustFilesPlus <version>, based on rustyfiles <base version> (`<commit>`) by Özer Güzel.

## What's new
- **<Feature>**: what it does. Where: <menu / button / Settings page>.

## Changed
- ...

## Fixed
- ...

## Not tried
- ...

## Credits
RustFilesPlus is a fork of [rustyfiles](https://github.com/gelenmedya/rustyfiles) by Özer Güzel,
MIT license. Everything listed above was added on top of it; the rest is rustyfiles' work.

## Download
RustFilesPlus-<version>.dmg · SHA-256: `<sha>`
Not notarized by Apple: the first time, right-click the app in Applications and choose Open.
macOS 26 or later, Apple silicon. Provided as is: see DISCLAIMER.md.
```

---

## Em português

Os mesmos passos, na mesma ordem, toda vez. Dois compromissos:

- **Honrar o original.** O RustFilesPlus existe porque o [rustyfiles](https://github.com/gelenmedya/rustyfiles),
  de Özer Güzel ([gelenmedya](https://github.com/gelenmedya)), é aberto sob a licença MIT. Toda versão
  diz em que rustyfiles se baseia (versão e commit), o que veio dele e o que foi construído aqui, e dá
  o crédito pelo nome.
- **Ser claro e detalhado.** Toda mudança é listada com o que faz, onde fica (menu, botão, página dos
  Ajustes) e como foi testada. O que não foi testado é dito, não escondido.

### Roteiro

1. **Código.** Cada mudança é um commit no `krenaktron` cujo título diz o que mudou para quem usa o
   app. Código novo leva o comentário `Krenaktron fork`, para separar o nosso do original.
2. **CHANGELOG.md.** Os itens de *Unreleased* viram uma entrada nova: versão, data e a base do
   rustyfiles (versão e commit), em **Added**, **Changed**, **Fixed**, **Docs** e **Not tried** (o
   que não deu para testar, e por quê). Cada item diz o quê, onde e por quê.
3. **docs/FEATURES.md e docs/LEIA-ME.pt-BR.md.** Toda novidade descrita nos dois idiomas, e as duas
   tabelas *Menus and Settings at a glance* / *Onde fica cada coisa* atualizadas.
4. **Traduções.** Todo texto novo nas 48 línguas; o build não mostra nenhum "no translation".
5. **Versão.** `macos/VERSION`, a do RustFilesPlus Server (`crates/rfp-server/Cargo.toml` e `.lock`, `windows/rfp-server.rc` e
   `make-res.sh`; o mesmo número do app), os selos e nomes de download do README e do LEIA-ME. Se nada em `crates/` que o servidor usa
   mudou desde a última versão dele, o servidor não é recompilado: mantém o número, o mesmo `.exe` (mesmo SHA-256) é anexado à
   Release nova, e as notas dizem isso.
6. **Compilar e testar.** `bash macos/build.sh release && bash macos/install.sh --release` (sem
   `--release`, o build de uma versão já publicada se chama `RustFilesPlus-<versão>-dev.dmg`). Conferir a versão
   instalada, o mesmo requisito de assinatura (as permissões continuam valendo) e cada mudança no
   app de verdade, discos NTFS incluídos.
7. **SHA-256.** Do DMG para `releases/<versão>/SHA256.txt`, e uma linha em `releases/README.md` com a
   data e a base do rustyfiles.
8. **Nada local.** Tudo o que é público é genérico: nenhum nome de conta, computador, disco, compartilhamento, pasta ou cliente, nenhum
   endereço de rede real. Procurar no diff, em **cada commit** a enviar, nos prints e, com `strings`, no app e no `.exe` do servidor.
   Usar nomes como `Data`, `Archive`, `192.168.1.20`.
9. **Publicar.** Enviar o `krenaktron` para o `main`. Criar a tag só no GitHub, junto com a Release
   (nunca `git push --tags`). Anexar o DMG e o `.exe` do servidor, usar o modelo de notas acima, baixar como visitante e
   conferir o SHA-256.
10. **Avisar.** Post curto no Patreon, em inglês e português, com a mesma lista e o link da Release.
11. **Anotar.** Registrar a versão (commit, tag, tamanho, SHA-256) nas notas do projeto.

### Quando o rustyfiles avançar

Ao trazer um rustyfiles mais novo para o fork: dizer a versão e o commit incorporados, listar o que
veio do original separado do que foi feito aqui (no CHANGELOG e nas notas da Release) e atualizar o
"Baseado em" em todos os lugares (Ajustes › Sobre, `RFBaseVersion` no Info.plist, README, LEIA-ME,
`releases/README.md`).
