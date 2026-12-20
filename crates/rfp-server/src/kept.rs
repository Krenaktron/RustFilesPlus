//! Files the server must not lose, written so that a power cut leaves the old one or the new one, whole (Krenaktron fork,
//! 2026-12-20: the computer went off seconds after the list of Macs was saved; Windows had put the new file in place but not
//! yet its contents, and every Mac had lost its access).

use std::io::Write;
use std::path::Path;

/// Writes `bytes` at `path`: beside it first, down to the disk, and only then in its place.
pub fn write(path: &Path, bytes: &[u8]) -> std::io::Result<()> {
    if let Some(dir) = path.parent() {
        std::fs::create_dir_all(dir)?;
    }
    let mut name = path.file_name().unwrap_or_default().to_os_string();
    name.push(".part");
    let part = path.with_file_name(name);
    let written = (|| {
        let mut f = std::fs::File::create(&part)?;
        f.write_all(bytes)?;
        f.sync_all()
    })();
    written.and_then(|_| std::fs::rename(&part, path)).inspect_err(|_| {
        let _ = std::fs::remove_file(&part);
    })
}

#[cfg(test)]
mod tests {
    #[test]
    fn a_kept_file_is_replaced_whole() {
        let d = std::env::temp_dir().join(format!("rfp-kept-{}", std::process::id()));
        let p = d.join("a.json");
        super::write(&p, b"one").unwrap();
        super::write(&p, b"two").unwrap();
        assert_eq!(std::fs::read(&p).unwrap(), b"two");
        assert_eq!(std::fs::read_dir(&d).unwrap().count(), 1, "nothing is left beside it");
        let _ = std::fs::remove_dir_all(&d);
    }
}
