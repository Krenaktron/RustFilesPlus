//! Searching a folder and every folder under it by name (the Windows app's `Location::Search`
//! when no index covers the folder: the disk is walked). The walk runs on rayon's threads, one
//! task per folder; the Swift side polls the hits and shows them as a gathered listing.

use std::os::macos::fs::MetadataExt as _;
use std::os::unix::fs::MetadataExt;
use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};


/// Folders that are one item to the user: they are found, not walked into.
const PACKAGES: &[&str] = &["app", "bundle", "framework", "photoslibrary", "musiclibrary", "tvlibrary", "plugin", "kext", "xcarchive", "pkg", "rtfd", "pages", "numbers", "key", "imovielibrary", "fcpbundle"];

// Krenaktron fork: no cap on the hits: the walk finds everything (2026-12-13).

/// What a typed query asks for: see namequery (words, a * / ? pattern, ext:, kind:).
type Query = crate::namequery::NameQuery;

/// A search running in the background; dropped or cancelled, it stops.
#[derive(uniffi::Object)]
pub struct SearchJob {
    hits: Arc<Mutex<Vec<String>>>,
    done: Arc<AtomicBool>,
    cancelled: Arc<AtomicBool>,
    folders: Arc<AtomicU64>,
}

#[uniffi::export]
impl SearchJob {
    /// Starts looking under `root` for names matching `query`. Hidden items (a leading dot)
    /// only with `include_hidden`; other disks mounted inside the folder are not walked, except, in a folder of another
    /// computer, what that same computer has there (Krenaktron fork, see [`Shares`]). Without `subfolders` only what is
    /// straight in `root` (Krenaktron fork).
    #[uniffi::constructor]
    pub fn start(root: String, query: String, include_hidden: bool, subfolders: bool) -> Arc<Self> {
        let job = Arc::new(SearchJob {
            hits: Arc::new(Mutex::new(Vec::new())),
            done: Arc::new(AtomicBool::new(false)),
            cancelled: Arc::new(AtomicBool::new(false)),
            folders: Arc::new(AtomicU64::new(0)),
        });
        let (hits, done, cancelled, folders) = (job.hits.clone(), job.done.clone(), job.cancelled.clone(), job.folders.clone());
        let q = Query::parse(&query);
        std::thread::Builder::new()
            .name("rf-search".into())
            .spawn(move || {
                let root = Path::new(&root);
                let mut w = Walk { q, include_hidden, devs: devices(root), whole: false, deep: subfolders, shares: None, hits, cancelled, folders };
                w.start(root);
                done.store(true, Ordering::Release);
            })
            .ok();
        job
    }

    /// Krenaktron fork: looks everywhere: each of `roots` ("/", "/Volumes/X"), one after the other. A disk whose MFT is in
    /// `indexes` answers from it at once and is not walked, and so do the shares connected of the computers of `servers`; the
    /// other shares are among the roots, last, since each of their folders is asked over the network. Backups of Time Machine are left out (every file would come
    /// again), and, without `include_hidden`, what macOS hides (`chflags hidden`: ~/Library, /usr, /private…).
    #[uniffi::constructor]
    pub fn everywhere(roots: Vec<String>, indexes: Vec<Arc<crate::ntfsindex::NtfsIndex>>, servers: Vec<Arc<crate::netsearch::NetServer>>, query: String, include_hidden: bool) -> Arc<Self> {
        let job = Arc::new(SearchJob {
            hits: Arc::new(Mutex::new(Vec::new())),
            done: Arc::new(AtomicBool::new(false)),
            cancelled: Arc::new(AtomicBool::new(false)),
            folders: Arc::new(AtomicU64::new(0)),
        });
        let (hits, done, cancelled, folders) = (job.hits.clone(), job.done.clone(), job.cancelled.clone(), job.folders.clone());
        std::thread::Builder::new()
            .name("rf-search".into())
            .spawn(move || {
                let q = Query::parse(&query);
                let mut roots = roots;
                if !q.is_empty() {
                    for ix in &indexes {
                        hits.lock().unwrap().extend(ix.paths(&q, include_hidden));
                    }
                    for s in &servers {
                        match s.paths(&query, include_hidden) {
                            Some(found) => hits.lock().unwrap().extend(found),
                            // it stopped answering: its shares are walked as any other computer's
                            None => roots.extend(s.mounted()),
                        }
                    }
                }
                let mut w = Walk { q, include_hidden, devs: Vec::new(), whole: true, deep: true, shares: None, hits, cancelled, folders };
                for root in roots.iter().map(Path::new) {
                    let indexed = indexes.iter().any(|ix| Path::new(&ix.mount()) == root);
                    if indexed || root.join("backup_manifest.plist").exists() || root.join("Backups.backupdb").exists() {
                        continue;
                    }
                    w.devs = devices(root);
                    w.start(root);
                }
                done.store(true, Ordering::Release);
            })
            .ok();
        job
    }

    /// Krenaktron fork: looks in a phone, from `inner` ("" for all of it). Its folders are asked one after the other.
    #[uniffi::constructor]
    pub fn in_phone(phone: Arc<crate::archive::Archive>, inner: String, query: String, include_hidden: bool, subfolders: bool) -> Arc<Self> {
        let job = Arc::new(SearchJob {
            hits: Arc::new(Mutex::new(Vec::new())),
            done: Arc::new(AtomicBool::new(false)),
            cancelled: Arc::new(AtomicBool::new(false)),
            folders: Arc::new(AtomicU64::new(0)),
        });
        let (hits, done, cancelled, folders) = (job.hits.clone(), job.done.clone(), job.cancelled.clone(), job.folders.clone());
        std::thread::Builder::new()
            .name("rf-search".into())
            .spawn(move || {
                let q = Query::parse(&query);
                if let (Some((phone, top)), false) = (phone.in_phone(), q.is_empty()) {
                    let hit = |found: Vec<String>| {
                        folders.fetch_add(1, Ordering::Relaxed);
                        hits.lock().unwrap().extend(found.into_iter().map(|p| format!("{top}/{p}")));
                    };
                    phone.search(&inner, include_hidden, subfolders, &q, &hit, &|| !cancelled.load(Ordering::Relaxed));
                }
                done.store(true, Ordering::Release);
            })
            .ok();
        job
    }

    /// The hits found since the last call (full paths).
    pub fn take(&self) -> Vec<String> {
        std::mem::take(&mut *self.hits.lock().unwrap())
    }

    /// Whether the walk has finished (or was cancelled).
    pub fn is_done(&self) -> bool {
        self.done.load(Ordering::Acquire)
    }

    /// How many folders were looked through so far.
    pub fn folders_seen(&self) -> u64 {
        self.folders.load(Ordering::Relaxed)
    }

    pub fn cancel(&self) {
        self.cancelled.store(true, Ordering::Relaxed);
    }
}

impl Drop for SearchJob {
    fn drop(&mut self) {
        self.cancelled.store(true, Ordering::Relaxed);
    }
}

/// Krenaktron fork: the disk `root` is on. The startup disk is two volumes shown as one: / (the system) and the user's data,
/// whose folders (/Users, /Applications…) are on another device; "/" is walked through both.
fn devices(root: &Path) -> Vec<u64> {
    let mut paths = vec![root];
    if root == Path::new("/") {
        paths.push(Path::new(DATA));
    }
    paths.into_iter().filter_map(|p| std::fs::metadata(p).ok()).map(|m| m.dev()).collect()
}

const DATA: &str = "/System/Volumes/Data";
/// Under "/": the volumes behind the startup disk, whose folders are shown in their places too, and macOS' own ways to files.
const TWICE: &[&str] = &["/System/Volumes", "/.vol", "/.nofollow", "/.resolve"];
/// `UF_HIDDEN` and `SF_DATALESS` from `<sys/stat.h>`: hidden in the Finder; a cloud folder not downloaded (reading it would).
const UF_HIDDEN: u32 = 0x8000;
const SF_DATALESS: u32 = 0x4000_0000;

/// Krenaktron fork: a search in a folder of another computer. A folder of a share may lead to another disk or folder there; macOS
/// connects it by itself, as one more volume, when it is opened, and the walk, which stays on one volume, left out all that was in
/// it: a share made of such folders came out empty (owner's report, 2026-12-23). Volumes of the same computer are walked too,
/// each place once, whichever way it is reached.
struct Shares {
    /// The kind of share and the computer ("smbfs", "192.168.1.20").
    host: (String, String),
    /// The volumes met, by device: walked or not.
    met: Mutex<HashMap<u64, bool>>,
    /// When the first folder of each was made: the same one connected twice has two devices.
    places: Mutex<HashSet<(i64, i64)>>,
}

/// The network volume `path` is on: its kind and computer, and where it is mounted. `None` on a disk of this Mac.
fn network(path: &Path) -> Option<((String, String), PathBuf)> {
    use std::os::unix::ffi::OsStrExt;
    let c = std::ffi::CString::new(path.as_os_str().as_bytes()).ok()?;
    let mut f: libc::statfs = unsafe { std::mem::zeroed() };
    if unsafe { libc::statfs(c.as_ptr(), &mut f) } != 0 || f.f_flags & libc::MNT_LOCAL as u32 != 0 {
        return None;
    }
    let text = |t: &[libc::c_char]| unsafe { std::ffi::CStr::from_ptr(t.as_ptr()) }.to_string_lossy().into_owned();
    Some(((text(&f.f_fstypename), computer(&text(&f.f_mntfromname))), PathBuf::from(text(&f.f_mntonname))))
}

/// The computer of a mount: "//me@192.168.1.20/Data", "nas:/export", "http://nas/dav".
fn computer(from: &str) -> String {
    let rest = from.split_once("//").map_or(from, |(_, r)| r);
    let rest = &rest[..rest.find('/').unwrap_or(rest.len())];
    rest.rsplit_once('@').map_or(rest, |(_, h)| h).trim_end_matches(':').to_lowercase()
}

/// Folders of a share asked at the same time: enough to go fast, and not a storm for the computer at the other end. They wait
/// in threads of their own: in the ones every list uses, a slow share held the lists back too.
const ASKED_AT_ONCE: usize = 8;

impl Shares {
    /// Whether the volume of `dir` is walked: this computer's, and not walked before.
    fn takes(&self, dir: &Path, dev: u64) -> bool {
        if let Some(known) = self.met.lock().unwrap().get(&dev) {
            return *known;
        }
        let place = network(dir).filter(|(host, _)| *host == self.host).and_then(|(_, at)| std::fs::metadata(at).ok());
        let mut met = self.met.lock().unwrap();
        // (another thread may have asked the same meanwhile)
        *met.entry(dev).or_insert_with(|| place.is_some_and(|m| self.places.lock().unwrap().insert((m.st_birthtime(), m.st_birthtime_nsec()))))
    }
}

struct Walk {
    q: Query,
    include_hidden: bool,
    devs: Vec<u64>,
    /// Looking everywhere, not in one folder the user is in.
    whole: bool,
    /// The folders found are walked too.
    deep: bool,
    /// In a folder of another computer.
    shares: Option<Shares>,
    hits: Arc<Mutex<Vec<String>>>,
    cancelled: Arc<AtomicBool>,
    folders: Arc<AtomicU64>,
}

impl Walk {
    /// Walks `root`: one of this Mac, or one of another computer, with what was met there before.
    fn start(&mut self, root: &Path) {
        let Some((host, _)) = network(root) else {
            self.shares = None;
            return self.walk(root);
        };
        if self.shares.as_ref().is_none_or(|s| s.host != host) {
            self.shares = Some(Shares { host, met: Mutex::default(), places: Mutex::default() });
        }
        match rayon::ThreadPoolBuilder::new().num_threads(ASKED_AT_ONCE).thread_name(|i| format!("rf-search-net-{i}")).build() {
            Ok(pool) => pool.install(|| self.walk(root)),
            Err(_) => self.walk(root),
        }
    }

    fn walk(&self, dir: &Path) {
        if self.cancelled.load(Ordering::Relaxed) {
            return;
        }
        let Ok(rd) = std::fs::read_dir(dir) else { return };
        if let Some(s) = &self.shares {
            // asked once the folder is open: opening it is what connects the volume it leads to
            let Ok(m) = std::fs::metadata(dir) else { return };
            if !s.takes(dir, m.dev()) {
                return;
            }
        }
        self.folders.fetch_add(1, Ordering::Relaxed);
        let mut found = Vec::new();
        let mut below = Vec::new();
        for e in rd.flatten() {
            let name = e.file_name();
            let name = name.to_string_lossy();
            if !self.include_hidden && name.starts_with('.') {
                continue;
            }
            let path = e.path();
            if !self.q.is_empty() && self.q.matches(&name) {
                found.push(path.display().to_string());
            }
            if !self.deep {
                continue;
            }
            // folders (not links to them, not packages, not other disks) are walked too
            let Ok(ft) = e.file_type() else { continue };
            if ft.is_dir() {
                let ext = name.rsplit_once('.').map(|(_, x)| x.to_ascii_lowercase()).unwrap_or_default();
                if PACKAGES.contains(&ext.as_str()) {
                    continue;
                }
                if path.to_str().is_some_and(|p| TWICE.contains(&p)) {
                    continue;
                }
                if self.shares.is_some() && !self.whole {
                    // its volume is looked at when it is opened
                    below.push(path);
                    continue;
                }
                let Ok(m) = std::fs::symlink_metadata(&path) else { continue };
                let left_out = self.whole && (m.st_flags() & SF_DATALESS != 0 || (!self.include_hidden && m.st_flags() & UF_HIDDEN != 0));
                if (self.shares.is_some() || self.devs.contains(&m.dev())) && !left_out {
                    below.push(path);
                }
            }
        }
        if !found.is_empty() {
            self.hits.lock().unwrap().extend(found);
        }
        use rayon::prelude::*;
        below.par_iter().for_each(|d| self.walk(d));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_computer_of_a_mount() {
        for (from, want) in [
            ("//me@192.168.1.20/Data", "192.168.1.20"), ("//me:x@NAS.local/Data/My%20Folder", "nas.local"), ("//nas._smb._tcp.local/Data", "nas._smb._tcp.local"),
            ("nas:/export/data", "nas"), ("http://nas/dav/", "nas"),
        ] {
            assert_eq!(computer(from), want, "{from}");
        }
        assert!(network(Path::new("/")).is_none());
    }

    /// A real share (RF_SHARE=/Volumes/Data RF_WORDS=.psd RF_SECONDS=20 cargo test --release -- --ignored a_real_share): what is
    /// found, how fast, and that no file comes twice.
    #[test]
    #[ignore]
    fn a_real_share_is_walked() {
        let env = |k: &str, or: &str| std::env::var(k).unwrap_or(or.into());
        let Ok(root) = std::env::var("RF_SHARE") else { return };
        let t = std::time::Instant::now();
        let job = SearchJob::start(root.clone(), env("RF_WORDS", ".psd"), false, true);
        let limit = env("RF_SECONDS", "20").parse().unwrap();
        while !job.is_done() && t.elapsed().as_secs() < limit {
            std::thread::sleep(std::time::Duration::from_millis(10));
        }
        let (done, found) = (job.is_done(), job.take());
        let mut first: std::collections::BTreeMap<String, usize> = Default::default();
        for p in &found {
            *first.entry(p[root.len()..].split('/').nth(1).unwrap_or("").into()).or_default() += 1;
        }
        eprintln!("{} found in {} folders, {:.1} s, {}; by first folder {first:?}", found.len(), job.folders_seen(), t.elapsed().as_secs_f64(), if done { "all" } else { "stopped" });
        job.cancel();
        assert_eq!(found.iter().collect::<HashSet<_>>().len(), found.len());
    }

    #[test]
    fn finds_by_words_and_patterns_and_skips_hidden() {
        let d = std::env::temp_dir().join(format!("rf-mac-search-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(d.join("a/b")).unwrap();
        std::fs::create_dir_all(d.join(".secret")).unwrap();
        for p in ["a/Rapor 2024.pdf", "a/b/rapor-eski.txt", "a/b/notes.md", ".secret/rapor.pdf"] {
            std::fs::write(d.join(p), b"x").unwrap();
        }
        let look = |q: &str, hidden: bool, deep: bool| {
            let job = SearchJob::start(d.display().to_string(), q.into(), hidden, deep);
            while !job.is_done() {
                std::thread::sleep(std::time::Duration::from_millis(5));
            }
            let mut names: Vec<String> = job.take().iter().map(|p| Path::new(p).file_name().unwrap().to_string_lossy().into_owned()).collect();
            names.sort();
            names
        };
        let run = |q: &str, hidden: bool| look(q, hidden, true);
        // only the folder itself: a folder in it is found, not looked into
        std::fs::write(d.join("a-rapor.txt"), b"x").unwrap();
        assert_eq!(look("a", false, false), ["a", "a-rapor.txt"]);
        std::fs::remove_file(d.join("a-rapor.txt")).unwrap();
        assert_eq!(run("rapor", false), ["Rapor 2024.pdf", "rapor-eski.txt"]);
        assert_eq!(run("rapor 2024", false), ["Rapor 2024.pdf"]);
        assert_eq!(run("*.pdf", false), ["Rapor 2024.pdf"]);
        assert_eq!(run("*.pdf", true), ["Rapor 2024.pdf", "rapor.pdf"]);
        let _ = std::fs::remove_dir_all(&d);
    }

    #[test]
    fn everywhere_looks_in_each_root_but_not_in_backups_or_hidden_folders() {
        let d = std::env::temp_dir().join(format!("rf-mac-everywhere-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        for p in ["one/a", "one/Library", "two", "backup"] {
            std::fs::create_dir_all(d.join(p)).unwrap();
        }
        for p in ["one/a/report.txt", "one/Library/report.log", "two/report.pdf", "backup/report.txt", "backup/backup_manifest.plist"] {
            std::fs::write(d.join(p), b"x").unwrap();
        }
        assert!(std::process::Command::new("chflags").arg("hidden").arg(d.join("one/Library")).status().unwrap().success());
        let roots: Vec<String> = ["one", "two", "backup"].iter().map(|r| d.join(r).display().to_string()).collect();
        let run = |hidden: bool| {
            let job = SearchJob::everywhere(roots.clone(), vec![], vec![], "report".into(), hidden);
            while !job.is_done() {
                std::thread::sleep(std::time::Duration::from_millis(5));
            }
            let mut found: Vec<String> = job.take().iter().map(|p| p[d.display().to_string().len() + 1..].to_string()).collect();
            found.sort();
            found
        };
        assert_eq!(run(false), ["one/a/report.txt", "two/report.pdf"]);
        assert_eq!(run(true), ["one/Library/report.log", "one/a/report.txt", "two/report.pdf"]);
        let _ = std::fs::remove_dir_all(&d);
    }

    /// The whole startup disk (cargo test --release -- --ignored --nocapture startup_disk): a file in the home folder is found
    /// once, and how long it takes.
    #[test]
    #[ignore]
    fn the_startup_disk_is_walked_once() {
        let home = std::env::var("HOME").unwrap();
        let name = format!("rf-everywhere-{}.txt", std::process::id());
        std::fs::write(format!("{home}/{name}"), b"x").unwrap();
        let t = std::time::Instant::now();
        let job = SearchJob::everywhere(vec!["/".into()], vec![], vec![], name.clone(), false);
        while !job.is_done() {
            std::thread::sleep(std::time::Duration::from_millis(20));
        }
        eprintln!("{} folders in {:?}", job.folders_seen(), t.elapsed());
        let found = job.take();
        std::fs::remove_file(format!("{home}/{name}")).unwrap();
        assert_eq!(found, [format!("{home}/{name}")]);
    }
}
