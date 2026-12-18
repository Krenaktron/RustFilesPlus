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

mod index;
mod net;
mod service;
mod volumes;

use std::time::Instant;

use index::VolumeIndex;

fn usage() -> ! {
    eprintln!("RustFilesPlus Server {}", env!("CARGO_PKG_VERSION"));
    eprintln!("usage: rfp-server test-file <$MFT file> [search words]");
    eprintln!("       rfp-server volumes            (Windows: the NTFS volumes and the shares on them)");
    eprintln!("       rfp-server test-volume D: [search words]   (Windows, as administrator: reads D:'s MFT)");
    eprintln!("       rfp-server serve              (Windows, as administrator: every NTFS volume, port {})", net::PORT);
    eprintln!("       rfp-server install            (Windows, as administrator: a service that starts with Windows)");
    eprintln!("       rfp-server uninstall          (Windows, as administrator: stops and removes the service)");
    eprintln!("       rfp-server serve-file <$MFT file> <letter>   (a test server for one MFT file)");
    eprintln!("       rfp-server pairing            (the code to give RustFilesPlus once)");
    eprintln!("       rfp-server client <host:port> <pairing code> [search words]   (a test client)");
    eprintln!("The data folder (certificate, key, token) is {}; RFP_SERVER_DATA changes it.", data_dir().display());
    std::process::exit(2)
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    match args.first().map(String::as_str) {
        Some("test-file") if args.len() >= 2 => test_file(&args[1], &args[2..].join(" ")),
        #[cfg(windows)]
        Some("volumes") => list_volumes(),
        #[cfg(windows)]
        Some("test-volume") if args.len() >= 2 => test_volume(&args[1], &args[2..].join(" ")),
        Some("serve-file") if args.len() == 3 => serve_file(&args[1], &args[2]),
        #[cfg(windows)]
        Some("serve") => serve_volumes(),
        #[cfg(windows)]
        Some("service") => service::run_as_service(&data_dir(), serve_volumes),
        #[cfg(windows)]
        Some("install") => std::process::exit(if service::install() { 0 } else { 1 }),
        #[cfg(windows)]
        Some("uninstall") => std::process::exit(if service::uninstall() { 0 } else { 1 }),
        Some("pairing") => println!("{}", identity().pairing_code()),
        Some("client") if args.len() >= 3 => client(&args[1], &args[2], &args[3..].join(" ")),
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
    let served = net::Served { letter: letter.to_string(), label: "test".into(), serial: 0, index: Some(ix), state: "ready".into() };
    let share = net::ShareInfo { name: "TEST".into(), letter: letter.to_string(), inside: String::new() };
    run(std::sync::Arc::new(net::State { volumes: std::sync::RwLock::new(vec![served]), shares: std::sync::RwLock::new(vec![share]) }))
}

/// Every NTFS volume of this computer, each read in the background (searchable as soon as it is read), and its shares.
#[cfg(windows)]
fn serve_volumes() {
    let vols = volumes::ntfs_volumes();
    let shares = volumes::shares()
        .iter()
        .filter_map(|s| s.place().map(|(letter, inside)| net::ShareInfo { name: s.name.clone(), letter, inside }))
        .collect();
    let served = vols
        .iter()
        .map(|v| net::Served { letter: v.letter.clone(), label: v.label.clone(), serial: v.serial, index: None, state: "reading".into() })
        .collect();
    let state = std::sync::Arc::new(net::State { volumes: std::sync::RwLock::new(served), shares: std::sync::RwLock::new(shares) });
    for (i, v) in vols.into_iter().enumerate() {
        let state = state.clone();
        std::thread::spawn(move || {
            let t = Instant::now();
            let read = volumes::read_volume(&v.letter);
            let mut all = state.volumes.write().unwrap_or_else(|e| e.into_inner());
            match read {
                Ok(ix) => {
                    eprintln!("rfp-server: {} read: {} files, {} folders, {:.1} s", v.letter, ix.files, ix.folders, t.elapsed().as_secs_f64());
                    all[i].index = Some(ix);
                    all[i].state = "ready".into();
                }
                Err(e) => {
                    eprintln!("rfp-server: {}: {e}", v.letter);
                    all[i].state = e.to_string();
                }
            }
        });
    }
    run(state)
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
    match c.search(&net::SearchAsk { q: words.to_string(), hidden: false, offset: 0, limit: 0 }) {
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
