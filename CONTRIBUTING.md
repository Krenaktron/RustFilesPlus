# Contributing to RustFilesPlus

Thanks for wanting to make it better. RustFilesPlus is MIT: you can use it, change it, and derive
your own tools from it, directly on GitHub. This page says how to do each, so your time is well spent.

## Report a problem or ask for something

- **Bug:** [open a bug report](https://github.com/Krenaktron/RustFilesPlus/issues/new?template=bug_report.yml).
  Steps, the macOS version and a screenshot help the most.
- **Idea:** [suggest a feature](https://github.com/Krenaktron/RustFilesPlus/issues/new?template=feature_request.yml).
  Say what wastes your time today; the solution can come later.
- **Privacy:** issues are public. Hide the names of your own files and folders before pasting paths,
  lists or screenshots.

## Change the code

1. Fork the repository and create a branch from `main`.
2. Build it (Xcode Command Line Tools + Rust, no Xcode needed):
   ```bash
   bash macos/build.sh release && bash macos/install.sh
   ```
3. Try your change in the real app, and say in the pull request what you tried and what you did not.
4. Open a pull request against `main`. One change per pull request; no unrelated reformatting.

House rules, short:

- **Read-only on NTFS, always.** The reading service only reads the MFT; nothing may ever write to a
  disk it reads. A change that weakens this is not taken.
- **Everything non-destructive.** File operations must be undoable (⌘Z) or go to the Trash.
- **No emoji as icons.** Use the inherited design system: Lucide icons, `Palette`, `SettingsCardView`,
  `PlainButton`, `IconButton`.
- **Every visible text goes through `String(localized:)`** and gets its translations
  (`macos/Localization/`, the fork's keys in `macos/tools/fork-l10n/keys.json`).
- **Mark the fork's code** with a `Krenaktron fork` comment that says why, so it stays easy to tell
  apart from rustyfiles when merging it.

## Derive your own

Fork it and make it yours: a different engine, another file system, a tool for your own workflow.
Keep the copyright notices of rustyfiles and RustFilesPlus (MIT), and if you publish something, tell
us in an issue: we would like to link to it.

## Releases

Every new version follows the same checklist, [docs/RELEASING.md](docs/RELEASING.md): each change
listed with what it does and where it lives, what was not tried said plainly, and the rustyfiles
version it is based on credited by name.

## Upstream

What comes from rustyfiles itself (outside what RustFilesPlus adds) belongs upstream:
[gelenmedya/rustyfiles](https://github.com/gelenmedya/rustyfiles), with its own guide in
[CONTRIBUTING.rustyfiles.md](CONTRIBUTING.rustyfiles.md).

## Support

If RustFilesPlus gives you time back and you want more tools like it, see [SUPPORT.md](SUPPORT.md).
