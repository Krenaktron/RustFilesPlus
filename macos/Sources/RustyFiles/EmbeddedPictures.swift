import AppKit
import Compression
import ImageIO

/// Krenaktron fork (owner's report, 2026-12-26): files macOS makes no picture of, though the program that wrote them left one inside: EPS,
/// InDesign, Photoshop's large documents (PSB) and CorelDRAW. Only that part of the file is read, never written, so a document of
/// gigabytes on a share costs little. Asked for once Quick Look has said no.
enum EmbeddedPictures {
    static func may(_ name: String) -> Bool { makers[(name as NSString).pathExtension.lowercased()] != nil }

    /// The picture inside the file; nil when there is none. `large`: the best there is, for the preview pane; else the quickest.
    static func picture(_ file: URL, large: Bool, wanted: @escaping @Sendable () -> Bool = { true }) -> CGImage? {
        guard let make = makers[file.pathExtension.lowercased()], let f = Reader(file, wanted: wanted) else { return nil }
        return make(f, large)
    }

    /// The same, no larger than a tile shows it.
    static func thumbnail(_ file: URL, side: CGFloat) -> CGImage? {
        // (the small picture in a PSB is 160 across)
        guard let cg = picture(file, large: side > 260) else { return nil }
        let part = min(side / CGFloat(cg.width), side / CGFloat(cg.height))
        guard part < 1, let ctx = CGContext(data: nil, width: max(Int(CGFloat(cg.width) * part), 1), height: max(Int(CGFloat(cg.height) * part), 1), bitsPerComponent: 8,
                                            bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return cg }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height))
        return ctx.makeImage() ?? cg
    }

    private static let makers: [String: @Sendable (Reader, Bool) -> CGImage?] = [
        "eps": eps, "epsf": eps, "indd": indesign, "indt": indesign, "psb": photoshop, "cdr": corel, "cdt": corel,
        // photos saved under another kind's name: read for what they are
        "heic": misnamed, "heif": misnamed,
    ]

    // MARK: EPS

    /// The preview for programs that don't speak PostScript (a TIFF, when the file has the header that says where), or the small
    /// picture in Illustrator's own description of the file.
    @Sendable private static func eps(_ f: Reader, _ large: Bool) -> CGImage? {
        guard let head = f.read(0, 32) else { return nil }
        // (some are PDF by another name)
        if head.starts(with: Array("%PDF".utf8)) { return firstPage(f) }
        var from: UInt64 = 0
        if head.le32(0) == 0xC6D3_D0C5 {
            let at = UInt64(head.le32(20) ?? 0), size = Int(head.le32(24) ?? 0)
            // (a black and white one says less than the small one in colour)
            if at > 0, size > 0, size <= 200 << 20, let tiff = f.read(at, size), let cg = decode(tiff), cg.bitsPerPixel > 1 { return onWhite(cg) }
            from = UInt64(head.le32(4) ?? 0)
        }
        return f.read(from, 4 << 20).flatMap(described)
    }

    private static func firstPage(_ f: Reader) -> CGImage? {
        guard f.size <= 200 << 20, let d = f.read(0, Int(f.size)), let from = CGDataProvider(data: d as CFData), let page = CGPDFDocument(from)?.page(at: 1) else { return nil }
        let box = page.getBoxRect(.cropBox)
        guard box.width > 0, box.height > 0 else { return nil }
        let part = 1600 / max(box.width, box.height)
        guard let ctx = CGContext(data: nil, width: max(Int(box.width * part), 1), height: max(Int(box.height * part), 1), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height))
        ctx.scaleBy(x: part, y: part)
        ctx.translateBy(x: -box.minX, y: -box.minY)
        ctx.drawPDFPage(page)
        return ctx.makeImage()
    }

    /// Drawn on paper, as it would be printed: black lines on nothing can't be seen over a dark window.
    private static func onWhite(_ cg: CGImage) -> CGImage {
        guard ![.none, .noneSkipFirst, .noneSkipLast].contains(cg.alphaInfo),
              let ctx = CGContext(data: nil, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return cg }
        let all = CGRect(x: 0, y: 0, width: cg.width, height: cg.height)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(all)
        ctx.draw(cg, in: all)
        return ctx.makeImage() ?? cg
    }

    // MARK: InDesign

    /// The document's description lies after its pages (XMP specification, part 3): the first page of it. Descriptions of the pictures
    /// placed in the document come earlier in the file and are not looked at.
    @Sendable private static func indesign(_ f: Reader, _ large: Bool) -> CGImage? {
        // two master pages; the one written last counts
        let masters = [f.read(0, 4096), f.read(4096, 4096)].compactMap { $0 }.filter { $0.count == 4096 && $0.starts(with: [0x06, 0x06, 0xED, 0xF5]) }
        guard let master = masters.max(by: { ($0.le64(264) ?? 0) < ($1.le64(264) ?? 0) }), let pages = master.le32(280) else { return nil }
        var at = UInt64(pages) * 4096
        for _ in 0..<200 {
            guard let head = f.read(at, 32), head.count == 32, head.starts(with: [0xDE, 0x39, 0x39, 0x79]), let size = head.le32(24) else { return nil }
            if size > 1000, size <= 64 << 20, let start = f.read(at + 36, 200), start.range(of: Data("<?xpacket".utf8)) != nil {
                return f.read(at + 36, Int(size)).flatMap(described)
            }
            at += UInt64(size) + 64
        }
        return nil
    }

    // MARK: Photoshop's large documents

    @Sendable private static func photoshop(_ f: Reader, _ large: Bool) -> CGImage? {
        guard let head = f.read(0, 30), head.count == 30, head.starts(with: Array("8BPS".utf8)), head.be16(4) == 2,
              let colours = head.be32(26), let count = f.read(30 + UInt64(colours), 4)?.be32(0) else { return nil }
        let resources = 34 + UInt64(colours)
        let small: () -> CGImage? = { f.read(resources, Int(min(count, 16 << 20))).flatMap(thumbnail) }
        if !large, let cg = small() { return cg }
        return flattened(f, head, colours: f.read(26, 4 + Int(colours)), layers: resources + UInt64(count)) ?? small()
    }

    /// Resource 1036: a JPEG, 160 across, behind 28 bytes about it.
    private static func thumbnail(_ d: Data) -> CGImage? {
        var i = 0
        while let mark = d.be32(i), mark == 0x3842_494D, let id = d.be16(i + 4), let name = d.at(i + 6) {
            let start = i + 6 + (Int(name) + 2) / 2 * 2
            guard let size = d.be32(start).map(Int.init) else { return nil }
            if id == 1036 { return d.slice(start + 4 + 28, size - 28).flatMap(decode) }
            i = start + 4 + (size + 1) / 2 * 2
        }
        return nil
    }

    /// The whole picture as last saved, made smaller while it is read (a poster has 50,000 points a side: macOS would lay out all of it in
    /// memory), then handed to macOS as the small plain Photoshop document it knows how to colour.
    private static func flattened(_ f: Reader, _ head: Data, colours: Data?, layers: UInt64) -> CGImage? {
        guard let colours, let channels = head.be16(12).map(Int.init), let high = head.be32(14).map(Int.init), let wide = head.be32(18).map(Int.init),
              let depth = head.be16(22).map(Int.init), let mode = head.be16(24), high > 0, wide > 0, high <= 300_000, wide <= 300_000, depth == 8 || depth == 16,
              let skip = f.read(layers, 8)?.be64(0), skip < f.size else { return nil }
        // the channels that make the colour, and the transparency: not the saved selections
        let used = min(channels, [1: 1, 2: 1, 3: 3, 4: 4, 8: 1, 9: 3][mode] ?? 0)
        guard used > 0 else { return nil }
        let at = layers + 8 + skip
        guard let packing = f.read(at, 2)?.be16(0), packing <= 1 else { return nil }
        let line = wide * depth / 8, lines = channels * high
        // where each line is, and how long
        var places: [(at: UInt64, count: Int)] = []
        var end = at + 2
        if packing == 1 {
            guard let table = f.read(end, lines * 4), table.count == lines * 4 else { return nil }
            end += UInt64(table.count)
            places.reserveCapacity(used * high)
            table.withUnsafeBytes { t in
                for l in 0..<(used * high) {
                    let n = Int(UInt32(bigEndian: t.loadUnaligned(fromByteOffset: l * 4, as: UInt32.self)))
                    places.append((end, n))
                    end += UInt64(n)
                }
            }
            guard places.allSatisfy({ $0.count <= line * 2 + 2 }) else { return nil }
        } else {
            for _ in 0..<(used * high) {
                places.append((end, line))
                end += UInt64(line)
            }
        }
        // read from end to end in pieces: jumping from line to line is slower on a hard disk (measured)
        var piece = Data(), from: UInt64 = 0
        func packed(_ place: (at: UInt64, count: Int)) -> Data? {
            if place.at < from || place.at + UInt64(place.count) > from + UInt64(piece.count) {
                guard f.wanted(), let next = f.read(place.at, max(Int(min(end - place.at, 8 << 20)), place.count)) else { return nil }
                (piece, from) = (next, place.at)
            }
            return piece.slice(Int(place.at - from), place.count)
        }
        let step = max((max(wide, high) + 2399) / 2400, 1)
        let w = wide / step, h = high / step, bytes = depth / 8
        guard w > 0, h > 0 else { return nil }
        var out = [UInt8](repeating: 0, count: used * w * h)
        var plain = [UInt8](repeating: 0, count: line)
        for c in 0..<used {
            for y in 0..<h {
                let place = places[c * high + y * step]
                guard let packed = packed(place) else { return nil }
                if packing == 1 { unpack(packed, &plain) } else { packed.copyBytes(to: &plain, count: line) }
                let row = (c * h + y) * w
                for x in 0..<w {
                    // (the first byte of a 16 bit point is the one that counts)
                    var sum = 0
                    for i in 0..<step { sum += Int(plain[(x * step + i) * bytes]) }
                    out[row + x] = UInt8(sum / step)
                }
            }
        }
        var psd = Data("8BPS".utf8) + [0, 1, 0, 0, 0, 0, 0, 0, 0, UInt8(used)]
        for n in [UInt32(h), UInt32(w)] { withUnsafeBytes(of: n.bigEndian) { psd += $0 } }
        psd += [0, 8, UInt8(mode >> 8), UInt8(mode & 0xFF)]
        psd += colours
        psd += Data(count: 8 + 2) // no resources, no layers, not packed
        psd += out
        return decode(psd)
    }

    /// One packed line (PackBits).
    private static func unpack(_ d: Data, _ out: inout [UInt8]) {
        let room = out.count
        out.withUnsafeMutableBufferPointer { o in
            d.withUnsafeBytes { s in
                var i = 0, at = 0
                while i < s.count, at < room {
                    let n = Int(Int8(bitPattern: s[i]))
                    i += 1
                    if n >= 0 {
                        let many = min(n + 1, s.count - i, room - at)
                        for k in 0..<max(many, 0) { o[at + k] = s[i + k] }
                        i += n + 1
                        at += n + 1
                    } else if n > -128 {
                        guard i < s.count else { return }
                        for k in at..<min(at + 1 - n, room) { o[k] = s[i] }
                        i += 1
                        at += 1 - n
                    }
                }
            }
        }
    }

    // MARK: CorelDRAW

    @Sendable private static func corel(_ f: Reader, _ large: Bool) -> CGImage? {
        guard let head = f.read(0, 4) else { return nil }
        // since X4: a ZIP with pictures in it
        if head.starts(with: Array("PK".utf8)) {
            let names = ["previews/thumbnail.png", "previews/page1.png", "metadata/thumbnails/thumbnail.bmp", "metadata/thumbnails/page1.bmp"]
            let all = names.lazy.compactMap { zipped(f, $0).flatMap(decode) }
            return large ? all.max { $0.width * $0.height < $1.width * $1.height } : all.first
        }
        // before: a RIFF whose DISP part is a Windows bitmap without the header a file of it has
        guard head.starts(with: Array("RIFF".utf8)) else { return nil }
        var at: UInt64 = 12
        for _ in 0..<16 {
            guard let part = f.read(at, 8), let size = part.le32(4) else { return nil }
            if part.starts(with: Array("DISP".utf8)) {
                guard size > 44, size < 16 << 20, let d = f.read(at + 8, Int(size)), d.le32(0) == 8, let bits = d.le16(18), let used = d.le32(36), used <= 256 else { return nil }
                let colours = used > 0 ? Int(used) : bits <= 8 ? 1 << Int(bits) : 0
                var bmp = Data("BM".utf8)
                for n in [UInt32(14 + d.count - 4), 0, UInt32(14 + 40 + colours * 4)] { withUnsafeBytes(of: n.littleEndian) { bmp += $0 } }
                return decode(bmp + d.dropFirst(4))
            }
            at += 8 + UInt64(size) + UInt64(size & 1)
        }
        return nil
    }

    /// One file of a ZIP, by its name.
    private static func zipped(_ f: Reader, _ name: String) -> Data? {
        let tail = min(f.size, 66000)
        guard let end = f.read(f.size - tail, Int(tail)), let e = end.range(of: Data([0x50, 0x4B, 5, 6]), options: .backwards).map({ end.distance(from: end.startIndex, to: $0.lowerBound) }),
              let size = end.le32(e + 12), size <= 16 << 20, let list = end.le32(e + 16), let dir = f.read(UInt64(list), Int(size)) else { return nil }
        var i = 0
        while dir.le32(i) == 0x0201_4B50, let kind = dir.le16(i + 10), let packed = dir.le32(i + 20), let whole = dir.le32(i + 24),
              let n = dir.le16(i + 28), let extra = dir.le16(i + 30), let note = dir.le16(i + 32), let at = dir.le32(i + 42) {
            if dir.slice(i + 46, Int(n)) == Data(name.utf8) {
                guard packed <= 64 << 20, whole <= 64 << 20, let local = f.read(UInt64(at), 30), let a = local.le16(26), let b = local.le16(28),
                      let d = f.read(UInt64(at) + 30 + UInt64(a) + UInt64(b), Int(packed)) else { return nil }
                if kind == 0 { return d }
                guard kind == 8, whole > 0 else { return nil }
                var out = Data(count: Int(whole))
                let got = out.withUnsafeMutableBytes { o in d.withUnsafeBytes { s in
                    compression_decode_buffer(o.bindMemory(to: UInt8.self).baseAddress!, Int(whole), s.bindMemory(to: UInt8.self).baseAddress!, d.count, nil, COMPRESSION_ZLIB)
                } }
                return got == Int(whole) ? out : nil
            }
            i += 46 + Int(n) + Int(extra) + Int(note)
        }
        return nil
    }

    // MARK: the rest

    @Sendable private static func misnamed(_ f: Reader, _ large: Bool) -> CGImage? {
        guard f.size <= 200 << 20, let d = f.read(0, Int(f.size)), let src = CGImageSourceCreateWithData(d as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(src, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: large ? 4096 : 512,
        ] as CFDictionary)
    }

    /// The first small picture of an XMP description: a JPEG written as text, its line ends written out.
    private static func described(_ d: Data) -> CGImage? {
        let ends: [(String, String)] = [("<xmpGImg:image>", "<"), ("<xapGImg:image>", "<"), ("xmpGImg:image=\"", "\""), ("xapGImg:image=\"", "\"")]
        for (open, close) in ends {
            guard let a = d.range(of: Data(open.utf8)), let b = d.range(of: Data(close.utf8), in: a.upperBound..<d.endIndex) else { continue }
            let text = String(decoding: d[a.upperBound..<b.lowerBound], as: UTF8.self).replacingOccurrences(of: "&#xA;", with: "").replacingOccurrences(of: "&#xD;", with: "")
            if let jpeg = Data(base64Encoded: text, options: .ignoreUnknownCharacters), let cg = decode(jpeg) { return cg }
        }
        return nil
    }

    private static func decode(_ d: Data) -> CGImage? {
        CGImageSourceCreateWithData(d as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) }
    }

    /// Reads parts of a file.
    final class Reader {
        private let handle: FileHandle
        let size: UInt64
        /// Asked between the pieces of a long read: false gives it up.
        let wanted: @Sendable () -> Bool

        init?(_ url: URL, wanted: @escaping @Sendable () -> Bool = { true }) {
            self.wanted = wanted
            guard let h = try? FileHandle(forReadingFrom: url), let n = try? h.seekToEnd() else { return nil }
            (handle, size) = (h, n)
        }

        /// Up to `count` bytes from `at`; nil past the end.
        func read(_ at: UInt64, _ count: Int) -> Data? {
            guard at < size, count > 0 else { return nil }
            // (each piece let go when the next one is read, not all of them at the end)
            return autoreleasepool {
                guard (try? handle.seek(toOffset: at)) != nil, let d = try? handle.read(upToCount: count), !d.isEmpty else { return nil }
                return d
            }
        }
    }
}

/// Numbers at a place counted from the data's start; nil past its end.
private extension Data {
    func slice(_ at: Int, _ n: Int) -> Data? { at >= 0 && n >= 0 && at + n <= count ? Data(self[(startIndex + at)..<(startIndex + at + n)]) : nil }
    func at(_ i: Int) -> UInt8? { i >= 0 && i < count ? self[startIndex + i] : nil }
    private func number(_ at: Int, _ n: Int, little: Bool) -> UInt64? {
        guard at >= 0, at + n <= count else { return nil }
        return (0..<n).reduce(0) { $0 << 8 | UInt64(self[startIndex + at + (little ? n - 1 - $1 : $1)]) }
    }
    func le16(_ at: Int) -> UInt16? { number(at, 2, little: true).map { UInt16($0) } }
    func le32(_ at: Int) -> UInt32? { number(at, 4, little: true).map { UInt32($0) } }
    func le64(_ at: Int) -> UInt64? { number(at, 8, little: true) }
    func be16(_ at: Int) -> UInt16? { number(at, 2, little: false).map { UInt16($0) } }
    func be32(_ at: Int) -> UInt32? { number(at, 4, little: false).map { UInt32($0) } }
    func be64(_ at: Int) -> UInt64? { number(at, 8, little: false) }
}
