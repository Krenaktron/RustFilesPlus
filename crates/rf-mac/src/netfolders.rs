//! Krenaktron fork (2026-12-20): folders on the shares of a computer with RustFilesPlus Server, listed by the server. Over SMB
//! macOS asks for every item apart (3 to 10 s for a folder of 2,500); the server reads the folder on its own disk and sends
//! the whole list at once. Only the list comes this way: opening, copying and renaming go through the share as before (but for the
//! picture of a file macOS cannot open there: `fetch_apart`).
//!
//! Never a wrong or stale list: the server reads the folder when asked, and the share's root must have been made at the same
//! moment here and there, or it is another computer's (two with a share of the same name). In any doubt, or with a server that
//! does not answer, macOS lists the folder as always.

use std::collections::HashMap;
use std::path::Path;
use std::sync::{Arc, Mutex, Weak};
use std::time::{Duration, SystemTime};

use rayon::prelude::*;
use rf_core::entry::{Entry, EntryKind, attrs};
use unicode_normalization::UnicodeNormalization;

use crate::netproto::{Client, Listing, Place, ReadAsk, TagsAsk, WireItem, WireTags, unhex};
use crate::netsearch::NetServer;

/// The servers of this Mac, for `Folder::open`, which is only given a path.
static SERVERS: Mutex<Vec<Weak<NetServer>>> = Mutex::new(Vec::new());

pub(crate) fn add(s: &Arc<NetServer>) {
    let mut all = SERVERS.lock().unwrap_or_else(|e| e.into_inner());
    all.retain(|w| w.strong_count() > 0);
    all.push(Arc::downgrade(s));
}

/// A connection for folders only, so a list does not wait for a long search. Waits are short: macOS can always do it.
#[derive(Default)]
pub(crate) struct Line {
    client: Option<Client>,
    /// Wall-clock time (it goes on while the Mac sleeps): a line not used for a minute may be dead, and is made again.
    used: Option<SystemTime>,
    /// After a failure the server is left alone until then.
    rest_until: Option<SystemTime>,
}

const CONNECT: Duration = Duration::from_secs(1);
const ANSWER: Duration = Duration::from_secs(4);
/// For what is read in the background (the tags of thousands of files on a disk not read lately).
const PATIENT: Duration = Duration::from_secs(60);

impl Line {
    /// Asks `f`; `None` when the server cannot say (the folder is then listed by macOS).
    fn ask<T>(&mut self, address: &str, pairing: &str, answer: Duration, f: impl Fn(&mut Client) -> std::io::Result<Result<T, String>>) -> Option<T> {
        let now = SystemTime::now();
        if self.rest_until.is_some_and(|t| t > now) {
            return None;
        }
        if self.used.is_none_or(|t| now.duration_since(t).is_ok_and(|d| d > Duration::from_secs(60))) {
            self.client = None;
        }
        let mut rest = 60;
        for _ in 0..2 {
            let fresh = self.client.is_none();
            if fresh {
                self.client = Client::connect_within(address, pairing, CONNECT, answer).ok();
            }
            let Some(c) = self.client.as_mut() else { break };
            match f(c) {
                Ok(Ok(v)) => {
                    self.used = Some(SystemTime::now());
                    return Some(v);
                }
                Ok(Err(why)) => {
                    self.used = Some(SystemTime::now());
                    // a server from before this: asked again in a while (it may be updated)
                    if why.contains("unknown request") {
                        self.rest_until = Some(now + Duration::from_secs(120));
                    }
                    return None;
                }
                Err(e) => {
                    self.client = None;
                    // given up here, not a server that fails: asked again as soon as there is something to ask
                    if e.kind() == std::io::ErrorKind::Interrupted {
                        return None;
                    }
                    // an old line the server had closed is made again once; a server that does not answer is not
                    if fresh || matches!(e.kind(), std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut) {
                        rest = 30;
                        break;
                    }
                }
            }
        }
        self.rest_until = Some(SystemTime::now() + Duration::from_secs(rest));
        None
    }
}

/// Characters Windows does not allow in names are kept on the disk as private ones, and macOS shows them as they were meant
/// (a Mac's "a:b" is "a\u{F022}b" there). The same table as macOS's SMB.
const PRIVATE: [(char, char); 10] = [
    ('\u{F020}', '"'), ('\u{F021}', '*'), ('\u{F022}', ':'), ('\u{F023}', '<'), ('\u{F024}', '>'),
    ('\u{F025}', '?'), ('\u{F026}', '\\'), ('\u{F027}', '|'), ('\u{F028}', ' '), ('\u{F029}', '.'),
];

/// The ranges macOS's file systems never take apart.
fn stays(c: char) -> bool {
    matches!(c, '\u{2000}'..='\u{2FFF}' | '\u{F900}'..='\u{FAFF}' | '\u{2F800}'..='\u{2FAFF}')
}

/// Accents apart from their letters, as macOS gives every name of a share (its file system rule: some ranges stay whole), so a
/// path is the same whoever listed the folder.
pub(crate) fn apart(c: char) -> impl Iterator<Item = char> {
    let (one, more) = if stays(c) { (Some(c), None) } else { (None, Some(std::iter::once(c).nfd())) };
    one.into_iter().chain(more.into_iter().flatten())
}

/// A name, or a path, of Windows as macOS gives it.
pub(crate) fn from_windows(name: &str) -> String {
    if name.is_ascii() {
        return name.to_string();
    }
    name.chars()
        .flat_map(apart)
        .map(|c| match c {
            '\u{F001}'..='\u{F01F}' => char::from_u32(c as u32 - 0xF000).unwrap_or(c),
            _ => PRIVATE.iter().find(|p| p.0 == c).map_or(c, |p| p.1),
        })
        .collect()
}

/// A path inside a share ("/a/b") as Windows has it, accents with their letters (a name Windows keeps apart cannot be opened by
/// macOS through a share at all).
pub(crate) fn to_windows(path: &str) -> String {
    let path: String = path.split_inclusive(stays).flat_map(|run| {
        let kept = run.chars().next_back().filter(|c| stays(*c));
        run[..run.len() - kept.map_or(0, char::len_utf8)].nfc().chain(kept).collect::<Vec<_>>()
    }).collect();
    let part = |name: &str| {
        let last = name.chars().count().saturating_sub(1);
        name.chars()
            .enumerate()
            .map(|(i, c)| match c {
                '\u{1}'..='\u{1F}' => char::from_u32(c as u32 + 0xF000).unwrap_or(c),
                // a space or a dot is only private at the end of a name
                ' ' | '.' if i != last => c,
                _ => PRIVATE.iter().find(|p| p.1 == c).map_or(c, |p| p.0),
            })
            .collect::<String>()
    };
    path.split('/').map(part).collect::<Vec<_>>().join("/")
}

/// A folder of this Mac on a computer's share: its place there, the share's own, and where the share is mounted here.
struct Found {
    at: Place,
    root: Place,
    mount: String,
}

fn place(listing: &Listing, mounts: &HashMap<String, String>, dir: &str) -> Option<Found> {
    let dir = dir.trim_end_matches('/');
    let (share, base) = mounts
        .iter()
        .map(|(name, at)| (name, at.trim_end_matches('/')))
        .filter(|(_, at)| dir == *at || dir.strip_prefix(at).is_some_and(|r| r.starts_with('/')))
        .max_by_key(|(_, at)| at.len())?;
    let s = listing.shares.iter().find(|s| s.name.eq_ignore_ascii_case(share))?;
    let root = Place { v: s.letter.clone(), d: s.inside.clone() };
    Some(Found { at: Place { v: root.v.clone(), d: format!("{}{}", root.d, to_windows(&dir[base.len()..])) }, root, mount: base.to_string() })
}

/// When the folder was made, as this Mac sees it through the share.
fn made_here(dir: &Path) -> Option<i64> {
    Some(std::fs::metadata(dir).ok()?.created().ok()?.duration_since(std::time::UNIX_EPOCH).ok()?.as_millis() as i64)
}

/// Whether the share mounted there is this computer's (two computers may have a share of the same name): its root was made at
/// the same moment on both sides. Asked once for each share connected: every question through the share takes its turn behind
/// the thumbnails and copies going on there, and a folder would wait for it.
fn proven(s: &NetServer, f: &Found) -> bool {
    if let Some(known) = s.with_proven(|p| p.get(&f.mount).copied()) {
        return known;
    }
    let there = s.folder_line(|line, address, pairing| line.ask(address, pairing, ANSWER, |c| c.count(&f.root)));
    let (Some((there, _)), Some(here)) = (there, made_here(Path::new(&f.mount))) else { return false };
    let same = there != 0 && there == here;
    s.with_proven(|p| p.insert(f.mount.clone(), same));
    same
}

/// Asks the server of `dir`'s computer.
fn asked<T>(dir: &Path, f: impl Fn(&NetServer, &Place) -> Option<(i64, T)>) -> Option<T> {
    let text = dir.to_str()?;
    // most folders are on this Mac: nothing is asked for them
    if !text.starts_with("/Volumes/") {
        return None;
    }
    let servers: Vec<Arc<NetServer>> = SERVERS.lock().unwrap_or_else(|e| e.into_inner()).iter().filter_map(Weak::upgrade).collect();
    servers.iter().find_map(|s| {
        let found = s.with_places(|l, m| place(l, m, text))?;
        if proven(s, &found) { f(s, &found.at).map(|(_, v)| v) } else { None }
    })
}

/// Whether the folder at `path` is on a Windows computer that lists it for this Mac: macOS knows nothing more of its files
/// (no Spotlight there), so nothing is asked of each.
#[uniffi::export]
pub fn served_folder(path: String) -> bool {
    asked(Path::new(&path), |_, _| Some((0, ()))).is_some()
}

/// An item as this Mac lists it.
fn made_entry(i: &WireItem) -> Entry {
    let name = from_windows(&i.n);
    let mut a = 0;
    if name.starts_with('.') || i.a & attrs::HIDDEN != 0 {
        a |= attrs::HIDDEN;
    }
    if i.f {
        a |= attrs::DIRECTORY;
    }
    Entry::new(&name, if i.f { EntryKind::Dir } else { EntryKind::File }, i.s, i.m, i.c, a)
}

/// The items of `dir`, when the server of its computer can say; `None`: macOS lists it. `each` is how one item is asked of
/// macOS: links (which Windows follows its own way) are, and they are few.
pub(crate) fn list(dir: &Path, each: impl Fn(&str) -> Option<Entry> + Sync) -> Option<Vec<Entry>> {
    let items = asked(dir, |s, at| s.folder_line(|line, address, pairing| line.ask(address, pairing, ANSWER, |c| c.list(at))))?;
    Some(items.par_iter().filter_map(|i| if i.a & attrs::REPARSE_POINT != 0 { each(&from_windows(&i.n)) } else { Some(made_entry(i)) }).collect())
}

fn count(dir: &Path) -> Option<u64> {
    asked(dir, |s, at| s.count_line(|line, address, pairing| line.ask(address, pairing, ANSWER, |c| c.count(at))))
}

/// An item's Finder tags: its name in the folder (or its whole path) and the attribute they are kept in (a property list).
#[derive(uniffi::Record)]
pub struct ItemTags {
    pub item: String,
    pub data: Vec<u8>,
}

fn tagged(dir: &Path, names: &[String]) -> Option<Vec<WireTags>> {
    asked(dir, |s, at| {
        let ask = TagsAsk { v: at.v.clone(), d: at.d.clone(), n: names.to_vec() };
        s.tags_line(|line, address, pairing| line.ask(address, pairing, PATIENT, |c| c.tags(&ask)))
    })
}

/// The tagged items of the folder at `path`, by name, when the server of its computer can say; `None`: macOS is asked, item by
/// item. Waits on the network: call it off the main thread.
#[uniffi::export]
pub fn folder_tags(path: String) -> Option<Vec<ItemTags>> {
    let found = tagged(Path::new(&path), &[])?;
    Some(found.iter().filter_map(|t| Some(ItemTags { item: from_windows(&t.n), data: unhex(&t.x)? })).collect())
}

/// What the servers say of many items (search results).
#[derive(uniffi::Record)]
pub struct ManyTags {
    /// The tagged ones, by path.
    pub found: Vec<ItemTags>,
    /// The ones no server answered for: macOS is asked.
    pub left: Vec<String>,
}

/// The tags of `paths`, asked of the server of each one's computer in one go. Waits on the network.
#[uniffi::export]
pub fn item_tags(paths: Vec<String>) -> ManyTags {
    let servers: Vec<Arc<NetServer>> = SERVERS.lock().unwrap_or_else(|e| e.into_inner()).iter().filter_map(Weak::upgrade).collect();
    let mut bases: Vec<String> = servers.iter().flat_map(|s| s.with_places(|_, m| m.values().cloned().collect::<Vec<_>>())).collect();
    bases.sort_by_key(|b| std::cmp::Reverse(b.len()));
    bases.dedup();
    // each share's items, by their place under it (as Windows has it) and their path here
    let mut groups: HashMap<String, HashMap<String, String>> = HashMap::new();
    let mut left = Vec::new();
    for p in paths {
        match bases.iter().find_map(|b| Some((b, p.strip_prefix(b.as_str())?.strip_prefix('/')?))) {
            Some((b, rest)) if !rest.is_empty() => {
                groups.entry(b.clone()).or_default().insert(to_windows(rest), p);
            }
            _ => left.push(p),
        }
    }
    let mut found = Vec::new();
    for (base, mut items) in groups {
        let names: Vec<String> = items.keys().cloned().collect();
        match tagged(Path::new(&base), &names) {
            Some(tags) => found.extend(tags.iter().filter_map(|t| Some(ItemTags { item: items.remove(&t.n)?, data: unhex(&t.x)? }))),
            None => left.extend(items.into_values()),
        }
    }
    ManyTags { found, left }
}

/// The last file asked for to be looked at: the ones before it are given up.
static LOOK: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);

/// Gives up the file being fetched to be looked at (another item was chosen).
#[uniffi::export]
pub fn stop_fetch_apart() {
    LOOK.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
}

/// Writes the file at `path`, of `max` bytes at most (the room there is), to `dest`, when it is one macOS cannot open through its share: its name, or a
/// folder's on the way, is kept on the Windows disk with an accent apart from its letter (copied there from an old Mac), and macOS
/// always asks for the accent with its letter (owner's report, 2026-12-23: no thumbnail, no preview, and fine on the PC). False: it
/// opens as any other, or its computer has no server that can send it. For showing it only: what is done to the copy does not reach
/// the original. `look`: for the preview pane, given up when another is (the thumbnails have a connection of their own, so a large one of
/// them does not hold the pane up). Waits on the network.
#[uniffi::export]
pub fn fetch_apart(path: String, dest: String, max: u64, look: bool) -> bool {
    use std::sync::atomic::Ordering::Relaxed;
    let turn = if look { LOOK.fetch_add(1, Relaxed) + 1 } else { 0 };
    // (`Path::exists` is false for any error; a file only refused or busy is not one of these)
    let missing = || std::fs::metadata(&path).is_err_and(|e| e.kind() == std::io::ErrorKind::NotFound);
    if path.is_ascii() || !path.starts_with("/Volumes/") || !missing() {
        return false;
    }
    let part = format!("{dest}.part");
    let got = asked(Path::new(&path), |s, at| {
        let ask = ReadAsk { v: at.v.clone(), d: at.d.clone(), max };
        let written = s.file_line(look, |line, address, pairing| {
            line.ask(address, pairing, PATIENT, |c| {
                let mut out = std::io::BufWriter::new(std::fs::File::create(&part)?);
                let written = c.read(&ask, &mut out, || !look || LOOK.load(Relaxed) == turn)?;
                std::io::Write::flush(&mut out)?;
                Ok(written)
            })
        })?;
        Some((0, written))
    });
    // whole, with the original's date, or not at all
    let whole = got.is_some_and(|written| {
        if let (Ok(f), Ok(ms)) = (std::fs::File::options().write(true).open(&part), u64::try_from(written)) {
            let _ = f.set_modified(std::time::UNIX_EPOCH + Duration::from_millis(ms));
        }
        std::fs::rename(&part, &dest).is_ok()
    });
    if !whole {
        let _ = std::fs::remove_file(&part);
    }
    whole
}

/// How many items the folder at `path` holds, as Finder counts them (names starting with a dot are left out). Blocks on the
/// disk or the network: call it off the main thread.
#[uniffi::export]
pub fn folder_item_count(path: String) -> u64 {
    use std::os::unix::ffi::OsStrExt;
    let dir = Path::new(&path);
    count(dir).unwrap_or_else(|| {
        std::fs::read_dir(dir).map_or(0, |d| d.flatten().filter(|e| !e.file_name().as_bytes().starts_with(b".")).count() as u64)
    })
}

/// Development aid (FolderCompare.swift): one folder listed both ways.
#[derive(uniffi::Record)]
pub struct FolderComparison {
    pub by_server: bool,
    pub items: u32,
    pub server_ms: f64,
    pub macos_ms: f64,
    pub differences: Vec<String>,
}

/// Lists `path` by the server and by macOS, and says each difference. Reads only.
#[uniffi::export]
pub fn compare_folder(path: String) -> FolderComparison {
    let dir = Path::new(&path);
    let t = std::time::Instant::now();
    let theirs = list(dir, |n| crate::entry(dir, std::ffi::OsStr::new(n)));
    let server_ms = t.elapsed().as_secs_f64() * 1000.0;
    let t = std::time::Instant::now();
    let ours = crate::list_here(dir).unwrap_or_default();
    let macos_ms = t.elapsed().as_secs_f64() * 1000.0;
    let mut differences = Vec::new();
    if let Some(theirs) = &theirs {
        let told = |e: &Entry| format!("{:?} {} bytes, written {}, made {}, attributes {:#x}, link {}", e.kind, e.size, e.modified_ms, e.created_ms, e.attrs, e.link);
        let by: HashMap<&str, &Entry> = theirs.iter().map(|e| (&*e.name, e)).collect();
        let mine: std::collections::HashSet<&str> = ours.iter().map(|e| &*e.name).collect();
        for e in &ours {
            match by.get(&*e.name) {
                None => differences.push(format!("only macOS: {:?} {}", e.name, told(e))),
                Some(s) if told(s) != told(e) => differences.push(format!("{:?}: server {} / macOS {}", e.name, told(s), told(e))),
                _ => {}
            }
        }
        differences.extend(theirs.iter().filter(|e| !mine.contains(&*e.name)).map(|e| format!("only the server: {:?} {}", e.name, told(e))));
    }
    FolderComparison { by_server: theirs.is_some(), items: ours.len() as u32, server_ms, macos_ms, differences }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Names of many languages: typed in either form of the accents and in capitals, found in either form on the disk, and a
    /// folder's path goes to Windows and back unchanged.
    #[test]
    fn names_of_any_language_are_found() {
        let names = [
            ("Portuguese", "Criação", "CRIAÇÃO"), ("French", "Élève garçon", "ÉLÈVE GARÇON"), ("German", "Größe Übung", "GRÖßE ÜBUNG"),
            ("Spanish", "Año niño", "AÑO NIÑO"), ("Polish", "Łódź żółć", "ŁÓDŹ ŻÓŁĆ"), ("Czech", "Příliš žluťoučký", "PŘÍLIŠ ŽLUŤOUČKÝ"),
            ("Vietnamese", "Tiếng Việt", "TIẾNG VIỆT"), ("Turkish", "Çalışma ğüş", "Çalışma ĞÜŞ"), ("Russian", "Мой ёлка", "МОЙ ЁЛКА"),
            ("Greek", "Φωτογραφία", "ΦΩΤΟΓΡΑΦΊΑ"), ("Japanese", "写真データ が", "写真データ が"), ("Korean", "사진 폴더", "사진 폴더"),
            ("Chinese", "照片文件夹", "照片文件夹"), ("Arabic", "صور العائلة أ", "صور العائلة أ"), ("Hebrew", "תמונות", "תמונות"),
            ("Hindi", "तस्वीरें फ़ोटो", "तस्वीरें फ़ोटो"), ("Thai", "รูปภาพ", "รูปภาพ"), ("Tamil", "படங்கள் கொ", "படங்கள் கொ"),
        ];
        let mut missed = Vec::new();
        for (language, name, capitals) in names {
            let forms = |t: &str| [t.nfc().collect::<String>(), t.nfd().collect::<String>()];
            for disk in forms(name) {
                for typed in forms(name).into_iter().chain(forms(capitals)) {
                    for q in [typed.clone(), format!("*{typed}*")] {
                        if !crate::namequery::NameQuery::parse(&q).matches(&format!("a {disk} 1.txt")) {
                            missed.push(format!("{language}: {q:?} in {disk:?}"));
                        }
                    }
                }
            }
            let [windows, _] = forms(name);
            if to_windows(&from_windows(&format!("/{windows}/x"))) != format!("/{windows}/x") {
                missed.push(format!("{language}: folder {windows:?}"));
            }
        }
        assert!(missed.is_empty(), "{}", missed.join("\n"));
    }
    use crate::netproto::ShareInfo;

    #[test]
    fn names_windows_does_not_allow_go_both_ways() {
        for (mac, win) in [("a:b", "a\u{F022}b"), ("fim.", "fim\u{F029}"), ("fim ", "fim\u{F028}"), ("a. b", "a. b"), ("Icon\r", "Icon\u{F00D}"), ("Mu\u{301}sica", "M\u{FA}sica"), ("Acao\u{303} \u{212B}", "Aca\u{F5} \u{212B}")] {
            assert_eq!(from_windows(win), mac);
            assert_eq!(to_windows(mac), win);
        }
        assert_eq!(to_windows("/a:b/c."), "/a\u{F022}b/c\u{F029}");
    }

    #[test]
    fn a_folder_is_found_on_its_computer() {
        let share = |name: &str, letter: &str, inside: &str| ShareInfo { name: name.into(), letter: letter.into(), inside: inside.into() };
        let l = Listing { volumes: vec![], shares: vec![share("Data", "D:", ""), share("Shared", "C:", "/Shared")] };
        let m = HashMap::from([("Data".to_string(), "/Volumes/Data".to_string()), ("Shared".to_string(), "/Volumes/Shared-1".to_string())]);
        let at = |d: &str| place(&l, &m, d).map(|f| format!("{}{}", f.at.v, f.at.d));
        assert_eq!(at("/Volumes/Data").as_deref(), Some("D:"));
        assert_eq!(at("/Volumes/Data/Projects/a/").as_deref(), Some("D:/Projects/a"));
        assert_eq!(at("/Volumes/Shared-1/x").as_deref(), Some("C:/Shared/x"));
        assert_eq!(at("/Volumes/Data2"), None);
        assert_eq!(at("/Volumes/Other"), None);
    }
}
