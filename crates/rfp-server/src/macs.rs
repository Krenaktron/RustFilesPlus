//! The Macs with access, one key each (Krenaktron fork, owner, 2026-12-18): a Mac paired through a share gets its own
//! key, so one Mac can be disconnected without the others. `macs.json` in the data folder keeps, per Mac, its name (the
//! Mac's computer name), its address, when it was paired and last seen, and only the SHA-256 of its key, never the key.
//! Macs paired before this kept the server's shared key (`pairing.token`): they still work, and the window shows them
//! as one "earlier pairing" row, disconnected by making a new shared key.

use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::time::{SystemTime, UNIX_EPOCH};

use serde::{Deserialize, Serialize};

#[derive(Serialize, Deserialize, Clone, Debug, Default, PartialEq)]
pub struct Mac {
    pub id: String,
    pub name: String,
    pub address: String,
    /// Seconds since 1970.
    pub paired: u64,
    pub last_seen: u64,
    /// SHA-256 of the key, hex.
    pub key_sha: String,
}

#[derive(Serialize, Deserialize, Clone, Debug, Default, PartialEq)]
pub struct Macs {
    #[serde(default)]
    pub macs: Vec<Mac>,
    /// A Mac (not this PC) used the shared key: its address and when.
    #[serde(default)]
    pub shared_key_seen: Option<(String, u64)>,
}

/// The service and the window write the same file: one at a time within a process (the window and the service are
/// different processes, and each writes whole files with a rename, so a reader never sees half of one).
static LOCK: Mutex<()> = Mutex::new(());

fn path(data: &Path) -> PathBuf {
    data.join("macs.json")
}

pub fn now() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0)
}

pub fn load(data: &Path) -> Macs {
    let Ok(b) = std::fs::read(path(data)) else { return Macs::default() };
    // damaged (a power cut before kept.rs): the copy made when a Mac was last added or disconnected
    serde_json::from_slice(&b).ok().or_else(|| serde_json::from_slice(&std::fs::read(copy(data)).ok()?).ok()).unwrap_or_default()
}

fn copy(data: &Path) -> PathBuf {
    data.join("macs.json.bak")
}

fn save(data: &Path, m: &Macs) -> std::io::Result<()> {
    crate::kept::write(&path(data), &serde_json::to_vec_pretty(m).map_err(std::io::Error::other)?)
}

/// When who has access changes, the copy changes too: a Mac disconnected must not come back with it.
fn save_both(data: &Path, m: &Macs) -> std::io::Result<()> {
    save(data, m)?;
    crate::kept::write(&copy(data), &serde_json::to_vec_pretty(m).map_err(std::io::Error::other)?)
}

fn hex(b: &[u8]) -> String {
    b.iter().map(|x| format!("{x:02x}")).collect()
}

fn key_sha(key: &str) -> String {
    hex(ring::digest::digest(&ring::digest::SHA256, key.as_bytes()).as_ref())
}

/// A new Mac: a new random key (returned, never stored) and its entry.
pub fn add(data: &Path, name: &str, address: &str) -> std::io::Result<String> {
    let mut k = [0u8; 32];
    ring::rand::SecureRandom::fill(&ring::rand::SystemRandom::new(), &mut k).map_err(|_| std::io::Error::other("no random numbers"))?;
    let key = hex(&k);
    let sha = key_sha(&key);
    let _g = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let mut m = load(data);
    let t = now();
    let name: String = name.chars().filter(|c| !c.is_control()).take(64).collect();
    m.macs.push(Mac { id: sha[..8].to_string(), name, address: address.to_string(), paired: t, last_seen: t, key_sha: sha });
    save_both(data, &m)?;
    Ok(key)
}

/// The Mac this key belongs to, compared in constant time against every entry.
pub fn find(data: &Path, key: &str) -> Option<String> {
    let sha = key_sha(key);
    let m = load(data);
    let mut found = None;
    for mac in &m.macs {
        if crate::netproto::same(mac.key_sha.as_bytes(), sha.as_bytes()) {
            found = Some(mac.id.clone());
        }
    }
    found
}

/// The Mac was seen now (written at most once a minute per Mac).
pub fn seen(data: &Path, id: &str, address: &str) {
    let _g = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let mut m = load(data);
    let t = now();
    if let Some(mac) = m.macs.iter_mut().find(|x| x.id == id) {
        if t.saturating_sub(mac.last_seen) < 60 && mac.address == address {
            return;
        }
        mac.last_seen = t;
        mac.address = address.to_string();
        let _ = save(data, &m);
    }
}

/// A Mac used the shared key (an earlier pairing).
pub fn shared_seen(data: &Path, address: &str) {
    let _g = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let mut m = load(data);
    let t = now();
    if let Some((a, when)) = &m.shared_key_seen {
        if t.saturating_sub(*when) < 60 && a == address {
            return;
        }
    }
    m.shared_key_seen = Some((address.to_string(), t));
    let _ = save(data, &m);
}

/// Disconnects one Mac: its key no longer opens this PC.
pub fn remove(data: &Path, id: &str) -> std::io::Result<()> {
    let _g = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let mut m = load(data);
    m.macs.retain(|x| x.id != id);
    save_both(data, &m)
}

/// After a new shared key: the earlier pairings are gone.
pub fn forget_shared(data: &Path) -> std::io::Result<()> {
    let _g = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let mut m = load(data);
    m.shared_key_seen = None;
    save_both(data, &m)
}

/// Disconnects every Mac.
pub fn clear(data: &Path) -> std::io::Result<()> {
    let _g = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    save_both(data, &Macs::default())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn each_mac_has_its_own_key_and_goes_alone() {
        let dir = std::env::temp_dir().join(format!("rfp-macs-{}", now()));
        let a = add(&dir, "Mac de teste A", "192.168.1.20").unwrap();
        let b = add(&dir, "Mac de teste B", "192.168.1.21").unwrap();
        assert_ne!(a, b);
        let ida = find(&dir, &a).unwrap();
        let idb = find(&dir, &b).unwrap();
        assert!(find(&dir, "not a key").is_none());
        // the file keeps the hash, never the key
        let text = std::fs::read_to_string(dir.join("macs.json")).unwrap();
        assert!(!text.contains(&a) && !text.contains(&b));
        // a damaged list is read from its copy, and a Mac disconnected is not in it
        std::fs::write(dir.join("macs.json"), [0u8; 300]).unwrap();
        assert!(find(&dir, &a).is_some() && find(&dir, &b).is_some());
        remove(&dir, &ida).unwrap();
        std::fs::write(dir.join("macs.json"), [0u8; 300]).unwrap();
        assert!(find(&dir, &a).is_none());
        assert_eq!(find(&dir, &b).as_deref(), Some(idb.as_str()));
        clear(&dir).unwrap();
        assert!(find(&dir, &b).is_none());
        let _ = std::fs::remove_dir_all(&dir);
    }
}
