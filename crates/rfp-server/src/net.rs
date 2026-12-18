//! The server's network side: TLS on a TCP port of the local network, a pairing token, and a protocol of lines.
//!
//! Pairing: the server makes once a certificate of its own and a random token, kept in its data folder, and shows a pairing
//! code, `rfp1:<token>:<certificate SHA-256>`. The Mac keeps it (Keychain) and only talks to the server whose certificate has
//! that fingerprint, then sends the token. Without the token nothing is answered. Only names, sizes and dates leave the
//! server: never a file's contents (files go through the share, with Windows' own password).
//!
//! After TLS, the client sends one line per request and gets:
//! - `HELLO <token>` → `OK rfp-server <version>` (or `ERR …` and the connection is closed);
//! - `VOLUMES` → one JSON line: the volumes (letter, label, serial, files, folders, state) and the shares;
//! - `SEARCH <json>` (`{"q":"psd","hidden":false,"offset":0,"limit":5000}`) → `OK <total> <sent>`, one JSON line per hit
//!   (`{"v":"D:","d":"/Projects","n":"logo.psd","f":false,"s":123,"m":1700000000000,"h":false}`), then `END`.

use std::io::{BufRead, BufReader, Write};
use std::net::{IpAddr, TcpListener, TcpStream};
use std::path::{Path, PathBuf};
use std::sync::{Arc, RwLock};

use rustls::pki_types::{CertificateDer, PrivateKeyDer, PrivatePkcs8KeyDer, ServerName, UnixTime};
use serde::{Deserialize, Serialize};

use crate::index::VolumeIndex;

pub const PORT: u16 = 47800;
const NAME: &str = "rfp-server";

/// ring, not aws-lc (which needs CMake and a C toolchain set up for it on Windows). rustls marks ring's provider deprecated
/// for its lack of post-quantum key exchange; the classic TLS 1.3 it gives is what this local-network link needs.
#[allow(deprecated)]
fn provider() -> Arc<rustls::crypto::CryptoProvider> {
    Arc::new(rustls::crypto::ring::default_provider())
}

/// Equal, in a time that does not depend on where the first difference is (the token is checked with it).
fn same(a: &[u8], b: &[u8]) -> bool {
    a.len() == b.len() && a.iter().zip(b).fold(0u8, |acc, (x, y)| acc | (x ^ y)) == 0
}

fn hex(b: &[u8]) -> String {
    b.iter().map(|x| format!("{x:02x}")).collect()
}

fn unhex(s: &str) -> Option<Vec<u8>> {
    (s.len() % 2 == 0).then_some(())?;
    (0..s.len()).step_by(2).map(|i| u8::from_str_radix(s.get(i..i + 2)?, 16).ok()).collect()
}

fn sha256(b: &[u8]) -> [u8; 32] {
    let d = ring::digest::digest(&ring::digest::SHA256, b);
    let mut out = [0u8; 32];
    out.copy_from_slice(d.as_ref());
    out
}

/// The server's certificate, key and token, made once and kept in `dir`.
pub struct Identity {
    cert: Vec<u8>,
    key: Vec<u8>,
    pub token: String,
}

impl Identity {
    pub fn load_or_make(dir: &Path) -> std::io::Result<Identity> {
        let (cp, kp, tp) = (dir.join("server.cert.der"), dir.join("server.key.der"), dir.join("pairing.token"));
        if let (Ok(cert), Ok(key), Ok(token)) = (std::fs::read(&cp), std::fs::read(&kp), std::fs::read_to_string(&tp)) {
            return Ok(Identity { cert, key, token: token.trim().to_string() });
        }
        std::fs::create_dir_all(dir)?;
        let made = rcgen::generate_simple_self_signed(vec![NAME.to_string()]).map_err(std::io::Error::other)?;
        let cert = made.cert.der().to_vec();
        let key = made.signing_key.serialize_der();
        let mut t = [0u8; 32];
        ring::rand::SecureRandom::fill(&ring::rand::SystemRandom::new(), &mut t).map_err(|_| std::io::Error::other("no random numbers"))?;
        let token = hex(&t);
        std::fs::write(&cp, &cert)?;
        std::fs::write(&kp, &key)?;
        std::fs::write(&tp, &token)?;
        Ok(Identity { cert, key, token })
    }

    /// What the Mac is given once: `rfp1:<token>:<certificate SHA-256>`.
    pub fn pairing_code(&self) -> String {
        format!("rfp1:{}:{}", self.token, hex(&sha256(&self.cert)))
    }
}

/// A volume the server knows: its index once read.
pub struct Served {
    pub letter: String,
    pub label: String,
    pub serial: u32,
    pub index: Option<VolumeIndex>,
    /// "ready", "reading", or the error of the last read.
    pub state: String,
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

pub struct State {
    pub volumes: RwLock<Vec<Served>>,
    pub shares: RwLock<Vec<ShareInfo>>,
    /// The data folder, where the keep-awake choice is kept.
    pub data: PathBuf,
}

/// Private and link-local addresses only: the server is for the local network, never the internet.
fn local(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(a) => a.is_private() || a.is_loopback() || a.is_link_local(),
        IpAddr::V6(a) => a.is_loopback() || a.is_unique_local() || a.is_unicast_link_local(),
    }
}

/// Listens on `port` of every interface and answers each client on a thread of its own.
pub fn serve(id: &Identity, state: Arc<State>, port: u16) -> std::io::Result<()> {
    let key = PrivateKeyDer::Pkcs8(PrivatePkcs8KeyDer::from(id.key.clone()));
    let config = rustls::ServerConfig::builder_with_provider(provider())
        .with_safe_default_protocol_versions()
        .map_err(std::io::Error::other)?
        .with_no_client_auth()
        .with_single_cert(vec![CertificateDer::from(id.cert.clone())], key)
        .map_err(std::io::Error::other)?;
    let config = Arc::new(config);
    let listener = TcpListener::bind(("0.0.0.0", port))?;
    eprintln!("rfp-server: listening on port {port}");
    for tcp in listener.incoming() {
        let Ok(tcp) = tcp else { continue };
        let Ok(peer) = tcp.peer_addr() else { continue };
        if !local(peer.ip()) {
            continue;
        }
        let (config, state, token) = (config.clone(), state.clone(), id.token.clone());
        std::thread::spawn(move || {
            match client(tcp, config, &state, &token) {
                // a client that went away without saying goodbye (a Mac put to sleep, a dropped Wi-Fi) is not news
                Err(e) if e.kind() == std::io::ErrorKind::UnexpectedEof => {}
                Err(e) => eprintln!("rfp-server: {peer}: {e}"),
                Ok(()) => {}
            }
        });
    }
    Ok(())
}

fn client(tcp: TcpStream, config: Arc<rustls::ServerConfig>, state: &State, token: &str) -> std::io::Result<()> {
    tcp.set_read_timeout(Some(std::time::Duration::from_secs(300)))?;
    let conn = rustls::ServerConnection::new(config).map_err(std::io::Error::other)?;
    let tls = rustls::StreamOwned::new(conn, tcp);
    let mut input = BufReader::new(tls);
    let mut line = String::new();
    input.read_line(&mut line)?;
    // the token is compared in constant time
    let given = line.trim_end().strip_prefix("HELLO ").unwrap_or("");
    if !same(given.as_bytes(), token.as_bytes()) {
        let tls = input.get_mut();
        writeln!(tls, "ERR not paired")?;
        tls.flush()?;
        return Ok(());
    }
    {
        let tls = input.get_mut();
        writeln!(tls, "OK {NAME} {}", env!("CARGO_PKG_VERSION"))?;
        tls.flush()?;
    }
    loop {
        line.clear();
        if input.read_line(&mut line)? == 0 {
            return Ok(());
        }
        let ask = line.trim_end();
        let mut out = std::io::BufWriter::with_capacity(1 << 20, input.get_mut());
        if ask == "VOLUMES" {
            serde_json::to_writer(&mut out, &listing(state))?;
            writeln!(out)?;
        } else if let Some(json) = ask.strip_prefix("SEARCH ") {
            match serde_json::from_str::<SearchAsk>(json) {
                Ok(a) => search(state, &a, &mut out)?,
                Err(e) => writeln!(out, "ERR {e}")?,
            }
        } else if ask == "KEEPAWAKE" {
            serde_json::to_writer(&mut out, &crate::keepawake::load(&state.data))?;
            writeln!(out)?;
        } else if let Some(json) = ask.strip_prefix("KEEPAWAKE ") {
            // a paired Mac chooses which disks of this computer stay awake; the answer is the choice as saved
            match serde_json::from_str::<crate::keepawake::KeepAwake>(json) {
                Ok(k) => match crate::keepawake::save(&state.data, &k) {
                    Ok(k) => {
                        serde_json::to_writer(&mut out, &k)?;
                        writeln!(out)?;
                    }
                    Err(e) => writeln!(out, "ERR {e}")?,
                },
                Err(e) => writeln!(out, "ERR {e}")?,
            }
        } else {
            writeln!(out, "ERR unknown request")?;
        }
        out.flush()?;
    }
}

pub fn listing(state: &State) -> Listing {
    let volumes = state.volumes.read().unwrap_or_else(|e| e.into_inner());
    Listing {
        volumes: volumes
            .iter()
            .map(|v| VolumeInfo {
                letter: v.letter.clone(),
                label: v.label.clone(),
                serial: v.serial,
                files: v.index.as_ref().map_or(0, |i| i.files),
                folders: v.index.as_ref().map_or(0, |i| i.folders),
                state: v.state.clone(),
            })
            .collect(),
        shares: state.shares.read().unwrap_or_else(|e| e.into_inner()).clone(),
    }
}

fn search(state: &State, a: &SearchAsk, out: &mut impl Write) -> std::io::Result<()> {
    let volumes = state.volumes.read().unwrap_or_else(|e| e.into_inner());
    let mut hits = Vec::new();
    for v in volumes.iter() {
        if let Some(ix) = &v.index {
            for h in ix.search(&a.q, a.hidden) {
                hits.push((v.letter.as_str(), h));
            }
        }
    }
    let total = hits.len();
    let end = if a.limit == 0 { total } else { a.offset.saturating_add(a.limit).min(total) };
    let page = hits.get(a.offset.min(total)..end).unwrap_or(&[]);
    writeln!(out, "OK {total} {}", page.len())?;
    for (letter, h) in page {
        let w = WireHit { v: letter.to_string(), d: h.dir.to_string(), n: h.name.clone(), f: h.is_dir, s: h.size, m: h.modified_ms, h: h.hidden };
        serde_json::to_writer(&mut *out, &w)?;
        writeln!(out)?;
    }
    writeln!(out, "END")
}

/// The data folder: `%ProgramData%\RustFilesPlus Server` on Windows, `./rfp-server-data` elsewhere (tests).
pub fn data_dir() -> PathBuf {
    match std::env::var_os("ProgramData") {
        Some(p) if cfg!(windows) => PathBuf::from(p).join("RustFilesPlus Server"),
        _ => PathBuf::from("rfp-server-data"),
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
        let tcp = TcpStream::connect(addr)?;
        tcp.set_read_timeout(Some(std::time::Duration::from_secs(60)))?;
        let mut c = Client { input: BufReader::new(rustls::StreamOwned::new(conn, tcp)) };
        let hello = c.ask(&format!("HELLO {token}"))?;
        if !hello.starts_with("OK ") {
            return Err(std::io::Error::new(std::io::ErrorKind::PermissionDenied, hello));
        }
        Ok(c)
    }

    fn ask(&mut self, line: &str) -> std::io::Result<String> {
        let tls = self.input.get_mut();
        writeln!(tls, "{line}")?;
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

    /// The server's keep-awake choice; with `set`, changes it first. The answer is what the server saved.
    pub fn keep_awake(&mut self, set: Option<&crate::keepawake::KeepAwake>) -> std::io::Result<crate::keepawake::KeepAwake> {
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
