//! Which disks the server serves, looked at again every few seconds. A disk can be late (a USB case still waking when Windows
//! starts the service), be unplugged, or come back: the list follows, without restarting the service.
//!
//! A disk keeps its place in `State::volumes` for the life of the server (its thread and `Sync` know it by that place): one
//! that went away is only marked `present: false`, and takes the same place when it comes back.

use crate::net::{Served, State};

/// A disk found on this computer now.
#[derive(Debug, Clone, PartialEq)]
pub struct Found {
    pub letter: String,
    pub label: String,
    pub serial: u32,
}

/// Who keeps a disk's index up to date.
#[derive(Debug, Clone, Copy, PartialEq)]
pub enum Followed {
    /// No thread: one is started when the disk is there.
    No,
    Yes,
    /// Read once, its thread is done (the disk has no change journal): not started again while the disk stays.
    Once,
}

/// A disk must be missing this many looks in a row to be taken as gone: a USB disk that only hiccups stays listed.
const MISSES: u8 = 2;

/// Brings the served disks in line with the ones `found` now. The answer is the places of the disks that need a thread
/// (already marked as followed). `changed` says what to write in the log.
pub fn settle(state: &State, found: &[Found]) -> (Vec<usize>, Vec<String>) {
    let mut all = state.volumes.write().unwrap_or_else(|e| e.into_inner());
    let (mut start, mut changed) = (Vec::new(), Vec::new());
    let same = |s: &Served, f: &Found| s.serial == f.serial && s.letter.eq_ignore_ascii_case(&f.letter);
    for v in all.iter_mut() {
        if found.iter().any(|f| same(v, f)) {
            v.misses = 0;
        } else if v.present {
            v.misses += 1;
            if v.misses >= MISSES {
                v.present = false;
                changed.push(format!("{} is gone", v.letter));
                // its thread keeps the index on disk and lets it go; a disk read once has no thread any more
                if v.followed != Followed::Yes {
                    v.index = None;
                    v.followed = Followed::No;
                }
            }
        }
    }
    for f in found {
        let i = match all.iter().position(|s| same(s, f)) {
            Some(i) => i,
            None => {
                all.push(Served::new(&f.letter, &f.label, f.serial));
                // the same place in both lists: added while the volumes are locked
                let place = state.sync.add();
                debug_assert_eq!(place, all.len() - 1);
                changed.push(format!("{} found", f.letter));
                all.len() - 1
            }
        };
        let v = &mut all[i];
        if !v.present {
            v.present = true;
            changed.push(format!("{} is back", v.letter));
            if v.index.is_none() {
                v.state = "reading".into();
            }
        }
        v.label.clone_from(&f.label);
        if v.followed == Followed::No {
            v.followed = Followed::Yes;
            start.push(i);
        }
    }
    (start, changed)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::net::{listing, Sync};
    use std::sync::RwLock;

    fn state() -> State {
        State { volumes: RwLock::new(Vec::new()), shares: RwLock::new(Vec::new()), data: std::env::temp_dir(), sync: Sync::new(0) }
    }
    fn disk(letter: &str, serial: u32) -> Found {
        Found { letter: letter.into(), label: format!("disk {serial}"), serial }
    }
    fn listed(s: &State) -> Vec<String> {
        listing(s).volumes.iter().map(|v| v.letter.clone()).collect()
    }
    /// What a disk's thread does when it ends because the disk is gone.
    fn thread_ends(s: &State, i: usize) {
        let mut all = s.volumes.write().unwrap();
        all[i].index = None;
        all[i].followed = Followed::No;
    }

    #[test]
    fn a_disk_that_wakes_after_the_server_is_served() {
        let s = state();
        assert_eq!(settle(&s, &[disk("C:", 1)]).0, vec![0]);
        assert_eq!(listed(&s), ["C:"]);
        // the USB case woke: its two disks come in, and only they get a thread
        assert_eq!(settle(&s, &[disk("C:", 1), disk("D:", 2), disk("F:", 3)]).0, vec![1, 2]);
        assert_eq!(listed(&s), ["C:", "D:", "F:"]);
        assert!(settle(&s, &[disk("C:", 1), disk("D:", 2), disk("F:", 3)]).0.is_empty());
    }

    #[test]
    fn a_disk_leaves_and_takes_its_place_again() {
        let s = state();
        settle(&s, &[disk("C:", 1), disk("D:", 2)]);
        // one miss is a hiccup, two are a disk that went away
        settle(&s, &[disk("C:", 1)]);
        assert_eq!(listed(&s), ["C:", "D:"]);
        settle(&s, &[disk("C:", 1)]);
        assert_eq!(listed(&s), ["C:"]);
        // back before its thread noticed: the same thread goes on, never a second one
        assert!(settle(&s, &[disk("C:", 1), disk("D:", 2)]).0.is_empty());
        assert_eq!(listed(&s), ["C:", "D:"]);
        // gone for good, its thread ended; back later: the same place, a new thread
        settle(&s, &[disk("C:", 1)]);
        settle(&s, &[disk("C:", 1)]);
        thread_ends(&s, 1);
        assert_eq!(settle(&s, &[disk("C:", 1), disk("D:", 2)]).0, vec![1]);
        assert_eq!(s.volumes.read().unwrap().len(), 2);
    }

    #[test]
    fn another_disk_with_the_same_letter_is_another_disk() {
        let s = state();
        settle(&s, &[disk("D:", 2)]);
        settle(&s, &[disk("D:", 9)]);
        let (start, _) = settle(&s, &[disk("D:", 9)]);
        assert!(start.is_empty(), "started the first time it was seen");
        let l = listing(&s);
        assert_eq!(l.volumes.iter().map(|v| v.serial).collect::<Vec<_>>(), [9]);
    }

    #[test]
    fn a_disk_read_once_is_not_read_again_while_it_stays() {
        let s = state();
        settle(&s, &[disk("D:", 2)]);
        s.volumes.write().unwrap()[0].followed = Followed::Once;
        assert!(settle(&s, &[disk("D:", 2)]).0.is_empty());
        settle(&s, &[]);
        settle(&s, &[]);
        assert_eq!(settle(&s, &[disk("D:", 2)]).0, vec![0]);
    }

    #[test]
    fn a_sync_does_not_wait_for_a_disk_without_a_thread() {
        let s = state();
        settle(&s, &[disk("D:", 2)]);
        s.sync.leave(0);
        let t = std::time::Instant::now();
        s.sync.now_all(&[0]);
        assert!(t.elapsed().as_millis() < 500);
    }
}
