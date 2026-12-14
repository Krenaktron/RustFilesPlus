# Security policy

RustFilesPlus reads raw disks through a service that runs as root, so its security model is kept
small on purpose, and written down here so you can check it against the code.

## Supported versions

Only the **latest release** gets fixes: <https://github.com/Krenaktron/RustFilesPlus/releases/latest>.

RustFilesPlus **does not update itself**. rustyfiles' automatic updates are turned off in the code
(they would replace RustFilesPlus with rustyfiles). **RustFilesPlus › Check for Updates…** and
**Help › RustFilesPlus Releases** only open the Releases page; nothing is downloaded in the
background.

## Reporting a vulnerability

Please report it **privately**: on GitHub, open the **Security** tab of this repository and choose
**Report a vulnerability**. Describe what an attacker could do, the steps, and the version. Do not
open a public issue for a vulnerability, and do not include names of your own files.

What comes from rustyfiles itself (outside what RustFilesPlus adds) belongs to rustyfiles:
<https://github.com/gelenmedya/rustyfiles/security>.

## The security model, in short

```
  NTFS disk ──read-only──► rf-mft-helper (root) ──MFT bytes, socket 0600──► RustFilesPlus (you)
```

**The reading service** (`rf-mft-helper`, a LaunchDaemon installed once with your password):

- takes requests of one line: `MFT /dev/rdiskNsM` (send the MFT, for the instant search) or
  `TOUCH /dev/rdiskNsM` (read one 4 KB block of the MFT and throw it away, to keep the disk awake;
  it answers only `OK` or the error, and sends no byte of the disk);
- accepts **only disk partitions** (`/dev/rdisk` + digits + `s` + digits): not a whole disk, not a
  file, not a path with anything after it (tested in `rf-mft-helper.rs`);
- opens the device **for reading only**, checks the **NTFS signature** in the boot sector, and sends
  the bytes of the MFT; nothing else;
- **writes nothing**, **runs nothing**, has **no network code**;
- listens on `/var/run/com.krenaktron.rustyfiles.mft.sock`, owned by your account, mode **0600**:
  other accounts on the Mac cannot open it;
- needs **Full Disk Access** to read a raw disk: macOS refuses it even to root otherwise.

**The app** runs as your account, without privileges. It parses the MFT, rebuilds the paths and
keeps the index in `~/Library/Caches/com.krenaktron.rustfilesplus/ntfs-index/`. That index holds the
**names, sizes and dates** of the files on your disks (not their contents): treat it as private, and
do not attach it to an issue.

**Removing it:** Extras › Uninstall RustFilesPlus…, or Extras › Remove NTFS Reading Service…, takes
the service, its LaunchDaemon and its socket away. The scripts in `macos/ntfs-service/` show exactly
what is installed and removed.

## Trusting a download

- The DMGs are signed with a **local certificate, not notarized by Apple**. macOS asks you to confirm
  the first launch.
- Each release lists its **SHA-256**, also in [releases/](releases/): `shasum -a 256 <file>.dmg`
  must print the same. A VirusTotal report is linked when available; it is a third-party scan, not
  a guarantee.
- The safest copy is the one you build yourself from this source (see the
  [README](README.md#quick-start)).

## Scope

In scope: the reading service, its socket and installer, the index files, and the features
RustFilesPlus adds. Out of scope: macOS' own NTFS driver, other NTFS drivers, and problems that need
an account that is already an administrator or root.

Provided as is, without warranty: see [DISCLAIMER.md](DISCLAIMER.md).
