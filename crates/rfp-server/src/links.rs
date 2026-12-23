//! Folders of a share that lead to another folder of this computer (Krenaktron fork, 2026-12-23). Windows opens them for the
//! Mac as any folder (a junction, a disk mounted in a folder), but the MFT keeps their files at their real address:
//! "\Shared\Archive" may lead to "F:\". A search that only compared addresses found those files and then threw them away, as
//! being outside the share. Here the server says where each of those folders leads, looked up when asked: nothing is kept about any
//! disk or share, and the same rule serves them all. Read only.

use std::collections::HashMap;
use std::sync::{LazyLock, Mutex};

use crate::index::VolumeIndex;
use crate::netproto::{Place, View};

/// No share needs more ways in than this; a computer full of junctions does not make a search endless.
const MOST: usize = 500;

/// Every place seen from the folder `start`: itself (`at` ""), then each folder below it that leads somewhere not already
/// seen, and what is below those. `leads` says where a folder leads (`None`: an ordinary folder, or one Windows would not follow for
/// the Mac).
pub fn views(volumes: &[(&str, &VolumeIndex)], start: Place, leads: impl Fn(&str, &str, u64) -> Option<Place>) -> Vec<View> {
    let mut out = vec![View { at: String::new(), v: start.v, d: start.d }];
    let mut i = 0;
    while i < out.len() && out.len() < MOST {
        let here = out[i].clone();
        i += 1;
        let Some((_, ix)) = volumes.iter().find(|(l, _)| l.eq_ignore_ascii_case(&here.v)) else { continue };
        let place = here.place();
        for (dir, modified) in ix.leading() {
            if out.len() >= MOST {
                break;
            }
            if !place.holds(&here.v, dir) || dir.len() == here.d.len() {
                continue;
            }
            let Some(to) = leads(&here.v, dir, modified) else { continue };
            // already seen some shorter way: its files come once, and a folder that leads back up does not go round forever
            if out.iter().any(|o| o.place().holds(&to.v, &to.d)) {
                continue;
            }
            out.push(View { at: format!("{}{}", here.at, &dir[here.d.len()..]), v: to.v, d: to.d });
        }
    }
    out
}

/// Where the folder `dir` of `letter`, last changed at `modified`, leads: asked of Windows once for each state of the folder.
pub fn leads(letter: &str, dir: &str, modified: u64) -> Option<Place> {
    type Known = HashMap<(String, String), (u64, Option<Place>)>;
    static KNOWN: LazyLock<Mutex<Known>> = LazyLock::new(Default::default);
    let key = (letter.to_ascii_uppercase(), dir.to_string());
    if let Some((m, to)) = KNOWN.lock().unwrap_or_else(|e| e.into_inner()).get(&key) {
        if *m == modified {
            return to.clone();
        }
    }
    let path = format!(r"\\?\{letter}{}", dir.replace('/', r"\"));
    let follows = followed_by_windows(&path);
    let to = if follows { real(&path) } else { None };
    // a place that does not answer now (its disk is away) is asked again next time
    if to.is_some() || !follows {
        KNOWN.lock().unwrap_or_else(|e| e.into_inner()).insert(key, (modified, to.clone()));
    }
    to
}

/// The real address of a path, through every folder that leads elsewhere: `\\?\F:\Photos` → "F:", "/Photos".
pub fn real(path: &str) -> Option<Place> {
    address(std::fs::canonicalize(path).ok()?.to_str()?)
}

fn address(path: &str) -> Option<Place> {
    let p = path.strip_prefix(r"\\?\").unwrap_or(path).replace('\\', "/");
    let b = p.as_bytes();
    if b.len() < 2 || !b[0].is_ascii_alphabetic() || b[1] != b':' {
        return None; // another computer, or a volume without a letter: not in any index
    }
    Some(Place { v: p[..2].to_ascii_uppercase(), d: p[2..].trim_end_matches('/').to_string() })
}

/// A junction or a mounted disk: Windows follows it itself for whoever opens the share. A symbolic link is left to the Mac,
/// which cannot follow a Windows address; a folder of a cloud service has a mark of its own and leads nowhere.
#[cfg(windows)]
fn followed_by_windows(path: &str) -> bool {
    use windows::Win32::Storage::FileSystem::{FindClose, FindFirstFileW, WIN32_FIND_DATAW};
    use windows::core::PCWSTR;
    const MOUNT_POINT: u32 = 0xA000_0003;
    const REPARSE: u32 = 0x400;
    let w: Vec<u16> = path.encode_utf16().chain(std::iter::once(0)).collect();
    let mut d = WIN32_FIND_DATAW::default();
    // SAFETY: `w` ends with a 0 and outlives the call; the handle is closed
    unsafe {
        let Ok(h) = FindFirstFileW(PCWSTR(w.as_ptr()), &mut d) else { return false };
        let _ = FindClose(h);
    }
    d.dwFileAttributes & REPARSE != 0 && d.dwReserved0 == MOUNT_POINT
}

#[cfg(not(windows))]
fn followed_by_windows(_: &str) -> bool {
    false
}

#[cfg(test)]
mod tests {
    use super::*;

    fn p(v: &str, d: &str) -> Place {
        Place { v: v.into(), d: d.into() }
    }

    #[test]
    fn a_folder_that_leads_elsewhere_shows_what_is_there() {
        // C: /Shared (a share) with three junctions; E: with one that comes back to the share, and one into itself
        let c = VolumeIndex::with_leading(&["/Shared/Home", "/Shared/Disk E", "/Shared/Gone", "/Other/x", "/Users/me/Old"]);
        let e = VolumeIndex::with_leading(&["/back", "/lib/a", "/deep/other"]);
        let to = |v: &str, d: &str, _: u64| match (v, d) {
            ("C:", "/Shared/Home") => Some(p("C:", "/Users/me")),
            ("C:", "/Shared/Disk E") => Some(p("E:", "")),
            ("C:", "/Users/me/Old") => Some(p("C:", "/Users/me/New")),
            ("E:", "/back") => Some(p("C:", "/Shared")),
            ("E:", "/lib/a") => Some(p("E:", "/store/a")),
            ("E:", "/deep/other") => Some(p("C:", "/Archive")),
            ("C:", "/Other/x") => panic!("outside the share: not asked"),
            _ => None,
        };
        let v = views(&[("C:", &c), ("E:", &e)], p("C:", "/Shared"), to);
        let got: Vec<_> = v.iter().map(|v| (v.at.as_str(), v.v.as_str(), v.d.as_str())).collect();
        assert_eq!(got, [("", "C:", "/Shared"), ("/Home", "C:", "/Users/me"), ("/Disk E", "E:", ""), ("/Disk E/deep/other", "C:", "/Archive")]);
        // an ordinary share is only itself, and so is one whose disk is not read yet
        assert_eq!(views(&[("E:", &VolumeIndex::with_leading(&[]))], p("E:", ""), |_, _, _| None).len(), 1);
        assert_eq!(views(&[], p("E:", ""), |_, _, _| None).len(), 1);
    }

    #[test]
    fn real_addresses() {
        assert_eq!(address(r"\\?\f:\"), Some(p("F:", "")));
        assert_eq!(address(r"\\?\C:\Users\me"), Some(p("C:", "/Users/me")));
        assert_eq!(address(r"\\?\UNC\pc\x"), None);
        assert_eq!(address(r"\\?\Volume{1}\"), None);
    }
}
