//! Krenaktron fork: typing letters in a list selects the item they start, as in the Finder. The search stays in Rust, so a
//! folder (or search results) with hundreds of thousands of names answers at once.
//!
//! What the Finder does, measured on macOS 27 (2026-12-23) with keys sent to it: letters typed one after the other add up;
//! about 1.1 s after the last one the next letter starts afresh; capitals and accents do not count; when no name starts with
//! what was typed, the next one in alphabetical order is selected. The order is the names', whatever the list is sorted by.

use crate::Folder;
use rayon::prelude::*;
use std::cmp::Ordering;
use unicode_normalization::{UnicodeNormalization, char::is_combining_mark};

/// A name as it is compared: no accents, no capitals.
fn folded(name: &str) -> String {
    if name.is_ascii() {
        return name.to_ascii_lowercase();
    }
    name.nfd().filter(|c| !is_combining_mark(*c)).flat_map(char::to_lowercase).collect()
}

#[uniffi::export]
impl Folder {
    /// The row to select for the letters `typed`: the first name in alphabetical order that starts with them.
    /// `after`: the same letters again, after the pause, with this row selected: the next name that starts with them (the first
    /// one after the last). `nearest`: with no such name, the next one in alphabetical order, or the last of all.
    /// `skip`: rows that cannot be selected (the headers of folded groups).
    pub fn type_select(&self, typed: String, after: Option<u32>, nearest: bool, skip: Vec<u32>) -> Option<u32> {
        let key = folded(&typed);
        if key.is_empty() {
            return None;
        }
        let skip: std::collections::HashSet<u32> = skip.into_iter().collect();
        let order = self.order.read().unwrap();
        let name = |r: u32| self.entries[order[r as usize] as usize].shown();
        // accents do not count in the order either: Árvore comes with the names in A, not after those in Z
        let by_name = |a: &u32, b: &u32| rf_core::sort::natural_cmp(&folded(name(*a)), &folded(name(*b))).then(a.cmp(b));
        let rows = (0..order.len() as u32).into_par_iter().filter(|r| !skip.contains(r));
        let hits: Vec<u32> = rows.clone().filter(|&r| folded(name(r)).starts_with(&key)).collect();
        if let Some(at) = after.filter(|a| hits.contains(a)) {
            if let Some(next) = hits.iter().filter(|r| by_name(r, &at) == Ordering::Greater).min_by(|a, b| by_name(a, b)) {
                return Some(*next);
            }
        }
        if let Some(first) = hits.into_iter().min_by(by_name) {
            return Some(first);
        }
        if !nearest {
            return None;
        }
        rows.clone().filter(|&r| folded(name(r)) > key).min_by(by_name).or_else(|| rows.max_by(by_name))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::SortColumn;

    fn folder(names: &[&str]) -> (std::path::PathBuf, std::sync::Arc<Folder>) {
        use std::sync::atomic::{AtomicU32, Ordering::Relaxed};
        static N: AtomicU32 = AtomicU32::new(0);
        let dir = std::env::temp_dir().join(format!("rf-typing-{}-{}", std::process::id(), N.fetch_add(1, Relaxed)));
        std::fs::create_dir_all(&dir).unwrap();
        for n in names {
            std::fs::write(dir.join(n), "x").unwrap();
        }
        let f = Folder::open(dir.display().to_string(), SortColumn::Name, false, true, false).unwrap();
        (dir, f)
    }

    #[test]
    fn letters_select_the_name_they_start() {
        let (dir, f) = folder(&["Alpha", "Ana.txt", "anb.txt", "Árvore", "Beta", "Carta 1", "Carta 2", "Delta", "Foto 2", "Foto 10", "zebra"]);
        let named = |r: Option<u32>| r.and_then(|r| f.item(r)).map(|i| i.name).unwrap_or("-".into());
        let go = |t: &str| named(f.type_select(t.into(), None, true, vec![]));
        // the list is sorted backwards: the first in alphabetical order is still the one
        assert_eq!(go("a"), "Alpha");
        assert_eq!(go("AN"), "Ana.txt");
        assert_eq!(go("anb"), "anb.txt");
        assert!(go("ar").ends_with("rvore"));
        assert!(go("ár").ends_with("rvore"));
        assert_eq!(go("carta 2"), "Carta 2");
        assert_eq!(go("foto"), "Foto 2");
        // no name starts so: the next one in alphabetical order, the last one after them all
        assert_eq!(go("e"), "Foto 2");
        assert_eq!(go("x"), "zebra");
        assert_eq!(go("zz"), "zebra");
        assert_eq!(f.type_select("a ".into(), None, false, vec![]), None);
        // the same letter again goes round the names that start with it
        let one = f.type_select("c".into(), None, true, vec![]);
        let two = f.type_select("c".into(), one, true, vec![]);
        assert_eq!((named(one).as_str(), named(two).as_str()), ("Carta 1", "Carta 2"));
        assert_eq!(f.type_select("c".into(), two, true, vec![]), one);
        // a folded group's row is left out
        assert_eq!(named(f.type_select("c".into(), None, true, vec![one.unwrap()])), "Carta 2");
        std::fs::remove_dir_all(dir).unwrap();
    }
}
