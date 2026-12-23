//! The server's network side: TLS on a TCP port of the local network, a pairing token, and the answers. The protocol
//! itself, its types and the client are in `rf-mac/src/netproto.rs`, shared with the Mac app.

use std::io::{BufRead, BufReader, Write};
use std::net::{IpAddr, TcpListener, TcpStream};
use std::path::{Path, PathBuf};
use std::sync::{Arc, RwLock};

use rustls::pki_types::{CertificateDer, PrivateKeyDer, PrivatePkcs8KeyDer};

use crate::index::VolumeIndex;
pub use crate::netproto::*;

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
        crate::kept::write(&cp, &cert)?;
        crate::kept::write(&kp, &key)?;
        crate::kept::write(&tp, token.as_bytes())?;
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
    /// The disk is connected now. One that went away keeps its place (disks.rs) but is not listed nor searched.
    pub present: bool,
    /// Looks in a row that did not find it.
    pub misses: u8,
    pub followed: crate::disks::Followed,
}

impl Served {
    /// A disk just found, not read yet.
    pub fn new(letter: &str, label: &str, serial: u32) -> Served {
        Served {
            letter: letter.into(),
            label: label.into(),
            serial,
            index: None,
            state: "reading".into(),
            present: true,
            misses: 0,
            followed: crate::disks::Followed::No,
        }
    }
}

pub struct State {
    pub volumes: RwLock<Vec<Served>>,
    pub shares: RwLock<Vec<ShareInfo>>,
    /// The data folder, where the keep-awake choice is kept.
    pub data: PathBuf,
    /// A Mac's "bring every disk up to date now" (`SYNC`), answered once each disk has read its journal.
    pub sync: Sync,
}

/// Krenaktron fork: `SYNC` before a search, so a file renamed a moment ago (through the share, from the Mac's own results)
/// is found under its new name: without it the search could come before the next look at the journal (every minute) and give
/// the old name, which no longer exists. Each disk's thread waits on this instead of sleeping; a SYNC wakes them all.
pub struct Sync {
    /// How many syncs were asked for, and up to which one each disk has caught up (`u64::MAX`: a disk not followed).
    turn: std::sync::Mutex<(u64, Vec<u64>)>,
    wake: std::sync::Condvar,
}

impl Sync {
    pub fn new(volumes: usize) -> Sync {
        Sync { turn: std::sync::Mutex::new((0, vec![0; volumes])), wake: std::sync::Condvar::new() }
    }

    /// One more disk (found after the start): its place.
    pub fn add(&self) -> usize {
        let mut g = self.turn.lock().unwrap_or_else(|e| e.into_inner());
        // caught up with every sync asked so far: one already waiting does not wait for it
        let now = g.0;
        g.1.push(now);
        g.1.len() - 1
    }

    /// For disk `i`'s thread: says it caught up with `done`, then waits until a sync is asked or `wait` passes. The answer
    /// is the sync number to catch up with next.
    #[cfg_attr(not(windows), allow(dead_code))] // the disks are followed on Windows
    pub fn rest(&self, i: usize, done: u64, wait: std::time::Duration) -> u64 {
        let mut g = self.turn.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(d) = g.1.get_mut(i) {
            *d = done;
        }
        self.wake.notify_all();
        let (g, _) = self.wake.wait_timeout_while(g, wait, |g| g.0 == done).unwrap_or_else(|e| e.into_inner());
        g.0
    }

    /// The sync number now (a disk's thread takes it before its first look at the journal).
    #[cfg_attr(not(windows), allow(dead_code))]
    pub fn now(&self) -> u64 {
        self.turn.lock().unwrap_or_else(|e| e.into_inner()).0
    }

    /// Disk `i` is not followed (no journal): a sync never waits for it.
    pub fn leave(&self, i: usize) {
        let mut g = self.turn.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(d) = g.1.get_mut(i) {
            *d = u64::MAX;
        }
        self.wake.notify_all();
    }

    /// Asks every disk to look at its journal now and waits until the disks `of` have (all when empty; 3 s at most: a disk
    /// being read whole does not hold the answer up). A disk the Mac does not search (the system disk, changing all the
    /// time) is brought up to date too, but not waited for.
    pub fn now_all(&self, of: &[usize]) {
        let mut g = self.turn.lock().unwrap_or_else(|e| e.into_inner());
        g.0 += 1;
        let want = g.0;
        self.wake.notify_all();
        let waits = |i: usize| of.is_empty() || of.contains(&i);
        let _ = self.wake.wait_timeout_while(g, std::time::Duration::from_secs(3), |g| {
            g.1.iter().enumerate().any(|(i, d)| waits(i) && *d < want)
        });
    }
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
        let (config, state, token, cert) = (config.clone(), state.clone(), id.token.clone(), sha256(&id.cert));
        std::thread::spawn(move || {
            match client(tcp, config, &state, &token, &cert, peer.ip()) {
                // a client that went away without saying goodbye (a Mac put to sleep, a dropped Wi-Fi) is not news
                Err(e) if e.kind() == std::io::ErrorKind::UnexpectedEof => {}
                Err(e) => eprintln!("rfp-server: {peer}: {e}"),
                Ok(()) => {}
            }
        });
    }
    Ok(())
}

fn client(tcp: TcpStream, config: Arc<rustls::ServerConfig>, state: &State, token: &str, cert: &[u8; 32], peer: IpAddr) -> std::io::Result<()> {
    tcp.set_read_timeout(Some(std::time::Duration::from_secs(300)))?;
    tcp.set_nodelay(true)?;
    let conn = rustls::ServerConnection::new(config).map_err(std::io::Error::other)?;
    let tls = rustls::StreamOwned::new(conn, tcp);
    let mut input = BufReader::new(tls);
    let mut line = String::new();
    input.read_line(&mut line)?;
    if let Some(json) = line.trim_end().strip_prefix("PAIR ") {
        return answer_pair(&mut input, state, token, cert, json, peer);
    }
    // the token is compared in constant time: the shared key (this PC's window, the command line, Macs paired before
    // each Mac had its own key) or one Mac's own key (macs.rs), which also says who was seen
    let given = line.trim_end().strip_prefix("HELLO ").unwrap_or("");
    let allowed = if same(given.as_bytes(), token.as_bytes()) {
        if !peer.is_loopback() {
            crate::macs::shared_seen(&state.data, &peer.to_string());
        }
        true
    } else if let Some(id) = crate::macs::find(&state.data, given) {
        crate::macs::seen(&state.data, &id, &peer.to_string());
        true
    } else {
        false
    };
    if !allowed {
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
        } else if let Some((counting, json)) = ask.strip_prefix("LIST ").map(|j| (false, j)).or_else(|| ask.strip_prefix("COUNT ").map(|j| (true, j))) {
            folder(state, counting, json, &mut out)?;
        } else if let Some(json) = ask.strip_prefix("LINKS ") {
            links(state, json, &mut out)?;
        } else if let Some(json) = ask.strip_prefix("TAGS ") {
            tags(state, json, &mut out)?;
        } else if let Some(json) = ask.strip_prefix("READ ") {
            read(state, json, &mut out)?;
        } else if ask == "SYNC" || ask.starts_with("SYNC ") {
            // "SYNC D: F:": the disks the Mac searches; "SYNC": all
            let wanted: Vec<String> = ask.split_whitespace().skip(1).map(str::to_ascii_uppercase).collect();
            let of: Vec<usize> = {
                let v = state.volumes.read().unwrap_or_else(|e| e.into_inner());
                v.iter().enumerate().filter(|(_, s)| s.present && wanted.contains(&s.letter.to_ascii_uppercase())).map(|(i, _)| i).collect()
            };
            if wanted.is_empty() || !of.is_empty() {
                state.sync.now_all(&of);
            }
            writeln!(out, "OK")?;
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

/// A random number from the system's generator.
fn random_u64() -> u64 {
    let mut b = [0u8; 8];
    let _ = ring::rand::SecureRandom::fill(&ring::rand::SystemRandom::new(), &mut b);
    u64::from_le_bytes(b)
}

/// The challenge for a share: a file of it, a piece of that file, its place on this computer and a random number.
fn challenge(state: &State, share: &ShareInfo) -> Option<(Challenge, String)> {
    let volumes = state.volumes.read().unwrap_or_else(|e| e.into_inner());
    let ix = volumes.iter().find(|v| v.present && v.letter.eq_ignore_ascii_case(&share.letter))?.index.as_ref()?;
    let (dir, name, size) = ix.pick_file(&share.inside, random_u64())?;
    let inside = format!("{}/{name}", &dir[share.inside.len()..]);
    let len = size.min(4096);
    let offset = if size > len { random_u64() % (size - len + 1) } else { 0 };
    let mut nonce = [0u8; 16];
    ring::rand::SecureRandom::fill(&ring::rand::SystemRandom::new(), &mut nonce).ok()?;
    let here = format!("{}{dir}/{name}", share.letter).replace('/', "\\");
    Some((Challenge { path: inside, offset, len, nonce: hex(&nonce) }, here))
}

/// The piece of `path` (on this computer) a challenge asks for, read only.
fn piece(path: &str, offset: u64, len: u64) -> std::io::Result<Vec<u8>> {
    use std::io::{Read, Seek, SeekFrom};
    let mut f = std::fs::File::open(path)?;
    f.seek(SeekFrom::Start(offset))?;
    let mut b = vec![0u8; len as usize];
    f.read_exact(&mut b)?;
    Ok(b)
}

/// Pairing (see netproto.rs): up to five files; a file this computer cannot read is skipped, and so is one the Mac cannot,
/// or one whose piece changed between the two reads (a file being saved). A wrong answer waits a second before the next.
fn answer_pair<S: std::io::Read + Write>(input: &mut BufReader<S>, state: &State, token: &str, cert: &[u8; 32], json: &str, peer: IpAddr) -> std::io::Result<()> {
    let say = |input: &mut BufReader<S>, text: String| -> std::io::Result<()> {
        let out = input.get_mut();
        writeln!(out, "{text}")?;
        out.flush()
    };
    let Ok(ask) = serde_json::from_str::<PairAsk>(json) else { return say(input, "ERR not a pairing request".into()) };
    let share = state.shares.read().unwrap_or_else(|e| e.into_inner()).iter().find(|s| s.name.eq_ignore_ascii_case(&ask.share)).cloned();
    let Some(share) = share else { return say(input, format!("ERR this computer has no share called {}", ask.share)) };
    let ready = state.volumes.read().unwrap_or_else(|e| e.into_inner()).iter().any(|v| v.present && v.letter.eq_ignore_ascii_case(&share.letter) && v.index.is_some());
    if !ready {
        // the client knows this one: it tries again a little later
        return say(input, "ERR busy: the disk is still being read".into());
    }
    let mut line = String::new();
    for _ in 0..5 {
        let Some((ch, here)) = challenge(state, &share) else { break };
        let Ok(mine) = piece(&here, ch.offset, ch.len) else { continue };
        say(input, format!("CHALLENGE {}", serde_json::to_string(&ch).map_err(std::io::Error::other)?))?;
        line.clear();
        if input.read_line(&mut line)? == 0 {
            return Ok(());
        }
        let Some(given) = line.trim_end().strip_prefix("PROOF ") else { continue };
        // read again now, so a piece that did not change gives the same answer the Mac computed
        let now = piece(&here, ch.offset, ch.len).unwrap_or_default();
        if same(given.as_bytes(), proof(&ch.nonce, cert, &now).as_bytes()) && now == mine {
            eprintln!("rfp-server: paired through {}", share.name);
            // the Mac's own key, so it can be disconnected alone; the shared key only if the list cannot be written
            let key = crate::macs::add(&state.data, &ask.name, &peer.to_string()).unwrap_or_else(|_| token.to_string());
            return say(input, format!("OK {key}"));
        }
        std::thread::sleep(std::time::Duration::from_secs(1));
    }
    eprintln!("rfp-server: pairing through {} refused", share.name);
    say(input, "ERR the share could not be proven".into())
}

pub fn listing(state: &State) -> Listing {
    let volumes = state.volumes.read().unwrap_or_else(|e| e.into_inner());
    Listing {
        volumes: volumes
            .iter()
            .filter(|v| v.present)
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

/// Every place seen from `start` (links.rs).
fn seen_from(volumes: &[Served], start: Place) -> Vec<View> {
    let read: Vec<(&str, &VolumeIndex)> = volumes.iter().filter(|v| v.present).filter_map(|v| Some((v.letter.as_str(), v.index.as_ref()?))).collect();
    crate::links::views(&read, start, crate::links::leads)
}

/// `LINKS`: the places seen from a folder of a share, starting with its own real address.
fn links(state: &State, json: &str, out: &mut impl Write) -> std::io::Result<()> {
    let at: Place = match serde_json::from_str(json) {
        Ok(a) => a,
        Err(e) => return writeln!(out, "ERR {e}"),
    };
    let path = crate::folders::real_path(&state.shares.read().unwrap_or_else(|e| e.into_inner()), &at);
    let Some(path) = path else { return writeln!(out, "ERR not in a share") };
    // the folder asked about may itself be reached through one that leads elsewhere
    let start = path.to_str().and_then(crate::links::real).unwrap_or(at);
    let views = seen_from(&state.volumes.read().unwrap_or_else(|e| e.into_inner()), start);
    serde_json::to_writer(&mut *out, &views)?;
    writeln!(out)
}

fn search(state: &State, a: &SearchAsk, out: &mut impl Write) -> std::io::Result<()> {
    let volumes = state.volumes.read().unwrap_or_else(|e| e.into_inner());
    let mut hits = Vec::new();
    // only the disks asked for are searched, and only what is in the folders asked for is sent
    // what no share shows is never sent, whoever asks: a name in a disk that is not shared is the PC owner's business
    // (what a share shows through a folder that leads elsewhere is shown: Windows opens it for the Mac as any other)
    let shares = state.shares.read().unwrap_or_else(|e| e.into_inner()).clone();
    let shown: Vec<Place> = shares
        .iter()
        .flat_map(|s| seen_from(&volumes, Place { v: s.letter.clone(), d: s.inside.clone() }))
        .map(|v| v.place())
        .collect();
    let asked = |letter: &str| a.within.is_empty() || a.within.iter().any(|p| p.v.eq_ignore_ascii_case(letter));
    for v in volumes.iter().filter(|v| v.present && asked(&v.letter)) {
        if let Some(ix) = &v.index {
            for h in ix.search(&a.q, a.hidden) {
                if !a.within.is_empty() && !a.within.iter().any(|p| p.holds(&v.letter, &h.dir) && (!a.direct || p.d.len() == h.dir.len())) {
                    continue;
                }
                if !shown.iter().any(|p| p.holds(&v.letter, &h.dir)) {
                    continue;
                }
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

/// `LIST` and `COUNT` (folders.rs): the answer is made before its first line is sent, so it is whole or an error.
fn folder(state: &State, counting: bool, json: &str, out: &mut impl Write) -> std::io::Result<()> {
    let at: Place = match serde_json::from_str(json) {
        Ok(a) => a,
        Err(e) => return writeln!(out, "ERR {e}"),
    };
    let path = crate::folders::real_path(&state.shares.read().unwrap_or_else(|e| e.into_inner()), &at);
    let Some(path) = path else { return writeln!(out, "ERR not in a share") };
    if counting {
        return match crate::folders::count(&path) {
            Ok((made, n)) => writeln!(out, "OK {n} {made}"),
            Err(e) => writeln!(out, "ERR {}", e.to_string().replace(['\r', '\n'], " ")),
        };
    }
    match crate::folders::list(&path) {
        Ok((made, items)) => {
            writeln!(out, "OK {} {made}", items.len())?;
            for i in &items {
                serde_json::to_writer(&mut *out, i)?;
                writeln!(out)?;
            }
            writeln!(out, "END")
        }
        Err(e) => writeln!(out, "ERR {}", e.to_string().replace(['\r', '\n'], " ")),
    }
}

/// `TAGS`: the Finder tags of a folder's items, or of the items named.
fn tags(state: &State, json: &str, out: &mut impl Write) -> std::io::Result<()> {
    let ask: TagsAsk = match serde_json::from_str(json) {
        Ok(a) => a,
        Err(e) => return writeln!(out, "ERR {e}"),
    };
    let shares = state.shares.read().unwrap_or_else(|e| e.into_inner()).clone();
    match crate::folders::tags(&shares, &ask) {
        Ok((made, items)) => {
            writeln!(out, "OK {} {made}", items.len())?;
            for i in &items {
                serde_json::to_writer(&mut *out, i)?;
                writeln!(out)?;
            }
            writeln!(out, "END")
        }
        Err(e) => writeln!(out, "ERR {}", e.to_string().replace(['\r', '\n'], " ")),
    }
}

/// `READ`: a file macOS cannot open through the share (folders.rs says which).
fn read(state: &State, json: &str, out: &mut impl Write) -> std::io::Result<()> {
    let ask: ReadAsk = match serde_json::from_str(json) {
        Ok(a) => a,
        Err(e) => return writeln!(out, "ERR {e}"),
    };
    let shares = state.shares.read().unwrap_or_else(|e| e.into_inner()).clone();
    match crate::folders::open_apart(&shares, &ask) {
        Ok((file, bytes, written)) => {
            writeln!(out, "OK {bytes} {written}")?;
            // cut short (the disk went away, the file shrank): the connection ends, so the Mac never takes a part for the whole
            if std::io::copy(&mut std::io::Read::take(file, bytes), out)? != bytes {
                return Err(std::io::ErrorKind::UnexpectedEof.into());
            }
            Ok(())
        }
        Err(e) => writeln!(out, "ERR {}", e.to_string().replace(['\r', '\n'], " ")),
    }
}

/// The data folder: `%ProgramData%\RustFilesPlus Server` on Windows, `./rfp-server-data` elsewhere (tests).
pub fn data_dir() -> PathBuf {
    match std::env::var_os("ProgramData") {
        Some(p) if cfg!(windows) => PathBuf::from(p).join("RustFilesPlus Server"),
        _ => PathBuf::from("rfp-server-data"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A file whose name is kept with an accent apart goes to the Mac whole, over the real connection; the others are refused, one given
    /// up half way harms nothing, and the line is good for the next question.
    #[test]
    fn a_file_macos_cannot_open_is_sent_whole() {
        let data = std::env::temp_dir().join(format!("rfp-read-{}", std::process::id()));
        let disk = std::env::temp_dir().join(format!("rfp-disk-{}-Q:", std::process::id()));
        for d in [&data, &disk] {
            let _ = std::fs::remove_dir_all(d);
        }
        std::fs::create_dir_all(disk.join("Shared")).unwrap();
        std::fs::create_dir_all(disk.join("Private")).unwrap();
        let big: Vec<u8> = (0..30_000_000u32).map(|i| (i.wrapping_mul(2_654_435_761) >> 24) as u8).collect();
        std::fs::write(disk.join("Shared/Ac\u{327}a\u{303}o.psd"), &big).unwrap();
        std::fs::write(disk.join("Shared/M\u{FA}sica.txt"), b"opens by itself").unwrap();
        std::fs::write(disk.join("Shared/vazi\u{301}o.txt"), b"").unwrap();
        std::fs::write(disk.join("Private/na\u{303}o.txt"), b"not shared").unwrap();
        let id = Identity::load_or_make(&data).unwrap();
        let state = Arc::new(State {
            volumes: RwLock::new(vec![]),
            shares: RwLock::new(vec![ShareInfo { name: "Shared".into(), letter: "Q:".into(), inside: "/Shared".into() }]),
            data: data.clone(),
            sync: Sync::new(0),
        });
        let port = TcpListener::bind(("127.0.0.1", 0)).unwrap().local_addr().unwrap().port();
        let code = id.pairing_code();
        std::thread::spawn(move || serve(&id, state, port));
        let address = format!("127.0.0.1:{port}");
        let connect = || (0..100).find_map(|_| Client::connect(&address, &code).ok().or_else(|| {
            std::thread::sleep(std::time::Duration::from_millis(20));
            None
        })).unwrap();
        let ask = |d: &str, max: u64| ReadAsk { v: "Q:".into(), d: d.into(), max };
        let mut c = connect();
        let mut got = Vec::new();
        let written = c.read(&ask("/Shared/A\u{E7}\u{E3}o.psd", u64::MAX), &mut got, || true).unwrap().unwrap();
        assert!(got == big && written > 1_700_000_000_000);
        got.clear();
        assert!(c.read(&ask("/Shared/vaz\u{ED}o.txt", 10), &mut got, || true).unwrap().is_ok() && got.is_empty());
        for (d, max, why) in [
            ("/Shared/M\u{FA}sica.txt", u64::MAX, "opens through the share"),
            ("/Shared/A\u{E7}\u{E3}o.psd", 1000, "too large"),
            ("/Private/n\u{E3}o.txt", u64::MAX, "not in a share"),
            ("/Shared/../Private/n\u{E3}o.txt", u64::MAX, "not in a share"),
            ("/Shared/falta\u{E7}.txt", u64::MAX, "opens through the share"),
        ] {
            let e = c.read(&ask(d, max), &mut got, || true).unwrap().unwrap_err();
            assert!(e.contains(why) && got.is_empty(), "{d}: {e}");
        }
        assert_eq!(c.volumes().unwrap().shares.len(), 1);
        // given up after some pieces
        let pieces = std::cell::Cell::new(0);
        let e = c.read(&ask("/Shared/A\u{E7}\u{E3}o.psd", u64::MAX), &mut got, || { pieces.set(pieces.get() + 1); pieces.get() < 5 }).unwrap_err();
        assert!(e.kind() == std::io::ErrorKind::Interrupted && got.len() < big.len());
        drop(c);
        got.clear();
        assert!(connect().read(&ask("/Shared/A\u{E7}\u{E3}o.psd", u64::MAX), &mut got, || true).unwrap().is_ok() && got == big);
        for d in [&data, &disk] {
            let _ = std::fs::remove_dir_all(d);
        }
    }

    /// A real server asked for files (RFP_ADDR, RFP_CODE, RFP_FILES="D:/a/b.png|…"): what it sends or why not, and how long it took.
    #[test]
    #[ignore]
    fn a_real_server_sends() {
        let var = |n: &str| std::env::var(n).unwrap_or_default();
        let t = std::time::Instant::now();
        let mut c = Client::connect(&var("RFP_ADDR"), &var("RFP_CODE")).unwrap();
        let l = c.volumes().unwrap();
        println!("  connected in {:?}: {}", t.elapsed(), l.volumes.iter().map(|v| format!("{} {}", v.letter, v.state)).collect::<Vec<_>>().join(", "));
        for f in var("RFP_FILES").split('|').filter(|f| f.len() > 2) {
            let t = std::time::Instant::now();
            let mut got = Vec::new();
            let r = c.read(&ReadAsk { v: f[..2].into(), d: f[2..].into(), max: u64::MAX }, &mut got, || true).unwrap();
            println!("  {}: {r:?}, {} bytes, {:?}, sha {}", f.rsplit('/').next().unwrap_or(f), got.len(), t.elapsed(), &hex(&sha256(&got))[..16]);
        }
    }
}
