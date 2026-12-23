//! One folder of a share, listed on this computer for the Mac (Krenaktron fork, 2026-12-20). Over SMB macOS asks for every item
//! apart: a folder of 2,500 items took 3 to 10 s to open on the Mac, and takes 10 to 50 ms here. The folder is read from the
//! file system when asked, not from the index: the index has no creation dates and follows the disk a few seconds behind, and
//! a file renamed a moment ago must show its new name. Read only: names, sizes, dates and attributes.

use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

use rayon::prelude::*;

use unicode_normalization::UnicodeNormalization;

use crate::netproto::{Place, ReadAsk, ShareInfo, TagsAsk, WireItem, WireTags, hex};

/// Where a place is on this computer. Only what a share shows is listed, and only plain names: no `..`, no stream (`a:b`).
pub fn real_path(shares: &[ShareInfo], at: &Place) -> Option<PathBuf> {
    let shown = shares.iter().any(|s| Place { v: s.letter.clone(), d: s.inside.clone() }.holds(&at.v, &at.d));
    let letter = at.v.as_bytes();
    let plain = at.d.is_empty()
        || at.d.strip_prefix('/').is_some_and(|d| d.split('/').all(|c| !matches!(c, "" | "." | "..") && !c.contains(['\\', ':', '\0'])));
    // what Windows keeps to itself, and the Mac's user cannot open: the share says so
    let kept = at.d.split('/').any(|c| c.eq_ignore_ascii_case("System Volume Information") || c.eq_ignore_ascii_case("$RECYCLE.BIN"));
    if !shown || !plain || kept || letter.len() != 2 || !letter[0].is_ascii_alphabetic() || letter[1] != b':' {
        return None;
    }
    // \\?\: names are taken as they are (a name ending in a dot or a space, a long path)
    Some(PathBuf::from(format!(r"\\?\{}{}\", at.v, at.d.replace('/', r"\"))))
}

/// Unix milliseconds; 0: unknown or before 1970, as the Mac's own listing says it.
fn ms(t: std::io::Result<SystemTime>) -> i64 {
    t.ok().and_then(|t| t.duration_since(UNIX_EPOCH).ok()).map_or(0, |d| d.as_millis() as i64)
}

#[cfg(windows)]
fn attributes(m: &std::fs::Metadata) -> u32 {
    std::os::windows::fs::MetadataExt::file_attributes(m)
}

#[cfg(not(windows))]
fn attributes(m: &std::fs::Metadata) -> u32 {
    if m.is_dir() { 0x10 } else { 0 }
}

/// When the folder was made: the Mac compares it with what the share says, and so knows both speak of the same folder.
fn created(dir: &Path) -> std::io::Result<i64> {
    Ok(ms(std::fs::metadata(dir)?.created()))
}

/// Everything in `dir`, and when `dir` was made. On Windows the figures come with the names, with no question per item. A name
/// that is not text (half a surrogate pair) fails the whole list: the Mac then lists the folder itself.
pub fn list(dir: &Path) -> std::io::Result<(i64, Vec<WireItem>)> {
    let made = created(dir)?;
    let mut out = Vec::new();
    for e in std::fs::read_dir(dir)? {
        let e = e?;
        let n = e.file_name().into_string().map_err(|_| std::io::Error::other("a name that is not text"))?;
        let m = e.metadata()?;
        let f = m.is_dir();
        out.push(WireItem { n, f, s: if f { 0 } else { m.len() }, m: ms(m.modified()), c: ms(m.created()), a: attributes(&m) });
    }
    Ok((made, out))
}

/// How many items `dir` holds, as the Mac counts them: names starting with a dot are left out.
pub fn count(dir: &Path) -> std::io::Result<(i64, usize)> {
    let made = created(dir)?;
    let mut n = 0;
    for e in std::fs::read_dir(dir)? {
        if !e?.file_name().to_string_lossy().starts_with('.') {
            n += 1;
        }
    }
    Ok((made, n))
}

/// Where macOS keeps an item's Finder tags on a Windows disk: a named stream of the item (the `:` of the attribute's name is a
/// private character there).
const TAGS: &str = "com.apple.metadata\u{F022}_kMDItemUserTags";

/// The item's tags as macOS wrote them, `None` when it has none. Only this stream is read, never the file's contents, and a
/// file kept online only is not brought down.
fn tags_of(item: &Path) -> Option<String> {
    use std::io::Read;
    let mut stream = item.as_os_str().to_owned();
    stream.push(":");
    stream.push(TAGS);
    let mut o = std::fs::OpenOptions::new();
    o.read(true);
    #[cfg(windows)]
    {
        use std::os::windows::fs::OpenOptionsExt;
        // FILE_FLAG_OPEN_NO_RECALL | FILE_FLAG_BACKUP_SEMANTICS (a folder's stream)
        o.custom_flags(0x0010_0000 | 0x0200_0000);
    }
    let mut b = Vec::new();
    o.open(stream).ok()?.take(1 << 16).read_to_end(&mut b).ok()?;
    (!b.is_empty()).then(|| hex(&b))
}

/// The Finder tags of everything in a folder, or of the items named, and when the folder was made.
pub fn tags(shares: &[ShareInfo], ask: &TagsAsk) -> std::io::Result<(i64, Vec<WireTags>)> {
    let no = || std::io::Error::other("not in a share");
    let dir = real_path(shares, &Place { v: ask.v.clone(), d: ask.d.clone() }).ok_or_else(no)?;
    let made = created(&dir)?;
    let names = if ask.n.is_empty() {
        std::fs::read_dir(&dir)?.filter_map(|e| e.ok()?.file_name().into_string().ok()).collect()
    } else {
        ask.n.clone()
    };
    // four at a time for the whole server: on a computer with many cores, one question per core at once is far more than a disk
    // in a USB case should be given
    static FEW: std::sync::LazyLock<Option<rayon::ThreadPool>> = std::sync::LazyLock::new(|| rayon::ThreadPoolBuilder::new().num_threads(4).build().ok());
    let look = || names
        .into_par_iter()
        .filter_map(|n| {
            let item = real_path(shares, &Place { v: ask.v.clone(), d: format!("{}/{n}", ask.d) })?;
            // without the separator a folder's path ends in
            let item = PathBuf::from(item.to_str()?.trim_end_matches('\\'));
            tags_of(&item).map(|x| WireTags { n, x })
        })
        .collect();
    let Some(few) = FEW.as_ref() else { return Err(std::io::Error::other("no threads")) };
    Ok((made, few.install(look)))
}

/// Where `parts` (accents with their letters) really is under `base`, when a name on the way is kept on the disk with an accent apart
/// from its letter; `None`: every name is as asked, and the Mac opens the file through the share itself, or there is no such file.
/// The names are compared with what the disk lists, not tried: a name kept both ways is the one asked for exactly.
fn kept_apart(base: &Path, parts: &str) -> Option<PathBuf> {
    let mut at = base.to_path_buf();
    let mut apart = false;
    for part in parts.split('/').filter(|p| !p.is_empty()) {
        if part.is_ascii() {
            at.push(part);
            continue;
        }
        let mut other = None;
        let mut exact = false;
        for e in std::fs::read_dir(&at).ok()? {
            let Ok(n) = e.ok()?.file_name().into_string() else { continue };
            if n == part {
                exact = true;
                break;
            }
            if other.is_none() && n.nfc().eq(part.nfc()) {
                other = Some(n);
            }
        }
        if exact {
            at.push(part);
        } else {
            at.push(other?);
            apart = true;
        }
    }
    apart.then_some(at)
}

/// The top of the disk `letter`. Elsewhere than on Windows (the tests) a folder stands for it.
fn disk(letter: &str) -> PathBuf {
    if cfg!(windows) { PathBuf::from(format!(r"\\?\{letter}\")) } else { std::env::temp_dir().join(format!("rfp-disk-{}-{letter}", std::process::id())) }
}

/// A file macOS cannot open through the share (`READ`), opened for reading, its size and when it was written. Only one a share shows,
/// and only when its path is kept with an accent apart: every other file goes through Windows sharing, never through here.
pub fn open_apart(shares: &[ShareInfo], ask: &ReadAsk) -> std::io::Result<(std::fs::File, u64, i64)> {
    let no = |why: &str| std::io::Error::other(why.to_string());
    // the same rules as for a folder: in a share, plain names
    real_path(shares, &Place { v: ask.v.clone(), d: ask.d.clone() }).ok_or_else(|| no("not in a share"))?;
    let path = kept_apart(&disk(&ask.v), &ask.d).ok_or_else(|| no("opens through the share"))?;
    let mut o = std::fs::OpenOptions::new();
    o.read(true);
    #[cfg(windows)]
    {
        // FILE_FLAG_OPEN_NO_RECALL: a file kept online only is not brought down
        std::os::windows::fs::OpenOptionsExt::custom_flags(&mut o, 0x0010_0000);
    }
    let f = o.open(path)?;
    let m = f.metadata()?;
    if !m.is_file() {
        return Err(no("not a file"));
    }
    if m.len() > ask.max {
        return Err(no("too large"));
    }
    Ok((f, m.len(), ms(m.modified())))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_what_a_share_shows_is_listed() {
        let shares = [ShareInfo { name: "Data".into(), letter: "D:".into(), inside: "".into() }, ShareInfo { name: "Shared".into(), letter: "C:".into(), inside: "/Shared".into() }];
        let at = |v: &str, d: &str| real_path(&shares, &Place { v: v.into(), d: d.into() }).map(|p| p.to_string_lossy().into_owned());
        assert_eq!(at("D:", "").as_deref(), Some(r"\\?\D:\"));
        assert_eq!(at("D:", "/Projects/2026 ").as_deref(), Some(r"\\?\D:\Projects\2026 \"));
        assert_eq!(at("C:", "/shared/a").as_deref(), Some(r"\\?\C:\shared\a\"));
        for (v, d) in [("C:", ""), ("C:", "/Windows"), ("C:", "/Shared/../Windows"), ("C:", "/Shared2"), ("E:", "/x"), ("D:", "/a//b"), ("D:", "/a:b"), ("D:", r"/a\..\b"), ("D:", "a"), ("D:", "/System Volume Information"), ("D:", "/$Recycle.Bin/S-1")] {
            assert_eq!(at(v, d), None, "{v}{d}");
        }
    }

    #[test]
    fn only_a_path_with_an_accent_apart_is_found() {
        let d = std::env::temp_dir().join(format!("rfp-apart-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        let (with, apart) = ("Ac\u{E3}o", "Aca\u{303}o");
        std::fs::create_dir_all(d.join(apart)).unwrap();
        std::fs::create_dir_all(d.join("Plain/M\u{FA}sica")).unwrap();
        std::fs::write(d.join(apart).join("a.png"), b"12345").unwrap();
        std::fs::write(d.join("Plain/M\u{FA}sica/b.png"), b"1").unwrap();
        // a folder kept apart, and a file straight in it
        let found = kept_apart(&d, &format!("/{with}/a.png")).unwrap();
        assert!(found.to_str().unwrap().ends_with(&format!("{apart}/a.png")));
        assert_eq!(std::fs::read(found).unwrap(), b"12345");
        // what the Mac opens itself is not given, nor what is not there
        assert_eq!(kept_apart(&d, "/Plain/M\u{FA}sica/b.png"), None);
        assert_eq!(kept_apart(&d, "/Plain"), None);
        assert_eq!(kept_apart(&d, "/N\u{E3}o/a.png"), None);
        let _ = std::fs::remove_dir_all(&d);
    }

    #[test]
    fn a_folder_is_listed_with_its_figures() {
        let d = std::env::temp_dir().join(format!("rfp-folders-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(d.join("Música")).unwrap();
        std::fs::write(d.join("logo.psd"), b"12345").unwrap();
        std::fs::write(d.join(".secret"), b"").unwrap();
        let (made, items) = list(&d).unwrap();
        assert!(made > 0 && items.len() == 3);
        let of = |n: &str| items.iter().find(|i| i.n == n).unwrap();
        assert!(!of("logo.psd").f && of("logo.psd").s == 5 && of("logo.psd").m > 0 && of("logo.psd").c > 0);
        assert!(items.iter().any(|i| i.f && i.s == 0) && !of(".secret").f);
        assert_eq!(count(&d).unwrap(), (made, 2));
        assert!(list(&d.join("gone")).is_err());
        let _ = std::fs::remove_dir_all(&d);
    }
}
