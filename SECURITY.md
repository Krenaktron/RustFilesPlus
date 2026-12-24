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

**Catching up from the change journal** (since 1.2.0): the service also takes `JOURNAL /dev/rdiskNsM` (where the disk's change journal
stands) and `CHANGES /dev/rdiskNsM …` (the MFT records of the files changed since a position). Still only MFT records, read only,
never a file's contents.

**Pasting in the Finder** (not in a release yet, off by default): with *Pasting in the Finder moves what was cut here* on, and the Accessibility
permission given, ⌘V is a hot key of the app while files cut in it wait to be pasted and the Finder is in front; it chooses *Move Item Here* in
the Finder's menu. The permission is needed for the Finder only. The app never sees what is typed.

**Android phones** (not in a release yet): spoken to over USB from the app itself, without privileges, only when you click the phone. To
take it, the app ends macOS' camera service (`ptpcamerad`, a process of your own account that macOS starts again by itself). Files are
copied out to a temporary folder first; one cut short is never left under the file's name. Nothing is changed in the phone but what
you ask for, and deleting there is asked first.

## RustFilesPlus Server (Windows)

Optional, on a Windows PC whose disks you want to search from the Mac. It runs as a Windows service (Local System, which reading a
raw disk needs).

- **Reads only.** It opens the NTFS volumes for reading: their MFT, change journal, folder listings and Finder tags. It writes only in
  its own folders (`C:\Program Files\RustFilesPlus Server`, `C:\ProgramData\RustFilesPlus Server`).
- **What leaves the PC:** names, sizes, dates and attributes, item counts and Finder tags, and, for pairing, one SHA-256. Files open through
  Windows sharing, with your Windows password, **with one exception** (not in a release yet): a file whose path is kept on the disk with an
  accent apart from its letter, which macOS cannot open through a share. The server sends it to a paired Mac, for its thumbnail and
  preview, only from what the shares show, and refuses every file the Mac can open itself. It reads it as the service, so **Windows' own
  permissions on that one file are not asked**: a paired Mac can see it even if its Windows account could not. Searches and folder listings answer only with
  what the PC's shares show; of a disk that is not shared, only its letter, name and number of files. What a share shows includes the
  folders in it that lead elsewhere on the PC (junctions), as Windows itself shows them through the share.
- **Local network only.** It listens on TCP 47800 and refuses addresses that are not local; its installer adds one Firewall rule (this
  program, private networks, local subnet). It never connects to the internet.
- **Encrypted, with a pinned certificate.** TLS with a certificate made on that PC; the Mac remembers its fingerprint at pairing and refuses
  any other.
- **Pairing without a code.** The Mac proves it can already open the share: the server asks for the SHA-256 of a random piece of a file in
  it, with a random number and the certificate the Mac sees. Nothing is written and the piece does not travel. **So whoever can
  open one share of that PC can pair**, and then see the names of the files in all of its shares: share disks only with people you
  trust.
- **A key per computer**, kept in the Mac's Keychain and revocable one by one in the server's window (On the Mac › Computers with
  access). On the PC the keys, the certificate and the index (names, sizes, dates) are in the data folder: treat it as private.
- **Uninstalling** removes the service, the Firewall rule and the program; the window asks whether to erase its data too.

## Trusting a download

- The DMGs are signed with a **local certificate, not notarized by Apple**. macOS asks you to confirm
  the first launch.
- Each release lists its **SHA-256**, also in [releases/](releases/): `shasum -a 256 <file>.dmg`
  must print the same. A VirusTotal report is linked when available; it is a third-party scan, not
  a guarantee.
- The safest copy is the one you build yourself from this source (see the
  [README](README.md#quick-start)).

## Scope

In scope: the reading service, RustFilesPlus Server, its socket and installer, the index files, and the features
RustFilesPlus adds. Out of scope: macOS' own NTFS driver, other NTFS drivers, and problems that need
an account that is already an administrator or root.

Provided as is, without warranty: see [DISCLAIMER.md](DISCLAIMER.md).
