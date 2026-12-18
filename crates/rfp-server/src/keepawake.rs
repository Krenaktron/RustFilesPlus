//! Keeping disks awake from the server (Krenaktron fork): the Mac app's "Keep Disks Awake", for the disks of the computer
//! the server runs on. Some USB cases stop their disks after a while without reads (the owner's: 20 minutes), and waking
//! them again takes seconds. The server reads one block of 4 KB of the disk's MFT straight from the disk, never from the
//! cache, at a different place each time, and throws it away. Nothing is ever written to the disks.
//!
//! The choice lives in `keep-awake.json` in the data folder, read again every few seconds, so a change made by
//! `rfp-server keep-awake …` or by a Mac over the network (`KEEPAWAKE`) applies without restarting the service.
//! It is off until a disk is chosen.

use std::collections::HashSet;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use serde::{Deserialize, Serialize};

const FILE: &str = "keep-awake.json";
pub const MIN_SECONDS: u64 = 15;
pub const MAX_SECONDS: u64 = 600;
pub const DEFAULT_SECONDS: u64 = 60;

#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
pub struct KeepAwake {
    /// The volumes kept awake ("D:"); none: off.
    pub letters: Vec<String>,
    /// Seconds between two reads of each disk.
    pub seconds: u64,
}

impl Default for KeepAwake {
    fn default() -> Self {
        KeepAwake { letters: Vec::new(), seconds: DEFAULT_SECONDS }
    }
}

impl KeepAwake {
    /// Upper-case drive letters ("d" or "d:" becomes "D:"), each once, anything else dropped; seconds kept in range.
    pub fn cleaned(&self) -> KeepAwake {
        let mut letters: Vec<String> = Vec::new();
        for l in &self.letters {
            let l = l.trim().trim_end_matches(['\\', '/']).trim_end_matches(':');
            let mut chars = l.chars();
            if let (Some(c), None) = (chars.next(), chars.next()) {
                if c.is_ascii_alphabetic() {
                    let l = format!("{}:", c.to_ascii_uppercase());
                    if !letters.contains(&l) {
                        letters.push(l);
                    }
                }
            }
        }
        KeepAwake { letters, seconds: self.seconds.clamp(MIN_SECONDS, MAX_SECONDS) }
    }
}

pub fn load(dir: &Path) -> KeepAwake {
    std::fs::read(dir.join(FILE))
        .ok()
        .and_then(|b| serde_json::from_slice::<KeepAwake>(&b).ok())
        .map(|k| k.cleaned())
        .unwrap_or_default()
}

/// Saves the choice; no disk chosen removes the file (off).
pub fn save(dir: &Path, k: &KeepAwake) -> std::io::Result<KeepAwake> {
    let k = k.cleaned();
    let path = dir.join(FILE);
    if k.letters.is_empty() {
        match std::fs::remove_file(&path) {
            Err(e) if e.kind() != std::io::ErrorKind::NotFound => return Err(e),
            _ => {}
        }
    } else {
        std::fs::create_dir_all(dir)?;
        std::fs::write(&path, serde_json::to_vec_pretty(&k).map_err(std::io::Error::other)?)?;
    }
    Ok(k)
}

/// Reads one block of the MFT of `letter`, from the disk itself.
#[cfg(windows)]
fn touch(letter: &str, pick: u64) -> std::io::Result<()> {
    use std::os::windows::fs::OpenOptionsExt;
    const FILE_FLAG_NO_BUFFERING: u32 = 0x2000_0000; // the read goes to the disk, not to Windows' cache
    let dev = std::fs::OpenOptions::new()
        .read(true)
        .share_mode(7)
        .custom_flags(FILE_FLAG_NO_BUFFERING)
        .open(format!(r"\\.\{letter}"))?;
    crate::mft::touch_mft(&dev, pick)
}

#[cfg(not(windows))]
fn touch(_letter: &str, _pick: u64) -> std::io::Result<()> {
    Err(std::io::Error::new(std::io::ErrorKind::Unsupported, "keeping disks awake runs on Windows"))
}

/// Runs for the life of the server: reads each chosen disk every `seconds`, and says in the log when a disk starts or
/// stops answering (not at every read).
pub fn run(dir: PathBuf) {
    let mut pick = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(1, |d| d.as_nanos() as u64);
    let mut failing: HashSet<String> = HashSet::new();
    let mut last = KeepAwake::default();
    loop {
        let k = load(&dir);
        if k != last {
            if k.letters.is_empty() {
                eprintln!("rfp-server: keep awake off");
            } else {
                eprintln!("rfp-server: keep awake {} every {} s", k.letters.join(" "), k.seconds);
            }
            failing.retain(|l| k.letters.contains(l));
            last = k.clone();
        }
        for letter in &k.letters {
            pick = pick.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
            match touch(letter, pick >> 11) {
                Ok(()) => {
                    if failing.remove(letter) {
                        eprintln!("rfp-server: keep awake {letter}: answering again");
                    }
                }
                Err(e) => {
                    if failing.insert(letter.clone()) {
                        eprintln!("rfp-server: keep awake {letter}: {e}");
                    }
                }
            }
        }
        // waits in short steps, so a new choice applies within seconds
        let wait = Duration::from_secs(if k.letters.is_empty() { MAX_SECONDS } else { k.seconds });
        let start = Instant::now();
        while start.elapsed() < wait {
            std::thread::sleep(Duration::from_secs(3));
            if load(&dir) != k {
                break;
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn letters_are_cleaned() {
        let k = KeepAwake { letters: vec!["d".into(), "F:\\".into(), "D:".into(), "12".into(), "".into()], seconds: 5 };
        assert_eq!(k.cleaned(), KeepAwake { letters: vec!["D:".into(), "F:".into()], seconds: MIN_SECONDS });
    }

    #[test]
    fn saved_and_turned_off() {
        let dir = std::env::temp_dir().join(format!("rfp-keepawake-{}", std::process::id()));
        let k = save(&dir, &KeepAwake { letters: vec!["e".into()], seconds: 90 }).unwrap();
        assert_eq!(load(&dir), k);
        save(&dir, &KeepAwake::default()).unwrap();
        assert!(load(&dir).letters.is_empty());
        let _ = std::fs::remove_dir_all(&dir);
    }
}
