import Foundation

/// A file Kiri shows in a read-only viewer instead of the editor: a
/// picture, a video (or a sound), a PDF, a document of Office or iWork, the
/// list of what an archive holds, the symbols of a program, a font or a
/// certificate.
///
/// Told from the file's first bytes (`headLength` of them), which say what
/// a file is whatever it is called; the name only decides for formats whose
/// first bytes say little (a `.bmp`, a `.tar.gz`, an old `.tar`), and tells
/// a document from the zip or OLE file that it is inside. A file
/// that is text is never media: SVG, which is text, opens in the editor
/// and has a preview of its own.
public enum MediaKind: Equatable, Hashable, Sendable {
    /// A picture ImageIO reads; the name is the format's, for the status
    /// bar ("PNG", "JPEG", "HEIC").
    case image(String)
    /// A movie or a sound, for AVFoundation; the name as for an image
    /// ("MPEG-4", "QuickTime", "MPEG").
    case video(String)
    case pdf
    case archive(ArchiveFormat)
    /// A Word, Excel, PowerPoint, Pages, Numbers or Keynote document.
    case document(DocumentFormat)
    /// Music as notes (`MIDIFile`), which the Mac's own instruments play.
    case midi
    /// A program or library, whose symbols the viewer lists.
    case program(ProgramFormat)
    /// A font ("TrueType", "OpenType", "WOFF2").
    case font(String)
    /// A certificate, or a provisioning profile, which has some in it.
    case certificate(CertificateFormat)

    public enum CertificateFormat: String, Hashable, Sendable {
        case certificate, profile

        public var name: String {
            switch self {
            case .certificate: "Certificate"
            case .profile: "Provisioning profile"
            }
        }
    }

    public enum ProgramFormat: String, Hashable, Sendable {
        case machO, elf, pe, coff, library

        /// "Mach-O", "ELF", "PE", "COFF", "Static library".
        public var name: String {
            switch self {
            case .machO: "Mach-O"
            case .elf: "ELF"
            case .pe: "PE"
            case .coff: "COFF"
            case .library: "Static library"
            }
        }
    }

    public enum ArchiveFormat: String, Hashable, Sendable {
        case zip, tar, tarGzip, sevenZip, package

        /// "ZIP", "TAR", "TAR.GZ", "7Z", "PKG".
        public var name: String {
            switch self {
            case .zip: "ZIP"
            case .tar: "TAR"
            case .tarGzip: "TAR.GZ"
            case .sevenZip: "7Z"
            case .package: "PKG"
            }
        }
    }

    /// How many bytes from the start of a file `detect` looks at.
    public static let headLength = 512

    /// The format's name, for the status bar.
    public var name: String {
        switch self {
        case .image(let name), .video(let name), .font(let name): name
        case .pdf: "PDF"
        case .archive(let format): format.name
        case .document(let format): format.name
        case .program(let format): format.name
        case .midi: "MIDI"
        case .certificate(let format): format.name
        }
    }

    /// "image", "video", "pdf", "archive", "document", "program", "midi", "font"
    /// or "certificate", for telemetry.
    public var family: String {
        switch self {
        case .image: "image"
        case .video: "video"
        case .pdf: "pdf"
        case .archive: "archive"
        case .document: "document"
        case .program: "program"
        case .midi: "midi"
        case .font: "font"
        case .certificate: "certificate"
        }
    }

    /// What a file named `fileName` that starts with `head` is, or nil
    /// for a file the editor opens (text, or a binary file Kiri has no
    /// viewer for).
    public static func detect(fileName: String, head: Data) -> MediaKind? {
        let bytes = [UInt8](head.prefix(headLength))
        let name = fileName.lowercased()
        let ext = (name as NSString).pathExtension
        if let kind = sniff(bytes, ext: ext, name: name) { return kind }
        // Nothing in the first bytes says what it is: the name decides,
        // for a file that isn't text.
        guard bytes.contains(0) else { return nil }
        if let image = imageExtensions[ext] { return .image(image) }
        if let video = videoExtensions[ext] { return .video(video) }
        // (Damaged, or with more before its header than `headLength`: the
        // viewer reads it, or says that it can't.)
        if ext == "pdf" { return .pdf }
        return nil
    }

    // MARK: First bytes

    private static func sniff(_ b: [UInt8], ext: String, name: String) -> MediaKind? {
        func starts(_ prefix: [UInt8], at offset: Int = 0) -> Bool {
            b.count >= offset + prefix.count && Array(b[offset..<offset + prefix.count]) == prefix
        }
        func ascii(_ s: String, at offset: Int = 0) -> Bool { starts(Array(s.utf8), at: offset) }

        if let program = programFormat(b) { return .program(program) }
        // (Only its processor starts an object file of Windows.)
        if ext == "obj", b.contains(0), isObjectFile(b) { return .program(.coff) }

        // Pictures.
        if starts([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return .image(isAnimatedPNG(b) ? "APNG" : "PNG") }
        if starts([0xFF, 0xD8, 0xFF]) { return .image("JPEG") }
        if ascii("GIF87a") || ascii("GIF89a") { return .image("GIF") }
        if ascii("RIFF"), ascii("WEBP", at: 8) { return .image("WebP") }
        if starts([0x49, 0x49, 0x2A, 0x00]) || starts([0x4D, 0x4D, 0x00, 0x2A]) {
            // Camera raw files are TIFF inside.
            return .image(rawExtensions.contains(ext) ? ext.uppercased() : "TIFF")
        }
        if ascii("icns") { return .image("ICNS") }
        if ascii("8BPS") { return .image("PSD") }
        if starts([0x00, 0x00, 0x00, 0x0C, 0x6A, 0x50, 0x20, 0x20]) { return .image("JPEG 2000") }
        if ascii("BM"), ext == "bmp" || ext == "dib" { return .image("BMP") }
        if starts([0x00, 0x00, 0x01, 0x00]), ext == "ico" { return .image("ICO") }
        if starts([0x00, 0x00, 0x02, 0x00]), ext == "cur" { return .image("CUR") }

        // ISO base media (MP4, QuickTime, HEIF): the brands in its `ftyp` box.
        if ascii("ftyp", at: 4) {
            let brands = isoBrands(b)
            if brands.contains(where: { avifBrands.contains($0) }) { return .image("AVIF") }
            if brands.contains(where: { heifBrands.contains($0) }) { return .image("HEIC") }
            if brands.first == "qt  " { return .video("QuickTime") }
            if brands.first.map({ $0.hasPrefix("3g") }) == true { return .video("3GPP") }
            if brands.first.map({ audioBrands.contains($0) }) == true { return .video("MPEG-4 Audio") }
            return .video("MPEG-4")
        }
        // An older QuickTime movie starts with another atom.
        if ["moov", "mdat", "wide", "pnot"].contains(where: { ascii($0, at: 4) }) { return .video("QuickTime") }
        // MPEG-1 and MPEG-2: a program stream, a video stream, a transport stream.
        if starts([0x00, 0x00, 0x01, 0xBA]) || starts([0x00, 0x00, 0x01, 0xB3]) { return .video("MPEG") }
        if b.count > 376, b[0] == 0x47, b[188] == 0x47, b[376] == 0x47 { return .video("MPEG-TS") }
        if starts([0x1A, 0x45, 0xDF, 0xA3]) { return .video(ext == "webm" ? "WebM" : "Matroska") }
        if ascii("RIFF"), ascii("AVI ", at: 8) { return .video("AVI") }
        if let sound = sound(b, ext: ext) { return sound }
        if let font = fontName(b, ext: ext) { return .font(font) }
        if let format = certificateFormat(b, ext: ext) { return .certificate(format) }

        // Archives, and the documents that are one inside.
        if starts([0x50, 0x4B, 0x03, 0x04]) || starts([0x50, 0x4B, 0x05, 0x06]) || starts([0x50, 0x4B, 0x07, 0x08]) {
            return DocumentFormat.of(ext: ext, container: .zip).map(MediaKind.document) ?? .archive(.zip)
        }
        if starts(DocumentFormat.oleMagic) { return DocumentFormat.of(ext: ext, container: .ole).map(MediaKind.document) }
        if starts(SevenZip.magic) { return .archive(.sevenZip) }
        if starts(InstallerPackage.magic) { return .archive(.package) }
        if starts([0x1F, 0x8B]), ext == "tgz" || name.hasSuffix(".tar.gz") { return .archive(.tarGzip) }
        if ascii("ustar", at: 257) { return .archive(.tar) }
        if ext == "tar", b.contains(0), TarHeader.checksumIsValid(b) { return .archive(.tar) }
        if isPDF(b, ext: ext) { return .pdf }
        return nil
    }

    /// A PDF starts with its header, "%PDF-1.7". Some have other bytes
    /// before it (blank lines, a mail or web server's headers, a MacBinary
    /// block), which every reader steps over.
    ///
    /// Text that only speaks of the header is not a PDF. So a header after
    /// something else counts only at the start of a line or after a byte
    /// that is no text, and only with something else to go by: the file's
    /// name, a NUL (no text has one), or the comment of four or more bytes
    /// above 127 that a PDF puts on the next line to say that it is binary.
    private static func isPDF(_ b: [UInt8], ext: String) -> Bool {
        let marker = Array("%PDF-".utf8)
        // Where a header is, and where it ends (after "1.7"), from `start`.
        func header(from start: Int) -> (start: Int, end: Int)? {
            var i = start
            while i + marker.count + 3 <= b.count {
                if b[i] == marker[0], Array(b[i..<i + marker.count]) == marker {
                    let version = b[(i + marker.count)..<(i + marker.count + 3)]
                    let digits: ClosedRange<UInt8> = 0x30...0x39
                    if digits.contains(version[version.startIndex]), version[version.startIndex + 1] == 0x2E,
                       digits.contains(version[version.startIndex + 2]) {
                        return (i, i + marker.count + 3)
                    }
                }
                i += 1
            }
            return nil
        }
        /// The next line is a comment of bytes that are no ASCII.
        func binaryComment(after end: Int) -> Bool {
            var i = end
            while i < b.count, b[i] != 0x0A, b[i] != 0x0D { i += 1 }
            while i < b.count, b[i] == 0x0A || b[i] == 0x0D { i += 1 }
            guard i < b.count, b[i] == 0x25 else { return false }
            return b[(i + 1)...].prefix(4).filter { $0 > 127 }.count == 4
        }
        let blank: Set<UInt8> = [0x09, 0x0A, 0x0D, 0x20]
        var from = 0
        while let found = header(from: from) {
            let before = b[..<found.start]
            // First in the file, but for blanks and a byte order mark.
            if (before.starts(with: [0xEF, 0xBB, 0xBF]) ? before.dropFirst(3) : before).allSatisfy(blank.contains) { return true }
            let last = b[found.start - 1]
            let startsLine = last == 0x0A || last == 0x0D || last < 0x09 || last > 127
            if startsLine, ext == "pdf" || b.contains(0) || binaryComment(after: found.end) { return true }
            from = found.end
        }
        return false
    }

    /// A sound, which plays in the video player, or MIDI.
    private static func sound(_ b: [UInt8], ext: String) -> MediaKind? {
        func starts(_ prefix: [UInt8], at offset: Int = 0) -> Bool {
            b.count >= offset + prefix.count && Array(b[offset..<offset + prefix.count]) == prefix
        }
        func ascii(_ s: String, at offset: Int = 0) -> Bool { starts(Array(s.utf8), at: offset) }
        if ascii("RIFF"), ascii("WAVE", at: 8) { return .video("WAVE") }
        if ascii("FORM"), ascii("AIFF", at: 8) || ascii("AIFC", at: 8) { return .video("AIFF") }
        if ascii("fLaC") { return .video("FLAC") }
        if ascii("OggS") { return .video(oggName(b)) }
        if ascii(".snd") { return .video("AU") }
        // (The long form of WAVE, whose name is lower case and a number.)
        if starts([0x72, 0x69, 0x66, 0x66, 0x2E, 0x91, 0xCF, 0x11]) { return .video("Wave64") }
        if ascii("RF64") || ascii("BW64"), ascii("WAVE", at: 8) { return .video("WAVE") }
        if ascii("MThd") { return .midi }
        // (Nothing but a few bits starts these, so the name has a say.)
        if starts([0x0B, 0x77]), let name = dolbyExtensions[ext] { return .video(name) }
        if b.count > 1, b[0] == 0xFF, b[1] & 0xF6 == 0xF0, ext == "aac" || ext == "adts" { return .video("AAC") }
        if ascii("ID3"), ext == "aac" { return .video("AAC") }
        if b.count > 1, b[0] == 0xFF, b[1] & 0xE6 == 0xE4, ext == "mp2" || ext == "mpa" { return .video("MP2") }
        if ascii("caff") { return .video("CAF") }
        if ascii("ID3") || (b.count > 1 && b[0] == 0xFF && b[1] & 0xE0 == 0xE0 && ext == "mp3") { return .video("MP3") }
        return nil
    }

    /// A font: by its first bytes, and for TrueType, which starts with
    /// next to nothing, by the names of its first tables.
    private static func fontName(_ b: [UInt8], ext: String) -> String? {
        guard b.count >= 32 else { return nil }
        switch Array(b[..<4]) {
        case Array("wOFF".utf8): return "WOFF"
        case Array("wOF2".utf8): return "WOFF2"
        case Array("OTTO".utf8): return "OpenType"
        case Array("ttcf".utf8): return "Font collection"
        case [0, 1, 0, 0], Array("true".utf8):
            let isTable = { (at: Int) in b[at..<at + 4].allSatisfy { (0x20...0x7E).contains($0) } }
            return b[4] == 0 && b[5] > 0 && isTable(12) && (b[5] == 1 || isTable(28)) ? "TrueType" : nil
        default: return nil
        }
    }

    /// A certificate as bytes (DER). One in letters (PEM) is text.
    private static func certificateFormat(_ b: [UInt8], ext: String) -> CertificateFormat? {
        guard b.count > 4, b[0] == 0x30, b[1] >= 0x80, b[1] <= 0x84 else { return nil }
        return ["cer": .certificate, "crt": .certificate, "der": .certificate, "provisionprofile": .profile, "mobileprovision": .profile][ext]
    }

    /// What an Ogg file has in it, from its first page.
    private static func oggName(_ b: [UInt8]) -> String {
        guard b.count > 27, b.count > 27 + Int(b[26]) else { return "Ogg" }
        let first = b[(27 + Int(b[26]))...]
        if first.starts(with: "OpusHead".utf8) { return "Opus" }
        if first.starts(with: [0x01] + Array("vorbis".utf8)) { return "Ogg Vorbis" }
        if first.starts(with: [0x7F] + Array("FLAC".utf8)) { return "Ogg FLAC" }
        return "Ogg"
    }

    private static let dolbyExtensions = ["ac3": "AC-3", "ec3": "E-AC-3", "eac3": "E-AC-3"]

    /// An object file for Windows: a processor, and a few sections.
    static func isObjectFile(_ b: [UInt8]) -> Bool {
        guard b.count >= 20 else { return false }
        return PE.architecture(Int(b[0]) | Int(b[1]) << 8) != nil && b[3] == 0 && b[16] == 0 && b[17] == 0
    }

    /// The kind of program or library that starts with `b`.
    static func programFormat(_ b: [UInt8]) -> ProgramFormat? {
        if ProgramHead.isMachO(b) { return .machO }
        if b.starts(with: [0x7F, 0x45, 0x4C, 0x46]) { return .elf }
        // (A package of Debian is the same kind of file, with an archive in it.)
        if b.starts(with: "!<arch>\n".utf8), !b.dropFirst(8).starts(with: "debian-binary".utf8) { return .library }
        if b.starts(with: "MZ".utf8), b.count >= 64 {
            let header = Int(b[60]) | Int(b[61]) << 8 | Int(b[62]) << 16 | Int(b[63]) << 24
            // (A header past the bytes that were read is taken at its word,
            // unless the rest is text.)
            if header + 4 <= b.count ? Array(b[header..<header + 4]) == [0x50, 0x45, 0, 0] : header < 1 << 20 && b.contains(0) { return .pe }
        }
        return nil
    }

    /// An animated PNG has an `acTL` chunk before its first `IDAT`.
    private static func isAnimatedPNG(_ b: [UInt8]) -> Bool {
        var i = 8
        while i + 8 <= b.count {
            let length = Int(b[i]) << 24 | Int(b[i + 1]) << 16 | Int(b[i + 2]) << 8 | Int(b[i + 3])
            let type = String(decoding: b[i + 4..<i + 8], as: UTF8.self)
            if type == "acTL" { return true }
            if type == "IDAT" { return false }
            i += 12 + length
        }
        return false
    }

    /// The major brand, then the compatible ones, of an `ftyp` box.
    private static func isoBrands(_ b: [UInt8]) -> [String] {
        guard b.count >= 12 else { return [] }
        let size = min(b.count, max(16, Int(b[0]) << 24 | Int(b[1]) << 16 | Int(b[2]) << 8 | Int(b[3])))
        var brands = [String(decoding: b[8..<12], as: UTF8.self)]
        var i = 16
        while i + 4 <= size {
            brands.append(String(decoding: b[i..<i + 4], as: UTF8.self))
            i += 4
        }
        return brands
    }

    private static let heifBrands: Set<String> = ["heic", "heix", "hevc", "hevx", "heim", "heis", "mif1", "msf1"]
    private static let avifBrands: Set<String> = ["avif", "avis"]
    private static let audioBrands: Set<String> = ["M4A ", "M4B ", "M4P ", "F4A "]
    private static let rawExtensions: Set<String> = ["dng", "nef", "cr2", "arw", "orf", "rw2", "pef", "srw", "raf"]

    // MARK: Names

    /// Formats told by their name when their first bytes say nothing.
    private static let imageExtensions: [String: String] = [
        "png": "PNG", "apng": "APNG", "jpg": "JPEG", "jpeg": "JPEG", "gif": "GIF", "webp": "WebP", "heic": "HEIC",
        "heif": "HEIC", "avif": "AVIF", "tif": "TIFF", "tiff": "TIFF", "bmp": "BMP", "ico": "ICO", "icns": "ICNS",
        "tga": "TGA", "exr": "OpenEXR", "jp2": "JPEG 2000",
    ]
    private static let videoExtensions: [String: String] = [
        "mov": "QuickTime", "qt": "QuickTime", "mp4": "MPEG-4", "m4v": "MPEG-4", "mpg": "MPEG", "mpeg": "MPEG",
        "mpe": "MPEG", "m1v": "MPEG", "m2v": "MPEG", "ts": "MPEG-TS", "mts": "MPEG-TS", "m2ts": "MPEG-TS",
        "3gp": "3GPP", "3g2": "3GPP", "m4a": "MPEG-4 Audio", "mp3": "MP3", "wav": "WAVE", "aif": "AIFF", "aiff": "AIFF",
        "flac": "FLAC", "ogg": "Ogg", "oga": "Ogg", "opus": "Opus", "aac": "AAC", "ac3": "AC-3", "ec3": "E-AC-3", "eac3": "E-AC-3", "mp2": "MP2",
        "au": "AU", "w64": "Wave64", "caf": "CAF",
    ]

    private static let programExtensions: [String: ProgramFormat] = [
        "dylib": .machO, "o": .machO, "so": .elf, "exe": .pe, "dll": .pe, "a": .library, "lib": .library, "rlib": .library,
    ]

    /// The file names the folder sidebar marks as pictures, videos, PDFs,
    /// documents and archives (`FileIcon`), from the name alone.
    public static func guess(fileName: String) -> MediaKind? {
        let name = fileName.lowercased()
        let ext = (name as NSString).pathExtension
        if let image = imageExtensions[ext] { return .image(image) }
        // (A `.ts` file is far more often TypeScript than a transport stream.)
        if let video = videoExtensions[ext], ext != "ts" { return .video(video) }
        if ext == "pdf" { return .pdf }
        if ext == "mid" || ext == "midi" { return .midi }
        if ["ttf", "otf", "ttc", "woff", "woff2"].contains(ext) { return .font(ext == "ttc" ? "Font collection" : ext == "ttf" ? "TrueType" : ext == "otf" ? "OpenType" : ext.uppercased()) }
        if ext == "7z" { return .archive(.sevenZip) }
        if ext == "pkg" { return .archive(.package) }
        if ext == "zip" || ext == "jar" || ext == "aar" || ext == "apk" || ext == "ipa" || ext == "war" { return .archive(.zip) }
        if ext == "tgz" || name.hasSuffix(".tar.gz") { return .archive(.tarGzip) }
        if ext == "tar" { return .archive(.tar) }
        if let program = programExtensions[ext] { return .program(program) }
        return DocumentFormat.guess(ext: ext).map(MediaKind.document)
    }
}

/// How the viewers' status bar puts sizes and lengths.
public enum MediaText {
    /// "1920 × 1080".
    public static func dimensions(_ width: Int, _ height: Int) -> String { "\(width) × \(height)" }

    /// "0:07", "2:31", "1:02:03": a length of time, as players show it.
    public static func duration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "" }
        let total = Int(seconds.rounded())
        let h = total / 3600, m = total / 60 % 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// "Page 3 of 12".
    public static func page(_ page: Int, of count: Int) -> String { "Page \(page) of \(count)" }

    /// "1 annotation", "14 annotations".
    public static func annotations(_ count: Int) -> String { count == 1 ? "1 annotation" : "\(count) annotations" }

    /// "1 file", "142 files".
    public static func files(_ count: Int) -> String { count == 1 ? "1 file" : "\(count) files" }
}

/// What the first bytes of a program say.
public enum ProgramHead {
    /// A Mach-O program or library, for one processor or for several.
    public static func isMachO(_ head: [UInt8]) -> Bool {
        guard head.count >= 8 else { return false }
        switch Array(head[..<4]) {
        case [0xCF, 0xFA, 0xED, 0xFE], [0xCE, 0xFA, 0xED, 0xFE], [0xFE, 0xED, 0xFA, 0xCF], [0xFE, 0xED, 0xFA, 0xCE]: return true
        default: return isUniversal(head)
        }
    }

    /// Several Mach-O programs in one file. (A Java class starts the same;
    /// its version, 45 and up, is where the number of processors is.)
    static func isUniversal(_ head: [UInt8]) -> Bool {
        guard head.count >= 8, Array(head[..<3]) == [0xCA, 0xFE, 0xBA], head[3] == 0xBE || head[3] == 0xBF else { return false }
        return head[4] == 0 && head[5] == 0 && head[6] == 0 && (1..<40).contains(head[7])
    }
}
