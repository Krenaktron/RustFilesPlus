//! Krenaktron fork: the instant search of NTFS disks (the second search button). Each disk's MFT is read once when it is
//! connected (see [`crate::mft`]); a search then only looks through names in memory, every disk at once, as Everything does.
//!
//! WHY an index and not the folder walk: Apple's NTFS mounts disks read-only, so nothing on them changes while they are connected,
//! and one read of the MFT (16 s for a 6 TB disk of two million entries) answers every search after it in milliseconds; walking
//! the same disk's folders ran for more than 7 minutes without finishing.

use std::io::{BufReader, Read, Seek, Write};
use std::path::PathBuf;
use std::sync::atomic::AtomicBool;
use std::sync::Arc;

use rayon::prelude::*;
use rf_core::entry::{Entry, EntryKind, attrs};

use crate::mft::{self, Table};
use crate::namequery::NameQuery;
use crate::{Folder, SortColumn};

/// Where the reading service listens (`bin/rf-mft-helper.rs`); only the account that installed it may connect.
pub const SOCKET: &str = "/var/run/com.krenaktron.rustyfiles.mft.sock";

// Krenaktron fork: no cap on the hits. Every match is shown (only system and hidden files, and
// what Settings › Instant search excludes, are left out), as the owner asked on 2026-12-13.

/// The root folder is record 5; records below 16 are the volume's own files ($MFT, $Bitmap…), and $Extend (11) holds more.
const ROOT: u32 = 5;
const FIRST_USER_RECORD: u32 = 16;

/// FILETIME (100 ns since 1601) to Unix milliseconds.
fn unix_ms(ft: u64) -> i64 {
    if ft == 0 { 0 } else { (ft / 10_000) as i64 - 11_644_473_600_000 }
}

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum NtfsError {
    /// The reading service is not installed (or not running): Settings installs it.
    #[error("the NTFS reading service is not installed")]
    NoService,
    #[error("{message}")]
    Failed { message: String },
}

impl From<std::io::Error> for NtfsError {
    fn from(e: std::io::Error) -> Self {
        NtfsError::Failed { message: e.to_string() }
    }
}

/// One NTFS disk's names, folders, sizes and dates, read from its MFT.
#[derive(uniffi::Object)]
pub struct NtfsIndex {
    mount: PathBuf,
    table: Table,
    /// Each folder's full path (by record number), `None` for what is not a folder reached from the root.
    dir_paths: Vec<Option<Arc<str>>>,
    /// Whether a folder is hidden or inside a hidden one ($RECYCLE.BIN, System Volume Information…).
    dir_hidden: Vec<bool>,
    files: u64,
    folders: u64,
    /// The folders left out by the last exclusion list asked for (worked out once, not at every letter typed).
    excluded: std::sync::Mutex<Option<(Vec<String>, Arc<Vec<bool>>)>>,
}

/// Krenaktron fork: what the instant search leaves out (Settings › Instant search › Excluded). An entry starting with "/" or "~"
/// is a folder or file and all that is in it; any other is a name, with * and ?, matched against every file and folder name
/// ("node_modules", "*.tmp", "$RECYCLE.BIN"), case ignored.
pub(crate) struct Exclusions {
    paths: Vec<String>,
    names: Vec<Vec<char>>,
}

impl Exclusions {
    pub(crate) fn parse(list: &[String]) -> Exclusions {
        let home = std::env::var("HOME").unwrap_or_default();
        let mut x = Exclusions { paths: Vec::new(), names: Vec::new() };
        for raw in list {
            let t = raw.trim();
            if t.is_empty() {
                continue;
            }
            if let Some(rest) = t.strip_prefix('~') {
                x.paths.push(format!("{home}{rest}").trim_end_matches('/').to_string());
            } else if t.starts_with('/') {
                x.paths.push(t.trim_end_matches('/').to_string());
            } else {
                x.names.push(t.to_lowercase().chars().collect());
            }
        }
        for p in &mut x.paths {
            *p = as_macos(p).into_owned();
        }
        for n in &mut x.names {
            *n = as_macos(&n.iter().collect::<String>()).chars().collect();
        }
        x
    }

    pub(crate) fn is_empty(&self) -> bool {
        self.paths.is_empty() && self.names.is_empty()
    }

    pub(crate) fn path_out(&self, path: &str) -> bool {
        let path = as_macos(path);
        self.paths.iter().any(|p| path == p.as_str() || (path.starts_with(p.as_str()) && path.as_bytes().get(p.len()) == Some(&b'/')))
    }

    pub(crate) fn name_out(&self, name: &str) -> bool {
        if self.names.is_empty() {
            return false;
        }
        let n: Vec<char> = as_macos(&name.to_lowercase()).chars().collect();
        self.names.iter().any(|g| glob(g, &n))
    }
}

/// The text with every accent apart from its letter, as macOS gives paths: a disk written by Windows has them together.
fn as_macos(text: &str) -> std::borrow::Cow<'_, str> {
    if text.is_ascii() { text.into() } else { text.chars().flat_map(crate::netfolders::apart).collect::<String>().into() }
}

/// `*` any run of characters, `?` one; both sides already lowercased.
fn glob(p: &[char], s: &[char]) -> bool {
    let (mut i, mut j) = (0, 0);
    let mut star: Option<(usize, usize)> = None;
    while j < s.len() {
        if i < p.len() && (p[i] == '?' || p[i] == s[j]) {
            i += 1;
            j += 1;
        } else if i < p.len() && p[i] == '*' {
            star = Some((i, j));
            i += 1;
        } else if let Some((si, sj)) = star {
            i = si + 1;
            j = sj + 1;
            star = Some((si, sj + 1));
        } else {
            return false;
        }
    }
    while i < p.len() && p[i] == '*' {
        i += 1;
    }
    i == p.len()
}

fn hidden(name: &str, attributes: u32) -> bool {
    name.starts_with('.') || attributes & (attrs::HIDDEN | attrs::SYSTEM) != 0
}

impl NtfsIndex {
    fn build(mount: PathBuf, table: Table) -> NtfsIndex {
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
        let root: Arc<str> = mount.display().to_string().into();
        if (ROOT as usize) < n {
            dir_paths[ROOT as usize] = Some(root);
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
        let mut files = 0;
        let mut folders = 0;
        for (i, e) in table.entries.iter().enumerate() {
            if e.used() && i as u32 >= FIRST_USER_RECORD {
                if e.dir() {
                    folders += 1;
                } else {
                    files += 1;
                }
            }
        }
        NtfsIndex { mount, table, dir_paths, dir_hidden, files, folders, excluded: Default::default() }
    }

    /// Which folders `x` leaves out, by record number: the folder itself or any folder above it (within the disk) excluded.
    fn excluded_dirs(&self, list: &[String], x: &Exclusions) -> Arc<Vec<bool>> {
        let mut kept = self.excluded.lock().unwrap_or_else(|e| e.into_inner());
        if let Some((l, v)) = kept.as_ref() {
            if l.as_slice() == list {
                return v.clone();
            }
        }
        let root = self.mount.display().to_string();
        let v: Vec<bool> = self
            .dir_paths
            .par_iter()
            .map(|p| {
                let Some(p) = p else { return false };
                x.path_out(p) || p.get(root.len()..).is_some_and(|inside| inside.split('/').any(|c| !c.is_empty() && x.name_out(c)))
            })
            .collect();
        let v = Arc::new(v);
        *kept = Some((list.to_vec(), v.clone()));
        v
    }

    /// Krenaktron fork: its hits for the magnifier looking everywhere (search.rs).
    pub(crate) fn paths(&self, q: &NameQuery, include_hidden: bool) -> Vec<String> {
        self.hits(q, None, include_hidden).into_iter().map(|(d, e)| d.join(&*e.name).display().to_string()).collect()
    }

    /// The hits for `q` (each with the folder it is in), under `under` when given.
    fn hits(&self, q: &NameQuery, under: Option<&str>, include_hidden: bool) -> Vec<(PathBuf, Entry)> {
        self.hits_excluding(q, under, include_hidden, &[])
    }

    /// The same without what `excluded` leaves out (see [`Exclusions`]).
    fn hits_excluding(&self, q: &NameQuery, under: Option<&str>, include_hidden: bool, excluded: &[String]) -> Vec<(PathBuf, Entry)> {
        let x = Exclusions::parse(excluded);
        let out = if x.is_empty() { Arc::new(Vec::new()) } else { self.excluded_dirs(excluded, &x) };
        let t = &self.table;
        let under = under.map(as_macos);
        let mut found: Vec<(PathBuf, Entry)> = t
            .links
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
                if !include_hidden && hidden(name, e.attrs) {
                    return None;
                }
                if !q.matches(name) {
                    return None;
                }
                let dir = self.dir_paths.get(l.parent as usize)?.as_ref()?;
                if !include_hidden && self.dir_hidden[l.parent as usize] {
                    return None;
                }
                if !x.is_empty()
                    && (out.get(l.parent as usize).copied().unwrap_or(false)
                        || x.name_out(name)
                        || (!x.paths.is_empty() && x.path_out(&format!("{dir}/{name}"))))
                {
                    return None;
                }
                if let Some(u) = under.as_deref() {
                    let dir = as_macos(dir);
                    let inside = dir.as_ref() == u || (dir.starts_with(u) && dir.as_bytes().get(u.len()) == Some(&b'/'));
                    if !inside {
                        return None;
                    }
                }
                let kind = if e.dir() { EntryKind::Dir } else { EntryKind::File };
                let mut a = e.attrs & (attrs::READONLY | attrs::HIDDEN | attrs::SYSTEM);
                if name.starts_with('.') {
                    a |= attrs::HIDDEN;
                }
                if e.dir() {
                    a |= attrs::DIRECTORY;
                }
                let size = if e.dir() { 0 } else { e.size };
                Some((PathBuf::from(dir.as_ref()), Entry::new(name, kind, size, unix_ms(e.modified), 0, a)))
            })
            .collect();
        found
    }
}

/// Krenaktron fork: keeps the NTFS disk on `device` ("/dev/rdisk4s2") awake: the reading service reads one block of its MFT
/// (Settings › Disks). Waits while a sleeping disk spins up: call it off the main thread.
#[uniffi::export]
pub fn ntfs_touch(device: String) -> Result<(), NtfsError> {
    use std::io::BufRead;
    let mut s = std::os::unix::net::UnixStream::connect(SOCKET).map_err(|_| NtfsError::NoService)?;
    s.set_read_timeout(Some(std::time::Duration::from_secs(60)))?;
    writeln!(s, "TOUCH {device}")?;
    let mut line = String::new();
    BufReader::new(s).read_line(&mut line)?;
    match line.trim_end() {
        "OK" => Ok(()),
        other => Err(NtfsError::Failed { message: other.strip_prefix("ERR ").unwrap_or(other).to_string() }),
    }
}

/// Krenaktron fork: asks the reading service where `device`'s change journal stands (`None`: none it can follow).
fn ask_journal(device: &str, usn: u32) -> Result<Option<(u64, u64)>, NtfsError> {
    use std::io::BufRead;
    let mut s = std::os::unix::net::UnixStream::connect(SOCKET).map_err(|_| NtfsError::NoService)?;
    s.set_read_timeout(Some(std::time::Duration::from_secs(60)))?;
    writeln!(s, "JOURNAL {device} {usn}")?;
    let mut line = String::new();
    BufReader::new(s).read_line(&mut line)?;
    let mut w = line.split_whitespace();
    Ok(match (w.next(), w.next().and_then(|v| v.parse().ok()), w.next().and_then(|v| v.parse().ok())) {
        (Some("OK"), Some(id), Some(next)) => Some((id, next)),
        _ => None,
    })
}

/// Krenaktron fork: the records that changed on `device` since `(id, next)`, as the reading service reads them on the disk
/// (`None` in a record: deleted), and where the journal is now. `None`: the journal cannot say, read the whole MFT.
#[allow(clippy::type_complexity)]
fn ask_changes(device: &str, usn: u32, id: u64, next: u64) -> Result<Option<((u64, u64), Vec<(u32, Option<Vec<u8>>)>)>, NtfsError> {
    use std::io::BufRead;
    let mut s = std::os::unix::net::UnixStream::connect(SOCKET).map_err(|_| NtfsError::NoService)?;
    s.set_read_timeout(Some(std::time::Duration::from_secs(120)))?;
    writeln!(s, "CHANGES {device} {usn} {id} {next}")?;
    let mut input = BufReader::with_capacity(1 << 20, s);
    let mut line = String::new();
    input.read_line(&mut line)?;
    let mut w = line.split_whitespace();
    let (Some("OK"), Some(id), Some(next), Some(count)) =
        (w.next(), w.next().and_then(|v| v.parse::<u64>().ok()), w.next().and_then(|v| v.parse::<u64>().ok()), w.next().and_then(|v| v.parse::<usize>().ok()))
    else {
        return Ok(None);
    };
    let mut records = Vec::with_capacity(count.min(1 << 20));
    let mut four = [0u8; 4];
    for _ in 0..count {
        input.read_exact(&mut four)?;
        let n = u32::from_le_bytes(four);
        input.read_exact(&mut four)?;
        let len = u32::from_le_bytes(four) as usize;
        if len > 1 << 16 {
            return Ok(None);
        }
        let mut rec = vec![0u8; len];
        input.read_exact(&mut rec)?;
        records.push((n, (len > 0).then_some(rec)));
    }
    Ok(Some(((id, next), records)))
}

#[uniffi::export]
impl NtfsIndex {
    /// Reads the MFT of the NTFS disk mounted at `mount` (its raw device `device`, "/dev/rdisk4s2") through the reading service.
    /// Takes seconds: call it off the main thread.
    #[uniffi::constructor]
    pub fn load(mount: String, device: String) -> Result<Arc<Self>, NtfsError> {
        let mut s = std::os::unix::net::UnixStream::connect(SOCKET).map_err(|_| NtfsError::NoService)?;
        writeln!(s, "MFT {device}")?;
        let mut input = BufReader::with_capacity(4 << 20, s);
        let head = mft::read_head(&mut input)?;
        let table = mft::parse_stream(input, head, &AtomicBool::new(false))?;
        Ok(Arc::new(NtfsIndex::build(PathBuf::from(mount), table)))
    }

    /// An index from a `$MFT` file copied off a disk (Sleuth Kit's `icat -f ntfs <device> 0`), its names shown under `mount`.
    #[uniffi::constructor]
    pub fn from_mft_file(mount: String, path: String) -> Result<Arc<Self>, NtfsError> {
        let mut f = std::fs::File::open(&path)?;
        let total = f.metadata()?.len();
        // record 0 says its own size (0x1C) and, by its update sequence, the sector size
        let mut rec0 = [0u8; 64];
        f.read_exact(&mut rec0)?;
        let rs = u32::from_le_bytes(rec0[0x1C..0x20].try_into().unwrap_or_default());
        let usa = u16::from_le_bytes([rec0[6], rec0[7]]) as u32;
        if &rec0[0..4] != b"FILE" || usa < 2 || rs == 0 || rs % (usa - 1) != 0 {
            return Err(NtfsError::Failed { message: format!("{path} is not an MFT") });
        }
        let head = mft::StreamHead { bytes_per_sector: rs / (usa - 1), record_size: rs, total: total / rs as u64 * rs as u64 };
        // the same file, read again from its start (not opened a second time)
        f.seek(std::io::SeekFrom::Start(0))?;
        let table = mft::parse_stream(BufReader::with_capacity(4 << 20, f), head, &AtomicBool::new(false))?;
        Ok(Arc::new(NtfsIndex::build(PathBuf::from(mount), table)))
    }

    /// Krenaktron fork: a disk connected again, brought up to date. With its index kept at `kept` and where the change journal
    /// stood then (`<kept>.usn`), only the records Windows changed meanwhile are read (seconds, or less); otherwise, or when the
    /// journal cannot say (another journal, records dropped since), the whole MFT is read as `load` does. Either way the new
    /// index and the journal's position are kept for the next time. Takes seconds: call it off the main thread.
    #[uniffi::constructor]
    pub fn update(mount: String, device: String, kept: String) -> Result<Arc<Self>, NtfsError> {
        let mark = format!("{kept}.usn");
        let position = std::fs::read_to_string(&mark).ok().and_then(|t| {
            let mut p = t.split_whitespace();
            Some((p.next()?.parse::<u64>().ok()?, p.next()?.parse::<u64>().ok()?))
        });
        if let (Some((id, next)), Ok(f)) = (position, std::fs::File::open(&kept)) {
            if let Ok(mut table) = Table::restore(&mut BufReader::with_capacity(8 << 20, f)) {
                if let Some(usn) = table.usn_journal() {
                    if let Ok(Some((now, records))) = ask_changes(&device, usn, id, next) {
                        let changes = records.into_iter().map(|(n, rec)| (n, rec.and_then(|r| mft::parse_record(&r, n as u64)))).collect();
                        table.refresh(changes);
                        let ix = Arc::new(NtfsIndex::build(PathBuf::from(mount), table));
                        if ix.save(kept).is_ok() {
                            let _ = std::fs::write(&mark, format!("{} {}", now.0, now.1));
                        }
                        return Ok(ix);
                    }
                }
            }
        }
        let ix = Self::load(mount, device.clone())?;
        let _ = std::fs::remove_file(&mark);
        if ix.save(kept).is_ok() {
            // the disk is mounted read-only on this Mac: the journal stands where it stood while it was read
            if let Some(Ok(Some((id, next)))) = ix.table.usn_journal().map(|usn| ask_journal(&device, usn)) {
                let _ = std::fs::write(&mark, format!("{id} {next}"));
            }
        }
        Ok(ix)
    }

    /// Krenaktron fork: the index kept on the Mac (`save`), for a disk connected again: searchable at once while its MFT is read
    /// again. Under a mount path given now (the disk may come back under another name).
    #[uniffi::constructor]
    pub fn saved(mount: String, path: String) -> Result<Arc<Self>, NtfsError> {
        let f = std::fs::File::open(&path)?;
        let table = Table::restore(&mut BufReader::with_capacity(8 << 20, f))?;
        Ok(Arc::new(NtfsIndex::build(PathBuf::from(mount), table)))
    }

    /// Keeps the index at `path`: written beside it first and put in place whole, so a crash never leaves half an index there.
    pub fn save(&self, path: String) -> Result<(), NtfsError> {
        let tmp = format!("{path}.part");
        let f = std::fs::File::create(&tmp)?;
        let mut out = std::io::BufWriter::with_capacity(8 << 20, f);
        let written = self.table.save(&mut out).and_then(|_| out.flush());
        drop(out);
        if let Err(e) = written.and_then(|_| std::fs::rename(&tmp, &path)) {
            let _ = std::fs::remove_file(&tmp);
            return Err(e.into());
        }
        Ok(())
    }

    /// Where the disk is mounted ("/Volumes/Data").
    pub fn mount(&self) -> String {
        self.mount.display().to_string()
    }

    pub fn files(&self) -> u64 {
        self.files
    }

    pub fn folders(&self) -> u64 {
        self.folders
    }
}

/// Searches every index at once and lists the hits (sizes and dates from the index: the disks are not asked again). `under`
/// keeps only what is in that folder; without `subfolders`, only what is straight in it.
#[uniffi::export]
pub fn ntfs_search(
    indexes: Vec<Arc<NtfsIndex>>, servers: Vec<Arc<crate::netsearch::NetServer>>, query: String, under: Option<String>, subfolders: bool,
    label: String, column: SortColumn, ascending: bool, folders_first: bool, show_hidden: bool, excluded: Vec<String>,
) -> Arc<Folder> {
    let q = NameQuery::parse(&query);
    let mut homes = Vec::new();
    let mut entries = Vec::new();
    if !q.is_empty() {
        let under = under.as_deref().map(|u| u.trim_end_matches('/'));
        // the other computers answer over the network while this Mac's disks are searched here
        let x = Exclusions::parse(&excluded);
        let remote: Vec<(PathBuf, Entry)> = std::thread::scope(|sc| {
            let asked: Vec<_> = servers.iter().map(|s| sc.spawn(|| s.hits(&query, under, subfolders, show_hidden, &x))).collect();
            for ix in &indexes {
                for (home, e) in ix.hits_excluding(&q, under, show_hidden, &excluded) {
                    if !subfolders && under.is_some_and(|u| as_macos(&home.to_string_lossy()) != as_macos(u)) {
                        continue;
                    }
                    homes.push(home);
                    entries.push(e);
                }
            }
            asked.into_iter().flat_map(|a| a.join().unwrap_or_default()).collect()
        });
        for (home, e) in remote {
            homes.push(home);
            entries.push(e);
        }
    }
    let folder = Folder::gathered_from(PathBuf::from(label), homes, entries);
    folder.arrange(column, ascending, folders_first, show_hidden, String::new(), None, true);
    Arc::new(folder)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn exclusions_know_an_accent_in_either_form() {
        let (apart, together) = ("c\u{327}a\u{303}o", "\u{e7}\u{e3}o");
        for (asked, on_disk) in [(apart, together), (together, apart), (apart, apart)] {
            let x = Exclusions::parse(&[format!("/Volumes/Data/{asked}"), format!("*{asked}*")]);
            assert!(x.path_out(&format!("/Volumes/Data/{on_disk}/x")) && !x.path_out("/Volumes/Data/cao"));
            assert!(x.name_out(&format!("a {on_disk}.txt")) && !x.name_out("cao.txt"));
        }
    }

    /// A real disk's MFT (not in the repository: it holds personal names). RF_MFT_FILE=…/MFT.bin cargo test --release -- --ignored
    #[test]
    #[ignore]
    fn a_real_mft_is_indexed_and_searched() {
        let Ok(path) = std::env::var("RF_MFT_FILE") else { return };
        let t0 = std::time::Instant::now();
        let ix = NtfsIndex::from_mft_file("/Volumes/TEST".into(), path).unwrap();
        let built = t0.elapsed();
        eprintln!("files {} folders {} in {:?}", ix.files(), ix.folders(), built);
        for q in ["pdf", "*.mp4", "kind:video", "2019"] {
            let t = std::time::Instant::now();
            let hits = ix.hits(&NameQuery::parse(q), None, false);
            eprintln!("{q:>12}: {} hits in {:?}  e.g. {:?}", hits.len(), t.elapsed(), hits.first().map(|(d, e)| d.join(&*e.name)));
        }
        let t = std::time::Instant::now();
        let all = ix.hits(&NameQuery::parse("*"), None, true);
        eprintln!("everything: {} in {:?}", all.len(), t.elapsed());
        drop(all);
        // the whole search as the app runs it: no cap, sorted by name
        for q in ["*", "a", ".psd"] {
            let t = std::time::Instant::now();
            let f = ntfs_search(vec![ix.clone()], vec![], q.into(), None, true, "x".into(), SortColumn::Name, true, true, false, vec![]);
            eprintln!("ntfs_search {q:>5}: {} in {:?}", f.count(), t.elapsed());
        }
        let rss = std::process::Command::new("ps").args(["-o", "rss=", "-p", &std::process::id().to_string()]).output().unwrap();
        eprintln!("memory now {} MB", String::from_utf8_lossy(&rss.stdout).trim().parse::<u64>().unwrap_or(0) / 1024);
    }
}

#[cfg(test)]
mod stream_tests {
    use super::*;
    use std::os::unix::fs::FileExt;

    /// The reading service's side tested without root: a sparse disk image with a boot sector and a real MFT laid out in its own
    /// pieces (as on the disk) is streamed and parsed, and must give the same index as the MFT file itself.
    /// RF_MFT_FILE=…/MFT.bin RF_SCRATCH=<folder> cargo test --release -- --ignored
    #[test]
    #[ignore]
    fn the_stream_of_a_disk_image_matches_its_mft() {
        let (Ok(path), Ok(scratch)) = (std::env::var("RF_MFT_FILE"), std::env::var("RF_SCRATCH")) else { return };
        let mft_bytes = std::fs::read(&path).unwrap();
        let mut rec0 = mft_bytes[..1024].to_vec();
        assert!(mft::fixup(&mut rec0, 512));
        let pieces = mft::data_runs(&rec0).unwrap();
        let image_path = PathBuf::from(scratch).join("ntfs-image.sparse");
        let image = std::fs::File::create(&image_path).unwrap();
        // the boot sector: 512-byte sectors, 8 per cluster, records of 2^10 bytes, the MFT at its first piece
        let mut boot = vec![0u8; 512];
        boot[3..11].copy_from_slice(b"NTFS    ");
        boot[0x0B..0x0D].copy_from_slice(&512u16.to_le_bytes());
        boot[0x0D] = 8;
        boot[0x30..0x38].copy_from_slice(&pieces[0].0.unwrap().to_le_bytes());
        boot[0x40] = (-10i8) as u8;
        image.write_all_at(&boot, 0).unwrap();
        let mut at = 0usize;
        for (start, count) in &pieces {
            let len = (*count as usize * 4096).min(mft_bytes.len() - at);
            if let Some(s) = start {
                image.write_all_at(&mft_bytes[at..at + len], s * 4096).unwrap();
            }
            at += len;
            if at >= mft_bytes.len() {
                break;
            }
        }
        drop(image);
        let t0 = std::time::Instant::now();
        let dev = std::fs::File::open(&image_path).unwrap();
        let (reader, mut writer) = std::io::pipe().unwrap();
        let sender = std::thread::spawn(move || {
            let mut out = std::io::BufWriter::with_capacity(4 << 20, &mut writer);
            mft::stream_mft(&dev, &mut out, &AtomicBool::new(false)).unwrap()
        });
        let mut input = BufReader::with_capacity(4 << 20, reader);
        let head = mft::read_head(&mut input).unwrap();
        let table = mft::parse_stream(input, head, &AtomicBool::new(false)).unwrap();
        assert_eq!(sender.join().unwrap(), head);
        let streamed = NtfsIndex::build("/Volumes/TEST".into(), table);
        eprintln!("streamed {} pieces in {:?}: {} files, {} folders", pieces.len(), t0.elapsed(), streamed.files(), streamed.folders());
        let direct = NtfsIndex::from_mft_file("/Volumes/TEST".into(), path).unwrap();
        // kept on the Mac and read back: the same index
        let kept = image_path.with_extension("idx").display().to_string();
        let t1 = std::time::Instant::now();
        direct.save(kept.clone()).unwrap();
        let saved_in = t1.elapsed();
        let t2 = std::time::Instant::now();
        let again = NtfsIndex::saved("/Volumes/TEST".into(), kept.clone()).unwrap();
        eprintln!("kept: {} MB, saved in {saved_in:?}, read back in {:?}", std::fs::metadata(&kept).unwrap().len() >> 20, t2.elapsed());
        let _ = std::fs::remove_file(&kept);
        assert_eq!((again.files(), again.folders()), (direct.files(), direct.folders()));
        assert_eq!((streamed.files(), streamed.folders()), (direct.files(), direct.folders()));
        let q = NameQuery::parse("*");
        let a: Vec<_> = streamed.hits(&q, None, true).into_iter().map(|(d, e)| d.join(&*e.name)).collect();
        let b: Vec<_> = direct.hits(&q, None, true).into_iter().map(|(d, e)| d.join(&*e.name)).collect();
        assert_eq!(a, b);
        let c: Vec<_> = again.hits(&q, None, true).into_iter().map(|(d, e)| d.join(&*e.name)).collect();
        assert_eq!(b, c);
        // exclusions: a name anywhere, a folder by its path
        let t3 = std::time::Instant::now();
        let ex = vec!["*.psd".to_string(), "/Volumes/TEST/$RECYCLE.BIN".to_string()];
        let left = again.hits_excluding(&q, None, true, &ex);
        eprintln!("excluding {ex:?}: {} of {} left in {:?}", left.len(), c.len(), t3.elapsed());
        assert!(left.iter().all(|(d, e)| !e.name.to_lowercase().ends_with(".psd") && !d.starts_with("/Volumes/TEST/$RECYCLE.BIN")));
        let psd = NameQuery::parse(".psd");
        let all = again.hits(&psd, None, true).len();
        let rest = again.hits_excluding(&psd, None, true, &ex);
        eprintln!(".psd: {all} found, {} once excluded (\".psd\" inside the name)", rest.len());
        assert!(all > rest.len() && rest.iter().all(|(_, e)| !e.name.to_lowercase().ends_with(".psd")));
        let _ = std::fs::remove_file(&image_path);
    }
}

#[cfg(test)]
mod service_tests {
    use super::*;

    /// Every NTFS disk connected now, read through the installed service as the app reads it.
    /// RF_NTFS_DISKS="/Volumes/X=/dev/rdisk5s1;/Volumes/Y=/dev/rdisk4s2" cargo test --release -- --ignored
    #[test]
    #[ignore]
    fn the_connected_disks_are_read_through_the_service() {
        let Ok(disks) = std::env::var("RF_NTFS_DISKS") else { return };
        let q = NameQuery::parse(".psd");
        for pair in disks.split(';') {
            let (mount, device) = pair.split_once('=').unwrap();
            let t0 = std::time::Instant::now();
            let index = NtfsIndex::load(mount.into(), device.into()).unwrap();
            let read = t0.elapsed();
            let t1 = std::time::Instant::now();
            let hits = index.hits(&q, None, false).len();
            eprintln!("{mount}: {} files, {} folders, read in {read:?}; .psd: {hits} in {:?}", index.files(), index.folders(), t1.elapsed());
        }
    }
}

#[cfg(test)]
mod exclusion_tests {
    use super::*;

    #[test]
    fn names_and_paths_are_excluded() {
        let x = Exclusions::parse(&["node_modules".into(), "*.TMP".into(), "/Volumes/A/Old/".into(), "  ".into(), "a?c".into()]);
        assert!(x.name_out("node_modules") && x.name_out("NODE_MODULES"));
        assert!(x.name_out("x.tmp") && !x.name_out("x.tmpl"));
        assert!(x.name_out("abc") && !x.name_out("abbc"));
        assert!(x.path_out("/Volumes/A/Old") && x.path_out("/Volumes/A/Old/b.txt") && !x.path_out("/Volumes/A/Older"));
        assert!(glob(&['*'], &[]) && glob(&"*a*b".chars().collect::<Vec<_>>(), &"xxaxxb".chars().collect::<Vec<_>>()));
    }
}
