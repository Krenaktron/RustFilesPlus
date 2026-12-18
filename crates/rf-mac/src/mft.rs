//! Reading an NTFS volume's Master File Table (MFT): every file and folder of the volume, its name(s), the folder it is in, its
//! size, its dates and its attributes, from one sequential read of the table instead of listing every folder.
//!
//! Krenaktron fork: the parsing is rf-win's `mft.rs` as it is (pure, tested on records made by hand); only the reading differs.
//! WHY: on a Mac, listing the folders of a 6 TB NTFS disk ran for more than 7 minutes without finishing, while its 2 GB MFT was
//! read in 13 s and parsed in 2.5 s. The raw disk needs root, so the MFT's bytes come from the reading service
//! (`bin/rf-mft-helper.rs`, installed once); the app itself parses them without any privilege.
/// What the volume's boot sector says about its layout.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Boot {
    pub bytes_per_sector: u32,
    pub bytes_per_cluster: u32,
    /// The cluster where the MFT starts.
    pub mft_lcn: u64,
    /// The size of one MFT record (1024 bytes on nearly every volume, 4096 on 4K-native disks).
    pub record_size: u32,
}

impl Boot {
    /// Reads an NTFS boot sector; `None` when it is not one (another file system, a damaged sector).
    pub fn parse(b: &[u8]) -> Option<Boot> {
        if b.len() < 512 || &b[3..11] != b"NTFS    " {
            return None;
        }
        let bytes_per_sector = u16::from_le_bytes([b[0x0B], b[0x0C]]) as u32;
        // sectors per cluster: a value above 0x80 is a power of two written negative (clusters of 64 KB and more)
        let spc = b[0x0D];
        let sectors_per_cluster = if spc > 0x80 {
            1u32.checked_shl(256 - spc as u32)?
        } else {
            spc as u32
        };
        let bytes_per_cluster = bytes_per_sector.checked_mul(sectors_per_cluster)?;
        let mft_lcn = u64::from_le_bytes(b[0x30..0x38].try_into().ok()?);
        // clusters per record: negative means the record is 2^-n bytes (smaller than a cluster), the usual case
        let cpr = b[0x40] as i8;
        let record_size = if cpr < 0 {
            1u32.checked_shl((-(cpr as i32)) as u32)?
        } else {
            bytes_per_cluster.checked_mul(cpr as u32)?
        };
        if bytes_per_sector < 256
            || bytes_per_cluster == 0
            || record_size < bytes_per_sector
            || record_size > 65536
        {
            return None;
        }
        Some(Boot {
            bytes_per_sector,
            bytes_per_cluster,
            mft_lcn,
            record_size,
        })
    }
}

/// Applies a record's update sequence: the last two bytes of each sector were replaced on disk by the sequence number (to catch a
/// torn write) and the real bytes are kept in the update sequence array. False when the record is damaged (a sector's check bytes
/// do not match) or not a record at all.
pub fn fixup(rec: &mut [u8], bytes_per_sector: usize) -> bool {
    if rec.len() < 48 || bytes_per_sector < 2 {
        return false;
    }
    let usa_off = u16::from_le_bytes([rec[4], rec[5]]) as usize;
    let usa_count = u16::from_le_bytes([rec[6], rec[7]]) as usize;
    if usa_count == 0
        || usa_off + usa_count * 2 > rec.len()
        || (usa_count - 1) * bytes_per_sector > rec.len()
    {
        return false;
    }
    let check = [rec[usa_off], rec[usa_off + 1]];
    for i in 1..usa_count {
        let end = i * bytes_per_sector;
        if rec[end - 2..end] != check {
            return false;
        }
        let real = [rec[usa_off + i * 2], rec[usa_off + i * 2 + 1]];
        rec[end - 2] = real[0];
        rec[end - 1] = real[1];
    }
    true
}

/// One name of an entry (a file with hard links has several): the folder it is in (its MFT record number) and the name.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Name {
    pub parent: u64,
    pub name: String,
}

/// What one MFT record says, after [`fixup`].
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Record {
    /// The record's number in the table (the low 48 bits of a file reference).
    pub number: u64,
    /// The record's sequence number: with the number it makes the file reference (file id) the change journal names it by.
    pub seq: u16,
    /// The base record this extension record belongs to (`None` for a base record).
    pub base: Option<u64>,
    pub dir: bool,
    /// The names that count: Win32 and POSIX names; a DOS 8.3 short name is left out when a long one exists.
    pub names: Vec<Name>,
    /// The size of the unnamed data stream (0 for a folder).
    pub size: u64,
    /// Last written, as a FILETIME (100 ns since 1601), from the standard information.
    pub modified: u64,
    pub created: u64,
    /// The FILE_ATTRIBUTE_* bits from the standard information.
    pub attrs: u32,
    /// The record carries a size (an unnamed data attribute was in it): an extension record may carry it for its base.
    pub has_size: bool,
    /// The number of the record's security descriptor in `$Secure` (NTFS 3.0+; 0 when the standard information is the old short one).
    pub security_id: u32,
}

pub(crate) const ATTR_STANDARD_INFORMATION: u32 = 0x10;
pub(crate) const ATTR_FILE_NAME: u32 = 0x30;
pub(crate) const ATTR_DATA: u32 = 0x80;
const ATTR_END: u32 = 0xFFFF_FFFF;
pub(crate) const FLAG_IN_USE: u16 = 0x01;
pub(crate) const FLAG_DIRECTORY: u16 = 0x02;
const NAMESPACE_DOS: u8 = 2;
/// The low 48 bits of a file reference are the record number (the high 16 are its sequence number).
pub const REF_MASK: u64 = 0x0000_FFFF_FFFF_FFFF;

fn u16_at(b: &[u8], o: usize) -> Option<u16> {
    Some(u16::from_le_bytes(b.get(o..o + 2)?.try_into().ok()?))
}
fn u32_at(b: &[u8], o: usize) -> Option<u32> {
    Some(u32::from_le_bytes(b.get(o..o + 4)?.try_into().ok()?))
}
fn u64_at(b: &[u8], o: usize) -> Option<u64> {
    Some(u64::from_le_bytes(b.get(o..o + 8)?.try_into().ok()?))
}

/// Reads one record (already fixed up). `None` for a record that is not in use or not a record ("FILE" missing, damaged).
pub fn parse_record(rec: &[u8], number: u64) -> Option<Record> {
    if rec.get(0..4)? != b"FILE" {
        return None;
    }
    let flags = u16_at(rec, 0x16)?;
    if flags & FLAG_IN_USE == 0 {
        return None;
    }
    let used = (u32_at(rec, 0x18)? as usize).min(rec.len());
    let base = u64_at(rec, 0x20)? & REF_MASK;
    let seq = u16_at(rec, 0x10)?;
    let mut r = Record {
        number,
        seq,
        base: (base != 0).then_some(base),
        dir: flags & FLAG_DIRECTORY != 0,
        ..Default::default()
    };
    let mut dos: Vec<Name> = Vec::new();
    let mut at = u16_at(rec, 0x14)? as usize;
    while at + 16 <= used {
        let kind = u32_at(rec, at)?;
        if kind == ATTR_END {
            break;
        }
        let len = u32_at(rec, at + 4)? as usize;
        if len < 16 || at + len > used {
            break;
        }
        let a = &rec[at..at + len];
        let non_resident = a[8] != 0;
        let name_len = a[9];
        match kind {
            ATTR_STANDARD_INFORMATION if !non_resident => {
                if let Some(v) = resident_value(a) {
                    r.created = u64_at(v, 0).unwrap_or(0);
                    r.modified = u64_at(v, 8).unwrap_or(0);
                    r.attrs = u32_at(v, 0x20).unwrap_or(0);
                    // NTFS 3.0's longer standard information names the security descriptor kept in $Secure
                    if v.len() >= 0x38 {
                        r.security_id = u32_at(v, 0x34).unwrap_or(0);
                    }
                }
            }
            ATTR_FILE_NAME if !non_resident => {
                if let Some((n, ns)) = resident_value(a).and_then(file_name) {
                    if ns == NAMESPACE_DOS {
                        dos.push(n)
                    } else {
                        r.names.push(n)
                    }
                }
            }
            // the unnamed data stream (named ones are alternate data streams)
            ATTR_DATA if name_len == 0 => {
                r.has_size = true;
                r.size = if non_resident {
                    // only the first piece of a data attribute split over records says the size (its starting VCN is 0)
                    if u64_at(a, 0x10).unwrap_or(1) == 0 {
                        u64_at(a, 0x30).unwrap_or(0)
                    } else {
                        r.size
                    }
                } else {
                    u32_at(a, 0x10).unwrap_or(0) as u64
                };
            }
            _ => {}
        }
        at += len;
    }
    // a DOS name counts only when there is no other (a file created with an 8.3 name only)
    if r.names.is_empty() {
        r.names = dos;
    }
    Some(r)
}

fn resident_value(a: &[u8]) -> Option<&[u8]> {
    let len = u32_at(a, 0x10)? as usize;
    let off = u16_at(a, 0x14)? as usize;
    a.get(off..off + len)
}

/// A $FILE_NAME value: the parent's record number, the name and its namespace.
fn file_name(v: &[u8]) -> Option<(Name, u8)> {
    let parent = u64_at(v, 0)? & REF_MASK;
    let chars = *v.get(0x40)? as usize;
    let ns = *v.get(0x41)?;
    let raw = v.get(0x42..0x42 + chars * 2)?;
    let units: Vec<u16> = raw
        .as_chunks::<2>()
        .0
        .iter()
        .map(|c| u16::from_le_bytes(*c))
        .collect();
    Some((
        Name {
            parent,
            name: String::from_utf16_lossy(&units),
        },
        ns,
    ))
}

/// The data runs of a non-resident attribute: (first cluster on the volume, number of clusters) for each piece, in order. A sparse
/// piece (no clusters on the disk) has `None`. `None` overall for a malformed run list.
pub fn runs(list: &[u8]) -> Option<Vec<(Option<u64>, u64)>> {
    let mut out = Vec::new();
    let (mut i, mut lcn) = (0usize, 0i64);
    while let Some(&head) = list.get(i) {
        if head == 0 {
            return Some(out);
        }
        let (len_size, off_size) = ((head & 0x0F) as usize, (head >> 4) as usize);
        if len_size == 0 || len_size > 8 || off_size > 8 {
            return None;
        }
        let len_bytes = list.get(i + 1..i + 1 + len_size)?;
        let count = len_bytes
            .iter()
            .rev()
            .fold(0u64, |v, b| (v << 8) | *b as u64);
        let start = if off_size == 0 {
            None
        } else {
            let off_bytes = list.get(i + 1 + len_size..i + 1 + len_size + off_size)?;
            // signed, little-endian, relative to the previous piece's start
            let mut delta = off_bytes
                .iter()
                .rev()
                .fold(0i64, |v, b| (v << 8) | *b as i64);
            if off_bytes.last().is_some_and(|b| b & 0x80 != 0) {
                delta -= 1i64 << (8 * off_size);
            }
            lcn = lcn.checked_add(delta)?;
            Some(u64::try_from(lcn).ok()?)
        };
        out.push((start, count));
        i += 1 + len_size + off_size;
    }
    None
}

/// The run list of the unnamed data attribute of a record (the $MFT's own record tells where the table lies on the disk).
pub fn data_runs(rec: &[u8]) -> Option<Vec<(Option<u64>, u64)>> {
    let used = (u32_at(rec, 0x18)? as usize).min(rec.len());
    let mut at = u16_at(rec, 0x14)? as usize;
    while at + 16 <= used {
        let kind = u32_at(rec, at)?;
        let len = u32_at(rec, at + 4)? as usize;
        if kind == ATTR_END || len < 16 || at + len > used {
            return None;
        }
        let a = &rec[at..at + len];
        if kind == ATTR_DATA && a[9] == 0 && a[8] != 0 {
            let off = u16_at(a, 0x20)? as usize;
            return runs(a.get(off..)?);
        }
        at += len;
    }
    None
}

/// One entry of the volume, by its record number in [`Table::entries`]: what the index and the filters need, kept small (a C: drive
/// has some five million records).
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct Entry {
    /// The record's sequence number (with the number, the file id the change journal names it by).
    pub seq: u16,
    /// [`Entry::USED`], [`Entry::DIR`].
    pub flags: u8,
    /// FILE_ATTRIBUTE_* bits.
    pub attrs: u32,
    pub size: u64,
    /// Last written, as a FILETIME.
    pub modified: u64,
}

impl Entry {
    pub const USED: u8 = 1;
    pub const DIR: u8 = 2;
    /// The size came from this entry's own record (an extension record's size does not overwrite it).
    const SIZED: u8 = 4;

    pub fn used(&self) -> bool {
        self.flags & Self::USED != 0
    }

    pub fn dir(&self) -> bool {
        self.flags & Self::DIR != 0
    }
}

/// One name of an entry in a folder (an entry with hard links has several).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Link {
    pub record: u32,
    pub parent: u32,
    off: u32,
    len: u32,
}

/// The whole table: entries by record number, their names, extension records already merged into their base records (an entry with
/// many names or a fragmented file keeps attributes in further records).
#[derive(Default, Clone)]
pub struct Table {
    pub entries: Vec<Entry>,
    pub links: Vec<Link>,
    pool: String,
    /// The security descriptor number of each folder (record number, `$Secure` id), for a reader that must leave out what a user
    /// cannot list (the administrator helper, see `rf_elevate`: it asks one folder of each number for its descriptor).
    pub dir_security: Vec<(u32, u32)>,
}

impl Table {
    /// Adds a parsed record (in any order: an extension record may come before its base).
    pub fn add(&mut self, r: Record) {
        let Ok(number) = u32::try_from(r.base.unwrap_or(r.number)) else {
            return;
        };
        let n = number as usize;
        if self.entries.len() <= n {
            self.entries.resize(n + 1, Entry::default());
        }
        let e = &mut self.entries[n];
        if r.base.is_none() {
            e.seq = r.seq;
            e.flags |= Entry::USED | if r.dir { Entry::DIR } else { 0 };
            e.attrs = r.attrs;
            e.modified = r.modified;
            if r.has_size {
                e.size = r.size;
                e.flags |= Entry::SIZED;
            }
            if r.dir && r.security_id != 0 {
                self.dir_security.push((number, r.security_id));
            }
        } else if r.has_size && e.flags & Entry::SIZED == 0 && e.size == 0 {
            e.size = r.size;
        }
        for name in r.names {
            let Ok(parent) = u32::try_from(name.parent) else {
                continue;
            };
            let off = self.pool.len() as u32;
            self.pool.push_str(&name.name);
            self.links.push(Link {
                record: number,
                parent,
                off,
                len: name.name.len() as u32,
            });
        }
    }

    /// Krenaktron fork: records changed since the table was made (the change journal names them), each with what its record
    /// says now: `None` when it is no longer in use (deleted). Their old names go and the new ones come, so a file created,
    /// renamed, moved or deleted shows as it is without reading the whole MFT again. Only base records are given; a size that
    /// lives in an extension record (a very fragmented file) is kept from before when the base record does not carry one.
    pub fn refresh(&mut self, changes: Vec<(u32, Option<Record>)>) {
        if changes.is_empty() {
            return;
        }
        let changed: std::collections::HashSet<u32> = changes.iter().map(|c| c.0).collect();
        self.links.retain(|l| !changed.contains(&l.record));
        self.dir_security.retain(|d| !changed.contains(&d.0));
        for (number, record) in changes {
            let n = number as usize;
            let before = self.entries.get(n).copied().unwrap_or_default();
            if let Some(e) = self.entries.get_mut(n) {
                *e = Entry::default();
            }
            let Some(mut r) = record else { continue };
            if r.number != number as u64 || r.base.is_some() {
                continue;
            }
            // the same file (same sequence) whose size is kept elsewhere: the size it had
            if !r.has_size && !r.dir && before.used() && before.seq == r.seq {
                r.size = before.size;
                r.has_size = before.flags & Entry::SIZED != 0;
            }
            self.add(r);
        }
        // names of deleted or renamed files stay in the pool, unused: when they are most of it, it is packed again
        let used: usize = self.links.iter().map(|l| l.len as usize).sum();
        if self.pool.len() > 1 << 20 && used < self.pool.len() / 2 {
            let mut pool = String::with_capacity(used);
            for l in &mut self.links {
                let off = pool.len() as u32;
                pool.push_str(&self.pool[l.off as usize..(l.off + l.len) as usize]);
                l.off = off;
            }
            self.pool = pool;
        }
    }

    pub fn name(&self, l: &Link) -> &str {
        &self.pool[l.off as usize..(l.off + l.len) as usize]
    }

    /// Krenaktron fork: the table as it is in memory, for the index kept on the Mac (an NTFS disk connected again is searchable at
    /// once, while its MFT is read again). Little-endian, one section after another; [`Table::restore`] reads it back.
    pub fn save(&self, out: &mut impl std::io::Write) -> std::io::Result<()> {
        out.write_all(Self::SAVED)?;
        for n in [self.entries.len(), self.links.len(), self.pool.len(), self.dir_security.len()] {
            out.write_all(&(n as u64).to_le_bytes())?;
        }
        let mut b = Vec::with_capacity(self.entries.len() * Self::ENTRY);
        for e in &self.entries {
            b.extend_from_slice(&e.seq.to_le_bytes());
            b.push(e.flags);
            b.extend_from_slice(&e.attrs.to_le_bytes());
            b.extend_from_slice(&e.size.to_le_bytes());
            b.extend_from_slice(&e.modified.to_le_bytes());
        }
        out.write_all(&b)?;
        b = Vec::with_capacity(self.links.len() * 16);
        for l in &self.links {
            for v in [l.record, l.parent, l.off, l.len] {
                b.extend_from_slice(&v.to_le_bytes());
            }
        }
        out.write_all(&b)?;
        out.write_all(self.pool.as_bytes())?;
        b = Vec::with_capacity(self.dir_security.len() * 8);
        for (r, id) in &self.dir_security {
            b.extend_from_slice(&r.to_le_bytes());
            b.extend_from_slice(&id.to_le_bytes());
        }
        out.write_all(&b)
    }

    /// A table saved by [`Table::save`]. Anything else (another version, a cut file) is an error, never a wrong table.
    pub fn restore(input: &mut impl std::io::Read) -> std::io::Result<Table> {
        use std::io::{Error, ErrorKind};
        let bad = |why: &str| Error::new(ErrorKind::InvalidData, format!("saved index: {why}"));
        let mut magic = [0u8; 8];
        input.read_exact(&mut magic)?;
        if &magic != Self::SAVED {
            return Err(bad("not this version"));
        }
        let mut counts = [0usize; 4];
        for c in &mut counts {
            let mut v = [0u8; 8];
            input.read_exact(&mut v)?;
            *c = usize::try_from(u64::from_le_bytes(v)).map_err(|_| bad("too large"))?;
        }
        let [entries, links, pool, dirs] = counts;
        // a disk has at most a few hundred million records: larger counts mean a damaged file, not memory to ask for
        if entries > 1 << 32 || links > 1 << 32 || pool > 1 << 36 || dirs > 1 << 32 {
            return Err(bad("damaged"));
        }
        let mut read = |len: usize| -> std::io::Result<Vec<u8>> {
            let mut v = vec![0u8; len];
            input.read_exact(&mut v)?;
            Ok(v)
        };
        let u16_at = |b: &[u8], i: usize| u16::from_le_bytes([b[i], b[i + 1]]);
        let u32_at = |b: &[u8], i: usize| u32::from_le_bytes(b[i..i + 4].try_into().unwrap());
        let u64_at = |b: &[u8], i: usize| u64::from_le_bytes(b[i..i + 8].try_into().unwrap());
        let b = read(entries * Self::ENTRY)?;
        let entries = b
            .chunks_exact(Self::ENTRY)
            .map(|c| Entry { seq: u16_at(c, 0), flags: c[2], attrs: u32_at(c, 3), size: u64_at(c, 7), modified: u64_at(c, 15) })
            .collect();
        let b = read(links * 16)?;
        let links: Vec<Link> = b
            .chunks_exact(16)
            .map(|c| Link { record: u32_at(c, 0), parent: u32_at(c, 4), off: u32_at(c, 8), len: u32_at(c, 12) })
            .collect();
        let pool = String::from_utf8(read(pool)?).map_err(|_| bad("damaged names"))?;
        // every name must be inside the pool and on a character boundary, or `name()` would fail later
        if links.iter().any(|l| {
            let (a, z) = (l.off as usize, l.off as usize + l.len as usize);
            z > pool.len() || !pool.is_char_boundary(a) || !pool.is_char_boundary(z)
        }) {
            return Err(bad("damaged names"));
        }
        let b = read(dirs * 8)?;
        let dir_security = b.chunks_exact(8).map(|c| (u32_at(c, 0), u32_at(c, 4))).collect();
        Ok(Table { entries, links, pool, dir_security })
    }

    const SAVED: &'static [u8; 8] = b"RFMFTIX1";
    /// seq 2 · flags 1 · attrs 4 · size 8 · modified 8
    const ENTRY: usize = 23;

    /// The file reference (file id) of record `number`: the number with its sequence number on top.
    pub fn file_id(&self, number: u32) -> u64 {
        number as u64 | ((self.entries.get(number as usize).map_or(0, |e| e.seq) as u64) << 48)
    }

    /// The links of each folder: `(starts, order)` where folder `p`'s links are `order[starts[p]..starts[p + 1]]` (indexes into
    /// [`Table::links`]).
    pub fn children(&self) -> (Vec<u32>, Vec<u32>) {
        let n = self.entries.len();
        let mut starts = vec![0u32; n + 2];
        for l in &self.links {
            if (l.parent as usize) < n {
                starts[l.parent as usize + 2] += 1;
            }
        }
        for i in 2..starts.len() {
            starts[i] += starts[i - 1];
        }
        let mut order = vec![0u32; starts[n + 1] as usize];
        for (k, l) in self.links.iter().enumerate() {
            if (l.parent as usize) < n {
                let at = &mut starts[l.parent as usize + 1];
                order[*at as usize] = k as u32;
                *at += 1;
            }
        }
        starts.pop();
        (starts, order)
    }

    /// The memory the table holds.
    pub fn memory(&self) -> usize {
        self.entries.capacity() * std::mem::size_of::<Entry>()
            + self.links.capacity() * std::mem::size_of::<Link>()
            + self.pool.capacity()
    }
}


// MARK: reading (Krenaktron fork)

/// What comes before the MFT's bytes: how to apply the records' fixups and how many bytes follow.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct StreamHead {
    pub bytes_per_sector: u32,
    pub record_size: u32,
    pub total: u64,
}

/// Krenaktron fork: reads `buf` whole at `pos` of a raw device: on the Mac a `/dev/rdisk…` (the reading service), on Windows a
/// volume such as `\\.\D:` (`rfp-server`, the network search). Both read whole sectors at sector offsets.
pub fn read_exact_at(dev: &std::fs::File, buf: &mut [u8], pos: u64) -> std::io::Result<()> {
    #[cfg(unix)]
    {
        use std::os::unix::fs::FileExt;
        dev.read_exact_at(buf, pos)
    }
    #[cfg(windows)]
    {
        // a volume is read into memory aligned to its sectors, as rustyfiles' own Windows reader does (rf-win mft.rs
        // `Aligned`): read into an aligned block, then copied
        use std::os::windows::fs::FileExt;
        let layout = std::alloc::Layout::from_size_align(buf.len().max(4096), 4096)
            .map_err(|e| std::io::Error::new(std::io::ErrorKind::InvalidInput, e.to_string()))?;
        // SAFETY: the layout's size is not zero; the block is freed below on every path
        let block = unsafe { std::alloc::alloc(layout) };
        if block.is_null() {
            return Err(std::io::Error::new(std::io::ErrorKind::OutOfMemory, "no memory for a volume read"));
        }
        // SAFETY: `block` holds `layout.size()` bytes, at least `buf.len()`
        let aligned = unsafe { std::slice::from_raw_parts_mut(block, buf.len()) };
        let mut done = 0;
        let mut result = Ok(());
        while done < buf.len() {
            match dev.seek_read(&mut aligned[done..], pos + done as u64) {
                Ok(0) => {
                    result = Err(std::io::Error::new(std::io::ErrorKind::UnexpectedEof, "the volume ended early"));
                    break;
                }
                Ok(n) => done += n,
                Err(e) => {
                    result = Err(e);
                    break;
                }
            }
        }
        if result.is_ok() {
            buf.copy_from_slice(aligned);
        }
        // SAFETY: allocated above with the same layout
        unsafe { std::alloc::dealloc(block, layout) };
        result
    }
}

/// The MFT's records of the NTFS volume on `dev` (a raw device opened for reading), as they are on the disk, written to `out`:
/// first the [`StreamHead`] line ("OK sector record total"), then the bytes. A sparse piece is written as zeros, so a record's place
/// in the stream stays its number. Used by the reading service; nothing is written to the disk.
pub fn stream_mft(dev: &std::fs::File, out: &mut impl std::io::Write, cancel: &std::sync::atomic::AtomicBool) -> std::io::Result<StreamHead> {
    use std::io::{Error, ErrorKind};
    // a raw device reads whole sectors at sector offsets; 4096 suits every sector size
    let mut boot = vec![0u8; 4096];
    read_exact_at(dev, &mut boot, 0)?;
    let b = Boot::parse(&boot).ok_or_else(|| Error::new(ErrorKind::InvalidData, "not an NTFS volume"))?;
    let rs = b.record_size as usize;
    let first_len = rs.div_ceil(4096) * 4096;
    let mut first = vec![0u8; first_len];
    read_exact_at(dev, &mut first, b.mft_lcn * b.bytes_per_cluster as u64)?;
    let mut rec0 = first[..rs].to_vec();
    if !fixup(&mut rec0, b.bytes_per_sector as usize) {
        return Err(Error::new(ErrorKind::InvalidData, "the MFT's first record is damaged"));
    }
    let mft = parse_record(&rec0, 0).ok_or_else(|| Error::new(ErrorKind::InvalidData, "the MFT's first record is not in use"))?;
    let pieces = data_runs(&rec0).ok_or_else(|| Error::new(ErrorKind::InvalidData, "the MFT's data runs could not be read"))?;
    let cluster = b.bytes_per_cluster as u64;
    let total = mft.size / rs as u64 * rs as u64;
    let head = StreamHead { bytes_per_sector: b.bytes_per_sector, record_size: b.record_size, total };
    writeln!(out, "OK {} {} {}", head.bytes_per_sector, head.record_size, head.total)?;
    const CHUNK: u64 = 16 << 20;
    let mut sent = 0u64;
    let mut buf = vec![0u8; CHUNK as usize + 4096];
    for (start, count) in pieces {
        let mut left = (count * cluster).min(total - sent);
        let mut at = start.map(|s| s * cluster);
        while left > 0 {
            if cancel.load(std::sync::atomic::Ordering::Relaxed) {
                return Err(Error::new(ErrorKind::Interrupted, "cancelled"));
            }
            let len = left.min(CHUNK) as usize;
            // the device is read in whole 4096-byte blocks; only `len` bytes of them are records
            let whole = len.div_ceil(4096) * 4096;
            match at {
                Some(pos) => {
                    read_exact_at(dev, &mut buf[..whole], pos)?;
                    at = Some(pos + len as u64);
                }
                None => buf[..len].fill(0),
            }
            out.write_all(&buf[..len])?;
            sent += len as u64;
            left -= len as u64;
        }
        if sent >= total {
            break;
        }
    }
    // a table shorter than its runs say: the rest is zeros (no records)
    while sent < total {
        let len = (total - sent).min(CHUNK) as usize;
        buf[..len].fill(0);
        out.write_all(&buf[..len])?;
        sent += len as u64;
    }
    out.flush()?;
    Ok(head)
}

/// Krenaktron fork: keeps a disk awake (Settings › Disks). Reads one block of 4096 bytes of the MFT of the NTFS volume on `dev`
/// (a raw device opened for reading), at the block `pick` falls on (any number: it is reduced to one of the table's blocks), and
/// throws it away. A raw device has no cache, so the read always reaches the disk; a different block each time keeps the disk's own
/// cache from answering. Nothing is written, and nothing read leaves the service.
pub fn touch_mft(dev: &std::fs::File, pick: u64) -> std::io::Result<()> {
    use std::io::{Error, ErrorKind};
    let mut boot = vec![0u8; 4096];
    read_exact_at(dev, &mut boot, 0)?;
    let b = Boot::parse(&boot).ok_or_else(|| Error::new(ErrorKind::InvalidData, "not an NTFS volume"))?;
    let rs = b.record_size as usize;
    let mut first = vec![0u8; rs.div_ceil(4096) * 4096];
    let start = b.mft_lcn * b.bytes_per_cluster as u64;
    read_exact_at(dev, &mut first, start)?;
    let mut rec0 = first[..rs].to_vec();
    let pieces = if fixup(&mut rec0, b.bytes_per_sector as usize) { data_runs(&rec0).unwrap_or_default() } else { Vec::new() };
    let at = touch_place(&pieces, b.bytes_per_cluster as u64, pick).unwrap_or(start);
    let mut block = vec![0u8; 4096];
    read_exact_at(dev, &mut block, at)?;
    Ok(())
}

// ---- Krenaktron fork: the change journal read from the disk itself ----
//
// On macOS there is no FSCTL to ask: the reading service reads `$Extend\$UsnJrnl` like any other file of the raw disk, its
// `$Max` stream (the journal's id and the oldest record kept) and its `$J` stream (the records; their offset in it is their
// USN). With the position kept beside an index (where `$J` ended), a disk connected again is brought up to date from what
// Windows wrote while it was away, instead of reading the whole MFT again. Read only.

/// The record of `$UsnJrnl` in a table: its name, in `$Extend` (record 11).
pub const EXTEND: u32 = 11;

impl Table {
    /// The record number of `$Extend\$UsnJrnl`, when the volume has a change journal.
    pub fn usn_journal(&self) -> Option<u32> {
        self.links.iter().find(|l| l.parent == EXTEND && self.name(l) == "$UsnJrnl").map(|l| l.record)
    }
}

/// An attribute of a record by its type and name (`$J`, `$Max`), as its bytes in the record.
fn named_attribute<'a>(rec: &'a [u8], kind: u32, name: &str) -> Option<&'a [u8]> {
    let used = (u32_at(rec, 0x18)? as usize).min(rec.len());
    let mut at = u16_at(rec, 0x14)? as usize;
    while at + 16 <= used {
        let k = u32_at(rec, at)?;
        let len = u32_at(rec, at + 4)? as usize;
        if k == ATTR_END || len < 16 || at + len > used {
            return None;
        }
        let a = &rec[at..at + len];
        if k == kind {
            let n = a[9] as usize;
            let off = u16_at(a, 0x0A)? as usize;
            let units: Vec<u16> = a.get(off..off + n * 2)?.chunks_exact(2).map(|c| u16::from_le_bytes([c[0], c[1]])).collect();
            if String::from_utf16_lossy(&units) == name {
                return Some(a);
            }
        }
        at += len;
    }
    None
}

/// A raw NTFS volume with what reading any record or stream needs: its boot sector and the pieces of its MFT.
pub struct RawVolume<'a> {
    dev: &'a std::fs::File,
    boot: Boot,
    mft: Vec<(Option<u64>, u64)>,
}

/// Where a volume's change journal stands: its id (a new journal has another) and where the next record goes.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct JournalAt {
    pub id: u64,
    pub next: u64,
}

impl<'a> RawVolume<'a> {
    pub fn open(dev: &'a std::fs::File) -> std::io::Result<RawVolume<'a>> {
        use std::io::{Error, ErrorKind};
        let mut b = vec![0u8; 4096];
        read_exact_at(dev, &mut b, 0)?;
        let boot = Boot::parse(&b).ok_or_else(|| Error::new(ErrorKind::InvalidData, "not an NTFS volume"))?;
        let rs = boot.record_size as usize;
        let mut first = vec![0u8; rs.div_ceil(4096) * 4096];
        read_exact_at(dev, &mut first, boot.mft_lcn * boot.bytes_per_cluster as u64)?;
        let mut rec0 = first[..rs].to_vec();
        if !fixup(&mut rec0, boot.bytes_per_sector as usize) {
            return Err(Error::new(ErrorKind::InvalidData, "the MFT's first record is damaged"));
        }
        let mft = data_runs(&rec0).ok_or_else(|| Error::new(ErrorKind::InvalidData, "the MFT has no pieces"))?;
        Ok(RawVolume { dev, boot, mft })
    }

    /// `len` bytes at `from` in a stream made of `pieces` (a sparse piece reads as zeros), read in whole 4 KB blocks: a raw disk
    /// takes nothing else.
    fn read_stream(&self, pieces: &[(Option<u64>, u64)], from: u64, len: usize) -> std::io::Result<Vec<u8>> {
        let cluster = self.boot.bytes_per_cluster as u64;
        let mut out = vec![0u8; len];
        let end = from + len as u64;
        let mut start = 0u64;
        for &(lcn, count) in pieces {
            let piece_end = start + count * cluster;
            let (a, b) = (from.max(start), end.min(piece_end));
            if let (Some(lcn), true) = (lcn, a < b) {
                let on_disk = lcn * cluster + (a - start);
                let aligned = on_disk / 4096 * 4096;
                let mut buf = vec![0u8; ((on_disk + (b - a)).div_ceil(4096) * 4096 - aligned) as usize];
                read_exact_at(self.dev, &mut buf, aligned)?;
                let s = (on_disk - aligned) as usize;
                out[(a - from) as usize..(b - from) as usize].copy_from_slice(&buf[s..s + (b - a) as usize]);
            }
            start = piece_end;
            if start >= end {
                break;
            }
        }
        Ok(out)
    }

    /// Record `n`, fixed up; `None` when it cannot be (never written, damaged).
    pub fn record(&self, n: u32) -> std::io::Result<Option<Vec<u8>>> {
        let rs = self.boot.record_size as u64;
        let mut r = self.read_stream(&self.mft, n as u64 * rs, rs as usize)?;
        Ok(fixup(&mut r, self.boot.bytes_per_sector as usize).then_some(r))
    }

    /// The journal's id, its oldest record kept, the pieces of `$J` and its size (where the next record goes). `None`: the
    /// record is not `$UsnJrnl`, or `$J` is not all in its record (a journal split by an attribute list: read the MFT whole).
    fn journal(&self, usn_record: u32) -> std::io::Result<Option<(u64, u64, Vec<(Option<u64>, u64)>, u64)>> {
        let Some(rec) = self.record(usn_record)? else { return Ok(None) };
        let is_journal = parse_record(&rec, usn_record as u64)
            .is_some_and(|r| r.names.iter().any(|n| n.name == "$UsnJrnl" && n.parent & REF_MASK == EXTEND as u64));
        if !is_journal {
            return Ok(None);
        }
        let Some(max) = named_attribute(&rec, ATTR_DATA, "$Max").filter(|a| a[8] == 0).and_then(resident_value) else { return Ok(None) };
        let (Some(id), Some(lowest)) = (u64_at(max, 16), u64_at(max, 24)) else { return Ok(None) };
        // $J in this record, or (a journal used a lot: many pieces) split over several records named by the attribute list
        let mut parts: Vec<(u64, Vec<u8>)> = Vec::new();
        if let Some(j) = named_attribute(&rec, ATTR_DATA, "$J").filter(|a| a[8] != 0) {
            parts.push((u64_at(j, 0x10).unwrap_or(0), j.to_vec()));
        }
        if parts.first().is_none_or(|p| p.0 != 0) {
            parts.clear();
            for (vcn, number) in self.attribute_list(&rec, ATTR_DATA, "$J")? {
                let other = if number == usn_record { Some(rec.clone()) } else { self.record(number)? };
                let Some(other) = other else { return Ok(None) };
                let Some(j) = named_attribute(&other, ATTR_DATA, "$J").filter(|a| a[8] != 0) else { return Ok(None) };
                if u64_at(j, 0x10) != Some(vcn) {
                    return Ok(None);
                }
                parts.push((vcn, j.to_vec()));
            }
        }
        parts.sort_by_key(|p| p.0);
        // the first piece says the size; every piece's runs follow one another
        let Some(size) = parts.first().filter(|p| p.0 == 0).and_then(|p| u64_at(&p.1, 0x30)) else { return Ok(None) };
        let mut pieces = Vec::new();
        for (_, a) in &parts {
            let Some(more) = u16_at(a, 0x20).and_then(|o| runs(a.get(o as usize..)?)) else { return Ok(None) };
            pieces.extend(more);
        }
        Ok(Some((id, lowest, pieces, size)))
    }

    /// The attribute list of `rec`: for the attribute `kind` named `name`, each part's first cluster in the stream (VCN) and
    /// the record holding it. Empty when the record has no list.
    fn attribute_list(&self, rec: &[u8], kind: u32, name: &str) -> std::io::Result<Vec<(u64, u32)>> {
        const ATTR_LIST: u32 = 0x20;
        let Some(a) = named_attribute(rec, ATTR_LIST, "") else { return Ok(Vec::new()) };
        // the list itself is in the record, or (a long one) in clusters of its own
        let list = if a[8] == 0 {
            resident_value(a).map(<[u8]>::to_vec).unwrap_or_default()
        } else {
            let (Some(size), Some(pieces)) = (u64_at(a, 0x30), u16_at(a, 0x20).and_then(|o| runs(a.get(o as usize..)?))) else {
                return Ok(Vec::new());
            };
            self.read_stream(&pieces, 0, size.min(1 << 24) as usize)?
        };
        let mut out = Vec::new();
        let mut p = 0usize;
        while p + 0x1A <= list.len() {
            let (Some(k), Some(len)) = (u32_at(&list, p), u16_at(&list, p + 4)) else { break };
            let len = len as usize;
            if len < 0x1A || p + len > list.len() {
                break;
            }
            let (n, off) = (list[p + 6] as usize, list[p + 7] as usize);
            let units: Vec<u16> = list.get(p + off..p + off + n * 2).unwrap_or_default().chunks_exact(2).map(|c| u16::from_le_bytes([c[0], c[1]])).collect();
            if k == kind && String::from_utf16_lossy(&units) == name {
                let (Some(vcn), Some(reference)) = (u64_at(&list, p + 8), u64_at(&list, p + 0x10)) else { break };
                if let Ok(number) = u32::try_from(reference & REF_MASK) {
                    out.push((vcn, number));
                }
            }
            p += len;
        }
        Ok(out)
    }

    /// Where the journal stands now.
    pub fn journal_at(&self, usn_record: u32) -> std::io::Result<Option<JournalAt>> {
        Ok(self.journal(usn_record)?.map(|(id, _, _, size)| JournalAt { id, next: size }))
    }

    /// The records that changed since `from` (in journal `id`), each as it is now on the disk (fixed up; `None` when it is no
    /// longer in use), and where the journal ends. `None` when the journal cannot say: another journal, records dropped since,
    /// or more than a million files changed.
    #[allow(clippy::type_complexity)]
    pub fn changes_since(&self, usn_record: u32, from: JournalAt) -> std::io::Result<Option<(JournalAt, Vec<(u32, Option<Vec<u8>>)>)>> {
        let Some((id, lowest, pieces, size)) = self.journal(usn_record)? else { return Ok(None) };
        if id != from.id || from.next < lowest || from.next > size {
            return Ok(None);
        }
        let len = size - from.next;
        if len > 256 << 20 {
            return Ok(None);
        }
        let buf = self.read_stream(&pieces, from.next, len as usize)?;
        let mut numbers = std::collections::BTreeSet::new();
        let mut p = 0usize;
        while p + 16 <= buf.len() {
            let rec_len = u32::from_le_bytes(buf[p..p + 4].try_into().unwrap_or_default()) as usize;
            // records do not cross a 4 KB page: the rest of a page is zeros
            if rec_len == 0 {
                p = (p / 4096 + 1) * 4096;
                continue;
            }
            if rec_len < 16 || p + rec_len > buf.len() {
                break;
            }
            let version = u16::from_le_bytes([buf[p + 4], buf[p + 5]]);
            if version == 2 || version == 3 {
                let frn = u64::from_le_bytes(buf[p + 8..p + 16].try_into().unwrap_or_default()) & REF_MASK;
                if let Ok(n) = u32::try_from(frn) {
                    numbers.insert(n);
                }
            }
            p += rec_len.next_multiple_of(8);
        }
        if numbers.len() > 1_000_000 {
            return Ok(None);
        }
        let mut out = Vec::with_capacity(numbers.len());
        for n in numbers {
            let rec = self.record(n)?.filter(|r| u16_at(r, 0x16).is_some_and(|f| f & FLAG_IN_USE != 0));
            out.push((n, rec));
        }
        Ok(Some((JournalAt { id, next: size }, out)))
    }
}

/// Where on the disk the block `pick` of the MFT is: its pieces (`(first cluster, clusters)`, a sparse piece has no cluster) are
/// cut into blocks of 4096 bytes and `pick` is reduced to one of them. `None` when no piece holds a whole block.
pub fn touch_place(pieces: &[(Option<u64>, u64)], cluster: u64, pick: u64) -> Option<u64> {
    let blocks = |count: u64| count.saturating_mul(cluster) / 4096;
    let total: u64 = pieces.iter().filter(|p| p.0.is_some()).map(|p| blocks(p.1)).sum();
    if total == 0 {
        return None;
    }
    let mut n = pick % total;
    for &(first, count) in pieces {
        let Some(first) = first else { continue };
        let here = blocks(count);
        if n < here {
            return Some(first * cluster + n * 4096);
        }
        n -= here;
    }
    None
}

/// Reads the [`StreamHead`] line the reading service sends first ("OK …", or "ERR why").
pub fn read_head(input: &mut impl std::io::Read) -> std::io::Result<StreamHead> {
    use std::io::{Error, ErrorKind};
    let mut line = Vec::new();
    let mut byte = [0u8; 1];
    while line.len() < 512 {
        input.read_exact(&mut byte)?;
        if byte[0] == b'\n' {
            break;
        }
        line.push(byte[0]);
    }
    let line = String::from_utf8_lossy(&line).into_owned();
    let mut parts = line.split(' ');
    match parts.next() {
        Some("OK") => {
            let mut num = || parts.next().and_then(|p| p.parse::<u64>().ok());
            match (num(), num(), num()) {
                (Some(s), Some(r), Some(t)) if s >= 256 && r >= s && r <= 65536 => {
                    Ok(StreamHead { bytes_per_sector: s as u32, record_size: r as u32, total: t })
                }
                _ => Err(Error::new(ErrorKind::InvalidData, format!("unexpected answer: {line}"))),
            }
        }
        _ => Err(Error::new(ErrorKind::Other, line.trim_start_matches("ERR ").to_string())),
    }
}

/// Parses MFT bytes as they come (from the service, or a `$MFT` file copied off a volume) into a [`Table`]: the next piece is read
/// while the one before is parsed on every core.
pub fn parse_stream(mut input: impl std::io::Read + Send, head: StreamHead, cancel: &std::sync::atomic::AtomicBool) -> std::io::Result<Table> {
    use std::io::{Error, ErrorKind};
    let rs = head.record_size as usize;
    let sector = head.bytes_per_sector as usize;
    let total = (head.total / rs as u64) as usize;
    let mut t = Table { entries: vec![Entry::default(); total], links: Vec::with_capacity(total + total / 8), pool: String::with_capacity(total * 12), dir_security: Vec::new() };
    let chunk = (16usize << 20) / rs * rs;
    let (tx, rx) = std::sync::mpsc::sync_channel::<std::io::Result<(usize, Vec<u8>)>>(3);
    std::thread::scope(|sc| -> std::io::Result<()> {
        let reader = sc.spawn(move || {
            let mut number = 0usize;
            while number < total {
                if cancel.load(std::sync::atomic::Ordering::Relaxed) {
                    let _ = tx.send(Err(Error::new(ErrorKind::Interrupted, "cancelled")));
                    return;
                }
                let len = ((total - number) * rs).min(chunk);
                let mut buf = vec![0u8; len];
                if let Err(e) = input.read_exact(&mut buf) {
                    let _ = tx.send(Err(e));
                    return;
                }
                if tx.send(Ok((number, buf))).is_err() {
                    return;
                }
                number += len / rs;
            }
        });
        for piece in rx {
            let (first, mut buf) = piece?;
            use rayon::prelude::*;
            let records: Vec<Record> = buf
                .par_chunks_exact_mut(rs)
                .enumerate()
                .filter_map(|(i, rec)| fixup(rec, sector).then(|| parse_record(rec, (first + i) as u64)).flatten())
                .collect();
            for r in records {
                t.add(r);
            }
        }
        reader.join().unwrap_or_else(|e| std::panic::resume_unwind(e));
        Ok(())
    })?;
    Ok(t)
}

#[cfg(test)]
pub(crate) mod tests {

    fn rec(number: u64, seq: u16, dir: bool, parent: u64, name: &str, size: u64) -> Record {
        Record {
            number,
            seq,
            dir,
            names: vec![Name { parent, name: name.into() }],
            size,
            has_size: !dir,
            ..Default::default()
        }
    }

    #[test]
    fn a_table_follows_changes_without_reading_again() {
        let mut t = Table::default();
        t.add(rec(5, 5, true, 5, ".", 0));
        t.add(rec(40, 1, true, 5, "Projetos", 0));
        t.add(rec(41, 1, false, 40, "logo.psd", 100));
        t.add(rec(42, 1, false, 40, "velho.txt", 7));
        let names = |t: &Table| {
            let mut v: Vec<(u32, u32, String)> = t.links.iter().map(|l| (l.record, l.parent, t.name(l).to_string())).collect();
            v.sort();
            v
        };
        // logo.psd renamed and moved to the root, velho.txt deleted, novo.ai created in record 43
        t.refresh(vec![
            (41, Some(rec(41, 1, false, 5, "logo final.psd", 120))),
            (42, None),
            (43, Some(rec(43, 1, false, 40, "novo.ai", 9))),
        ]);
        assert_eq!(
            names(&t),
            vec![(5, 5, ".".into()), (40, 5, "Projetos".into()), (41, 5, "logo final.psd".into()), (43, 40, "novo.ai".into())]
        );
        assert!(!t.entries[42].used());
        assert_eq!(t.entries[41].size, 120);
        assert_eq!(t.entries[43].size, 9);
        // a record that now carries no size (it went to an extension record): the size it had stays
        let mut r = rec(41, 1, false, 5, "logo final.psd", 0);
        r.has_size = false;
        t.refresh(vec![(41, Some(r))]);
        assert_eq!(t.entries[41].size, 120);
    }

    use super::*;

    /// The first records' numbers on every NTFS volume: the root folder is record 5.
    pub const ROOT: u64 = 5;

    /// A record made by hand: `attrs` are (type, non-resident, attribute name length, body after the 16-byte header), laid out as
    /// NTFS does, with the update sequence applied as on the disk (sector size 512, record 1024).
    pub fn make_record(flags: u16, base: u64, attrs: &[(u32, Vec<u8>)]) -> Vec<u8> {
        let mut r = vec![0u8; 1024];
        r[0..4].copy_from_slice(b"FILE");
        r[4..6].copy_from_slice(&0x30u16.to_le_bytes()); // update sequence array at 0x30
        r[6..8].copy_from_slice(&3u16.to_le_bytes()); // 1 check value + 2 sectors
        r[0x14..0x16].copy_from_slice(&0x38u16.to_le_bytes()); // first attribute
        r[0x16..0x18].copy_from_slice(&flags.to_le_bytes());
        r[0x20..0x28].copy_from_slice(&base.to_le_bytes());
        let mut at = 0x38usize;
        for (kind, a) in attrs {
            r[at..at + a.len()].copy_from_slice(a);
            r[at..at + 4].copy_from_slice(&kind.to_le_bytes());
            at += a.len();
        }
        r[at..at + 4].copy_from_slice(&ATTR_END.to_le_bytes());
        r[0x18..0x1C].copy_from_slice(&((at + 8) as u32).to_le_bytes());
        // the update sequence: check value 0x0A0B, the real last two bytes of each sector kept in the array
        r[0x30..0x32].copy_from_slice(&[0x0B, 0x0A]);
        for i in 1..=2 {
            let end = i * 512;
            let real = [r[end - 2], r[end - 1]];
            r[0x30 + i * 2] = real[0];
            r[0x30 + i * 2 + 1] = real[1];
            r[end - 2] = 0x0B;
            r[end - 1] = 0x0A;
        }
        r
    }

    /// A resident attribute: 24-byte header, value at 0x18.
    pub fn resident(value: &[u8], name_len: u8) -> Vec<u8> {
        let len = (0x18 + value.len()).div_ceil(8) * 8;
        let mut a = vec![0u8; len];
        a[4..8].copy_from_slice(&(len as u32).to_le_bytes());
        a[9] = name_len;
        a[0x10..0x14].copy_from_slice(&(value.len() as u32).to_le_bytes());
        a[0x14..0x16].copy_from_slice(&0x18u16.to_le_bytes());
        a[0x18..0x18 + value.len()].copy_from_slice(value);
        a
    }

    pub fn std_info(created: u64, modified: u64, attrs: u32) -> Vec<u8> {
        let mut v = vec![0u8; 0x30];
        v[0..8].copy_from_slice(&created.to_le_bytes());
        v[8..16].copy_from_slice(&modified.to_le_bytes());
        v[0x20..0x24].copy_from_slice(&attrs.to_le_bytes());
        resident(&v, 0)
    }

    pub fn file_name_attr(parent: u64, name: &str, ns: u8) -> Vec<u8> {
        let units: Vec<u16> = name.encode_utf16().collect();
        let mut v = vec![0u8; 0x42 + units.len() * 2];
        // (a sequence number in the high 16 bits, as on the disk: it must be masked off)
        v[0..8].copy_from_slice(&(parent | (7u64 << 48)).to_le_bytes());
        v[0x40] = units.len() as u8;
        v[0x41] = ns;
        for (i, u) in units.iter().enumerate() {
            v[0x42 + i * 2..0x44 + i * 2].copy_from_slice(&u.to_le_bytes());
        }
        resident(&v, 0)
    }

    pub fn non_resident_data(size: u64, start_vcn: u64, run_list: &[u8]) -> Vec<u8> {
        let len = (0x40 + run_list.len()).div_ceil(8) * 8;
        let mut a = vec![0u8; len];
        a[4..8].copy_from_slice(&(len as u32).to_le_bytes());
        a[8] = 1;
        a[0x10..0x18].copy_from_slice(&start_vcn.to_le_bytes());
        a[0x20..0x22].copy_from_slice(&0x40u16.to_le_bytes());
        a[0x30..0x38].copy_from_slice(&size.to_le_bytes());
        a[0x40..0x40 + run_list.len()].copy_from_slice(run_list);
        a
    }

    fn parse(mut rec: Vec<u8>, number: u64) -> Option<Record> {
        assert!(fixup(&mut rec, 512), "the update sequence checks");
        parse_record(&rec, number)
    }

    #[test]
    fn a_boot_sector_tells_the_layout() {
        let mut b = vec![0u8; 512];
        b[3..11].copy_from_slice(b"NTFS    ");
        b[0x0B..0x0D].copy_from_slice(&512u16.to_le_bytes());
        b[0x0D] = 8; // 4 KB clusters
        b[0x30..0x38].copy_from_slice(&786_432u64.to_le_bytes());
        b[0x40] = (-10i8) as u8; // 1024-byte records
        assert_eq!(
            Boot::parse(&b),
            Some(Boot {
                bytes_per_sector: 512,
                bytes_per_cluster: 4096,
                mft_lcn: 786_432,
                record_size: 1024
            })
        );
        b[0x0D] = 0xF4; // 2^12 sectors per cluster written negative: 2 MB clusters
        assert_eq!(
            Boot::parse(&b).map(|x| x.bytes_per_cluster),
            Some(2 * 1024 * 1024)
        );
        b[3] = b'F';
        assert_eq!(Boot::parse(&b), None, "another file system");
    }

    #[test]
    fn a_touch_falls_on_a_block_of_the_table() {
        // two pieces of 4 clusters of 4096 bytes, a sparse one between them: 8 blocks in all
        let pieces = [(Some(100), 4), (None, 9), (Some(500), 4)];
        assert_eq!(touch_place(&pieces, 4096, 0), Some(100 * 4096));
        assert_eq!(touch_place(&pieces, 4096, 3), Some(103 * 4096));
        assert_eq!(touch_place(&pieces, 4096, 4), Some(500 * 4096));
        assert_eq!(touch_place(&pieces, 4096, 8 + 5), Some(501 * 4096));
        // clusters of 512 bytes: 8 of them make a block
        assert_eq!(touch_place(&[(Some(16), 16)], 512, 1), Some(16 * 512 + 4096));
        // nothing that holds a whole block
        assert_eq!(touch_place(&[(Some(16), 3)], 512, 7), None);
        assert_eq!(touch_place(&[(None, 10)], 4096, 7), None);
    }

    #[test]
    fn a_damaged_sector_is_refused() {
        let mut rec = make_record(FLAG_IN_USE, 0, &[]);
        rec[1023] ^= 0xFF;
        assert!(!fixup(&mut rec, 512));
    }

    #[test]
    fn a_file_gives_its_name_folder_size_and_dates() {
        let rec = make_record(
            FLAG_IN_USE,
            0,
            &[
                (ATTR_STANDARD_INFORMATION, std_info(111, 222, 0x20)),
                (
                    ATTR_FILE_NAME,
                    file_name_attr(ROOT, "RAPOR~1.TXT", NAMESPACE_DOS),
                ),
                (ATTR_FILE_NAME, file_name_attr(ROOT, "rapor 2026.txt", 1)),
                (ATTR_DATA, resident(b"hello", 0)),
            ],
        );
        let r = parse(rec, 40).unwrap();
        assert_eq!(
            r.names,
            vec![Name {
                parent: ROOT,
                name: "rapor 2026.txt".into()
            }],
            "the short name is left out"
        );
        assert_eq!(
            (r.size, r.created, r.modified, r.attrs, r.dir),
            (5, 111, 222, 0x20, false)
        );
    }

    #[test]
    fn hard_links_and_folders_and_streams() {
        let rec = make_record(
            FLAG_IN_USE | FLAG_DIRECTORY,
            0,
            &[
                (ATTR_FILE_NAME, file_name_attr(ROOT, "Belgeler", 1)),
                (ATTR_FILE_NAME, file_name_attr(9, "Docs", 0)),
            ],
        );
        let r = parse(rec, 41).unwrap();
        assert!(r.dir);
        assert_eq!(r.names.len(), 2, "both links");
        // a named stream (Zone.Identifier) is not the file's size; the unnamed one, non-resident, is
        let rec = make_record(
            FLAG_IN_USE,
            0,
            &[
                (ATTR_FILE_NAME, file_name_attr(ROOT, "film.mkv", 1)),
                (ATTR_DATA, resident(b"ZoneId=3", 15)),
                (
                    ATTR_DATA,
                    non_resident_data(4_000_000_000, 0, &[0x11, 0x10, 0x20, 0x00]),
                ),
            ],
        );
        assert_eq!(parse(rec, 42).unwrap().size, 4_000_000_000);
    }

    #[test]
    fn a_free_record_is_nothing() {
        assert_eq!(
            parse(
                make_record(
                    0,
                    0,
                    &[(ATTR_FILE_NAME, file_name_attr(ROOT, "gone.txt", 1))]
                ),
                43
            ),
            None
        );
    }

    #[test]
    fn extension_records_are_merged_into_their_base() {
        let mut t = Table::default();
        // the extension first: records are read in number order, but a base may have a higher number than its extension
        t.add(
            parse(
                make_record(
                    FLAG_IN_USE,
                    50,
                    &[
                        (
                            ATTR_DATA,
                            non_resident_data(9_999, 0, &[0x11, 0x01, 0x05, 0x00]),
                        ),
                        (ATTR_FILE_NAME, file_name_attr(9, "link.bin", 1)),
                    ],
                ),
                49,
            )
            .unwrap(),
        );
        t.add(
            parse(
                make_record(
                    FLAG_IN_USE,
                    0,
                    &[
                        (ATTR_STANDARD_INFORMATION, std_info(1, 2, 0x20)),
                        (ATTR_FILE_NAME, file_name_attr(ROOT, "big.bin", 1)),
                    ],
                ),
                50,
            )
            .unwrap(),
        );
        assert_eq!(
            t.entries[50],
            Entry {
                seq: 0,
                flags: Entry::USED,
                attrs: 0x20,
                size: 9_999,
                modified: 2
            }
        );
        assert!(
            !t.entries[49].used(),
            "the extension is no entry of its own"
        );
        let names: Vec<_> = t
            .links
            .iter()
            .map(|l| (l.record, l.parent, t.name(l)))
            .collect();
        assert_eq!(
            names,
            vec![(50, 9, "link.bin"), (50, ROOT as u32, "big.bin")]
        );
        let (starts, order) = t.children();
        let root_children: Vec<_> = order
            [starts[ROOT as usize] as usize..starts[ROOT as usize + 1] as usize]
            .iter()
            .map(|&k| t.name(&t.links[k as usize]))
            .collect();
        assert_eq!(root_children, vec!["big.bin"]);
    }

    #[test]
    fn data_runs_decode_relative_and_sparse_pieces() {
        // 0x10 clusters at 0x20; then 0x08 clusters 0x10 back (at 0x10, a negative offset); then a sparse piece of 4
        assert_eq!(
            runs(&[0x11, 0x10, 0x20, 0x11, 0x08, 0xF0, 0x01, 0x04, 0x00]),
            Some(vec![(Some(0x20), 0x10), (Some(0x10), 0x08), (None, 4)])
        );
        assert_eq!(runs(&[0x11, 0x10]), None, "cut short");
        let rec = make_record(
            FLAG_IN_USE,
            0,
            &[(
                ATTR_DATA,
                non_resident_data(1 << 20, 0, &[0x21, 0x40, 0x00, 0x01, 0x00]),
            )],
        );
        let mut rec = rec;
        assert!(fixup(&mut rec, 512));
        assert_eq!(data_runs(&rec), Some(vec![(Some(0x100), 0x40)]));
    }
}

