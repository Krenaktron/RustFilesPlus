import AppKit
import Compression
import ImageIO

/// Krenaktron fork (owner's report, 2026-12-26): files macOS makes no picture of, though the program that wrote them left one inside: EPS,
/// InDesign, Photoshop's large documents (PSB) and CorelDRAW. Only that part of the file is read, never written, so a document of
/// gigabytes on a share costs little. Asked for once Quick Look has said no.
enum EmbeddedPictures {
    static func may(_ name: String) -> Bool { makers[(name as NSString).pathExtension.lowercased()] != nil }

    /// The picture inside the file; nil when there is none. `large`: the best there is, for the preview pane; else the quickest.
    static func picture(_ file: URL, large: Bool) -> CGImage? {
        guard let make = makers[file.pathExtension.lowercased()], let f = Reader(file) else { return nil }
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

    /// The whole picture as last saved, handed to macOS as the plain Photoshop document it would read: the same without layers. The two
    /// differ in how the length of a packed line is written.
    private static func flattened(_ f: Reader, _ head: Data, colours: Data?, layers: UInt64) -> CGImage? {
        guard let colours, let channels = head.be16(12).map(Int.init), let high = head.be32(14).map(Int.init), let wide = head.be32(18).map(Int.init),
              let depth = head.be16(22).map(Int.init), high > 0, wide > 0, high <= 30000, wide <= 30000, channels > 0, channels <= 56,
              let skip = f.read(layers, 8)?.be64(0) else { return nil }
        let at = layers + 8 + skip
        guard let packing = f.read(at, 2)?.be16(0), packing <= 1 else { return nil }
        var out = Data(head.prefix(26))
        out[5] = 1
        out += colours
        out += Data(count: 8) // no resources, no layers
        out += [0, UInt8(packing)]
        if packing == 0 {
            let size = channels * high * ((wide * depth + 7) / 8)
            guard size <= 1 << 30, let raw = f.read(at + 2, size), raw.count == size else { return nil }
            out += raw
        } else {
            let lines = channels * high
            guard let table = f.read(at + 2, lines * 4), table.count == lines * 4 else { return nil }
            var total = 0
            var short = Data(capacity: lines * 2)
            for l in 0..<lines {
                guard let n = table.be32(l * 4), n <= 0xFFFF else { return nil }
                total += Int(n)
                short += [UInt8(n >> 8), UInt8(n & 0xFF)]
            }
            guard total <= 1 << 30, let raw = f.read(at + 2 + UInt64(lines * 4), total), raw.count == total else { return nil }
            out += short
            out += raw
        }
        return decode(out)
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

        init?(_ url: URL) {
            guard let h = try? FileHandle(forReadingFrom: url), let n = try? h.seekToEnd() else { return nil }
            (handle, size) = (h, n)
        }

        /// Up to `count` bytes from `at`; nil past the end.
        func read(_ at: UInt64, _ count: Int) -> Data? {
            guard at < size, count > 0, (try? handle.seek(toOffset: at)) != nil, let d = try? handle.read(upToCount: count), !d.isEmpty else { return nil }
            return d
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
