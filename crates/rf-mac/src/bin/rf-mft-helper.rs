//! Krenaktron fork: the NTFS reading service of rustyfiles' instant search.
//!
//! WHY a service: a disk's raw device belongs to root (root:operator, 0640), and reading the MFT straight from it is what makes the
//! search instant. The app never runs as root; this small program does, installed once from the app's Settings (the owner types
//! the password in macOS' own dialog), and it does one thing only: it sends the MFT of an NTFS partition, read-only. It writes
//! nothing to any disk, runs no command, and sends no file's contents; the app parses the records itself, without privilege.
//!
//! `rf-mft-helper --serve <uid>`: listens on [`rf_mac::ntfsindex::SOCKET`], owned by that account and closed to every other one.
//! A request is one line, "MFT /dev/rdisk4s2"; the answer is "OK sector record total" and the table's bytes, or "ERR why".
//! Krenaktron fork: or "TOUCH /dev/rdisk4s2" (Settings › Disks keeps the disk awake): one block of the MFT is read and thrown
//! away, and the answer is "OK" or "ERR why"; no byte of the disk is sent.

use std::io::{BufRead, BufReader, BufWriter, Read, Write};
use std::os::unix::fs::PermissionsExt;
use std::os::unix::net::{UnixListener, UnixStream};
use std::sync::atomic::AtomicBool;

/// "/dev/rdisk" + digits + "s" + digits: a partition of a disk, nothing else (not a whole disk, not a file).
fn is_partition(path: &str) -> bool {
    let Some(rest) = path.strip_prefix("/dev/rdisk") else { return false };
    let Some((disk, part)) = rest.split_once('s') else { return false };
    let digits = |s: &str| !s.is_empty() && s.len() <= 4 && s.bytes().all(|b| b.is_ascii_digit());
    digits(disk) && digits(part)
}

fn serve_one(stream: UnixStream) {
    let mut reader = BufReader::new(&stream);
    let mut line = String::new();
    // one short line, then the answer; a client that sends more is not read further
    if reader.by_ref().take(256).read_line(&mut line).is_err() {
        return;
    }
    let mut out = BufWriter::with_capacity(4 << 20, &stream);
    let line = line.trim_end();
    let touch = line.starts_with("TOUCH ");
    let device = line.strip_prefix("MFT ").or_else(|| line.strip_prefix("TOUCH ")).unwrap_or("");
    if !is_partition(device) {
        let _ = writeln!(out, "ERR not a disk partition: {device}");
        return;
    }
    // read-only: the file is opened for reading and nothing else
    let dev = match std::fs::File::open(device) {
        Ok(f) => f,
        Err(e) => {
            let _ = writeln!(out, "ERR {device}: {e}");
            return;
        }
    };
    if touch {
        // a block picked by the clock: a different one each time
        let pick = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_nanos() as u64 / 997).unwrap_or(0);
        let _ = match rf_mac::mft::touch_mft(&dev, pick) {
            Ok(()) => writeln!(out, "OK"),
            Err(e) => writeln!(out, "ERR {device}: {e}"),
        };
        let _ = out.flush();
        return;
    }
    if let Err(e) = rf_mac::mft::stream_mft(&dev, &mut out, &AtomicBool::new(false)) {
        // before the "OK" line the app reads this; after it, the stream ends short and the app reports it
        let _ = writeln!(out, "ERR {device}: {e}");
    }
    let _ = out.flush();
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let uid = match args.as_slice() {
        [_, flag, uid] if flag == "--serve" => uid.parse::<u32>().ok(),
        _ => None,
    };
    let Some(uid) = uid else {
        eprintln!("usage: rf-mft-helper --serve <uid>");
        std::process::exit(2);
    };
    let socket = rf_mac::ntfsindex::SOCKET;
    let _ = std::fs::remove_file(socket);
    let listener = match UnixListener::bind(socket) {
        Ok(l) => l,
        Err(e) => {
            eprintln!("rf-mft-helper: {socket}: {e}");
            std::process::exit(1);
        }
    };
    // only the owner's account may connect (the folder, /var/run, is root's: nobody else can put a socket there)
    if std::os::unix::fs::chown(socket, Some(uid), None).is_err()
        || std::fs::set_permissions(socket, std::fs::Permissions::from_mode(0o600)).is_err()
    {
        eprintln!("rf-mft-helper: could not restrict {socket}");
        let _ = std::fs::remove_file(socket);
        std::process::exit(1);
    }
    for stream in listener.incoming().flatten() {
        // each disk on its own thread, so two disks are read at once
        std::thread::spawn(move || serve_one(stream));
    }
}

#[cfg(test)]
mod tests {
    use super::is_partition;

    #[test]
    fn only_partitions_are_read() {
        assert!(is_partition("/dev/rdisk4s2"));
        assert!(is_partition("/dev/rdisk12s1"));
        for bad in ["/dev/rdisk4", "/dev/disk4s2", "/dev/rdisk4s2/../../etc", "/etc/passwd", "/dev/rdisks1", "/dev/rdisk4s", "/dev/rdisk4s2 x", ""] {
            assert!(!is_partition(bad), "{bad}");
        }
    }
}
