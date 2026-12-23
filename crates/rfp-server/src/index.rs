//! One NTFS volume's names, folders, sizes and dates, read from its MFT, and the search over them. The same work as the Mac
//! app's `NtfsIndex` (crates/rf-mac/src/ntfsindex.rs), without what ties that one to the app (UniFFI, `Folder`, mount points):
//! paths here are inside the volume ("/Projects/2026/logo.psd", the root is ""), and the Mac puts the share in front of them.

use std::io::{BufReader, Read, Seek};
use std::sync::Arc;
use std::sync::atomic::AtomicBool;

use rayon::prelude::*;
use rf_core::entry::attrs;

use crate::mft::{self, Table};
use crate::namequery::NameQuery;

/// The root folder is record 5; records below 16 are the volume's own files ($MFT, $Bitmap…), and $Extend (11) holds more.
const ROOT: u32 = 5;
const FIRST_USER_RECORD: u32 = 16;

/// FILETIME (100 ns since 1601) to Unix milliseconds.
fn unix_ms(ft: u64) -> i64 {
    if ft == 0 { 0 } else { (ft / 10_000) as i64 - 11_644_473_600_000 }
}

/// Hidden as Explorer and Finder see it: the hidden or system attribute, or a name starting with a dot.
fn hidden(name: &str, attributes: u32) -> bool {
    name.starts_with('.') || attributes & (attrs::HIDDEN | attrs::SYSTEM) != 0
}

/// One search result.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Hit {
    /// The folder it is in, inside the volume ("" for the root, "/Projects/2026").
    pub dir: Arc<str>,
    pub name: String,
    pub is_dir: bool,
    /// 0 for a folder.
    pub size: u64,
    /// Last written, Unix milliseconds.
    pub modified_ms: i64,
    pub hidden: bool,
}

pub struct VolumeIndex {
    table: Table,
    /// Each folder's path inside the volume (by record number), `None` for what is not a folder reached from the root.
    dir_paths: Vec<Option<Arc<str>>>,
    /// Whether a folder is hidden or inside a hidden one ($RECYCLE.BIN, System Volume Information…).
    dir_hidden: Vec<bool>,
    /// The folders marked as leading elsewhere (links.rs), the nearest to the root first.
    leading: Vec<u32>,
    pub files: u64,
    pub folders: u64,
}

impl VolumeIndex {
    /// The index of the MFT bytes in `input`, as `mft::stream_mft` sends them (after its head line).
    pub fn from_stream(input: impl Read + Send, head: mft::StreamHead) -> std::io::Result<VolumeIndex> {
        let table = mft::parse_stream(input, head, &AtomicBool::new(false))?;
        Ok(VolumeIndex::build(table))
    }

    /// The index of a `$MFT` file copied off a volume (Sleuth Kit's `icat -f ntfs <device> 0`): for tests on a computer
    /// without the disk.
    pub fn from_mft_file(path: &str) -> std::io::Result<VolumeIndex> {
        use std::io::{Error, ErrorKind};
        let mut f = std::fs::File::open(path)?;
        let total = f.metadata()?.len();
        // record 0 says its own size (0x1C) and, by its update sequence, the sector size
        let mut rec0 = [0u8; 64];
        f.read_exact(&mut rec0)?;
        let rs = u32::from_le_bytes(rec0[0x1C..0x20].try_into().unwrap_or_default());
        let usa = u16::from_le_bytes([rec0[6], rec0[7]]) as u32;
        if &rec0[0..4] != b"FILE" || usa < 2 || rs == 0 || rs % (usa - 1) != 0 {
            return Err(Error::new(ErrorKind::InvalidData, format!("{path} is not an MFT")));
        }
        let head = mft::StreamHead { bytes_per_sector: rs / (usa - 1), record_size: rs, total: total / rs as u64 * rs as u64 };
        f.seek(std::io::SeekFrom::Start(0))?;
        VolumeIndex::from_stream(BufReader::with_capacity(4 << 20, f), head)
    }

    /// The index kept by `save` (a fraction of a second to load, against up to a minute to read a disk's MFT again).
    pub fn saved(path: &std::path::Path) -> std::io::Result<VolumeIndex> {
        let f = std::fs::File::open(path)?;
        let table = Table::restore(&mut BufReader::with_capacity(8 << 20, f))?;
        Ok(VolumeIndex::build(table))
    }

    /// The record of `$Extend\$UsnJrnl`, when the volume has a change journal.
    #[cfg_attr(not(windows), allow(dead_code))]
    pub fn usn_journal(&self) -> Option<u32> {
        self.table.usn_journal()
    }

    /// Keeps the index at `path`: written beside it first and put in place whole, so a crash or a power cut never leaves
    /// half an index there.
    pub fn save(&self, path: &std::path::Path) -> std::io::Result<()> {
        use std::io::Write;
        if let Some(dir) = path.parent() {
            std::fs::create_dir_all(dir)?;
        }
        let tmp = path.with_extension("part");
        let written = (|| {
            let mut out = std::io::BufWriter::with_capacity(8 << 20, std::fs::File::create(&tmp)?);
            self.table.save(&mut out)?;
            out.flush()?;
            // down to the disk before it takes its place
            out.get_ref().sync_all()
        })();
        if let Err(e) = written.and_then(|_| std::fs::rename(&tmp, path)) {
            let _ = std::fs::remove_file(&tmp);
            return Err(e);
        }
        Ok(())
    }

    /// Krenaktron fork: this index with the records changed since it was made (the change journal), each as it is now
    /// (`None`: deleted), the folders' paths worked out again (a renamed folder renames all that is in it). Made beside this
    /// one, so searches go on meanwhile and the new index takes its place at once.
    #[cfg_attr(not(windows), allow(dead_code))] // the change journal is Windows'
    pub fn refreshed(&self, changes: Vec<(u32, Option<mft::Record>)>) -> VolumeIndex {
        let mut table = self.table.clone();
        table.refresh(changes);
        VolumeIndex::build(table)
    }

    fn build(table: Table) -> VolumeIndex {
        let n = table.entries.len();
        // a folder's name: its first link (folders have no hard links)
        let mut link_of = vec![u32::MAX; n];
        for (k, l) in table.links.iter().enumerate() {
            if let Some(slot) = link_of.get_mut(l.record as usize) {
                if *slot == u32::MAX {
                    *slot = k as u32;
                }
            }
        }
        let mut dir_paths: Vec<Option<Arc<str>>> = vec![None; n];
        let mut dir_hidden = vec![false; n];
        // 0 not worked out yet, 1 being worked out (a loop guard), 2 done
        let mut state = vec![0u8; n];
        if (ROOT as usize) < n {
            dir_paths[ROOT as usize] = Some("".into());
            state[ROOT as usize] = 2;
        }
        let mut chain = Vec::new();
        for start in 0..n as u32 {
            if state[start as usize] != 0 || !table.entries[start as usize].dir() {
                continue;
            }
            // up to the first folder already known, then down again
            chain.clear();
            let mut at = start;
            loop {
                let i = at as usize;
                if i >= n || state[i] == 2 {
                    break;
                }
                let e = &table.entries[i];
                if state[i] == 1 || at < FIRST_USER_RECORD || !e.used() || !e.dir() || link_of[i] == u32::MAX {
                    // a loop, a system folder or a folder whose parent is gone: not reachable
                    for &c in &chain {
                        state[c as usize] = 2;
                    }
                    state[i] = 2;
                    chain.clear();
                    break;
                }
                state[i] = 1;
                chain.push(at);
                at = table.links[link_of[i] as usize].parent;
            }
            for &c in chain.iter().rev() {
                let i = c as usize;
                let l = &table.links[link_of[i] as usize];
                let p = l.parent as usize;
                if let Some(parent) = dir_paths.get(p).cloned().flatten() {
                    let name = table.name(l);
                    dir_paths[i] = Some(format!("{parent}/{name}").into());
                    dir_hidden[i] = dir_hidden[p] || hidden(name, table.entries[i].attrs);
                }
                state[i] = 2;
            }
        }
        let (mut files, mut folders) = (0, 0);
        for (i, e) in table.entries.iter().enumerate() {
            if e.used() && i as u32 >= FIRST_USER_RECORD {
                if e.dir() {
                    folders += 1;
                } else {
                    files += 1;
                }
            }
        }
        const REPARSE_POINT: u32 = 0x400;
        let mut leading: Vec<u32> = (FIRST_USER_RECORD..n as u32)
            .filter(|&i| {
                let e = &table.entries[i as usize];
                e.used() && e.dir() && e.attrs & REPARSE_POINT != 0 && dir_paths[i as usize].is_some()
            })
            .collect();
        leading.sort_by_key(|&i| {
            let p = dir_paths[i as usize].clone().unwrap_or_default();
            (p.matches('/').count(), p)
        });
        VolumeIndex { table, dir_paths, dir_hidden, leading, files, folders }
    }

    /// The folders that may lead elsewhere, the nearest to the root first, each with when it last changed.
    pub fn leading(&self) -> impl Iterator<Item = (&str, u64)> {
        self.leading.iter().filter_map(|&i| Some((self.dir_paths[i as usize].as_deref()?, self.table.entries[i as usize].modified)))
    }

    /// An index with nothing but folders that lead elsewhere (the tests of links.rs).
    #[cfg(test)]
    pub fn with_leading(dirs: &[&str]) -> VolumeIndex {
        let mut ix = VolumeIndex::build(Table::default());
        ix.leading = (0..dirs.len() as u32).collect();
        ix.dir_paths = dirs.iter().map(|d| Some((*d).into())).collect();
        ix.table.entries = dirs.iter().map(|_| mft::Entry::default()).collect();
        ix
    }

    /// Every name `text` matches (the instant search's words: parts of the name, `*` and `?`, `ext:`, `kind:`), hidden and
    /// system items only when asked. In the volume's order; the Mac sorts them.
    /// Pairing: one file under the folder `inside` ("" the whole volume, "/Shared"), not hidden and with something in it,
    /// chosen by `pick`. Its folder and name, and its size. Larger files (4 KB and more) are preferred.
    /// Files changed in the last day are left for last: one being saved while it is read would not give the same piece twice.
    pub fn pick_file(&self, inside: &str, pick: u64) -> Option<(Arc<str>, String, u64)> {
        let day_ago = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(0, |d| d.as_millis() as i64) - 86_400_000;
        let t = &self.table;
        let under = |dir: &str| {
            inside.is_empty()
                || (dir.len() >= inside.len()
                    && dir.as_bytes()[..inside.len()].eq_ignore_ascii_case(inside.as_bytes())
                    && (dir.len() == inside.len() || dir.as_bytes()[inside.len()] == b'/'))
        };
        let candidates = |min: u64, settled: bool| -> Vec<usize> {
            t.links
                .par_iter()
                .enumerate()
                .filter_map(|(k, l)| {
                    let e = t.entries.get(l.record as usize)?;
                    let ok = l.record >= FIRST_USER_RECORD
                        && e.used()
                        && !e.dir()
                        && e.size >= min
                        && (!settled || unix_ms(e.modified) < day_ago)
                        && !hidden(t.name(l), e.attrs)
                        && !self.dir_hidden.get(l.parent as usize).copied().unwrap_or(true)
                        && self.dir_paths.get(l.parent as usize)?.as_deref().is_some_and(under);
                    ok.then_some(k)
                })
                .collect()
        };
        let mut found = candidates(4096, true);
        for (min, settled) in [(1, true), (4096, false), (1, false)] {
            if found.is_empty() {
                found = candidates(min, settled);
            }
        }
        let k = *found.get((pick % found.len().max(1) as u64) as usize)?;
        let l = &t.links[k];
        let e = &t.entries[l.record as usize];
        Some((self.dir_paths[l.parent as usize].clone()?, t.name(l).to_string(), e.size))
    }

    pub fn search(&self, text: &str, include_hidden: bool) -> Vec<Hit> {
        let q = NameQuery::parse(text);
        if q.is_empty() {
            return Vec::new();
        }
        let t = &self.table;
        t.links
            .par_iter()
            .filter_map(|l| {
                if l.record < FIRST_USER_RECORD {
                    return None;
                }
                let e = t.entries.get(l.record as usize)?;
                if !e.used() {
                    return None;
                }
                let name = t.name(l);
                let is_hidden = hidden(name, e.attrs) || self.dir_hidden.get(l.parent as usize).copied().unwrap_or(false);
                if (!include_hidden && is_hidden) || !q.matches(name) {
                    return None;
                }
                let dir = self.dir_paths.get(l.parent as usize)?.clone()?;
                Some(Hit {
                    dir,
                    name: name.to_string(),
                    is_dir: e.dir(),
                    size: if e.dir() { 0 } else { e.size },
                    modified_ms: unix_ms(e.modified),
                    hidden: is_hidden,
                })
            })
            .collect()
    }
}
