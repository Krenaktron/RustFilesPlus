//! RustFilesPlus Server (Krenaktron fork). Step 1 of the network search: the index and the search, tried on a `$MFT` file.
//! Next steps add, on Windows, the NTFS volumes and their network shares, the network answers (TLS, a pairing token) and
//! running as a Windows service.

// The same source files as the Mac app, not copies: a fix in one is a fix in both.
#[path = "../../rf-mac/src/mft.rs"]
#[allow(dead_code)]
mod mft;
#[path = "../../rf-mac/src/namequery.rs"]
#[allow(dead_code)]
mod namequery;

#[path = "../../rf-mac/src/netproto.rs"]
mod netproto;

mod disks;
mod folders;
mod index;
mod keepawake;
mod kept;
mod links;
mod macs;
mod net;
mod service;
mod setup;
#[cfg(windows)]
mod ui;
mod usn;
mod volumes;

use std::time::Instant;

use index::VolumeIndex;

fn usage() -> ! {
    eprintln!("RustFilesPlus Server {}", env!("CARGO_PKG_VERSION"));
    eprintln!("usage: rfp-server test-file <$MFT file> [search words]");
    eprintln!("       rfp-server volumes            (Windows: the NTFS volumes and the shares on them)");
    eprintln!("       rfp-server test-volume D: [search words]   (Windows, as administrator: reads D:'s MFT)");
    eprintln!("       rfp-server serve              (Windows, as administrator: every NTFS volume, port {})", net::PORT);
    eprintln!("       rfp-server                    (Windows: the installer, step by step; also `setup`)");
    eprintln!("       rfp-server install-all        (Windows, as administrator: installs or updates, as the installer does)");
    eprintln!("       rfp-server uninstall-all      (Windows, as administrator: service, Firewall rule and data removed)");
    eprintln!("       rfp-server status             (Windows: installed?, network type, the disks and their shares)");
    eprintln!("       rfp-server install            (Windows, as administrator: a service that starts with Windows)");
    eprintln!("       rfp-server uninstall          (Windows, as administrator: removes the service and its data: every pairing ends)");
    eprintln!("       rfp-server keep-awake [off | D: F: …] [--every SECONDS]   (keeps those disks awake; no argument: the choice)");
    eprintln!("       rfp-server serve-file <$MFT file> <letter>   (a test server for one MFT file)");
    eprintln!("       rfp-server pairing            (the code to give RustFilesPlus once)");
    eprintln!("       rfp-server client <host:port> <pairing code> [search words]   (a test client)");
    eprintln!("       rfp-server client-pair <host:port> <share> <where the share is mounted>   (pairing through a share)");
    eprintln!("       rfp-server client-keep-awake <host:port> <pairing code> [off | D: F: …] [--every SECONDS]");
    eprintln!("The data folder (certificate, key, token) is {}; RFP_SERVER_DATA changes it.", data_dir().display());
    std::process::exit(2)
}

fn main() {
    // Eight threads at most, however many cores there are: every search and every disk read used them all at once, and that
    // jump in power is the last thing an old computer with many disks needs (2026-12-20: one went off during a test).
    let cores = std::thread::available_parallelism().map_or(4, |n| n.get());
    let _ = rayon::ThreadPoolBuilder::new().num_threads(cores.min(8)).build_global();
    let args: Vec<String> = std::env::args().skip(1).collect();
    match args.first().map(String::as_str) {
        // a double click (no argument), or the installer asked again with administrator permission
        #[cfg(windows)]
        None | Some("setup") => {
            setup::run(&data_dir(), false);
            setup::finish();
        }
        // Settings › Apps › Installed apps › Uninstall: the installer, on its uninstall page
        #[cfg(windows)]
        Some("uninstall-ui") => {
            setup::run(&data_dir(), true);
            setup::finish();
        }
        #[cfg(windows)]
        Some("install-all") => match setup::install_all() {
            Ok(()) => println!("installed: {}", setup::installed_exe().display()),
            Err(e) => {
                eprintln!("{e}");
                std::process::exit(1)
            }
        },
        #[cfg(windows)]
        Some("uninstall-all") => {
            setup::uninstall_all(&data_dir(), args.iter().any(|a| a == "--erase-data"));
            setup::finish();
        }
        #[cfg(windows)]
        Some("status") => setup::status(),
        Some("test-file") if args.len() >= 2 => test_file(&args[1], &args[2..].join(" ")),
        #[cfg(windows)]
        Some("volumes") => list_volumes(),
        #[cfg(windows)]
        Some("test-volume") if args.len() >= 2 => test_volume(&args[1], &args[2..].join(" ")),
        #[cfg(windows)]
        Some("test-journal") if args.len() >= 2 => test_journal(&args[1], args.get(2).and_then(|v| v.parse().ok())),
        Some("serve-file") if args.len() == 3 => serve_file(&args[1], &args[2]),
        #[cfg(windows)]
        Some("serve") => serve_volumes(),
        #[cfg(windows)]
        Some("service") => service::run_as_service(&data_dir(), serve_volumes),
        #[cfg(windows)]
        Some("install") => std::process::exit(if service::install() { 0 } else { 1 }),
        #[cfg(windows)]
        Some("uninstall") => std::process::exit(if service::uninstall(&data_dir(), args.iter().any(|a| a == "--erase-data")) { 0 } else { 1 }),
        Some("pairing") => println!("{}", identity().pairing_code()),
        Some("client") if args.len() >= 3 => client(&args[1], &args[2], &args[3..].join(" ")),
        Some("keep-awake") => keep_awake_here(&args[1..]),
        Some("client-pair") if args.len() == 4 => client_pair(&args[1], &args[2], &args[3]),
        Some("client-keep-awake") if args.len() >= 3 => keep_awake_there(&args[1], &args[2], &args[3..]),
        _ => usage(),
    }
}

fn data_dir() -> std::path::PathBuf {
    std::env::var_os("RFP_SERVER_DATA").map(Into::into).unwrap_or_else(net::data_dir)
}

fn identity() -> net::Identity {
    net::Identity::load_or_make(&data_dir()).unwrap_or_else(|e| {
        eprintln!("{}: {e}", data_dir().display());
        std::process::exit(1)
    })
}

fn run(state: std::sync::Arc<net::State>) -> ! {
    let id = identity();
    if let Err(e) = net::serve(&id, state, net::PORT) {
        eprintln!("rfp-server: {e}");
        std::process::exit(1)
    }
    std::process::exit(0)
}

/// A test server: one `$MFT` file served as the volume `letter`, shared as "TEST".
fn serve_file(path: &str, letter: &str) {
    let ix = VolumeIndex::from_mft_file(path).unwrap_or_else(|e| {
        eprintln!("{path}: {e}");
        std::process::exit(1)
    });
    let served = net::Served { index: Some(ix), state: "ready".into(), ..net::Served::new(letter, "test", 0) };
    let share = net::ShareInfo { name: "TEST".into(), letter: letter.to_string(), inside: String::new() };
    let sync = net::Sync::new(1);
    sync.leave(0);
    run(std::sync::Arc::new(net::State {
        volumes: std::sync::RwLock::new(vec![served]),
        shares: std::sync::RwLock::new(vec![share]),
        data: data_dir(),
        sync,
    }))
}

/// Every NTFS volume of this computer, each read in the background (searchable as soon as it is read), and its shares. Both
/// are looked at again every 5 s: a USB case that wakes after Windows started the service, a disk plugged in or taken out, a
/// new share (2026-12-19: the service came up 16 s after Windows, before the case, and never saw its two disks).
#[cfg(windows)]
fn serve_volumes() {
    let state = std::sync::Arc::new(net::State {
        volumes: std::sync::RwLock::new(Vec::new()),
        shares: std::sync::RwLock::new(Vec::new()),
        data: data_dir(),
        sync: net::Sync::new(0),
    });
    look_for_disks(&state, true);
    let data = data_dir();
    std::thread::spawn(move || keepawake::run(data));
    let watched = state.clone();
    std::thread::spawn(move || {
        loop {
            std::thread::sleep(std::time::Duration::from_secs(5));
            look_for_disks(&watched, false);
        }
    });
    run(state)
}

/// The disks and shares there are now; a thread for each disk that needs one.
#[cfg(windows)]
fn look_for_disks(state: &std::sync::Arc<net::State>, first: bool) {
    let shares: Vec<_> = volumes::shares()
        .iter()
        .filter_map(|s| s.place().map(|(letter, inside)| net::ShareInfo { name: s.name.clone(), letter, inside }))
        .collect();
    *state.shares.write().unwrap_or_else(|e| e.into_inner()) = shares;
    let found: Vec<_> =
        volumes::ntfs_volumes().into_iter().map(|v| disks::Found { letter: v.letter, label: v.label, serial: v.serial }).collect();
    let (start, changed) = disks::settle(state, &found);
    if !first {
        for c in changed {
            eprintln!("rfp-server: {c}");
        }
    }
    for i in start {
        let state = state.clone();
        std::thread::spawn(move || {
            let (letter, serial) = {
                let all = state.volumes.read().unwrap_or_else(|e| e.into_inner());
                (all[i].letter.clone(), all[i].serial)
            };
            let how = follow(&state, i, letter, serial);
            // the index of a disk that went away is on this computer's disk: not kept in memory too
            let mut all = state.volumes.write().unwrap_or_else(|e| e.into_inner());
            if how == disks::Followed::No {
                all[i].index = None;
                all[i].state = "reading".into();
            }
            all[i].followed = how;
            drop(all);
            state.sync.leave(i);
        });
    }
}

/// `[off | D: F: …] [--every SECONDS]`: `None` when nothing is asked (only show the choice).
fn keep_awake_args(args: &[String], now: &keepawake::KeepAwake) -> Option<keepawake::KeepAwake> {
    if args.is_empty() {
        return None;
    }
    let mut k = keepawake::KeepAwake { letters: Vec::new(), seconds: now.seconds };
    let mut it = args.iter();
    while let Some(a) = it.next() {
        match a.as_str() {
            "off" => k.letters.clear(),
            "--every" => k.seconds = it.next().and_then(|s| s.parse().ok()).unwrap_or_else(|| usage()),
            l => k.letters.push(l.to_string()),
        }
    }
    Some(k)
}

fn show_keep_awake(k: &keepawake::KeepAwake) {
    if k.letters.is_empty() {
        println!("keep awake: off");
    } else {
        println!("keep awake: {} every {} s", k.letters.join(" "), k.seconds);
    }
}

/// Chooses the disks this computer's server keeps awake (the running service applies it within seconds).
fn keep_awake_here(args: &[String]) {
    let dir = data_dir();
    let now = keepawake::load(&dir);
    let k = match keep_awake_args(args, &now) {
        Some(k) => keepawake::save(&dir, &k).unwrap_or_else(|e| {
            eprintln!("{}: {e}", dir.display());
            std::process::exit(1)
        }),
        None => now,
    };
    show_keep_awake(&k);
}

/// The same, on a paired server over the network.
fn keep_awake_there(addr: &str, pairing: &str, args: &[String]) {
    let mut c = net::Client::connect(addr, pairing).unwrap_or_else(|e| {
        eprintln!("{addr}: {e}");
        std::process::exit(1)
    });
    let now = c.keep_awake(None).unwrap_or_else(|e| {
        eprintln!("{addr}: {e}");
        std::process::exit(1)
    });
    let k = match keep_awake_args(args, &now) {
        Some(k) => c.keep_awake(Some(&k)).unwrap_or_else(|e| {
            eprintln!("{addr}: {e}");
            std::process::exit(1)
        }),
        None => now,
    };
    show_keep_awake(&k);
}

/// Pairs through a share mounted here, as the Mac app does, and prints the pairing code it gets.
fn client_pair(addr: &str, share: &str, mount: &str) {
    use std::io::{Read, Seek, SeekFrom};
    let t = Instant::now();
    let mut tries = 0;
    let code = net::pair(addr, share, |ch| {
        tries += 1;
        let mut f = std::fs::File::open(format!("{}{}", mount.trim_end_matches('/'), ch.path))?;
        f.seek(SeekFrom::Start(ch.offset))?;
        let mut b = vec![0u8; ch.len as usize];
        f.read_exact(&mut b)?;
        Ok(b)
    });
    match code {
        Ok(c) => println!("paired in {:.0} ms ({tries} file(s) read): {}…", t.elapsed().as_secs_f64() * 1000.0, &c[..12]),
        Err(e) => {
            eprintln!("{addr}: {e}");
            std::process::exit(1)
        }
    }
}

/// Keeps one volume's index: from the index kept last time (searchable at once), brought up to date through the change
/// journal; the whole MFT is read only when there is no kept index or the journal cannot say what changed (it was reset, or
/// wrapped while the server was off). Then the journal is followed every minute, and at once before a search, for the life of the server: a file created,
/// renamed, moved or deleted is found by the next search. The index and the journal position are kept again every 4 hours of
/// changes and after each whole read. Ends when the disk went away (`No`), or once read when it has no journal (`Once`).
#[cfg(windows)]
fn follow(state: &net::State, i: usize, letter: String, serial: u32) -> disks::Followed {
    use std::time::Duration;
    let base = data_dir().join("index").join(format!("{}-{:08X}", letter.trim_end_matches(':'), serial));
    let (kept, mark) = (base.with_extension("idx"), base.with_extension("usn"));
    let put = |ix: VolumeIndex| {
        let mut all = state.volumes.write().unwrap_or_else(|e| e.into_inner());
        all[i].index = Some(ix);
        all[i].state = "ready".into();
    };
    let keep = |pos: Option<usn::Journal>| {
        let all = state.volumes.read().unwrap_or_else(|e| e.into_inner());
        if let Some(ix) = &all[i].index {
            match ix.save(&kept) {
                Ok(()) => {
                    let _ = match pos {
                        Some(j) => kept::write(&mark, format!("{} {}", j.id, j.next).as_bytes()),
                        None => std::fs::remove_file(&mark),
                    };
                }
                Err(e) => eprintln!("rfp-server: {letter} not kept: {e}"),
            }
        }
    };
    // a volume whose journal is turned off (or cannot be opened) is read once, as before: never read again in a loop
    let open = || usn::Volume::open(&letter).and_then(|v| v.journal().map(|_| v));
    let mut vol = open().map_err(|e| eprintln!("rfp-server: {letter}: no change journal ({e}): read once")).ok();
    let mut boot = vol.as_ref().and_then(|v| v.boot().ok());
    let present = || state.volumes.read().unwrap_or_else(|e| e.into_inner())[i].present;
    // where the kept index stopped in the journal
    let mut pos: Option<usn::Journal> = std::fs::read_to_string(&mark).ok().and_then(|t| {
        let mut p = t.split_whitespace();
        Some(usn::Journal { id: p.next()?.parse().ok()?, first: 0, next: p.next()?.parse().ok()? })
    });
    let t = Instant::now();
    match VolumeIndex::saved(&kept) {
        Ok(ix) => {
            eprintln!("rfp-server: {letter} from its kept index in {:.1} s", t.elapsed().as_secs_f64());
            put(ix);
        }
        Err(_) => pos = None,
    }
    // the records that changed, as they are now; `None` when the journal cannot say (read the whole MFT)
    let changes = |vol: &Option<usn::Volume>, boot: &Option<mft::Boot>, at: usn::Journal| -> Option<(Vec<(u32, Option<mft::Record>)>, usn::Journal)> {
        let (vol, boot) = (vol.as_ref()?, boot.as_ref()?);
        let (numbers, next) = vol.changed(at.id, at.next).ok()?;
        // a change too large to follow record by record (a whole disk copied): read again
        if numbers.len() > 1_000_000 {
            return None;
        }
        let mut unread = false;
        let list = numbers
            .into_iter()
            .filter_map(|n| match vol.record(n, boot.record_size as usize, boot.bytes_per_sector as usize) {
                Ok(Some(rec)) => Some((n, mft::parse_record(&rec, n as u64))),
                Ok(None) => Some((n, None)),
                Err(_) => {
                    unread = true;
                    None
                }
            })
            .collect();
        // the disk went away half way: these changes are asked again when it is back, not skipped
        if unread && vol.journal().is_err() {
            return None;
        }
        Some((list, usn::Journal { next, ..at }))
    };
    let mut changed_since_kept = 0usize;
    let mut kept_at = Instant::now();
    let mut told_at = Instant::now();
    let mut told = 0usize;
    let mut last_full: Option<Instant> = None;
    let mut first = true;
    let mut turn = state.sync.now();
    loop {
        if !present() {
            if changed_since_kept > 0 {
                keep(pos);
            }
            return disks::Followed::No;
        }
        // caught up from the journal, or read whole
        let caught = pos.and_then(|at| {
            let t = Instant::now();
            let (list, now) = changes(&vol, &boot, at).or_else(|| {
                // the disk was taken out and put back: what was open on it is dead, the journal goes on where it was
                let again = open().ok()?;
                boot = again.boot().ok();
                vol = Some(again);
                changes(&vol, &boot, at)
            })?;
            let n = list.len();
            // nothing changed: the index stays as it is (no work on an idle disk)
            if n == 0 {
                return Some((0, now, t));
            }
            let fresh = {
                let all = state.volumes.read().unwrap_or_else(|e| e.into_inner());
                all[i].index.as_ref().map(|ix| ix.refreshed(list))
            }?;
            put(fresh);
            Some((n, now, t))
        });
        match caught {
            Some((n, now, t)) => {
                // the first catch-up after the start: what changed while the server was off
                if first {
                    eprintln!("rfp-server: {letter} brought up to date: {n} changes in {:.1} s", t.elapsed().as_secs_f64());
                    first = false;
                }
                changed_since_kept += n;
                told += n;
                pos = Some(now);
            }
            // the disk does not answer now (taken out and put back, a USB case that reset): what is known of it stays, and it
            // is tried again at once instead of being read whole
            None if usn::Volume::open(&letter).is_err()
                && state.volumes.read().unwrap_or_else(|e| e.into_inner())[i].index.is_some() =>
            {
                wait_while(present, Duration::from_secs(3));
                continue;
            }
            None => {
                // the journal failed right after a whole read: wait instead of reading 2 GB again and again
                if last_full.is_some_and(|t| t.elapsed() < Duration::from_secs(600)) {
                    wait_while(present, Duration::from_secs(60));
                    continue;
                }
                last_full = Some(Instant::now());
                let t = Instant::now();
                let start = vol.as_ref().and_then(|v| v.journal().ok());
                match volumes::read_volume(&letter) {
                    Ok(ix) => {
                        eprintln!("rfp-server: {letter} read: {} files, {} folders, {:.1} s", ix.files, ix.folders, t.elapsed().as_secs_f64());
                        put(ix);
                        // what changed while it was read comes at the next turn
                        pos = start;
                        first = false;
                        keep(pos);
                        kept_at = Instant::now();
                        changed_since_kept = 0;
                    }
                    Err(e) => {
                        eprintln!("rfp-server: {letter}: {e}");
                        let mut all = state.volumes.write().unwrap_or_else(|e| e.into_inner());
                        // a kept index stays searchable when the disk cannot be read again now
                        if all[i].index.is_none() {
                            all[i].state = e.to_string();
                        }
                        drop(all);
                        // asked again in a minute, whatever the last whole read was
                        last_full = None;
                        wait_while(present, Duration::from_secs(60));
                        continue;
                    }
                }
            }
        }
        if changed_since_kept > 0 && kept_at.elapsed() > KEEP_EVERY {
            keep(pos);
            kept_at = Instant::now();
            changed_since_kept = 0;
        }
        if told > 0 && told_at.elapsed() > Duration::from_secs(60) {
            eprintln!("rfp-server: {letter} followed {told} changes");
            told = 0;
            told_at = Instant::now();
        }
        // without a journal (it could not be opened) the index stays as read
        if vol.is_none() || boot.is_none() {
            return disks::Followed::Once;
        }
        // a minute, or at once when a Mac asks for a sync, as it does before each search (it waits for this turn to be done)
        turn = state.sync.rest(i, turn, LOOK_EVERY);
    }
}

/// How often a disk's kept index is written again. It is the whole list (100 to 200 MB a disk): written every five minutes, four busy
/// disks were 1.7 GB in 20 minutes (measured 2026-12-23). An older one costs nothing: at the start the journal says what changed since.
#[cfg_attr(not(windows), allow(dead_code))]
const KEEP_EVERY: std::time::Duration = std::time::Duration::from_secs(4 * 3600);

/// How often a disk's journal is looked at when no Mac asks. Each look with changes makes the list anew: every 3 s, the system disk
/// alone kept 15% of a core busy.
#[cfg_attr(not(windows), allow(dead_code))]
const LOOK_EVERY: std::time::Duration = std::time::Duration::from_secs(60);

/// Waits `time`, or less when `there` stops being true (the disk went away).
#[cfg(windows)]
fn wait_while(there: impl Fn() -> bool, time: std::time::Duration) {
    let t = Instant::now();
    while t.elapsed() < time && there() {
        std::thread::sleep(std::time::Duration::from_secs(1));
    }
}

/// A test client: the server's volumes and shares, then a search.
fn client(addr: &str, pairing: &str, words: &str) {
    let t = Instant::now();
    let mut c = net::Client::connect(addr, pairing).unwrap_or_else(|e| {
        eprintln!("{addr}: {e}");
        std::process::exit(1)
    });
    println!("connected in {:.0} ms", t.elapsed().as_secs_f64() * 1000.0);
    match c.volumes() {
        Ok(l) => {
            for v in &l.volumes {
                println!("{} \"{}\" {} files, {} folders, {}", v.letter, v.label, v.files, v.folders, v.state);
            }
            for s in &l.shares {
                println!("  share {} -> {}{}", s.name, s.letter, s.inside);
            }
        }
        Err(e) => eprintln!("volumes: {e}"),
    }
    if words.trim().is_empty() {
        return;
    }
    let t = Instant::now();
    // as the Mac app does: the server reads its journals first (an old server answers ERR: then just the search)
    let _ = c.sync(&std::env::var("RFP_SYNC").map(|v| v.split_whitespace().map(String::from).collect::<Vec<_>>()).unwrap_or_default());
    match c.search(&net::SearchAsk { q: words.to_string(), hidden: false, offset: 0, limit: 0, within: Vec::new(), direct: false }) {
        Ok((total, hits)) => {
            println!("search \"{words}\": {total} hits, {} received, {:.0} ms", hits.len(), t.elapsed().as_secs_f64() * 1000.0)
        }
        Err(e) => eprintln!("search: {e}"),
    }
}

/// The NTFS volumes and the shares on them.
#[cfg(windows)]
fn list_volumes() {
    let shares = volumes::shares();
    for v in volumes::ntfs_volumes() {
        println!("{}  \"{}\"  serial {:08X}", v.letter, v.label, v.serial);
        for s in &shares {
            if let Some((letter, inside)) = s.place() {
                if letter == v.letter {
                    println!("    share {}  ->  {}{}", s.name, v.letter, if inside.is_empty() { "\\".to_string() } else { inside.replace('/', "\\") });
                }
            }
        }
    }
}

/// Checks the change journal read from the raw disk (as the Mac's reading service does) against what Windows says of it.
#[cfg(windows)]
fn test_journal(letter: &str, from: Option<i64>) {
    let ix = volumes::read_volume(letter).unwrap_or_else(|e| {
        eprintln!("{letter}: {e}");
        std::process::exit(1)
    });
    let Some(usn) = ix.usn_journal() else {
        println!("{letter}: no $UsnJrnl");
        return;
    };
    let win = usn::Volume::open(letter).and_then(|v| v.journal().map(|j| (v, j)));
    let dev = std::fs::OpenOptions::new().read(true).open(format!(r"\\.\{letter}"));
    let (Ok((v, j)), Ok(dev)) = (win, dev) else {
        eprintln!("{letter}: cannot open");
        std::process::exit(1)
    };
    let raw = mft::RawVolume::open(&dev).expect("raw volume");
    let at = raw.journal_at(usn);
    println!("$UsnJrnl record {usn}; Windows: id {} first {} next {}; raw disk: {at:?}", j.id, j.first, j.next);
    // the last 64 KB of the journal, read both ways
    let from = from.unwrap_or(j.first);
    let mut w = v.changed(j.id, from).map(|x| x.0).unwrap_or_default();
    w.sort_unstable();
    match raw.changes_since(usn, mft::JournalAt { id: j.id, next: from as u64 }) {
        Ok(Some((now, recs))) => {
            let r: Vec<u32> = recs.iter().map(|x| x.0).collect();
            let deleted = recs.iter().filter(|x| x.1.is_none()).count();
            println!("from {from}: Windows {} files changed; raw disk {} ({deleted} deleted), up to {}; the same: {}", w.len(), r.len(), now.next, r == w);
        }
        other => println!("raw disk: {other:?}"),
    }
}

/// Reads a volume's MFT (as administrator), says what it holds and how long it took, and searches it.
#[cfg(windows)]
fn test_volume(letter: &str, words: &str) {
    let t = Instant::now();
    match volumes::read_volume(letter) {
        Ok(ix) => report(ix, t, words),
        Err(e) => {
            eprintln!("{letter}: {e}");
            std::process::exit(1)
        }
    }
}

/// Reads a `$MFT` file, says what it holds and how long it took, and searches it.
fn test_file(path: &str, words: &str) {
    let t = Instant::now();
    let ix = match VolumeIndex::from_mft_file(path) {
        Ok(ix) => ix,
        Err(e) => {
            eprintln!("{path}: {e}");
            std::process::exit(1)
        }
    };
    // kept and loaded again, as the server does at each start: the same index
    let kept = std::env::temp_dir().join("rfp-test-file.idx");
    let t2 = Instant::now();
    if let Err(e) = ix.save(&kept) {
        eprintln!("{}: {e}", kept.display());
        std::process::exit(1)
    }
    let saved_in = t2.elapsed();
    let t2 = Instant::now();
    match VolumeIndex::saved(&kept) {
        Ok(back) => {
            let size = std::fs::metadata(&kept).map_or(0, |m| m.len());
            println!(
                "kept: {} MB written in {:.2} s, loaded again in {:.2} s: {} files, {} folders ({})",
                size >> 20,
                saved_in.as_secs_f64(),
                t2.elapsed().as_secs_f64(),
                back.files,
                back.folders,
                if back.files == ix.files && back.folders == ix.folders && back.search(".psd", false).len() == ix.search(".psd", false).len() { "the same" } else { "DIFFERENT" }
            );
        }
        Err(e) => eprintln!("{}: {e}", kept.display()),
    }
    let _ = std::fs::remove_file(&kept);
    report(ix, t, words);
}

fn report(ix: VolumeIndex, t: Instant, words: &str) {
    println!("index: {} files, {} folders, {:.2} s", ix.files, ix.folders, t.elapsed().as_secs_f64());
    if words.trim().is_empty() {
        return;
    }
    let t = Instant::now();
    let hits = ix.search(words, false);
    println!("search \"{words}\": {} hits, {:.0} ms", hits.len(), t.elapsed().as_secs_f64() * 1000.0);
    for h in hits.iter().take(5) {
        println!("  {}/{}{}  {} bytes", h.dir, h.name, if h.is_dir { "/" } else { "" }, h.size);
    }
}
