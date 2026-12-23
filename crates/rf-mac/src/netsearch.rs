//! Krenaktron fork: the NTFS disks of other computers of the local network, searched through their RustFilesPlus Server
//! (`crates/rfp-server`). A disk that is not on this Mac cannot have its MFT read here; the server reads it where it is and
//! answers searches. Each hit is turned into the path of the same file under the computer's share mounted on this Mac
//! (D:\Projects\logo.psd → /Volumes/Data/Projects/logo.psd), so opening, Quick Look, dragging and copying work as for
//! any file: the file itself always comes through the share, with Windows' own password.

use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::{Arc, Mutex};

use rf_core::entry::{Entry, EntryKind, attrs};

use crate::netfolders::{from_windows, to_windows};
use crate::netfolders::Line;
use crate::netproto::{self, Client, KeepAwake, Listing, Place, SearchAsk, View, WireHit};
use crate::ntfsindex::{Exclusions, NtfsError};

/// A disk of a server, as the settings list it.
#[derive(uniffi::Record, Debug, Clone, PartialEq)]
pub struct NetVolume {
    /// "D:"
    pub letter: String,
    pub label: String,
    pub files: u64,
    pub folders: u64,
    /// "ready", "reading" or what went wrong.
    pub state: String,
    /// The shares that show this disk (or a folder of it): their names.
    pub shares: Vec<String>,
    /// The other shares that lead to it through a folder of theirs (a junction).
    pub through: Vec<String>,
}

/// What `refresh` learned of a server.
#[derive(uniffi::Record, Debug, Clone, PartialEq)]
pub struct NetStatus {
    pub volumes: Vec<NetVolume>,
    /// The disks the server keeps awake ("D:"), and how often.
    pub keep_awake: Vec<String>,
    pub keep_awake_seconds: u64,
}

#[derive(uniffi::Object)]
pub struct NetServer {
    address: String,
    pairing: String,
    client: Mutex<Option<Client>>,
    listing: Mutex<Listing>,
    /// Share name → where it is mounted on this Mac ("Data" → "/Volumes/Data").
    mounts: Mutex<HashMap<String, String>>,
    /// The shares left out of the search (by name).
    off: Mutex<Vec<String>>,
    last_error: Mutex<Option<String>>,
    /// Connections of their own for opening folders and for counting what is in them (netfolders.rs).
    folders: Mutex<Line>,
    counts: Mutex<Line>,
    tags: Mutex<Line>,
    /// Files macOS cannot open through a share: for thumbnails, and for the preview pane.
    files: [Mutex<Line>; 2],
    /// The mounts known to be (or not to be) this computer's shares (netfolders.rs).
    proven: Mutex<HashMap<String, bool>>,
}

/// "192.168.1.20" → "192.168.1.20:47800"; an address that already says its port is kept.
fn with_port(address: &str) -> String {
    let a = address.trim();
    let has_port = a.rsplit_once(':').is_some_and(|(host, port)| !host.is_empty() && !host.ends_with(':') && port.parse::<u16>().is_ok());
    if has_port { a.to_string() } else { format!("{a}:{}", netproto::PORT) }
}

/// A folder of the computer seen from this Mac: `at` on its disk, opened here at `base`. `led`: reached through a folder that
/// leads elsewhere (a junction), not straight in the share.
#[derive(Debug, Clone, PartialEq)]
struct Seen {
    base: String,
    at: Place,
    led: bool,
}

/// Where a hit's folder `dir` of volume `letter` is on this Mac: in the place that shows it, straight in a share before one
/// reached through a folder that leads elsewhere, then the deepest. `None` when none shows it: the Mac could not open it.
fn local_dir(seen: &[Seen], letter: &str, dir: &str) -> Option<String> {
    let s = seen.iter().filter(|s| s.at.holds(letter, dir)).max_by_key(|s| (!s.led, s.at.d.len()))?;
    // the names as macOS gives them: once it has listed a folder of a share, it opens the names in it in that form only
    Some(format!("{}{}", s.base.trim_end_matches('/'), from_windows(&dir[s.at.d.len()..])))
}

/// What a search looks in: the folder of each share searched, or the part of it that is inside `under` (a folder of this Mac).
fn places(listing: &Listing, mounts: &HashMap<String, String>, off: &[String], under: Option<&str>) -> Vec<Seen> {
    let inside = |a: &str, b: &str| a == b || (a.starts_with(b) && a.as_bytes().get(b.len()) == Some(&b'/'));
    let under = under.map(from_windows);
    listing
        .shares
        .iter()
        .filter(|s| !off.iter().any(|o| o.eq_ignore_ascii_case(&s.name)))
        .filter_map(|s| {
            // compared as macOS gives names; asked as Windows has them (an accent with its letter, 2026-12-23)
            let base = mounts.get(&s.name).cloned().unwrap_or_else(|| format!("/Volumes/{}", s.name));
            let base = from_windows(base.trim_end_matches('/'));
            let base = base.as_str();
            let below = match under.as_deref().map(|u| u.trim_end_matches('/')) {
                Some(u) if inside(base, u) || u.is_empty() => "",
                Some(u) if inside(u, base) => &u[base.len()..],
                Some(_) => return None,
                None => "",
            };
            Some(Seen { base: format!("{base}{below}"), at: Place { v: s.letter.clone(), d: format!("{}{}", s.inside, to_windows(below)) }, led: false })
        })
        .collect()
}

/// A place searched and, as the server says, where the folders in it that lead elsewhere go. The same rule for every share
/// and every folder: a share made only of junctions is searched as any other (owner, 2026-12-23).
fn seen_from(place: &Seen, views: Vec<View>) -> Vec<Seen> {
    views.into_iter().map(|w| Seen { base: format!("{}{}", place.base, from_windows(&w.at)), led: !w.at.is_empty(), at: w.place() }).collect()
}

impl NetServer {
    /// The computer's shares and where they are on this Mac, for `f`.
    pub(crate) fn with_places<T>(&self, f: impl FnOnce(&Listing, &HashMap<String, String>) -> T) -> T {
        let listing = self.listing.lock().unwrap_or_else(|e| e.into_inner());
        let mounts = self.mounts.lock().unwrap_or_else(|e| e.into_inner());
        f(&listing, &mounts)
    }

    pub(crate) fn folder_line<T>(&self, f: impl FnOnce(&mut Line, &str, &str) -> T) -> T {
        f(&mut self.folders.lock().unwrap_or_else(|e| e.into_inner()), &with_port(&self.address), &self.pairing)
    }

    pub(crate) fn count_line<T>(&self, f: impl FnOnce(&mut Line, &str, &str) -> T) -> T {
        f(&mut self.counts.lock().unwrap_or_else(|e| e.into_inner()), &with_port(&self.address), &self.pairing)
    }

    pub(crate) fn with_proven<T>(&self, f: impl FnOnce(&mut HashMap<String, bool>) -> T) -> T {
        f(&mut self.proven.lock().unwrap_or_else(|e| e.into_inner()))
    }

    pub(crate) fn tags_line<T>(&self, f: impl FnOnce(&mut Line, &str, &str) -> T) -> T {
        f(&mut self.tags.lock().unwrap_or_else(|e| e.into_inner()), &with_port(&self.address), &self.pairing)
    }

    pub(crate) fn file_line<T>(&self, look: bool, f: impl FnOnce(&mut Line, &str, &str) -> T) -> T {
        f(&mut self.files[look as usize].lock().unwrap_or_else(|e| e.into_inner()), &with_port(&self.address), &self.pairing)
    }

    /// Runs `f` on a connection, connecting first when there is none; a connection that broke (the PC restarted, the Mac
    /// slept) is made again once.
    fn with_client<T>(&self, f: impl Fn(&mut Client) -> std::io::Result<T>) -> Result<T, NtfsError> {
        let mut slot = self.client.lock().unwrap_or_else(|e| e.into_inner());
        for attempt in 0..2 {
            if slot.is_none() {
                match Client::connect(&with_port(&self.address), &self.pairing) {
                    Ok(c) => *slot = Some(c),
                    Err(e) => return Err(self.failed(e)),
                }
            }
            let Some(c) = slot.as_mut() else { continue };
            match f(c) {
                Ok(v) => {
                    *self.last_error.lock().unwrap_or_else(|e| e.into_inner()) = None;
                    return Ok(v);
                }
                Err(e) => {
                    *slot = None;
                    if attempt == 1 {
                        return Err(self.failed(e));
                    }
                }
            }
        }
        Err(NtfsError::Failed { message: "no connection".into() })
    }

    fn failed(&self, e: std::io::Error) -> NtfsError {
        let message = e.to_string();
        *self.last_error.lock().unwrap_or_else(|e| e.into_inner()) = Some(message.clone());
        NtfsError::Failed { message }
    }

    /// The hits of `q` on this server, each with its folder on this Mac. Hits outside every share are left out (the Mac
    /// could not open them), and so is what `x` excludes.
    pub(crate) fn hits(&self, q: &str, under: Option<&str>, subfolders: bool, show_hidden: bool, x: &Exclusions) -> Vec<(PathBuf, Entry)> {
        self.found(q, under, subfolders, show_hidden, x, false).unwrap_or_default()
    }

    /// Its hits for the magnifier looking everywhere (search.rs): in every share connected, the ones left out of ⚡ too. `None`
    /// when the server does not answer.
    pub(crate) fn paths(&self, q: &str, show_hidden: bool) -> Option<Vec<String>> {
        let found = self.found(q, None, true, show_hidden, &Exclusions::parse(&[]), true)?;
        Some(found.into_iter().map(|(d, e)| d.join(&*e.name).display().to_string()).collect())
    }

    /// Where its shares connected are mounted.
    pub(crate) fn mounted(&self) -> Vec<String> {
        self.mounts.lock().unwrap_or_else(|e| e.into_inner()).values().cloned().collect()
    }

    fn found(&self, q: &str, under: Option<&str>, subfolders: bool, show_hidden: bool, x: &Exclusions, every_share: bool) -> Option<Vec<(PathBuf, Entry)>> {
        let searched = {
            let listing = self.listing.lock().unwrap_or_else(|e| e.into_inner());
            let mounts = self.mounts.lock().unwrap_or_else(|e| e.into_inner());
            let off = self.off.lock().unwrap_or_else(|e| e.into_inner());
            // every share: the connected ones, whatever is unchecked for ⚡
            let away: Vec<String> = listing.shares.iter().map(|s| s.name.clone()).filter(|n| !mounts.contains_key(n)).collect();
            places(&listing, &mounts, if every_share { &away } else { &off }, under)
        };
        // nothing of this computer is searched (an empty list would ask for everything)
        if searched.is_empty() {
            return Some(Vec::new());
        }
        let Ok(seen) = self.with_client(|c| {
            let mut all = Vec::new();
            for p in &searched {
                all.extend(seen_from(p, c.links(&p.at)?));
            }
            Ok(all)
        }) else {
            return None;
        };
        let direct = under.is_some() && !subfolders;
        let within = seen.iter().filter(|s| !direct || !s.led).map(|s| s.at.clone()).collect();
        let ask = SearchAsk { q: q.to_string(), hidden: show_hidden, offset: 0, limit: 0, within, direct };
        // the server reads the journals of the disks searched first: a file renamed or deleted a moment ago shows as it is now
        let letters: Vec<String> = {
            let mut l: Vec<String> = ask.within.iter().map(|p| p.v.to_ascii_uppercase()).collect();
            l.sort();
            l.dedup();
            l
        };
        let Ok((_, found)) = self.with_client(|c| {
            c.sync(&letters)?;
            c.search(&ask)
        }) else {
            return None;
        };
        let mut out = Vec::with_capacity(found.len());
        // each folder worked out once: where it is on this Mac, and whether an exclusion leaves it out
        let mut dirs: HashMap<(String, String), Option<(String, bool)>> = HashMap::new();
        let under = under.map(from_windows);
        for WireHit { v, d, n, f, s, m, h } in found {
            let n = from_windows(&n);
            let known = dirs.entry((v.clone(), d.clone())).or_insert_with(|| {
                let dir = local_dir(&seen, &v, &d)?;
                let left_out = !x.is_empty() && (x.path_out(&dir) || d.split('/').any(|c| !c.is_empty() && x.name_out(c)));
                Some((dir, left_out))
            });
            let Some((dir, left_out)) = known.clone() else { continue };
            if left_out || (!x.is_empty() && (x.name_out(&n) || x.path_out(&format!("{dir}/{n}")))) {
                continue;
            }
            if let Some(u) = under.as_deref() {
                if direct && dir != u {
                    continue; // a server from before `direct` sends the folders below too
                }
                if !(dir == u || (dir.starts_with(u) && dir.as_bytes().get(u.len()) == Some(&b'/'))) {
                    continue;
                }
            }
            let mut a = 0;
            if h {
                a |= attrs::HIDDEN;
            }
            if f {
                a |= attrs::DIRECTORY;
            }
            let kind = if f { EntryKind::Dir } else { EntryKind::File };
            out.push((PathBuf::from(dir), Entry::new(&n, kind, if f { 0 } else { s }, m, 0, a)));
        }
        Some(out)
    }
}

/// Pairs with the RustFilesPlus Server at `address` through its share `share`, mounted on this Mac at `mount`: the server
/// asks for a piece of one of the share's files, read here through the share (proof that this Mac has the Windows
/// password). The answer is the pairing code to keep in the Keychain. Waits on the network: call it off the main thread.
#[uniffi::export]
pub fn net_pair(address: String, share: String, mount: String) -> Result<String, NtfsError> {
    use std::io::{Read, Seek, SeekFrom};
    netproto::pair(&with_port(&address), &share, |ch| {
        let mut f = std::fs::File::open(format!("{}{}", mount.trim_end_matches('/'), ch.path))?;
        f.seek(SeekFrom::Start(ch.offset))?;
        let mut piece = vec![0u8; ch.len as usize];
        f.read_exact(&mut piece)?;
        Ok(piece)
    })
    .map_err(|e| NtfsError::Failed { message: e.to_string() })
}

#[uniffi::export]
impl NetServer {
    /// A server at `address` ("192.168.1.20", or with ":port") with its pairing code. Nothing is asked until `refresh`.
    #[uniffi::constructor]
    pub fn new(address: String, pairing: String) -> Arc<Self> {
        let s = Arc::new(NetServer {
            address,
            pairing,
            client: Mutex::new(None),
            listing: Mutex::new(Listing::default()),
            mounts: Mutex::new(HashMap::new()),
            off: Mutex::new(Vec::new()),
            last_error: Mutex::new(None),
            folders: Default::default(),
            counts: Default::default(),
            tags: Default::default(),
            files: Default::default(),
            proven: Default::default(),
        });
        crate::netfolders::add(&s);
        s
    }

    pub fn address(&self) -> String {
        self.address.clone()
    }

    /// Asks the server for its disks, shares and keep-awake choice. Waits on the network: call it off the main thread.
    pub fn refresh(&self) -> Result<NetStatus, NtfsError> {
        let (listing, keep, seen) = self.with_client(|c| {
            let listing = c.volumes()?;
            let mut seen = Vec::new();
            for s in &listing.shares {
                seen.push((s.name.clone(), c.links(&Place { v: s.letter.clone(), d: s.inside.clone() })?));
            }
            Ok((listing, c.keep_awake(None)?, seen))
        })?;
        *self.listing.lock().unwrap_or_else(|e| e.into_inner()) = listing.clone();
        let volumes = listing
            .volumes
            .iter()
            .map(|v| NetVolume {
                letter: v.letter.clone(),
                label: v.label.clone(),
                files: v.files,
                folders: v.folders,
                state: v.state.clone(),
                shares: listing.shares.iter().filter(|s| s.letter.eq_ignore_ascii_case(&v.letter)).map(|s| s.name.clone()).collect(),
                through: listing
                    .shares
                    .iter()
                    .filter(|s| !s.letter.eq_ignore_ascii_case(&v.letter))
                    .filter(|s| seen.iter().any(|(n, to)| *n == s.name && to.iter().any(|w| w.v.eq_ignore_ascii_case(&v.letter))))
                    .map(|s| s.name.clone())
                    .collect(),
            })
            .collect();
        Ok(NetStatus { volumes, keep_awake: keep.letters, keep_awake_seconds: keep.seconds })
    }

    /// Where this Mac has the server's shares mounted: share name → mount path.
    pub fn set_mounts(&self, mounts: HashMap<String, String>) {
        let mut now = self.mounts.lock().unwrap_or_else(|e| e.into_inner());
        // something was connected or ejected: what is mounted there is looked at again
        if *now != mounts {
            self.with_proven(|p| p.clear());
            *now = mounts;
        }
    }

    /// The shares left out of the search, by name ("Archive").
    pub fn set_off_shares(&self, shares: Vec<String>) {
        *self.off.lock().unwrap_or_else(|e| e.into_inner()) = shares;
    }

    /// Chooses the disks the server keeps awake (none: off). The answer is what the server saved.
    pub fn set_keep_awake(&self, letters: Vec<String>, seconds: u64) -> Result<NetStatus, NtfsError> {
        let k = KeepAwake { letters, seconds };
        self.with_client(|c| c.keep_awake(Some(&k)))?;
        self.refresh()
    }

    /// What went wrong the last time, if it did.
    pub fn last_error(&self) -> Option<String> {
        self.last_error.lock().unwrap_or_else(|e| e.into_inner()).clone()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::netproto::ShareInfo;

    fn listing() -> Listing {
        let share = |name: &str, letter: &str, inside: &str| ShareInfo { name: name.into(), letter: letter.into(), inside: inside.into() };
        Listing {
            volumes: Vec::new(),
            shares: vec![share("Data", "D:", ""), share("Shared", "C:", "/Shared"), share("Fotos", "D:", "/Fotos")],
        }
    }

    #[test]
    fn hits_land_under_the_share_that_shows_them() {
        let l = listing();
        let m = HashMap::from([("Data".to_string(), "/Volumes/Data".to_string()), ("Fotos".to_string(), "/Volumes/Fotos-1".to_string())]);
        let dir = |off: &[String], under: Option<&str>, v: &str, d: &str| local_dir(&places(&l, &m, off, under), v, d);
        assert_eq!(dir(&[], None, "D:", "/Projetos/x").as_deref(), Some("/Volumes/Data/Projetos/x"));
        assert_eq!(dir(&[], None, "D:", "").as_deref(), Some("/Volumes/Data"));
        // the deepest share wins, and Windows names are compared without case
        assert_eq!(dir(&[], None, "D:", "/fotos/2024").as_deref(), Some("/Volumes/Fotos-1/2024"));
        // a share not mounted: where the Finder would mount it
        assert_eq!(dir(&[], None, "c:", "/Shared/a").as_deref(), Some("/Volumes/Shared/a"));
        // outside every share: the Mac could not open it
        assert_eq!(dir(&[], None, "C:", "/Windows"), None);
        assert_eq!(dir(&[], None, "C:", "/Shared2"), None);
        // a share left out: its hits go to another share that shows them, or nowhere
        assert_eq!(dir(&["fotos".into()], None, "D:", "/Fotos/2024").as_deref(), Some("/Volumes/Data/Fotos/2024"));
        assert_eq!(dir(&["Data".into()], None, "D:", "/Projetos"), None);
        // in one folder: its files stay under that folder, though another share shows them too
        assert_eq!(dir(&[], Some("/Volumes/Data/Fotos"), "D:", "/Fotos/2024").as_deref(), Some("/Volumes/Data/Fotos/2024"));
    }

    #[test]
    fn a_folder_that_leads_elsewhere_shows_its_files_in_the_share() {
        let l = listing();
        let m = HashMap::from([("Data".to_string(), "/Volumes/Data".to_string()), ("Shared".to_string(), "/Volumes/Shared".to_string())]);
        let view = |at: &str, v: &str, d: &str| View { at: at.into(), v: v.into(), d: d.into() };
        let views = || vec![view("", "C:", "/Shared"), view("/Home", "C:", "/Users/me"), view("/Disk D", "D:", ""), view("/Disk E", "E:", "")];
        // only that share connected: everything it leads to is found in it
        let only = ["data".to_string(), "fotos".to_string()];
        let seen: Vec<_> = places(&l, &m, &only, None).iter().flat_map(|p| seen_from(p, views())).collect();
        assert_eq!(local_dir(&seen, "E:", "/a/b").as_deref(), Some("/Volumes/Shared/Disk E/a/b"));
        assert_eq!(local_dir(&seen, "C:", "/users/me").as_deref(), Some("/Volumes/Shared/Home"));
        assert_eq!(local_dir(&seen, "D:", "/x").as_deref(), Some("/Volumes/Shared/Disk D/x"));
        assert_eq!(local_dir(&seen, "C:", "/Users/other"), None);
        // the disk's own share connected too: each file once, straight in that share
        let mut both = seen.clone();
        both.push(Seen { base: "/Volumes/Data".into(), at: Place { v: "D:".into(), d: "".into() }, led: false });
        assert_eq!(local_dir(&both, "D:", "/x").as_deref(), Some("/Volumes/Data/x"));
        // one of those folders searched: the server gives its real address
        let p = &places(&l, &m, &only, Some("/Volumes/Shared/Disk E/a"))[0];
        assert_eq!(p.at, Place { v: "C:".into(), d: "/Shared/Disk E/a".into() });
        assert_eq!(local_dir(&seen_from(p, vec![view("", "E:", "/a")]), "E:", "/a/b").as_deref(), Some("/Volumes/Shared/Disk E/a/b"));
    }

    #[test]
    fn a_search_asks_only_for_the_shares_searched() {
        let l = listing();
        let m = HashMap::from([("Data".to_string(), "/Volumes/Data".to_string()), ("Shared".to_string(), "/Volumes/Shared-1".to_string())]);
        let p = |v: &str, d: &str| Place { v: v.into(), d: d.into() };
        let off = vec!["fotos".to_string()];
        let places = |l: &Listing, m: &HashMap<String, String>, off: &[String], under: Option<&str>| -> Vec<Place> { places(l, m, off, under).into_iter().map(|s| s.at).collect() };
        assert_eq!(places(&l, &m, &off, None), [p("D:", ""), p("C:", "/Shared")]);
        assert_eq!(places(&l, &m, &off, Some("/Volumes")), [p("D:", ""), p("C:", "/Shared")]);
        assert_eq!(places(&l, &m, &off, Some("/Volumes/Shared-1/a/")), [p("C:", "/Shared/a")]);
        assert_eq!(places(&l, &m, &off, Some("/Volumes/Data")), [p("D:", "")]);
        assert!(places(&l, &m, &off, Some("/Users/me")).is_empty());
        assert!(places(&l, &m, &["Data".into(), "Shared".into(), "Fotos".into()], None).is_empty());
        // a folder with accents: macOS keeps them apart from their letters, Windows together; asked and shown each in its own
        let (mac, win) = ("/Volumes/Data/Criac\u{327}a\u{303}o", "/Cria\u{e7}\u{e3}o");
        for given in [mac.to_string(), format!("/Volumes/Data{win}")] {
            let seen = super::places(&l, &m, &off, Some(&given));
            assert_eq!(seen, [Seen { base: mac.into(), at: p("D:", win), led: false }]);
            assert_eq!(local_dir(&seen, "D:", &format!("{win}/\u{e9}")), Some(format!("{mac}/e\u{301}")));
        }
        // the server's side of it
        assert!(p("D:", "").holds("d:", "/x"));
        assert!(p("C:", "/Shared").holds("C:", "/shared/a") && p("C:", "/Shared").holds("C:", "/Shared"));
        assert!(!p("C:", "/Shared").holds("C:", "/Shared2") && !p("C:", "/Shared").holds("D:", "/Shared") && !p("C:", "/Shared").holds("C:", ""));
    }

    /// A real server (RFP_SERVER=192.168.1.20 RFP_PAIRING=rfp1:… cargo test --release -- --ignored netsearch): its disks, and a
    /// search through the same function the app calls.
    #[test]
    #[ignore]
    fn a_real_server_is_searched() {
        let (Ok(addr), Ok(code)) = (std::env::var("RFP_SERVER"), std::env::var("RFP_PAIRING")) else { return };
        let s = NetServer::new(addr, code);
        let st = s.refresh().unwrap();
        for v in &st.volumes {
            eprintln!("{} {} {} files {:?} {}", v.letter, v.label, v.files, v.shares, v.state);
        }
        eprintln!("keep awake {:?} every {} s", st.keep_awake, st.keep_awake_seconds);
        // the shares searched: the ones named in RFP_MOUNTS ("Data=/Volumes/Data;…"), all when it is not given
        if let Ok(m) = std::env::var("RFP_MOUNTS") {
            let m: HashMap<String, String> = m.split(';').filter_map(|p| p.split_once('=')).map(|(a, b)| (a.into(), b.into())).collect();
            s.set_off_shares(st.volumes.iter().flat_map(|v| v.shares.clone()).filter(|n| !m.contains_key(n)).collect());
            s.set_mounts(m);
        }
        let under = std::env::var("RFP_UNDER").ok();
        let words = std::env::var("RFP_WORDS").unwrap_or(".psd|*.mp4".into());
        for q in words.split('|') {
            let t = std::time::Instant::now();
            let f = crate::ntfsindex::ntfs_search(vec![], vec![s.clone()], q.into(), under.clone(), std::env::var("RFP_DIRECT").is_err(), "x".into(), crate::SortColumn::Name, true, true, false, vec![]);
            eprintln!("{q}: {} in {:?}", f.count(), t.elapsed());
            if under.is_none() {
                let t = std::time::Instant::now();
                let all = s.paths(q, false).expect("the server answers");
                eprintln!("  the magnifier everywhere, every share connected: {} in {:?}", all.len(), t.elapsed());
                // (a folder of Windows may hold the same name twice, its accents written in the two ways: one path here)
                let mut seen = std::collections::HashSet::new();
                for p in all.iter().filter(|p| !seen.insert(p.as_str())) {
                    eprintln!("  twice: {p}");
                }
            }
            // what the Mac can open of what was found: some of the paths, spread over the list
            let n = f.count();
            let some: Vec<String> = (0..n.min(12)).filter_map(|i| f.child_path(i * n / n.min(12))).collect();
            for p in &some {
                if let Err(e) = std::fs::symlink_metadata(p) {
                    eprintln!("  not open: {p:?} {e}");
                }
            }
            eprintln!("  open: {} of {}", some.iter().filter(|p| std::fs::symlink_metadata(p).is_ok()).count(), some.len());
        }
    }

    #[test]
    fn the_port_is_added_when_missing() {
        assert_eq!(with_port("192.168.1.20"), "192.168.1.20:47800");
        assert_eq!(with_port(" pc.local:5000 "), "pc.local:5000");
    }
}
