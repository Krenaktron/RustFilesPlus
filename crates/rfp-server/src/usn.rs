//! A volume's change journal (USN journal), followed by the server (Krenaktron fork): Windows writes in it every file created,
//! renamed, moved, deleted or written, on every NTFS volume. The server reads what was added since last time (every few
//! seconds, and at start from where its kept index stopped) and asks the file system for those records as they are now
//! (`FSCTL_GET_NTFS_FILE_RECORD`, through Windows' cache, so never older than the journal), and the index follows without
//! reading the whole MFT again. Read only: the journal and the records are read, nothing is written.
//!
//! Based on rustyfiles' `rf-win/src/usn.rs` (Özer Güzel), which reads the journal without administrator rights (only which
//! folders changed); the service runs as Local System and reads the full records (`FSCTL_READ_USN_JOURNAL`), with each file's
//! reference.
#![cfg(windows)]

use std::os::windows::io::AsRawHandle;

use windows::Win32::Foundation::HANDLE;
use windows::Win32::System::IO::DeviceIoControl;
use windows::Win32::System::Ioctl::{
    FSCTL_GET_NTFS_FILE_RECORD, FSCTL_QUERY_USN_JOURNAL, FSCTL_READ_USN_JOURNAL, NTFS_FILE_RECORD_INPUT_BUFFER, READ_USN_JOURNAL_DATA_V1,
    USN_JOURNAL_DATA_V0,
};

/// Where a volume's journal stands.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Journal {
    /// Changes when the journal is deleted and created again: older positions mean nothing.
    pub id: u64,
    /// The oldest record still kept (older ones were dropped as the journal wrapped).
    pub first: i64,
    /// Where the next record will go.
    pub next: i64,
}

/// The journal cannot say what changed since a position: the whole MFT must be read again.
#[derive(Debug)]
pub struct Lost;

/// The volume (`D:`), opened read only for the journal and its records.
pub struct Volume {
    file: std::fs::File,
}

impl Volume {
    pub fn open(letter: &str) -> std::io::Result<Volume> {
        use std::os::windows::fs::OpenOptionsExt;
        let file = std::fs::OpenOptions::new().read(true).share_mode(7).open(format!(r"\\.\{letter}"))?;
        Ok(Volume { file })
    }

    fn handle(&self) -> HANDLE {
        HANDLE(self.file.as_raw_handle())
    }

    /// The volume's boot sector: the record size and sector size the records are read with.
    pub fn boot(&self) -> std::io::Result<crate::mft::Boot> {
        let mut b = vec![0u8; 4096];
        crate::mft::read_exact_at(&self.file, &mut b, 0)?;
        crate::mft::Boot::parse(&b).ok_or_else(|| std::io::Error::new(std::io::ErrorKind::InvalidData, "not an NTFS volume"))
    }

    pub fn journal(&self) -> std::io::Result<Journal> {
        let mut jd = USN_JOURNAL_DATA_V0::default();
        let mut got = 0u32;
        unsafe {
            DeviceIoControl(
                self.handle(),
                FSCTL_QUERY_USN_JOURNAL,
                None,
                0,
                Some(&mut jd as *mut _ as *mut _),
                std::mem::size_of_val(&jd) as u32,
                Some(&mut got),
                None,
            )
        }
        .map_err(std::io::Error::other)?;
        Ok(Journal { id: jd.UsnJournalID, first: jd.FirstUsn, next: jd.NextUsn })
    }

    /// The record numbers of every file that changed from `from` on, and where to read next time.
    pub fn changed(&self, id: u64, from: i64) -> Result<(Vec<u32>, i64), Lost> {
        let j = self.journal().map_err(|_| Lost)?;
        if j.id != id || from < j.first || from > j.next {
            return Err(Lost);
        }
        let mut req = READ_USN_JOURNAL_DATA_V1 {
            StartUsn: from,
            ReasonMask: u32::MAX,
            ReturnOnlyOnClose: 0,
            Timeout: 0,
            BytesToWaitFor: 0,
            UsnJournalID: id,
            MinMajorVersion: 2,
            MaxMajorVersion: 2,
        };
        let mut buf = vec![0u8; 1 << 16];
        let mut records = std::collections::HashSet::new();
        let mut at = from;
        while at < j.next {
            let mut got = 0u32;
            let read = unsafe {
                DeviceIoControl(
                    self.handle(),
                    FSCTL_READ_USN_JOURNAL,
                    Some(&req as *const _ as *const _),
                    std::mem::size_of_val(&req) as u32,
                    Some(buf.as_mut_ptr() as *mut _),
                    buf.len() as u32,
                    Some(&mut got),
                    None,
                )
            };
            if read.is_err() || got < 8 {
                return Err(Lost);
            }
            let next = i64::from_le_bytes(buf[0..8].try_into().unwrap_or_default());
            // USN_RECORD_V2: length (u32) at 0, major version (u16) at 4, file reference (u64) at 8
            let mut p = 8usize;
            while p + 16 <= got as usize {
                let len = u32::from_le_bytes(buf[p..p + 4].try_into().unwrap_or_default()) as usize;
                if len < 16 || p + len > got as usize {
                    break;
                }
                let version = u16::from_le_bytes([buf[p + 4], buf[p + 5]]);
                if version == 2 {
                    let frn = u64::from_le_bytes(buf[p + 8..p + 16].try_into().unwrap_or_default());
                    if let Ok(n) = u32::try_from(frn & 0xFFFF_FFFF_FFFF) {
                        records.insert(n);
                    }
                }
                p += len;
            }
            if next <= at {
                break;
            }
            at = next;
            req.StartUsn = next;
        }
        let mut v: Vec<u32> = records.into_iter().collect();
        v.sort_unstable();
        Ok((v, at))
    }

    /// Record `number` as the file system has it now, fixed up; `None` when it is not in use (the file was deleted).
    pub fn record(&self, number: u32, record_size: usize, bytes_per_sector: usize) -> std::io::Result<Option<Vec<u8>>> {
        let input = NTFS_FILE_RECORD_INPUT_BUFFER { FileReferenceNumber: number as i64 };
        // NTFS_FILE_RECORD_OUTPUT_BUFFER: the reference (i64), the length (u32), then the record
        let mut out = vec![0u8; 16 + record_size.max(1024)];
        let mut got = 0u32;
        unsafe {
            DeviceIoControl(
                self.handle(),
                FSCTL_GET_NTFS_FILE_RECORD,
                Some(&input as *const _ as *const _),
                std::mem::size_of_val(&input) as u32,
                Some(out.as_mut_ptr() as *mut _),
                out.len() as u32,
                Some(&mut got),
                None,
            )
        }
        .map_err(std::io::Error::other)?;
        // asked for a record not in use, Windows gives the nearest one below that is: not this file
        let given = u64::from_le_bytes(out[0..8].try_into().unwrap_or_default()) & 0xFFFF_FFFF_FFFF;
        if given != number as u64 {
            return Ok(None);
        }
        let len = (u32::from_le_bytes(out[8..12].try_into().unwrap_or_default()) as usize).min(out.len() - 12);
        let mut rec = out[12..12 + len].to_vec();
        // the cache's copy may already be fixed up: fixed up again only when its sector ends still carry the check value
        let mut raw = rec.clone();
        if crate::mft::fixup(&mut raw, bytes_per_sector) {
            rec = raw;
        }
        Ok(Some(rec))
    }
}
