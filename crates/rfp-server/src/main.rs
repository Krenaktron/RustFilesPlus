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
mod volumes;

use std::time::Instant;

use index::VolumeIndex;

fn usage() -> ! {
    eprintln!("RustFilesPlus Server {}", env!("CARGO_PKG_VERSION"));
    eprintln!("usage: rfp-server test-file <$MFT file> [search words]");
    eprintln!("       rfp-server volumes            (Windows: the NTFS volumes and the shares on them)");
    eprintln!("       rfp-server test-volume D: [search words]   (Windows, as administrator: reads D:'s MFT)");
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
        _ => usage(),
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
