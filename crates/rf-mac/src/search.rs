//! Searching a folder and every folder under it by name (the Windows app's `Location::Search`
//! when no index covers the folder: the disk is walked). The walk runs on rayon's threads, one
//! task per folder; the Swift side polls the hits and shows them as a gathered listing.

use std::os::macos::fs::MetadataExt as _;
use std::os::unix::fs::MetadataExt;
use std::path::Path;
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
    /// only with `include_hidden`; other disks mounted inside the folder are not walked. Without `subfolders` only what is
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
                let w = Walk { q, include_hidden, devs: devices(root), whole: false, deep: subfolders, hits, cancelled, folders };
                w.walk(root);
                done.store(true, Ordering::Release);
            })
            .ok();
        job
    }

    /// Krenaktron fork: looks everywhere on this Mac: each of `roots` ("/", "/Volumes/X"), one after the other. A disk whose MFT
    /// is in `indexes` answers from it at once and is not walked. Backups of Time Machine are left out (every file would come
    /// again), and, without `include_hidden`, what macOS hides (`chflags hidden`: ~/Library, /usr, /private…).
    #[uniffi::constructor]
    pub fn everywhere(roots: Vec<String>, indexes: Vec<Arc<crate::ntfsindex::NtfsIndex>>, query: String, include_hidden: bool) -> Arc<Self> {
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
                if !q.is_empty() {
                    for ix in &indexes {
                        hits.lock().unwrap().extend(ix.paths(&q, include_hidden));
                    }
                }
                let mut w = Walk { q, include_hidden, devs: Vec::new(), whole: true, deep: true, hits, cancelled, folders };
                for root in roots.iter().map(Path::new) {
                    let indexed = indexes.iter().any(|ix| Path::new(&ix.mount()) == root);
                    if indexed || root.join("backup_manifest.plist").exists() || root.join("Backups.backupdb").exists() {
                        continue;
                    }
                    w.devs = devices(root);
                    w.walk(root);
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

struct Walk {
    q: Query,
    include_hidden: bool,
    devs: Vec<u64>,
    /// Looking everywhere, not in one folder the user is in.
    whole: bool,
    /// The folders found are walked too.
    deep: bool,
    hits: Arc<Mutex<Vec<String>>>,
    cancelled: Arc<AtomicBool>,
    folders: Arc<AtomicU64>,
}

impl Walk {
    fn walk(&self, dir: &Path) {
        if self.cancelled.load(Ordering::Relaxed) {
            return;
        }
        let Ok(rd) = std::fs::read_dir(dir) else { return };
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
                let Ok(m) = std::fs::symlink_metadata(&path) else { continue };
                let left_out = self.whole && (m.st_flags() & SF_DATALESS != 0 || (!self.include_hidden && m.st_flags() & UF_HIDDEN != 0));
                if self.devs.contains(&m.dev()) && !left_out {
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
            let job = SearchJob::everywhere(roots.clone(), vec![], "report".into(), hidden);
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
        let job = SearchJob::everywhere(vec!["/".into()], vec![], name.clone(), false);
        while !job.is_done() {
            std::thread::sleep(std::time::Duration::from_millis(20));
        }
        eprintln!("{} folders in {:?}", job.folders_seen(), t.elapsed());
        let found = job.take();
        std::fs::remove_file(format!("{home}/{name}")).unwrap();
        assert_eq!(found, [format!("{home}/{name}")]);
    }
}
