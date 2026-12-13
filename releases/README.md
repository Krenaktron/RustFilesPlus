# Releases

Each version of RustFilesPlus keeps its own folder here, with:

- `RustFilesPlus-<version>.dmg`: the app, ready to drag to Applications (Apple silicon, macOS 26+);
- `SHA256.txt`: the checksum of the DMG (`shasum -a 256 RustFilesPlus-<version>.dmg` must print the same);
- `VIRUSTOTAL.md`: the link to the VirusTotal report of that DMG, when it has been scanned.

The DMGs are **not notarized by Apple**: the first time, right-click the app in Applications and
choose Open. A VirusTotal report is an independent third-party scan offered for your peace of mind,
not a guarantee; see [DISCLAIMER.md](../DISCLAIMER.md). If you prefer, build the app yourself from the
source (see the [README](../README.md#build-it-yourself)).

| Version | Date | Based on | DMG | VirusTotal |
| --- | --- | --- | --- | --- |
| 1.0.0 | 2026-12-13 | rustyfiles 1.2.1 (`0b490c3`) | [RustFilesPlus-1.0.0.dmg](1.0.0/) | pending |
