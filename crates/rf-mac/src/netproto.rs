//! The RustFilesPlus network protocol (Krenaktron fork): what the server and the Mac app say to each other, and the client.
//! One file shared by `crates/rfp-server` (by `#[path]`) and the Mac app's core, as `mft.rs` is: a change in one is a change
//! in both.
//!
//! Pairing, with nothing to type: whoever opens one of the computer's shares on the Mac already has its Windows password,
//! and that is the proof asked. The Mac says which share (`PAIR`); the server picks a file of that share and asks for the
//! SHA-256 of a piece of it, mixed with a random number and with the certificate the Mac sees (so a machine in the middle
//! cannot pass another Mac's answer on). The Mac reads the piece through the share; the server reads it on its disk. When
//! they agree the server gives its token, and the Mac keeps `rfp1:<token>:<certificate SHA-256>` (Keychain): from then on
//! it only talks to the server with that certificate, and sends the token. Nothing is written anywhere; the piece itself
//! never travels. Only names, sizes, dates, attributes and Finder tags leave the server; a file's contents go through the
//! share, but for the files macOS cannot open through one (`READ`).
//!
//! After TLS, the client sends one line per request and gets:
//! - `PAIR {"share":"Data"}` → `CHALLENGE {"path":"/Projects/logo.psd","offset":8192,"len":4096,"nonce":"…"}` (the path
//!   inside the share); the client answers `PROOF <hex>` (→ `OK <token>` or `ERR …`, then the connection is closed) or
//!   `SKIP` when it cannot read that file (→ another `CHALLENGE`, five at most);
//! - `HELLO <token>` → `OK rfp-server <version>` (or `ERR …` and the connection is closed);
//! - `VOLUMES` → one JSON line: the volumes (letter, label, serial, files, folders, state) and the shares;
//! - `SEARCH <json>` (`{"q":"psd","hidden":false,"offset":0,"limit":5000}`) → `OK <total> <sent>`, one JSON line per hit
//!   (`{"v":"D:","d":"/Projects","n":"logo.psd","f":false,"s":123,"m":1700000000000,"h":false}`), then `END`;
//! - `SYNC [D: F: …]` → `OK` once those disks (every disk without a list) have read their change journal (up to 3 s): sent
//!   before a search, so what was just renamed or deleted through a share shows as it is now;
//! - `LIST {"v":"D:","d":"/Projects"}` → `OK <items> <created>` (when the folder was made, Unix ms), one JSON line per item
//!   (`{"n":"logo.psd","f":false,"s":123,"m":1700000000000,"c":1700000000000,"a":32}`), then `END`: the folder as it is now
//!   on the disk. `COUNT` with the same → `OK <items> <created>`. Only folders a share shows;
//! - `TAGS {"v":"D:","d":"/Projects"}` → `OK <tagged> <created>`, one JSON line per item with Finder tags
//!   (`{"n":"logo.psd","x":"62706c…"}`, the tags as macOS keeps them, in hexadecimal), then `END`; with `"n":["a/b.psd",…]`,
//!   of those items of the folder only;
//! - `READ {"v":"D:","d":"/Projects/Ação.png","max":104857600}` → `OK <bytes> <written>` and then the file's bytes; `ERR …` when it is larger
//!   than `max`, is not in a share, or macOS can open it itself. Only for a path kept on the disk with an accent apart from its
//!   letter: macOS always asks a share for the accent with its letter, and Windows answers that there is no such file;
//! - `KEEPAWAKE` → the disks the server keeps awake (`{"letters":["D:"],"seconds":60}`); `KEEPAWAKE <json>` changes them.

use std::io::{BufRead, BufReader, Write};
use std::net::TcpStream;
use std::sync::Arc;

use rustls::pki_types::{CertificateDer, ServerName, UnixTime};
use serde::{Deserialize, Serialize};

pub const PORT: u16 = 47800;
pub const NAME: &str = "rfp-server";

/// ring, not aws-lc (which needs CMake and a C toolchain set up for it on Windows). rustls marks ring's provider deprecated
/// for its lack of post-quantum key exchange; the classic TLS 1.3 it gives is what this local-network link needs.
#[allow(deprecated)]
pub fn provider() -> Arc<rustls::crypto::CryptoProvider> {
    Arc::new(rustls::crypto::ring::default_provider())
}

/// Equal, in a time that does not depend on where the first difference is (the token is checked with it).
pub fn same(a: &[u8], b: &[u8]) -> bool {
    a.len() == b.len() && a.iter().zip(b).fold(0u8, |acc, (x, y)| acc | (x ^ y)) == 0
}

pub fn hex(b: &[u8]) -> String {
    b.iter().map(|x| format!("{x:02x}")).collect()
}

pub fn unhex(s: &str) -> Option<Vec<u8>> {
    (s.len() % 2 == 0).then_some(())?;
    (0..s.len()).step_by(2).map(|i| u8::from_str_radix(s.get(i..i + 2)?, 16).ok()).collect()
}

pub fn sha256(b: &[u8]) -> [u8; 32] {
    let d = ring::digest::digest(&ring::digest::SHA256, b);
    let mut out = [0u8; 32];
    out.copy_from_slice(d.as_ref());
    out
}

#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
pub struct VolumeInfo {
    pub letter: String,
    pub label: String,
    pub serial: u32,
    pub files: u64,
    pub folders: u64,
    pub state: String,
}

#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
pub struct ShareInfo {
    pub name: String,
    /// The volume ("D:") and the folder inside it it shows ("" for the root).
    pub letter: String,
    pub inside: String,
}

#[derive(Serialize, Deserialize, Debug, Clone, PartialEq, Default)]
pub struct Listing {
    pub volumes: Vec<VolumeInfo>,
    pub shares: Vec<ShareInfo>,
}

#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct SearchAsk {
    pub q: String,
    #[serde(default)]
    pub hidden: bool,
    #[serde(default)]
    pub offset: usize,
    /// 0: every hit.
    #[serde(default)]
    pub limit: usize,
    /// Only what is in these folders (the shares connected on the Mac); empty: every disk. Without it a search sent every
    /// hit of the computer over the network, and the Mac threw most of them away (2026-12-19: 447,000 sent for 8,000). A
    /// server from before this does not know it and still sends everything.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub within: Vec<Place>,
    /// Only what is straight in those folders, not in the ones below them.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub direct: bool,
}

/// A folder of a disk: "D:" and "/Projects" ("": the whole disk).
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
pub struct Place {
    pub v: String,
    pub d: String,
}

impl Place {
    /// Whether the folder `dir` of `letter` is this one or inside it (Windows names are compared without case).
    pub fn holds(&self, letter: &str, dir: &str) -> bool {
        let (d, inside) = (dir.as_bytes(), self.d.as_bytes());
        self.v.eq_ignore_ascii_case(letter)
            && d.len() >= inside.len()
            && d[..inside.len()].eq_ignore_ascii_case(inside)
            && (inside.is_empty() || d.len() == inside.len() || d[inside.len()] == b'/')
    }
}

/// A place seen from a folder asked about (`LINKS`): at `at` below it ("" the folder itself, "/Archive") is the folder `d` of
/// the disk `v`. More than one when folders inside it lead elsewhere on the computer (junctions).
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
pub struct View {
    pub at: String,
    pub v: String,
    pub d: String,
}

impl View {
    pub fn place(&self) -> Place {
        Place { v: self.v.clone(), d: self.d.clone() }
    }
}

#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
pub struct WireHit {
    pub v: String,
    pub d: String,
    pub n: String,
    pub f: bool,
    pub s: u64,
    pub m: i64,
    pub h: bool,
}

/// One item of a listed folder: its name, whether it is a folder, size, written and created (Unix ms) and Windows attributes.
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
pub struct WireItem {
    pub n: String,
    pub f: bool,
    pub s: u64,
    pub m: i64,
    pub c: i64,
    pub a: u32,
}

/// Which items' Finder tags: all those in the folder `d` of `v`, or (`n`) the ones at these places under it.
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
pub struct TagsAsk {
    pub v: String,
    pub d: String,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub n: Vec<String>,
}

/// A file macOS cannot open through the share: its path on the disk (accents with their letters) and the most bytes wanted.
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
pub struct ReadAsk {
    pub v: String,
    pub d: String,
    pub max: u64,
}

/// An item's Finder tags: the extended attribute macOS keeps them in (a property list), in hexadecimal.
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
pub struct WireTags {
    pub n: String,
    pub x: String,
}

/// Pairing: which share the Mac opens.
#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct PairAsk {
    pub share: String,
    /// The Mac's computer name, shown in the server's list of Macs with access (Krenaktron, 2026-12-18); an older
    /// Mac sends none.
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub name: String,
}

/// This computer's name as people know it ("Studio de Ana"), for the server's list of Macs.
pub fn this_computer_name() -> String {
    #[cfg(target_os = "macos")]
    {
        if let Ok(o) = std::process::Command::new("/usr/sbin/scutil").args(["--get", "ComputerName"]).output() {
            let n = String::from_utf8_lossy(&o.stdout).trim().to_string();
            if !n.is_empty() {
                return n;
            }
        }
    }
    std::env::var("HOSTNAME").unwrap_or_default()
}

/// Pairing: the piece of a file the Mac must read through the share.
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
pub struct Challenge {
    /// Inside the share, with `/`: "/Projects/logo.psd".
    pub path: String,
    pub offset: u64,
    pub len: u64,
    pub nonce: String,
}

/// The answer to a challenge: SHA-256 of a fixed word, the nonce, the server certificate's SHA-256 and the piece read.
pub fn proof(nonce: &str, cert_sha: &[u8; 32], piece: &[u8]) -> String {
    let mut c = ring::digest::Context::new(&ring::digest::SHA256);
    c.update(b"rfp-pair-1\n");
    c.update(nonce.as_bytes());
    c.update(cert_sha);
    c.update(piece);
    hex(c.finish().as_ref())
}

/// The disks a server keeps awake, and how often each is read.
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
pub struct KeepAwake {
    /// The volumes kept awake ("D:"); none: off.
    pub letters: Vec<String>,
    /// Seconds between two reads of each disk.
    pub seconds: u64,
}

impl Default for KeepAwake {
    fn default() -> Self {
        KeepAwake { letters: Vec::new(), seconds: 60 }
    }
}

// ---- the client side (the Mac app will use the same code; here it is the test client) ----

/// Trusts only the certificate whose SHA-256 the pairing code gave.
#[derive(Debug)]
struct Pinned {
    sha: [u8; 32],
    provider: Arc<rustls::crypto::CryptoProvider>,
}

impl rustls::client::danger::ServerCertVerifier for Pinned {
    fn verify_server_cert(
        &self, end_entity: &CertificateDer<'_>, _intermediates: &[CertificateDer<'_>], _name: &ServerName<'_>, _ocsp: &[u8],
        _now: UnixTime,
    ) -> Result<rustls::client::danger::ServerCertVerified, rustls::Error> {
        if sha256(end_entity) == self.sha {
            Ok(rustls::client::danger::ServerCertVerified::assertion())
        } else {
            Err(rustls::Error::General("this is not the paired server".into()))
        }
    }

    fn verify_tls12_signature(
        &self, message: &[u8], cert: &CertificateDer<'_>, dss: &rustls::DigitallySignedStruct,
    ) -> Result<rustls::client::danger::HandshakeSignatureValid, rustls::Error> {
        rustls::crypto::verify_tls12_signature(message, cert, dss, &self.provider.signature_verification_algorithms)
    }

    fn verify_tls13_signature(
        &self, message: &[u8], cert: &CertificateDer<'_>, dss: &rustls::DigitallySignedStruct,
    ) -> Result<rustls::client::danger::HandshakeSignatureValid, rustls::Error> {
        rustls::crypto::verify_tls13_signature(message, cert, dss, &self.provider.signature_verification_algorithms)
    }

    fn supported_verify_schemes(&self) -> Vec<rustls::SignatureScheme> {
        self.provider.signature_verification_algorithms.supported_schemes()
    }
}

/// Pairing: any certificate is taken, and remembered; it is the one pinned afterwards (and the proof is bound to it).
#[derive(Debug)]
struct FirstSeen {
    seen: std::sync::Mutex<Option<[u8; 32]>>,
    provider: Arc<rustls::crypto::CryptoProvider>,
}

impl rustls::client::danger::ServerCertVerifier for FirstSeen {
    fn verify_server_cert(
        &self, end_entity: &CertificateDer<'_>, _intermediates: &[CertificateDer<'_>], _name: &ServerName<'_>, _ocsp: &[u8],
        _now: UnixTime,
    ) -> Result<rustls::client::danger::ServerCertVerified, rustls::Error> {
        *self.seen.lock().unwrap_or_else(|e| e.into_inner()) = Some(sha256(end_entity));
        Ok(rustls::client::danger::ServerCertVerified::assertion())
    }

    fn verify_tls12_signature(
        &self, message: &[u8], cert: &CertificateDer<'_>, dss: &rustls::DigitallySignedStruct,
    ) -> Result<rustls::client::danger::HandshakeSignatureValid, rustls::Error> {
        rustls::crypto::verify_tls12_signature(message, cert, dss, &self.provider.signature_verification_algorithms)
    }

    fn verify_tls13_signature(
        &self, message: &[u8], cert: &CertificateDer<'_>, dss: &rustls::DigitallySignedStruct,
    ) -> Result<rustls::client::danger::HandshakeSignatureValid, rustls::Error> {
        rustls::crypto::verify_tls13_signature(message, cert, dss, &self.provider.signature_verification_algorithms)
    }

    fn supported_verify_schemes(&self) -> Vec<rustls::SignatureScheme> {
        self.provider.signature_verification_algorithms.supported_schemes()
    }
}

fn tcp(addr: &str, connect: std::time::Duration, answer: std::time::Duration) -> std::io::Result<TcpStream> {
    let tcp = std::net::ToSocketAddrs::to_socket_addrs(addr)?
        .find_map(|a| TcpStream::connect_timeout(&a, connect).ok())
        .ok_or_else(|| std::io::Error::new(std::io::ErrorKind::TimedOut, format!("{addr} does not answer")))?;
    tcp.set_read_timeout(Some(answer))?;
    // small questions go at once: held back for an acknowledgement, each one took 40 ms more
    tcp.set_nodelay(true)?;
    Ok(tcp)
}

/// A computer that is off or asleep must not hold a search up: 3 s to answer the call, a minute for a long answer.
const CONNECT: std::time::Duration = std::time::Duration::from_secs(3);
const ANSWER: std::time::Duration = std::time::Duration::from_secs(60);

/// Pairs with the server at `addr` through its share `share`: `read` reads a challenge's piece through the share on this
/// computer. The answer is the pairing code to keep.
pub fn pair(addr: &str, share: &str, mut read: impl FnMut(&Challenge) -> std::io::Result<Vec<u8>>) -> std::io::Result<String> {
    let p = provider();
    let verifier = Arc::new(FirstSeen { seen: std::sync::Mutex::new(None), provider: p.clone() });
    let config = rustls::ClientConfig::builder_with_provider(p)
        .with_safe_default_protocol_versions()
        .map_err(std::io::Error::other)?
        .dangerous()
        .with_custom_certificate_verifier(verifier.clone())
        .with_no_client_auth();
    let name = ServerName::try_from(NAME).map_err(std::io::Error::other)?.to_owned();
    let conn = rustls::ClientConnection::new(Arc::new(config), name).map_err(std::io::Error::other)?;
    let mut c = Client { input: BufReader::new(rustls::StreamOwned::new(conn, tcp(addr, CONNECT, ANSWER)?)) };
    let mut line = c.ask(&format!("PAIR {}", serde_json::to_string(&PairAsk { share: share.to_string(), name: this_computer_name() }).map_err(std::io::Error::other)?))?;
    loop {
        let Some(json) = line.strip_prefix("CHALLENGE ") else {
            return Err(std::io::Error::new(std::io::ErrorKind::PermissionDenied, line.strip_prefix("ERR ").unwrap_or(&line).to_string()));
        };
        let ch: Challenge = serde_json::from_str(json).map_err(std::io::Error::other)?;
        let cert = verifier.seen.lock().unwrap_or_else(|e| e.into_inner()).ok_or_else(|| std::io::Error::other("no certificate"))?;
        line = match read(&ch) {
            Ok(piece) => {
                let answer = c.ask(&format!("PROOF {}", proof(&ch.nonce, &cert, &piece)))?;
                return match answer.strip_prefix("OK ") {
                    Some(token) => Ok(format!("rfp1:{}:{}", token.trim(), hex(&cert))),
                    None => Err(std::io::Error::new(std::io::ErrorKind::PermissionDenied, answer.strip_prefix("ERR ").unwrap_or(&answer).to_string())),
                };
            }
            Err(_) => c.ask("SKIP")?,
        };
    }
}

pub struct Client {
    input: BufReader<rustls::StreamOwned<rustls::ClientConnection, TcpStream>>,
}

impl Drop for Client {
    /// Says goodbye in TLS (close_notify), so the server sees a clean end.
    fn drop(&mut self) {
        let tls = self.input.get_mut();
        tls.conn.send_close_notify();
        let _ = tls.flush();
    }
}

impl Client {
    /// Connects to `addr` ("192.168.1.20:47800") with a pairing code, and says hello.
    pub fn connect(addr: &str, pairing: &str) -> std::io::Result<Client> {
        Client::connect_within(addr, pairing, CONNECT, ANSWER)
    }

    /// The same, waiting at most `connect` for the computer and `answer` for each answer.
    pub fn connect_within(addr: &str, pairing: &str, connect: std::time::Duration, answer: std::time::Duration) -> std::io::Result<Client> {
        let bad = || std::io::Error::new(std::io::ErrorKind::InvalidInput, "not a pairing code");
        let mut parts = pairing.trim().split(':');
        let (Some("rfp1"), Some(token), Some(fp)) = (parts.next(), parts.next(), parts.next()) else { return Err(bad()) };
        let sha: [u8; 32] = unhex(fp).and_then(|v| v.try_into().ok()).ok_or_else(bad)?;
        let p = provider();
        let config = rustls::ClientConfig::builder_with_provider(p.clone())
            .with_safe_default_protocol_versions()
            .map_err(std::io::Error::other)?
            .dangerous()
            .with_custom_certificate_verifier(Arc::new(Pinned { sha, provider: p }))
            .with_no_client_auth();
        let name = ServerName::try_from(NAME).map_err(std::io::Error::other)?.to_owned();
        let conn = rustls::ClientConnection::new(Arc::new(config), name).map_err(std::io::Error::other)?;
        let tcp = tcp(addr, connect, answer)?;
        let mut c = Client { input: BufReader::new(rustls::StreamOwned::new(conn, tcp)) };
        let hello = c.ask(&format!("HELLO {token}"))?;
        if !hello.starts_with("OK ") {
            return Err(std::io::Error::new(std::io::ErrorKind::PermissionDenied, hello));
        }
        Ok(c)
    }

    fn ask(&mut self, line: &str) -> std::io::Result<String> {
        let tls = self.input.get_mut();
        tls.write_all(format!("{line}\n").as_bytes())?;
        tls.flush()?;
        self.line()
    }

    fn line(&mut self) -> std::io::Result<String> {
        let mut l = String::new();
        if self.input.read_line(&mut l)? == 0 {
            return Err(std::io::Error::new(std::io::ErrorKind::UnexpectedEof, "the server closed the connection"));
        }
        Ok(l.trim_end().to_string())
    }

    pub fn volumes(&mut self) -> std::io::Result<Listing> {
        let l = self.ask("VOLUMES")?;
        serde_json::from_str(&l).map_err(std::io::Error::other)
    }

    /// Asks the server to bring every disk up to date with its change journal now, and waits for it. A server from before
    /// `SYNC` answers `ERR`: then the search simply goes on.
    pub fn sync(&mut self, letters: &[String]) -> std::io::Result<()> {
        let line = if letters.is_empty() { "SYNC".to_string() } else { format!("SYNC {}", letters.join(" ")) };
        self.ask(&line).map(|_| ())
    }

    /// Every place seen from a folder: itself, at its real address, and where the folders in it that lead elsewhere go. A
    /// server from before `LINKS` answers `ERR`: then the folder is only itself.
    pub fn links(&mut self, at: &Place) -> std::io::Result<Vec<View>> {
        let l = self.ask(&format!("LINKS {}", serde_json::to_string(at).map_err(std::io::Error::other)?))?;
        if l.starts_with("ERR") {
            return Ok(vec![View { at: String::new(), v: at.v.clone(), d: at.d.clone() }]);
        }
        serde_json::from_str(&l).map_err(std::io::Error::other)
    }

    /// The head of a folder's answer: its items and when it was made; `Err`: why the server cannot say.
    fn folder_head(&mut self, ask: &str, at: &impl Serialize) -> std::io::Result<Result<(i64, usize), String>> {
        let head = self.ask(&format!("{ask} {}", serde_json::to_string(at).map_err(std::io::Error::other)?))?;
        let mut p = head.split(' ');
        match (p.next(), p.next().and_then(|n| n.parse().ok()), p.next().and_then(|n| n.parse().ok())) {
            (Some("OK"), Some(items), Some(made)) => Ok(Ok((made, items))),
            (Some("ERR"), ..) => Ok(Err(head)),
            _ => Err(std::io::Error::other(head)),
        }
    }

    /// What is in a folder now, and when the folder was made.
    pub fn list(&mut self, at: &Place) -> std::io::Result<Result<(i64, Vec<WireItem>), String>> {
        self.folder_lines("LIST", at)
    }

    /// The Finder tags of what is in a folder, and when the folder was made.
    pub fn tags(&mut self, ask: &TagsAsk) -> std::io::Result<Result<(i64, Vec<WireTags>), String>> {
        self.folder_lines("TAGS", ask)
    }

    fn folder_lines<T: serde::de::DeserializeOwned>(&mut self, ask: &str, at: &impl Serialize) -> std::io::Result<Result<(i64, Vec<T>), String>> {
        let (made, n) = match self.folder_head(ask, at)? {
            Ok(h) => h,
            Err(e) => return Ok(Err(e)),
        };
        let mut items = Vec::with_capacity(n.min(1 << 20));
        for _ in 0..n {
            let l = self.line()?;
            items.push(serde_json::from_str(&l).map_err(std::io::Error::other)?);
        }
        if self.line()? != "END" {
            return Err(std::io::Error::other("a list without its end"));
        }
        Ok(Ok((made, items)))
    }

    /// How many items a folder holds (names starting with a dot left out), and when it was made.
    pub fn count(&mut self, at: &Place) -> std::io::Result<Result<(i64, u64), String>> {
        Ok(self.folder_head("COUNT", at)?.map(|(made, n)| (made, n as u64)))
    }

    /// A file macOS cannot open through the share, written into `out`: when it was written (Unix ms); `Err`: why the server does not
    /// send it. `go` false gives it up (`Interrupted`: the connection is of no more use, the rest of the file is still on its way).
    pub fn read(&mut self, ask: &ReadAsk, out: &mut impl Write, go: impl Fn() -> bool) -> std::io::Result<Result<i64, String>> {
        // the head is a folder's: a number of bytes in place of the number of items, and a time
        let (written, bytes) = match self.folder_head("READ", ask)? {
            Ok(h) => h,
            Err(e) => return Ok(Err(e)),
        };
        if bytes as u64 > ask.max {
            return Err(std::io::Error::other("more than was asked for"));
        }
        let mut left = bytes;
        while left > 0 {
            if !go() {
                return Err(std::io::ErrorKind::Interrupted.into());
            }
            let piece = self.input.fill_buf()?;
            if piece.is_empty() {
                return Err(std::io::ErrorKind::UnexpectedEof.into());
            }
            let n = piece.len().min(left);
            out.write_all(&piece[..n])?;
            self.input.consume(n);
            left -= n;
        }
        Ok(Ok(written))
    }

    /// The server's keep-awake choice; with `set`, changes it first. The answer is what the server saved.
    pub fn keep_awake(&mut self, set: Option<&KeepAwake>) -> std::io::Result<KeepAwake> {
        let l = match set {
            Some(k) => self.ask(&format!("KEEPAWAKE {}", serde_json::to_string(k).map_err(std::io::Error::other)?))?,
            None => self.ask("KEEPAWAKE")?,
        };
        if let Some(e) = l.strip_prefix("ERR ") {
            return Err(std::io::Error::other(e.to_string()));
        }
        serde_json::from_str(&l).map_err(std::io::Error::other)
    }

    /// The hits and how many there are in all.
    pub fn search(&mut self, ask: &SearchAsk) -> std::io::Result<(usize, Vec<WireHit>)> {
        let head = self.ask(&format!("SEARCH {}", serde_json::to_string(ask).map_err(std::io::Error::other)?))?;
        let mut p = head.split(' ');
        let (Some("OK"), Some(total), Some(sent)) = (p.next(), p.next(), p.next()) else {
            return Err(std::io::Error::other(head));
        };
        let (total, sent): (usize, usize) = (total.parse().unwrap_or(0), sent.parse().unwrap_or(0));
        let mut hits = Vec::with_capacity(sent);
        loop {
            let l = self.line()?;
            if l == "END" {
                break;
            }
            hits.push(serde_json::from_str(&l).map_err(std::io::Error::other)?);
        }
        Ok((total, hits))
    }
}
