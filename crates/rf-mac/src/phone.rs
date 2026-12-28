//! Krenaktron fork: Android phones (and other MTP devices) on the USB cable (owner's request, 2026-12-23). macOS shows only
//! their photos, in Image Capture; the whole storage speaks MTP, which mtp-rs (MIT/Apache-2.0) does in Rust.
//!
//! A phone is browsed the way an archive is: a place that is no folder of this Mac, whose files are written out when they are
//! opened, copied or dragged, and into which files are sent (`Archive::phone`, archive.rs). "" is the phone, its storages are the
//! folders in it. Everything here waits for the phone: off the main thread.

use std::collections::{BTreeMap, HashMap};
use std::path::{Path, PathBuf};
use std::pin::pin;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, LazyLock, Mutex, MutexGuard, Weak};
use std::time::{Duration, UNIX_EPOCH};

use futures::StreamExt as _;
use futures::executor::block_on;
use futures::future::{Either, select};
use mtp_rs::{ByteRange, DEFAULT_CANCEL_TIMEOUT, DateTime, MtpDevice, MtpDeviceInfo, NewObjectInfo, ObjectHandle, ObjectInfo, Storage, UtcOffset};
use rf_core::entry::{Entry, EntryKind, attrs};
use unicode_normalization::UnicodeNormalization as _;

use crate::archive::ArchiveError;

type Mtp<T> = Result<T, mtp_rs::Error>;

/// A phone on the cable now.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct PhoneInfo {
    /// What it is opened by: the same for as long as it stays connected.
    pub id: String,
    pub name: String,
}

const APPLE: u16 = 0x05ac;

fn info(d: &MtpDeviceInfo) -> PhoneInfo {
    let maker = d.manufacturer.clone().unwrap_or_default().trim().to_string();
    let model = d.product.clone().unwrap_or_default().trim().to_string();
    // "Phone 9S" says enough; a bare "MTP" or "Android" does not
    let plain = model.is_empty() || ["mtp", "android", "mtp device"].contains(&model.to_lowercase().as_str());
    let name = if !plain { model } else if maker.is_empty() { "Android".into() } else { maker };
    // (it becomes part of a path)
    PhoneInfo { id: format!("{:x}", d.location_id), name: name.replace(['/', ':'], " ") }
}

/// The phones connected now, whatever the USB mode they say they are in lets see. Two of the same name are told apart.
#[uniffi::export]
pub fn phones() -> Vec<PhoneInfo> {
    let mut out: Vec<PhoneInfo> = Vec::new();
    for d in MtpDevice::list_devices().unwrap_or_default().iter().filter(|d| d.vendor_id != APPLE) {
        let mut p = info(d);
        let (first, mut n) = (p.name.clone(), 1);
        while out.iter().any(|o| o.name == p.name) {
            n += 1;
            p.name = format!("{first} {n}");
        }
        out.push(p);
    }
    out
}

/// Tells when a phone is plugged in or out.
#[derive(uniffi::Object)]
pub struct PhoneWatch(Mutex<mtp_rs::DeviceWatch>);

#[uniffi::export]
impl PhoneWatch {
    /// `None` when macOS gives no news of USB devices.
    #[uniffi::constructor]
    pub fn start() -> Result<Arc<Self>, ArchiveError> {
        mtp_rs::watch_devices().map(|w| Arc::new(PhoneWatch(Mutex::new(w)))).map_err(|e| ArchiveError::Failed { message: e.to_string() })
    }

    /// Waits for the next change; false: there will be no more news.
    pub fn next(&self) -> bool {
        block_on(self.0.lock().unwrap_or_else(|e| e.into_inner()).next()).is_some()
    }
}

/// The phones opened, by id: every window browses the same session, since a phone holds only one.
static OPENED: LazyLock<Mutex<HashMap<String, Weak<Phone>>>> = LazyLock::new(Default::default);

struct Session {
    #[allow(dead_code)] // held: the phone's session lasts as long as it
    device: MtpDevice,
    storages: Vec<(String, Storage)>,
}

#[derive(Clone)]
struct Node {
    entry: Entry,
    handle: ObjectHandle,
}

pub(crate) struct Phone {
    id: String,
    session: Mutex<Option<Session>>,
    /// The folders listed, by their path in it.
    seen: Mutex<BTreeMap<String, Vec<Node>>>,
    /// Bytes gone and to go, of the copy under way.
    done: AtomicU64,
    total: AtomicU64,
    stop: AtomicBool,
    /// One copy at a time; the phone is still browsed between its files.
    copying: Mutex<()>,
    /// The last file asked for a preview: the ones before it are given up.
    turn: AtomicU64,
    /// The app is quitting: nothing more is asked.
    closing: AtomicBool,
}

/// Ends the talk with every phone, once what is under way has ended: cut half way, Android's service stops answering until the cable is
/// pulled (measured on a phone, 2026-12-23). Called when the app quits; waits a few seconds at most.
#[uniffi::export]
pub fn close_phones() {
    let all: Vec<Arc<Phone>> = lock(&OPENED).values().filter_map(Weak::upgrade).collect();
    for p in &all {
        p.closing.store(true, Ordering::Relaxed);
        p.stop.store(true, Ordering::Relaxed);
        p.turn.fetch_add(1, Ordering::Relaxed);
    }
    let end = std::time::Instant::now() + Duration::from_secs(6);
    for p in &all {
        loop {
            if let Ok(mut held) = p.session.try_lock() {
                if let Some(Session { device, storages }) = held.take() {
                    drop(storages);
                    let _ = wait(2, device.close());
                }
                break;
            }
            if std::time::Instant::now() > end {
                break;
            }
            std::thread::sleep(Duration::from_millis(20));
        }
    }
}

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}

/// A path in the phone, its accents with their letters: macOS gives them apart, Android has them together.
fn norm(p: &str) -> String {
    p.trim_matches('/').nfc().collect()
}

fn split(p: &str) -> (&str, &str) {
    p.rsplit_once('/').unwrap_or(("", p))
}

fn join(dir: &str, name: &str) -> String {
    if dir.is_empty() { norm(name) } else { format!("{dir}/{}", norm(name)) }
}

/// This Mac's hours from UTC at that moment: phones say local time, mostly without saying so.
fn local_offset(secs: i64) -> UtcOffset {
    let mut tm: libc::tm = unsafe { std::mem::zeroed() };
    unsafe { libc::localtime_r(&secs, &mut tm) };
    UtcOffset::from_minutes((tm.tm_gmtoff / 60) as i16).unwrap_or(UtcOffset::UTC)
}

fn ms(d: Option<DateTime>) -> i64 {
    let Some(d) = d else { return 0 };
    let rough = d.to_unix_seconds_with_fallback(UtcOffset::UTC).unwrap_or(0);
    d.to_unix_seconds_with_fallback(local_offset(rough)).map_or(0, |s| s * 1000)
}

fn node(o: &ObjectInfo) -> Node {
    let mut a = if o.is_folder() { attrs::DIRECTORY } else { 0 };
    if o.filename.starts_with('.') {
        a |= attrs::HIDDEN;
    }
    let kind = if o.is_folder() { EntryKind::Dir } else { EntryKind::File };
    Node { entry: Entry::new(&o.filename, kind, if o.is_folder() { 0 } else { o.size }, ms(o.modified), ms(o.created), a), handle: o.handle }
}

fn failed(e: mtp_rs::Error) -> ArchiveError {
    if e.is_exclusive_access() {
        ArchiveError::PhoneBusy
    } else if e.is_disconnected() || matches!(e, mtp_rs::Error::NoDevice) {
        ArchiveError::PhoneGone
    } else if matches!(e, mtp_rs::Error::Cancelled) {
        ArchiveError::Stopped
    } else if matches!(e, mtp_rs::Error::Timeout | mtp_rs::Error::NoAnswer) {
        ArchiveError::PhoneStuck
    } else {
        ArchiveError::Failed { message: e.to_string() }
    }
}

/// The answer, or an end to waiting after `secs`. A phone whose service has stopped (an exchange cut half way does that) says nothing at
/// all, not even an error, and a folder said "Loading…" for ever (owner's report, 2026-12-23).
fn wait<T>(secs: u64, answer: impl Future<Output = Mtp<T>>) -> Mtp<T> {
    block_on(async {
        match select(pin!(answer), futures_timer::Delay::new(Duration::from_secs(secs))).await {
            Either::Left((v, _)) => v,
            Either::Right(_) => Err(mtp_rs::Error::Timeout),
        }
    })
}

/// How long a phone may take to say who it is, to list a folder (one of ten thousand photos takes some seconds), and to do something
/// on its own side (a folder deleted, a big file stored).
const TO_OPEN: u64 = 12;
const TO_LIST: u64 = 30;
const TO_DO: u64 = 180;

fn io(e: std::io::Error) -> mtp_rs::Error {
    mtp_rs::Error::invalid_data(e.to_string())
}

/// macOS' camera service takes every phone that is plugged in, for Photos and Image Capture, and lets no one else speak to it.
/// It is this account's own process and macOS starts it again when it is wanted; ended, it leaves the phone free for a moment.
fn free_from_cameras() {
    let me = unsafe { libc::getuid() }.to_string();
    let _ = std::process::Command::new("/usr/bin/pkill").args(["-9", "-x", "-U", &me, "ptpcamerad"]).status();
}

fn connect(id: &str) -> Result<Session, ArchiveError> {
    let place = u64::from_str_radix(id, 16).map_err(|_| ArchiveError::PhoneGone)?;
    let mut tries = 0;
    let device = loop {
        match wait(TO_OPEN, MtpDevice::open_by_location(place)) {
            Ok(d) => break d,
            Err(e) if e.is_exclusive_access() && tries < 30 => {
                free_from_cameras();
                std::thread::sleep(Duration::from_millis(100));
                tries += 1;
            }
            Err(e) => return Err(failed(e)),
        }
    };
    // (with the screen locked, or only charging, Android shows no storage at all)
    let found = wait(TO_OPEN, device.storages()).map_err(failed)?;
    if found.is_empty() {
        return Err(ArchiveError::PhoneLocked);
    }
    let mut storages: Vec<(String, Storage)> = Vec::new();
    for s in found {
        let said = s.info().description.trim().replace(['/', ':'], " ");
        let mut first = if said.is_empty() { "Storage".to_string() } else { said };
        // a card has the name it was given, which says nothing: "android" was the card, and looked like the phone's own memory
        if s.info().storage_type == mtp_rs::StorageType::RemovableRam && !first.to_uppercase().contains("SD") {
            first += " (SD)";
        }
        let (mut name, mut n) = (first.clone(), 1);
        while storages.iter().any(|(o, _)| *o == name) {
            n += 1;
            name = format!("{first} {n}");
        }
        storages.push((name, s));
    }
    Ok(Session { device, storages })
}

/// A file to be copied: where it is in the phone, and where it goes.
struct Want {
    storage: usize,
    node: Node,
    dest: PathBuf,
}

impl Phone {
    /// Opens the phone `id` ([`phones`]), or gives the one already open.
    pub(crate) fn open(id: &str) -> Result<Arc<Phone>, ArchiveError> {
        if let Some(p) = lock(&OPENED).get(id).and_then(Weak::upgrade) {
            return Ok(p);
        }
        let p = Arc::new(Phone {
            id: id.into(),
            session: Mutex::new(Some(connect(id)?)),
            seen: Mutex::default(),
            done: AtomicU64::new(0),
            total: AtomicU64::new(0),
            stop: AtomicBool::new(false),
            copying: Mutex::default(),
            turn: AtomicU64::new(0),
            closing: AtomicBool::new(false),
        });
        lock(&OPENED).insert(id.into(), Arc::downgrade(&p));
        Ok(p)
    }

    /// Asks the phone. A session that ended (the screen locked for long, the cable touched) or went silent is opened again; `again`: the
    /// question itself may be asked twice.
    fn ask<T>(&self, again: bool, f: impl Fn(&Session) -> Mtp<T>) -> Result<T, ArchiveError> {
        let mut held = lock(&self.session);
        if self.closing.load(Ordering::Relaxed) {
            return Err(ArchiveError::PhoneGone);
        }
        if held.is_none() {
            *held = Some(connect(&self.id)?);
        }
        let first = f(held.as_ref().expect("opened above"));
        match first {
            Ok(v) => Ok(v),
            Err(e) if e.is_disconnected() || matches!(e, mtp_rs::Error::DeviceReset | mtp_rs::Error::Timeout | mtp_rs::Error::NoAnswer) => {
                *held = None;
                lock(&self.seen).clear();
                if !again {
                    return Err(failed(e));
                }
                // a phone that went silent wants quiet before it is spoken to again
                if !e.is_disconnected() {
                    std::thread::sleep(Duration::from_secs(3));
                }
                let s = connect(&self.id)?;
                let v = f(&s).map_err(failed);
                *held = Some(s);
                v
            }
            Err(e) if again && (e.is_stale_handle() || e.is_retryable()) => {
                lock(&self.seen).clear();
                f(held.as_ref().expect("opened above")).map_err(failed)
            }
            Err(e) => Err(failed(e)),
        }
    }

    fn storage<'a>(s: &'a Session, path: &str) -> Mtp<(usize, &'a Storage)> {
        let name = path.split('/').next().unwrap_or("");
        s.storages.iter().position(|(n, _)| norm(n) == name).map(|i| (i, &s.storages[i].1)).ok_or(mtp_rs::Error::NotFound)
    }

    /// What is in the folder `path`, from memory unless `fresh`.
    fn children(&self, s: &Session, path: &str, fresh: bool) -> Mtp<Vec<Node>> {
        if !fresh && let Some(known) = lock(&self.seen).get(path) {
            return Ok(known.clone());
        }
        let found: Vec<Node> = if path.is_empty() {
            s.storages
                .iter()
                .map(|(name, _)| Node { entry: Entry::new(name, EntryKind::Dir, 0, 0, 0, attrs::DIRECTORY), handle: ObjectHandle::ROOT })
                .collect()
        } else {
            let (_, storage) = Self::storage(s, path)?;
            wait(TO_LIST, storage.list_objects(self.folder(s, path)?))?.iter().map(node).collect()
        };
        lock(&self.seen).insert(path.into(), found.clone());
        Ok(found)
    }

    /// The folder at `path`: `None` for the top of a storage.
    fn folder(&self, s: &Session, path: &str) -> Mtp<Option<ObjectHandle>> {
        if !path.contains('/') {
            return Ok(None);
        }
        let n = self.at(s, path)?;
        if n.entry.is_dir() { Ok(Some(n.handle)) } else { Err(mtp_rs::Error::NotFound) }
    }

    fn at(&self, s: &Session, path: &str) -> Mtp<Node> {
        let (dir, name) = split(path);
        let find = |all: Vec<Node>| all.into_iter().find(|n| norm(&n.entry.name) == name);
        if let Some(n) = find(self.children(s, dir, false)?) {
            return Ok(n);
        }
        find(self.children(s, dir, true)?).ok_or(mtp_rs::Error::NotFound)
    }

    /// Lists a folder again.
    pub(crate) fn list(&self, inner: &str) -> Result<(), ArchiveError> {
        self.ask(true, |s| self.children(s, &norm(inner), true)).map(|_| ())
    }

    /// How many items a folder holds, as Finder counts them: without the hidden ones.
    pub(crate) fn count(&self, inner: &str) -> Option<u32> {
        let all = self.ask(true, |s| self.children(s, &norm(inner), true)).ok()?;
        Some(all.iter().filter(|n| !n.entry.is_hidden()).count() as u32)
    }

    /// The folder's items as last listed.
    pub(crate) fn entries(&self, inner: &str) -> Option<Vec<Entry>> {
        lock(&self.seen).get(&norm(inner)).map(|v| v.iter().map(|n| n.entry.clone()).collect())
    }

    /// Every file under `path`, and the folders made for them in `dest`.
    fn gather(&self, s: &Session, path: &str, n: Node, dest: PathBuf, files: &mut Vec<Want>) -> Mtp<()> {
        if self.stop.load(Ordering::Relaxed) {
            return Err(mtp_rs::Error::Cancelled);
        }
        if n.entry.is_dir() {
            std::fs::create_dir_all(&dest).map_err(io)?;
            for c in self.children(s, path, false)? {
                let (p, d) = (join(path, &c.entry.name), dest.join(&*c.entry.name));
                self.gather(s, &p, c, d, files)?;
            }
            return Ok(());
        }
        let (storage, _) = Self::storage(s, path)?;
        self.total.fetch_add(n.entry.size, Ordering::Relaxed);
        files.push(Want { storage, node: n, dest });
        Ok(())
    }

    /// Writes `inner` (a folder with all that is in it; none: the whole phone) into `dest`, keeping their paths.
    pub(crate) fn copy_out(&self, inner: &[String], dest: &Path, max_bytes: Option<u64>) -> Result<u64, ArchiveError> {
        let _one = lock(&self.copying);
        self.begin();
        let files = self.ask(false, |s| {
            let mut files = Vec::new();
            let all: Vec<String> = if inner.is_empty() { s.storages.iter().map(|(n, _)| norm(n)).collect() } else { inner.iter().map(|p| norm(p)).collect() };
            for p in &all {
                let n = self.at(s, p)?;
                // (the names as the caller spelled them, so it finds what it asked for)
                let to = inner.iter().find(|i| norm(i) == *p).map_or(p.as_str(), |i| i.trim_matches('/'));
                if let Some(dir) = dest.join(to).parent() {
                    std::fs::create_dir_all(dir).map_err(io)?;
                }
                self.gather(s, p, n, dest.join(to), &mut files)?;
            }
            Ok(files)
        })?;
        if max_bytes.is_some_and(|m| self.total.load(Ordering::Relaxed) > m) {
            return Err(ArchiveError::Failed { message: "too large to preview".into() });
        }
        // (asked for one by one: between two files the phone can be browsed)
        for w in &files {
            self.ask(false, |s| {
                self.copy_one(&s.storages[w.storage].1, w, &|n| {
                    self.done.fetch_add(n, Ordering::Relaxed);
                    !self.stop.load(Ordering::Relaxed)
                })
            })?;
        }
        Ok(files.len() as u64)
    }

    /// Writes one file, of `max` bytes at most, to `dest` for a preview: apart from the copies and their count, and given up when
    /// another is asked for.
    pub(crate) fn peek(&self, inner: &str, dest: &Path, max: u64) -> Result<(), ArchiveError> {
        let turn = self.turn.fetch_add(1, Ordering::Relaxed) + 1;
        let p = norm(inner);
        self.ask(true, |s| {
            if self.turn.load(Ordering::Relaxed) != turn {
                return Err(mtp_rs::Error::Cancelled);
            }
            let (storage, node) = (Self::storage(s, &p)?, self.at(s, &p)?);
            if node.entry.is_dir() || node.entry.size > max {
                return Err(mtp_rs::Error::invalid_data("too large to preview"));
            }
            self.copy_one(storage.1, &Want { storage: storage.0, node, dest: dest.into() }, &|_| self.turn.load(Ordering::Relaxed) == turn)
        })
    }

    pub(crate) fn stop_peek(&self) {
        self.turn.fetch_add(1, Ordering::Relaxed);
    }

    /// Names matching `q` in `inner` and, with `deep`, in every folder below it. `hit` gets their paths; `go` false ends it.
    pub(crate) fn search(&self, inner: &str, hidden: bool, deep: bool, q: &crate::namequery::NameQuery, hit: &dyn Fn(Vec<String>), go: &dyn Fn() -> bool) {
        let dir = norm(inner);
        if !go() {
            return;
        }
        // (a folder the phone will not list, as Android/data, is passed over)
        let Ok(all) = self.ask(true, |s| self.children(s, &dir, false)) else { return };
        let seen = |n: &&Node| hidden || !n.entry.is_hidden();
        hit(all.iter().filter(seen).filter(|n| q.matches(&n.entry.name)).map(|n| join(&dir, &n.entry.name)).collect());
        if deep {
            for n in all.iter().filter(seen).filter(|n| n.entry.is_dir()) {
                self.search(&join(&dir, &n.entry.name), hidden, deep, q, hit, go);
            }
        }
    }

    /// The item at `inner`, as last listed.
    pub(crate) fn known(&self, inner: &str) -> Option<Entry> {
        let p = norm(inner);
        let (dir, name) = split(&p);
        lock(&self.seen).get(dir)?.iter().find(|n| norm(&n.entry.name) == name).map(|n| n.entry.clone())
    }

    /// `more`: told how many bytes came; false stops the copy.
    fn copy_one(&self, storage: &Storage, w: &Want, more: &dyn Fn(u64) -> bool) -> Mtp<()> {
        use std::io::Write as _;
        // under another name until it is whole: a copy cut short never looks like the file
        let part = w.dest.with_file_name(format!(".{}.part", w.dest.file_name().unwrap_or_default().to_string_lossy()));
        let write = || -> Mtp<()> {
            let mut out = std::io::BufWriter::with_capacity(1 << 20, std::fs::File::create(&part).map_err(io)?);
            let mut got = wait(TO_LIST, storage.download(w.node.handle, ByteRange::Full))?;
            let mut n = 0;
            while let Some(chunk) = wait(TO_LIST, async { got.next_chunk().await.transpose() })? {
                out.write_all(&chunk).map_err(io)?;
                n += chunk.len() as u64;
                if !more(chunk.len() as u64) {
                    let _ = block_on(got.cancel(DEFAULT_CANCEL_TIMEOUT));
                    return Err(mtp_rs::Error::Cancelled);
                }
            }
            if n != got.size() {
                return Err(mtp_rs::Error::invalid_data(format!("{}: {n} bytes of {}", w.node.entry.name, got.size())));
            }
            let file = out.into_inner().map_err(|e| io(e.into_error()))?;
            if w.node.entry.modified_ms > 0 {
                let _ = file.set_modified(UNIX_EPOCH + Duration::from_millis(w.node.entry.modified_ms as u64));
            }
            std::fs::rename(&part, &w.dest).map_err(io)
        };
        write().inspect_err(|_| {
            let _ = std::fs::remove_file(&part);
        })
    }

    /// Sends files and folders of this Mac into the folder `inner`; a name taken there becomes "name (2)". Nothing in the phone is
    /// replaced.
    pub(crate) fn send(&self, sources: &[PathBuf], inner: &str) -> Result<u64, ArchiveError> {
        let _one = lock(&self.copying);
        self.begin();
        let dir = norm(inner);
        for s in sources {
            self.total.fetch_add(size_of(s), Ordering::Relaxed);
        }
        let sent = self
            .ask(true, |s| {
                if dir.is_empty() {
                    return Err(mtp_rs::Error::AccessDenied);
                }
                let names: Vec<String> = self.children(s, &dir, true)?.iter().map(|n| norm(&n.entry.name).to_lowercase()).collect();
                Ok((self.folder(s, &dir)?, names))
            })
            .and_then(|(parent, mut names)| {
                let mut files = 0;
                for src in sources {
                    let name = free_name(&src.file_name().unwrap_or_default().to_string_lossy(), src.is_dir(), &names);
                    names.push(name.to_lowercase());
                    files += self.send_one(&dir, src, &name, parent)?;
                }
                Ok(files)
            });
        // (also when it stopped half way: what is there now is seen)
        lock(&self.seen).retain(|p, _| *p != dir);
        sent
    }

    /// `top`: a path in the storage it goes to. (Asked for one by one: between two files the phone can be browsed.)
    fn send_one(&self, top: &str, src: &Path, name: &str, parent: Option<ObjectHandle>) -> Result<u64, ArchiveError> {
        if self.stop.load(Ordering::Relaxed) {
            return Err(ArchiveError::Stopped);
        }
        let m = std::fs::metadata(src).map_err(|e| failed(io(e)))?;
        if m.is_dir() {
            let made = self.ask(false, |s| wait(TO_LIST, Self::storage(s, top)?.1.create_folder(parent, name)))?;
            let mut files = 0;
            let mut inside: Vec<_> = std::fs::read_dir(src).map_err(|e| failed(io(e)))?.flatten().map(|e| e.path()).filter(|p| !macs_own(p)).collect();
            inside.sort();
            for p in inside {
                let n: String = p.file_name().unwrap_or_default().to_string_lossy().nfc().collect();
                files += self.send_one(top, &p, &n, Some(made))?;
            }
            return Ok(files);
        }
        let mut what = NewObjectInfo::file(name, m.len());
        if let Some(secs) = m.modified().ok().and_then(|t| t.duration_since(UNIX_EPOCH).ok()).map(|d| d.as_secs() as i64)
            && let Some(d) = DateTime::from_unix_seconds(secs, local_offset(secs))
        {
            // (local time without its offset is what every Android understands)
            what = what.with_modified(DateTime::new(d.year, d.month, d.day, d.hour, d.minute, d.second).unwrap_or(d));
        }
        self.ask(false, |s| {
            let storage = Self::storage(s, top)?.1;
            let pieces = Pieces { file: std::fs::File::open(src).map_err(io)?, phone: self };
            let upload = async { Ok(storage.upload(parent, what.clone(), futures::stream::iter(pieces)).await) };
            self.wait_moving(upload)?.map(|_| 1).map_err(|e| {
                // what was sent of it stays in the phone under the file's name, as if it were whole (measured on a phone, 2026-12-23): taken
                // away. The name was free before this file was sent, so what has it now is this file.
                let left = e.partial.or_else(|| {
                    let there = wait(TO_LIST, storage.list_objects(parent)).ok()?;
                    there.iter().find(|o| !o.is_folder() && norm(&o.filename) == norm(name)).map(|o| o.handle)
                });
                if let Some(h) = left {
                    let _ = wait(TO_DO, storage.delete(h));
                }
                if self.stop.load(Ordering::Relaxed) { mtp_rs::Error::Cancelled } else { e.into() }
            })
        })
    }

    /// Waits as long as bytes go; [`TO_DO`] without any, and it is given up.
    fn wait_moving<T>(&self, work: impl Future<Output = Mtp<T>>) -> Mtp<T> {
        block_on(async {
            let mut work = pin!(work);
            loop {
                let before = self.done.load(Ordering::Relaxed);
                match select(work.as_mut(), futures_timer::Delay::new(Duration::from_secs(TO_DO))).await {
                    Either::Left((v, _)) => return v,
                    Either::Right(_) if self.done.load(Ordering::Relaxed) == before => return Err(mtp_rs::Error::Timeout),
                    Either::Right(_) => {}
                }
            }
        })
    }

    pub(crate) fn delete(&self, inner: &[String]) -> Result<u64, ArchiveError> {
        self.change(inner.iter().map(|p| split(&norm(p)).0.to_string()), |s| {
            for p in inner {
                let p = norm(p);
                // a storage is not a thing to delete
                if !p.contains('/') {
                    return Err(mtp_rs::Error::AccessDenied);
                }
                wait(TO_DO, Self::storage(s, &p)?.1.delete(self.at(s, &p)?.handle))?;
            }
            Ok(inner.len() as u64)
        })
    }

    pub(crate) fn rename(&self, from: &str, to: &str) -> Result<(), ArchiveError> {
        let from = norm(from);
        let dir = split(&from).0.to_string();
        self.change([dir.clone()].into_iter(), |s| {
            if !from.contains('/') {
                return Err(mtp_rs::Error::AccessDenied);
            }
            let to = norm(to);
            // (another item's name: Android would answer yes and leave two, or lose one)
            let me = self.at(s, &from)?;
            if self.children(s, &dir, false)?.iter().any(|n| n.handle != me.handle && norm(&n.entry.name).eq_ignore_ascii_case(&to)) {
                return Err(mtp_rs::Error::AlreadyExists);
            }
            wait(TO_LIST, Self::storage(s, &from)?.1.rename(me.handle, &to))
        })
    }

    /// Makes a folder in `inner`; a name taken becomes "name (2)". Returns the name it got.
    pub(crate) fn make_folder(&self, inner: &str, name: &str) -> Result<String, ArchiveError> {
        let dir = norm(inner);
        self.change([dir.clone()].into_iter(), |s| {
            if dir.is_empty() {
                return Err(mtp_rs::Error::AccessDenied);
            }
            let names: Vec<String> = self.children(s, &dir, true)?.iter().map(|n| norm(&n.entry.name).to_lowercase()).collect();
            let name = free_name(name, true, &names);
            wait(TO_LIST, Self::storage(s, &dir)?.1.create_folder(self.folder(s, &dir)?, &name))?;
            Ok(name)
        })
    }

    fn change<T>(&self, dirs: impl Iterator<Item = String>, f: impl Fn(&Session) -> Mtp<T>) -> Result<T, ArchiveError> {
        let done = self.ask(false, f);
        // a folder renamed or deleted takes what is known of its inside along
        let dirs: Vec<String> = dirs.collect();
        lock(&self.seen).retain(|p, _| !dirs.iter().any(|d| p == d || p.starts_with(&format!("{d}/"))));
        done
    }

    /// The small picture the phone keeps of a photo or a video.
    pub(crate) fn thumbnail(&self, inner: &str) -> Option<Vec<u8>> {
        let p = norm(inner);
        self.ask(true, |s| wait(TO_LIST, Self::storage(s, &p)?.1.thumbnail(self.at(s, &p)?.handle))).ok().filter(|b| !b.is_empty())
    }

    fn begin(&self) {
        self.done.store(0, Ordering::Relaxed);
        self.total.store(0, Ordering::Relaxed);
        self.stop.store(false, Ordering::Relaxed);
    }

    pub(crate) fn progress(&self) -> (u64, u64) {
        (self.done.load(Ordering::Relaxed), self.total.load(Ordering::Relaxed))
    }

    pub(crate) fn cancel(&self) {
        self.stop.store(true, Ordering::Relaxed);
    }
}

/// A file read a piece at a time, counted as it goes.
struct Pieces<'a> {
    file: std::fs::File,
    phone: &'a Phone,
}

impl Iterator for Pieces<'_> {
    type Item = std::io::Result<bytes::Bytes>;

    fn next(&mut self) -> Option<Self::Item> {
        use std::io::Read as _;
        if self.phone.stop.load(Ordering::Relaxed) {
            return Some(Err(std::io::ErrorKind::Interrupted.into()));
        }
        let mut piece = vec![0u8; 256 << 10];
        match self.file.read(&mut piece) {
            Ok(0) => None,
            Ok(n) => {
                piece.truncate(n);
                self.phone.done.fetch_add(n as u64, Ordering::Relaxed);
                Some(Ok(piece.into()))
            }
            Err(e) => Some(Err(e)),
        }
    }
}

/// What macOS keeps in folders for itself, of no use in a phone.
fn macs_own(p: &Path) -> bool {
    let n = p.file_name().unwrap_or_default().to_string_lossy();
    n == ".DS_Store" || n == ".localized" || n.starts_with("._")
}

fn size_of(p: &Path) -> u64 {
    match std::fs::metadata(p) {
        Ok(m) if m.is_dir() => std::fs::read_dir(p).map_or(0, |d| d.flatten().map(|e| e.path()).filter(|p| !macs_own(p)).map(|p| size_of(&p)).sum()),
        Ok(m) => m.len(),
        Err(_) => 0,
    }
}

/// `name`, or "name (2)", "name (3)"… when it is taken (`taken`: in lower case; Android's storage does not tell capitals apart).
fn free_name(name: &str, dir: bool, taken: &[String]) -> String {
    let name: String = name.nfc().collect();
    let (stem, ext) = match name.rsplit_once('.') {
        Some((s, e)) if !dir && !s.is_empty() => (s.to_string(), format!(".{e}")),
        _ => (name.clone(), String::new()),
    };
    let mut out = name;
    let mut n = 1;
    while taken.contains(&out.to_lowercase()) {
        n += 1;
        out = format!("{stem} ({n}){ext}");
    }
    out
}

/// A phone that is a folder of this Mac, to try all of it without one on the cable (the `virtual-phone` feature: never in the app
/// people get). Returns its id.
#[cfg(any(test, feature = "virtual-phone"))]
pub(crate) fn plug_in(name: &str, dir: &Path) -> String {
    use mtp_rs::virtual_device::{VirtualDeviceConfig, VirtualStorageConfig, register_virtual_device};
    let d = register_virtual_device(&VirtualDeviceConfig {
        manufacturer: "Test".into(),
        model: name.into(),
        serial: format!("virtual-{name}"),
        storages: vec![VirtualStorageConfig { description: "Internal shared storage".into(), capacity: 64 << 30, backing_dir: dir.into(), read_only: false }],
        ..Default::default()
    });
    format!("{:x}", d.location_id)
}

/// Development: makes the folder `dir` a phone. False in the app people get, which has no such thing.
#[uniffi::export]
pub fn try_phone(name: String, dir: String) -> bool {
    #[cfg(any(test, feature = "virtual-phone"))]
    return !plug_in(&name, Path::new(&dir)).is_empty();
    #[cfg(not(any(test, feature = "virtual-phone")))]
    {
        let _ = (name, dir);
        false
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::SortColumn;
    use crate::archive::Archive;

    fn scratch(what: &str) -> PathBuf {
        let d = std::env::temp_dir().join(format!("rf-phone-{what}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(&d).unwrap();
        d
    }

    fn names(a: &Archive, dir: &str) -> Vec<String> {
        a.prepare(dir.into()).unwrap();
        let f = a.folder(dir.into(), SortColumn::Name, true, true, false).unwrap();
        (0..f.count()).map(|r| f.item(r).unwrap().name).collect()
    }

    const TOP: &str = "Internal shared storage";

    #[test]
    fn a_phone_is_browsed_and_copied_both_ways() {
        let (dir, mac) = (scratch("dev"), scratch("mac"));
        std::fs::create_dir_all(dir.join("DCIM/Camera")).unwrap();
        std::fs::create_dir_all(dir.join("Músicas")).unwrap();
        let big: Vec<u8> = (0..3_000_000u32).map(|i| (i % 251) as u8).collect();
        std::fs::write(dir.join("DCIM/Camera/a.jpg"), &big).unwrap();
        std::fs::write(dir.join("DCIM/Camera/vazio.txt"), b"").unwrap();
        std::fs::write(dir.join("Músicas/canção.mp3"), b"abc").unwrap();
        let id = plug_in("Pixel Test", &dir);
        assert!(phones().iter().any(|p| p.id == id && p.name == "Pixel Test"));
        let a = Archive::phone(id, "/Phones/Pixel Test".into()).unwrap();
        assert!(a.is_phone() && a.is_editable() && !a.needs_password());
        assert_eq!(names(&a, ""), [TOP]);
        assert_eq!(names(&a, TOP), ["DCIM", "Músicas"]);
        assert_eq!(names(&a, &format!("{TOP}/DCIM/Camera")), ["a.jpg", "vazio.txt"]);
        // out: a folder with what is in it, and a name whose accents macOS wrote apart
        let music: String = format!("{TOP}/Músicas/canção.mp3").nfd().collect();
        assert_eq!(a.extract(vec![format!("{TOP}/DCIM"), music.clone()], mac.display().to_string()).unwrap(), 3);
        assert_eq!(std::fs::read(mac.join(TOP).join("DCIM/Camera/a.jpg")).unwrap(), big);
        assert_eq!(std::fs::read(mac.join(&music)).unwrap(), b"abc");
        assert_eq!(a.copied().done, 3_000_003);
        assert!(a.extract(vec![format!("{TOP}/não existe")], mac.display().to_string()).is_err());
        // in: a folder, and a name that is taken, which is not replaced
        let send = mac.join("Envio");
        std::fs::create_dir_all(send.join("dentro")).unwrap();
        std::fs::write(send.join("dentro/b.bin"), &big).unwrap();
        std::fs::write(send.join(".DS_Store"), b"x").unwrap();
        std::fs::write(mac.join("a.jpg"), b"other").unwrap();
        let camera = format!("{TOP}/DCIM/Camera");
        assert_eq!(a.add(vec![send.display().to_string(), mac.join("a.jpg").display().to_string()], camera.clone()).unwrap(), 2);
        assert_eq!(names(&a, &camera), ["Envio", "a (2).jpg", "a.jpg", "vazio.txt"]);
        assert_eq!(std::fs::read(dir.join("DCIM/Camera/a.jpg")).unwrap(), big);
        assert_eq!(std::fs::read(dir.join("DCIM/Camera/a (2).jpg")).unwrap(), b"other");
        assert_eq!(std::fs::read(dir.join("DCIM/Camera/Envio/dentro/b.bin")).unwrap(), big);
        assert!(!dir.join("DCIM/Camera/Envio/.DS_Store").exists());
        // a new folder, a new name, and out it goes
        assert_eq!(a.make_folder(camera.clone(), "Nova".into()).unwrap(), "Nova");
        assert_eq!(a.make_folder(camera.clone(), "nova".into()).unwrap(), "nova (2)");
        a.rename(format!("{camera}/Nova"), "Férias".into()).unwrap();
        assert!(a.rename(format!("{camera}/Férias"), "A.JPG".into()).is_err());
        assert!(dir.join("DCIM/Camera/Férias").is_dir());
        assert_eq!(a.delete(vec![format!("{camera}/Envio"), format!("{camera}/a (2).jpg")]).unwrap(), 2);
        assert!(!dir.join("DCIM/Camera/Envio").exists());
        assert_eq!(names(&a, &camera), ["Férias", "nova (2)", "a.jpg", "vazio.txt"]);
        // found by name, in one folder or in all, and one file taken aside for a preview
        let look = |dir: &str, q: &str, deep: bool| {
            let job = crate::search::SearchJob::in_phone(a.clone(), dir.into(), q.into(), false, deep);
            while !job.is_done() {
                std::thread::sleep(Duration::from_millis(5));
            }
            let f = a.found("results".into(), job.take(), SortColumn::Name, true, true, false);
            (0..f.count()).map(|r| f.child_path(r).unwrap()).collect::<Vec<_>>()
        };
        assert_eq!(look("", "cancao", true), [format!("/Phones/Pixel Test/{TOP}/Músicas/canção.mp3")]);
        assert_eq!(look(TOP, "*.jpg", false).len(), 0);
        assert_eq!(look(TOP, "*.jpg", true), [format!("/Phones/Pixel Test/{camera}/a.jpg")]);
        a.peek(format!("{camera}/a.jpg"), mac.join("olhada.jpg").display().to_string(), 10_000_000).unwrap();
        assert_eq!(std::fs::read(mac.join("olhada.jpg")).unwrap(), big);
        assert!(a.peek(format!("{camera}/a.jpg"), mac.join("outra.jpg").display().to_string(), 1000).is_err() && !mac.join("outra.jpg").exists());
        assert_eq!((a.item_count(camera.clone()), a.item_count(format!("{TOP}/nada"))), (Some(4), None));
        // the storages themselves are not to be touched
        assert!(a.delete(vec![TOP.into()]).is_err() && a.add(vec![mac.join("a.jpg").display().to_string()], String::new()).is_err());
        let _ = std::fs::remove_dir_all(&dir);
        let _ = std::fs::remove_dir_all(&mac);
    }

    /// A real phone on the cable, only read (cargo test --release -- --ignored a_real_phone --nocapture; RF_PHONE_DIR=DCIM/Camera): what
    /// it says of itself, its storages, and how much is in a folder.
    #[test]
    #[ignore]
    fn a_real_phone_is_read() {
        for p in phones() {
            eprintln!("{p:?}");
            let t = std::time::Instant::now();
            let s = match connect(&p.id) {
                Ok(s) => s,
                Err(e) => {
                    eprintln!("  not opened: {e:?}");
                    continue;
                }
            };
            eprintln!("  opened in {:?}: {:?}", t.elapsed(), s.device.device_info());
            eprintln!("  {:?}", s.device.capabilities());
            for (name, st) in &s.storages {
                eprintln!("  storage {name:?}: {:?}", st.info());
                let t = std::time::Instant::now();
                match block_on(st.collect_objects(None)) {
                    Ok(c) => eprintln!("    top: {} objects, {} skipped, {} folders, {:?}", c.objects.len(), c.skipped.len(), c.objects.iter().filter(|o| o.is_folder()).count(), t.elapsed()),
                    Err(e) => eprintln!("    top: {e:?} after {:?}", t.elapsed()),
                }
                for o in block_on(st.list_objects(None)).unwrap_or_default().iter().filter(|o| o.is_folder()) {
                    let t = std::time::Instant::now();
                    match block_on(st.list_objects(Some(o.handle))) {
                        Ok(c) => eprintln!("      {}: {} ({} hidden), {:?}", o.filename, c.len(), c.iter().filter(|o| o.filename.starts_with('.')).count(), t.elapsed()),
                        Err(e) => eprintln!("      {}: {e:?}", o.filename),
                    }
                }
            }
        }
    }

    /// A real phone, written to (RF_PHONE_WRITE=<a folder of it that takes a test folder, "Internal shared storage/Download">, cargo test
    /// --release -- --ignored a_real_phone_is_written --nocapture): photos read with their small pictures, then everything done in a
    /// folder of the test's own, which is the only thing deleted.
    #[test]
    #[ignore]
    fn a_real_phone_is_written() {
        let Ok(place) = std::env::var("RF_PHONE_WRITE") else { return };
        let mac = scratch("real");
        let a = Archive::phone(phones()[0].id.clone(), "/Phones/x".into()).unwrap();
        let since = std::time::Instant::now;
        let rate = |n: u64, t: std::time::Instant| format!("{:.1} MB, {:.1} MB/s", n as f64 / 1e6, n as f64 / 1e6 / t.elapsed().as_secs_f64());
        // photos: the first of the camera's folder
        if let Ok(camera) = std::env::var("RF_PHONE_DIR") {
            a.prepare(camera.clone()).unwrap();
            let f = a.folder(camera.clone(), SortColumn::Name, true, true, false).unwrap();
            let pick: Vec<_> = (0..f.count()).filter_map(|r| f.item(r)).filter(|i| ["jpg", "mp4"].contains(&i.ext.as_str())).take(8).collect();
            let t = since();
            let small: Vec<usize> = pick.iter().map(|i| a.thumbnail(format!("{camera}/{}", i.name)).map_or(0, |b| b.len())).collect();
            eprintln!("  {} in the folder; small pictures of {}: {small:?} bytes, {:?}", f.count(), pick.len(), t.elapsed());
            let t = since();
            let n = a.extract(pick.iter().map(|i| format!("{camera}/{}", i.name)).collect(), mac.display().to_string()).unwrap();
            eprintln!("  copied {n}: {}", rate(a.copied().done, t));
            for i in &pick {
                let m = std::fs::metadata(mac.join(&camera).join(&i.name)).unwrap();
                assert_eq!(m.len(), i.size);
                let there = m.modified().unwrap().duration_since(UNIX_EPOCH).unwrap().as_millis() as i64;
                assert!((there - i.modified_ms).abs() < 2000 || i.modified_ms == 0);
            }
        }
        // (what an earlier run that failed left there)
        for old in names(&a, &place).iter().filter(|n| n.starts_with("rfp-teste-")) {
            eprintln!("  taken away: {old}");
            a.delete(vec![format!("{place}/{old}")]).unwrap();
        }
        let name = a.make_folder(place.clone(), format!("rfp-teste-{}", std::process::id())).unwrap();
        let mine = format!("{place}/{name}");
        let big: Vec<u8> = (0..60_000_000u32).map(|i| (i.wrapping_mul(2654435761) >> 13) as u8).collect();
        std::fs::write(mac.join("grande.bin"), &big).unwrap();
        std::fs::write(mac.join("canção.txt"), "olá").unwrap();
        let send = |n: &str| mac.join(n).display().to_string();
        let t = since();
        assert_eq!(a.add(vec![send("grande.bin"), send("canção.txt")], mine.clone()).unwrap(), 2);
        eprintln!("  sent: {}", rate(big.len() as u64, t));
        assert_eq!(a.add(vec![send("canção.txt")], mine.clone()).unwrap(), 1);
        assert_eq!(names(&a, &mine), ["canção (2).txt", "canção.txt", "grande.bin"]);
        a.rename(format!("{mine}/canção (2).txt"), "Férias é aqui.txt".into()).unwrap();
        a.delete(vec![format!("{mine}/canção.txt")]).unwrap();
        assert_eq!(names(&a, &mine), ["Férias é aqui.txt", "grande.bin"]);
        let back = mac.join("volta");
        let t = since();
        assert_eq!(a.extract(vec![mine.clone()], back.display().to_string()).unwrap(), 2);
        eprintln!("  back: {}", rate(big.len() as u64, t));
        assert!(std::fs::read(back.join(&mine).join("grande.bin")).unwrap() == big);
        assert_eq!(std::fs::read(back.join(&mine).join("Férias é aqui.txt")).unwrap(), "olá".as_bytes());
        // stopped half way, out and in: nothing is left of it, and the phone goes on answering
        for out in [true, false] {
            let stopper = a.clone();
            let h = std::thread::spawn(move || {
                while stopper.copied().done < 5_000_000 || stopper.copied().done > 50_000_000 {
                    std::thread::sleep(Duration::from_millis(5));
                }
                stopper.stop_copy();
            });
            let t = since();
            let r = if out { a.extract(vec![format!("{mine}/grande.bin")], mac.join("parado").display().to_string()) } else { a.add(vec![send("grande.bin")], mine.clone()) };
            h.join().unwrap();
            eprintln!("  stopped ({}): {r:?}, {:?}", if out { "out" } else { "in" }, t.elapsed());
            assert!(matches!(r, Err(ArchiveError::Stopped)));
        }
        assert_eq!(std::fs::read_dir(mac.join("parado").join(&mine)).unwrap().count(), 0);
        assert_eq!(names(&a, &mine), ["Férias é aqui.txt", "grande.bin"]);
        a.delete(vec![mine.clone()]).unwrap();
        assert!(!names(&a, &place).contains(&name));
        let _ = std::fs::remove_dir_all(&mac);
        eprintln!("  the test's folder is gone from the phone");
    }

    /// A real phone, only read: folders listed (RF_PHONE_DIR="…/DCIM|…/DCIM/Screenshots"), a search in all of it (RF_PHONE_FIND), and the
    /// first files of the last folder taken for a preview, timed. The talk is ended whole.
    #[test]
    #[ignore]
    fn a_real_phone_lists() {
        let Ok(dirs) = std::env::var("RF_PHONE_DIR") else { return };
        let found = phones();
        let Some(first) = found.first() else { return eprintln!("  no phone in file transfer mode") };
        let t = std::time::Instant::now();
        let p = match Phone::open(&first.id) {
            Ok(p) => p,
            Err(e) => return eprintln!("  not opened: {e:?}, {:?}", t.elapsed()),
        };
        eprintln!("  opened, {:?}", t.elapsed());
        for d in dirs.split('|') {
            let t = std::time::Instant::now();
            let r = p.list(d).map(|_| p.entries(d).map_or(0, |e| e.len()));
            eprintln!("  list {}: {r:?}, {:?}", d.rsplit('/').next().unwrap_or(d), t.elapsed());
        }
        let last = dirs.rsplit('|').next().unwrap_or_default();
        let files = p.entries(last).unwrap_or_default();
        for e in files.iter().filter(|e| !e.is_dir()).take(3) {
            let to = std::env::temp_dir().join(format!("rfp-peek-{}", std::process::id()));
            let t = std::time::Instant::now();
            let r = p.peek(&join(last, &e.name), &to, 100 << 20);
            let same = std::fs::metadata(&to).map(|m| m.len() == e.size);
            eprintln!("  preview of {} bytes: {r:?}, whole: {same:?}, {:?}", e.size, t.elapsed());
            let _ = std::fs::remove_file(&to);
        }
        if let Ok(words) = std::env::var("RF_PHONE_FIND") {
            for w in words.split('|') {
                let (n, t) = (std::cell::Cell::new(0), std::time::Instant::now());
                let q = crate::namequery::NameQuery::parse(w);
                p.search("", false, true, &q, &|h| n.set(n.get() + h.len()), &|| t.elapsed() < Duration::from_secs(40));
                eprintln!("  search {w}: {} found, {:?}", n.get(), t.elapsed());
            }
        }
        close_phones();
    }

    #[test]
    fn names_are_not_taken_twice() {
        let taken = ["foto.jpg".to_string(), "foto (2).jpg".into(), "v1.0".into()];
        assert_eq!(free_name("Foto.jpg", false, &taken), "Foto (3).jpg");
        assert_eq!(free_name("v1.0", true, &taken), "v1.0 (2)");
        assert_eq!(free_name("nova.jpg", false, &taken), "nova.jpg");
        assert_eq!(join("a", "b"), "a/b");
        assert_eq!(split("a/b/c"), ("a/b", "c"));
    }
}
