//! The NTFS volumes of this Windows computer, the network shares on them, and reading a volume's MFT.
//!
//! A share is how the Mac reaches the files (`smb://pc/Data` mounted at `/Volumes/Data`): the server says which folder of
//! which volume each share is, and the Mac turns a hit inside the volume ("/Projects/logo.psd" on D:) into a path under the
//! share it has mounted. The share's name is never taken to mean a drive letter.

// the types are only made on Windows; on the Mac only the tests use them
#![cfg_attr(not(windows), allow(dead_code))]

/// A volume formatted NTFS, by its drive letter.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Volume {
    /// "D:".
    pub letter: String,
    /// The volume's name in Explorer ("Data"); may be empty.
    pub label: String,
    /// The volume serial number, which stays when the letter changes: the Mac knows a volume by it.
    pub serial: u32,
}

/// A shared folder: its name on the network and the folder it shows.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Share {
    /// "Data".
    pub name: String,
    /// "D:\" or "D:\Projects": a folder on one volume.
    pub path: String,
}

impl Share {
    /// The volume ("D:") and the folder inside it ("" for the root, "/Projects") this share shows, in the index's own form.
    pub fn place(&self) -> Option<(String, String)> {
        let p = self.path.replace('\\', "/");
        let mut c = p.chars();
        let (l, colon) = (c.next()?, c.next()?);
        if !l.is_ascii_alphabetic() || colon != ':' {
            return None;
        }
        let inside = p[2..].trim_end_matches('/').to_string();
        Some((format!("{}:", l.to_ascii_uppercase()), inside))
    }
}

#[cfg(windows)]
mod win {
    use super::{Share, Volume};
    use crate::index::VolumeIndex;
    use windows::Win32::NetworkManagement::NetManagement::{MAX_PREFERRED_LENGTH, NetApiBufferFree};
    use windows::Win32::Storage::FileSystem::{
        GetDriveTypeW, GetLogicalDrives, GetVolumeInformationW, NetShareEnum, SHARE_INFO_2, STYPE_DISKTREE,
    };
    use windows::core::PCWSTR;

    const DRIVE_REMOVABLE: u32 = 2;
    const DRIVE_FIXED: u32 = 3;

    fn wide(s: &str) -> Vec<u16> {
        s.encode_utf16().chain(std::iter::once(0)).collect()
    }

    fn text(w: &[u16]) -> String {
        let end = w.iter().position(|&c| c == 0).unwrap_or(w.len());
        String::from_utf16_lossy(&w[..end])
    }

    /// The local volumes (fixed and USB disks) formatted NTFS.
    pub fn ntfs_volumes() -> Vec<Volume> {
        // SAFETY: no arguments
        let mask = unsafe { GetLogicalDrives() };
        let mut out = Vec::new();
        for i in 0..26u32 {
            if mask & (1 << i) == 0 {
                continue;
            }
            let letter = format!("{}:", (b'A' + i as u8) as char);
            let root = wide(&format!("{letter}\\"));
            // SAFETY: `root` ends with a 0
            let kind = unsafe { GetDriveTypeW(PCWSTR(root.as_ptr())) };
            if kind != DRIVE_FIXED && kind != DRIVE_REMOVABLE {
                continue;
            }
            let mut label = [0u16; 261];
            let mut fs = [0u16; 261];
            let mut serial = 0u32;
            // SAFETY: the buffers outlive the call; their lengths are passed with them
            let ok = unsafe {
                GetVolumeInformationW(PCWSTR(root.as_ptr()), Some(&mut label), Some(&mut serial), None, None, Some(&mut fs))
            };
            if ok.is_ok() && text(&fs) == "NTFS" {
                out.push(Volume { letter, label: text(&label), serial });
            }
        }
        out
    }

    /// This computer's disk shares (level 2 needs administrator rights: the service runs as LocalSystem). Hidden
    /// administrative shares (C$, ADMIN$) are left out.
    pub fn shares() -> Vec<Share> {
        let mut buf: *mut u8 = std::ptr::null_mut();
        let (mut read, mut total) = (0u32, 0u32);
        // SAFETY: the out pointers outlive the call; `buf` is freed below
        let status =
            unsafe { NetShareEnum(PCWSTR::null(), 2, &mut buf, MAX_PREFERRED_LENGTH, &mut read, &mut total, None) };
        let mut out = Vec::new();
        if status == 0 && !buf.is_null() {
            // SAFETY: on success `buf` holds `read` SHARE_INFO_2 records
            let infos = unsafe { std::slice::from_raw_parts(buf as *const SHARE_INFO_2, read as usize) };
            for s in infos {
                // the low bits are the kind; the high ones mark special (administrative) and temporary shares
                if s.shi2_type.0 != STYPE_DISKTREE.0 {
                    continue;
                }
                // SAFETY: both are 0-terminated strings inside `buf`
                let (name, path) = unsafe { (s.shi2_netname.to_string(), s.shi2_path.to_string()) };
                if let (Ok(name), Ok(path)) = (name, path) {
                    out.push(Share { name, path });
                }
            }
        }
        if !buf.is_null() {
            // SAFETY: allocated by NetShareEnum
            unsafe {
                let _ = NetApiBufferFree(Some(buf as *const _));
            }
        }
        out
    }

    /// Reads the MFT of the volume `letter` ("D:") and indexes it. Needs administrator rights; nothing is written to the disk.
    pub fn read_volume(letter: &str) -> std::io::Result<VolumeIndex> {
        use std::io::BufReader;
        use std::os::windows::fs::OpenOptionsExt;
        // read only; others may go on reading, writing and deleting on the volume (FILE_SHARE_READ | WRITE | DELETE)
        let dev = std::fs::OpenOptions::new().read(true).share_mode(7).open(format!(r"\\.\{letter}"))?;
        let (reader, mut writer) = std::io::pipe()?;
        std::thread::scope(|sc| {
            let sender = sc.spawn(move || {
                let mut out = std::io::BufWriter::with_capacity(4 << 20, &mut writer);
                crate::mft::stream_mft(&dev, &mut out, &std::sync::atomic::AtomicBool::new(false))
            });
            let mut input = BufReader::with_capacity(4 << 20, reader);
            let result = crate::mft::read_head(&mut input).and_then(|head| VolumeIndex::from_stream(input, head));
            let sent = sender.join().unwrap_or_else(|e| std::panic::resume_unwind(e));
            sent?;
            result
        })
    }
}

#[cfg(windows)]
pub use win::{ntfs_volumes, read_volume, shares};

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_share_is_a_folder_on_a_volume() {
        let s = |p: &str| Share { name: "x".into(), path: p.into() };
        assert_eq!(s(r"D:\").place(), Some(("D:".into(), "".into())));
        assert_eq!(s(r"d:\Projetos\2026\").place(), Some(("D:".into(), "/Projetos/2026".into())));
        assert_eq!(s(r"E:\NVME TRAB").place(), Some(("E:".into(), "/NVME TRAB".into())));
        assert_eq!(s(r"\\?\Volume{x}\").place(), None);
        assert_eq!(s("").place(), None);
    }
}
