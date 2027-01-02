import CommonCrypto
import CryptoKit
import Foundation

/// What the owner of a protected PDF allows. An unprotected file, or the owner password, allows everything.
public struct PDFPermissions: Equatable, Sendable {
    /// change page content (also flattening and redaction)
    public var modify = true
    /// add and change annotations
    public var annotate = true
    public var fillForms = true
    /// insert, turn, delete and move pages
    public var assemble = true
    /// copy text out of the document
    public var copy = true
}

/// The password protection of a PDF (standard security handler, revisions 2 to 6: RC4 and AES).
///
/// PDFKit opens these files but doesn't save them safely: it writes AES-256 files without any password, and restricted ones
/// with weaker encryption and no restrictions. So this keeps the file's own key and encryption dictionary, takes off
/// whatever PDFKit put on a saved copy, and protects it like the original.
struct PDFProtection {
    enum Method { case none, rc4, aes128, aes256 }

    let isOwner: Bool
    let permissions: PDFPermissions
    private let key: [UInt8]
    private let id: [UInt8]
    private let v: Int, r: Int, p: Int32, length: Int
    private let o: [UInt8], u: [UInt8], oe: [UInt8], ue: [UInt8], perms: [UInt8]
    private let strings: Method, streams: Method
    private let encryptMetadata: Bool

    // MARK: Reading

    /// The protection of `data`, unlocked with `password` (user or owner). Nil when it isn't encrypted, the encryption is
    /// of another kind, or the password is wrong.
    init?(data: Data, password: String) {
        let bytes = [UInt8](data)
        guard let (dict, idArray) = Self.encryption(in: bytes) else { return nil }
        guard dict["/Filter"]?.text == "/Standard", let v = dict["/V"]?.int, [1, 2, 4, 5].contains(v),
              let r = dict["/R"]?.int, (2...6).contains(r), let p = dict["/P"]?.int,
              let o = dict["/O"]?.bytes, let u = dict["/U"]?.bytes, o.count >= 32, u.count >= 32 else { return nil }
        self.v = v; self.r = r; self.o = o; self.u = u
        self.p = Int32(truncatingIfNeeded: p)
        oe = dict["/OE"]?.bytes ?? []; ue = dict["/UE"]?.bytes ?? []; perms = dict["/Perms"]?.bytes ?? []
        id = idArray
        length = v == 1 ? 5 : v == 4 ? 16 : v == 5 ? 32 : min(16, max(5, (dict["/Length"]?.int ?? 40) / 8))
        encryptMetadata = dict["/EncryptMetadata"]?.text != "false"
        func method(_ which: String) -> Method {
            if v < 4 { return .rc4 }
            guard let name = dict[which]?.text, name != "/Identity" else { return .none }
            switch dict["/CF"]?[name]?["/CFM"]?.text {
            case "/V2": return .rc4
            case "/AESV2": return .aes128
            case "/AESV3": return .aes256
            default: return .none
            }
        }
        strings = method("/StrF"); streams = method("/StmF")

        let found: (key: [UInt8], owner: Bool)?
        if v == 5 {
            found = Self.modernKey(password, r: r, o: o, u: u, oe: oe, ue: ue)
        } else {
            let make = { [id, length, encryptMetadata, p = self.p] (padded: [UInt8]) in
                Self.legacyKey(padded, r: r, o: o, p: p, id: id, length: length, encryptMetadata: encryptMetadata)
            }
            found = Self.legacyUnlock(password, r: r, o: o, u: u, id: id, length: length, key: make)
        }
        guard let found else { return nil }
        key = found.key; isOwner = found.owner
        let flags = self.p
        let bit = { (n: Int32) in found.owner || flags & (1 << (n - 1)) != 0 }
        permissions = PDFPermissions(modify: bit(4), annotate: bit(4) || bit(6), fillForms: bit(4) || bit(6) || (r >= 3 && bit(9)),
                                     assemble: bit(4) || (r >= 3 && bit(11)), copy: bit(5))
    }

    /// The encryption dictionary and the first part of the file ID, found without the cross-reference table: both are
    /// always stored in the clear, in the trailer or a cross-reference stream's dictionary.
    private static func encryption(in b: [UInt8]) -> (Node, [UInt8])? {
        let name = [UInt8]("/Encrypt".utf8)
        var at = b.count - name.count
        while let i = lastRange(of: name, in: b, before: at) {
            at = i - 1
            var parser = Parser(b, at: i + name.count)
            guard i + name.count < b.count, !Parser.isRegular(b[i + name.count]), let value = parser.node() else { continue }
            var dict = value
            if let ref = value.reference {
                guard let object = lastObject(ref, in: b) else { continue }
                dict = object
            }
            guard dict["/O"] != nil else { continue }
            return (dict, fileID(near: i, in: b))
        }
        return nil
    }

    private static func fileID(near i: Int, in b: [UInt8]) -> [UInt8] {
        let name = [UInt8]("/ID".utf8)
        var best: (distance: Int, id: [UInt8])?
        for start in max(0, i - 4000)..<min(b.count - 3, i + 4000) where b[start] == 0x2F && Array(b[start..<start + 3]) == name {
            var parser = Parser(b, at: start + 3)
            guard !Parser.isRegular(b[start + 3]), case .array(let parts)? = parser.node(), let id = parts.first?.bytes else { continue }
            if best == nil || abs(start - i) < best!.distance { best = (abs(start - i), id) }
        }
        return best?.id ?? []
    }

    private static func lastObject(_ number: Int, in b: [UInt8]) -> Node? {
        let head = [UInt8]("\(number) 0 obj".utf8)
        var at = b.count - head.count
        while let i = lastRange(of: head, in: b, before: at) {
            at = i - 1
            if i > 0, (0x30...0x39).contains(b[i - 1]) { continue }
            var parser = Parser(b, at: i + head.count)
            return parser.node()
        }
        return nil
    }

    private static func lastRange(of x: [UInt8], in b: [UInt8], before end: Int) -> Int? {
        var i = min(end, b.count - x.count)
        while i >= 0 {
            if b[i] == x[0], b[i..<i + x.count].elementsEqual(x) { return i }
            i -= 1
        }
        return nil
    }

    // MARK: Keys

    private static let pad: [UInt8] = [
        0x28, 0xBF, 0x4E, 0x5E, 0x4E, 0x75, 0x8A, 0x41, 0x64, 0x00, 0x4E, 0x56, 0xFF, 0xFA, 0x01, 0x08,
        0x2E, 0x2E, 0x00, 0xB6, 0xD0, 0x68, 0x3E, 0x80, 0x2F, 0x0C, 0xA9, 0xFE, 0x64, 0x53, 0x69, 0x7A]

    private static func padded(_ password: String) -> [UInt8] {
        let latin = password.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) }
        return Array((latin.prefix(32) + pad).prefix(32))
    }

    private static func legacyKey(_ user: [UInt8], r: Int, o: [UInt8], p: Int32, id: [UInt8], length: Int, encryptMetadata: Bool) -> [UInt8] {
        let flags = withUnsafeBytes(of: p.littleEndian) { Array($0) }
        var h = md5(user + o.prefix(32) + flags + id + (r >= 4 && !encryptMetadata ? [255, 255, 255, 255] : []))
        if r >= 3 { for _ in 0..<50 { h = md5(Array(h.prefix(length))) } }
        return Array(h.prefix(length))
    }

    private static func legacyUnlock(_ password: String, r: Int, o: [UInt8], u: [UInt8], id: [UInt8], length: Int,
                                     key: ([UInt8]) -> [UInt8]) -> ([UInt8], Bool)? {
        let xor = { (k: [UInt8], i: Int) in k.map { $0 ^ UInt8(i) } }
        let matches = { (k: [UInt8]) -> Bool in
            if r == 2 { return rc4(k, pad) == Array(u.prefix(32)) }
            var h = rc4(k, md5(pad + id))
            for i in 1..<20 { h = rc4(xor(k, i), h) }
            return h == Array(u.prefix(16))
        }
        // as the owner password: it unlocks the user password stored in /O
        var h = md5(padded(password))
        if r >= 3 { for _ in 0..<50 { h = md5(Array(h.prefix(length))) } }
        let ownerKey = Array(h.prefix(length))
        var user = Array(o.prefix(32))
        if r == 2 { user = rc4(ownerKey, user) } else { for i in stride(from: 19, through: 0, by: -1) { user = rc4(xor(ownerKey, i), user) } }
        let viaOwner = key(user)
        if matches(viaOwner) { return (viaOwner, true) }
        let direct = key(padded(password))
        return matches(direct) ? (direct, false) : nil
    }

    private static func modernKey(_ password: String, r: Int, o: [UInt8], u: [UInt8], oe: [UInt8], ue: [UInt8]) -> ([UInt8], Bool)? {
        guard o.count >= 48, u.count >= 48 else { return nil }
        let pw = Array(password.precomposedStringWithCompatibilityMapping.utf8.prefix(127))
        let zero = [UInt8](repeating: 0, count: 16)
        let user = Array(u.prefix(48))
        if oe.count >= 32, hash(pw, Array(o[32..<40]), user, r: r) == Array(o.prefix(32)) {
            return (aes(false, hash(pw, Array(o[40..<48]), user, r: r), zero, Array(oe.prefix(32)), padding: false), true)
        }
        if ue.count >= 32, hash(pw, Array(u[32..<40]), [], r: r) == Array(u.prefix(32)) {
            return (aes(false, hash(pw, Array(u[40..<48]), [], r: r), zero, Array(ue.prefix(32)), padding: false), false)
        }
        return nil
    }

    /// Algorithm 2.B (revision 6); revision 5 is a single SHA-256.
    private static func hash(_ password: [UInt8], _ salt: [UInt8], _ udata: [UInt8], r: Int) -> [UInt8] {
        var k = Array(SHA256.hash(data: password + salt + udata))
        if r < 6 { return k }
        var i = 0
        while true {
            let one = password + k + udata
            var k1: [UInt8] = []
            k1.reserveCapacity(one.count * 64)
            for _ in 0..<64 { k1 += one }
            let e = aes(true, Array(k[0..<16]), Array(k[16..<32]), k1, padding: false)
            switch e.prefix(16).reduce(0, { $0 + Int($1) }) % 3 {
            case 0: k = Array(SHA256.hash(data: e))
            case 1: k = Array(SHA384.hash(data: e))
            default: k = Array(SHA512.hash(data: e))
            }
            if i >= 63, Int(e[e.count - 1]) <= i - 31 { return Array(k.prefix(32)) }
            i += 1
        }
    }

    private static func md5(_ b: [UInt8]) -> [UInt8] { Array(Insecure.MD5.hash(data: b)) }

    private static func rc4(_ key: [UInt8], _ data: [UInt8]) -> [UInt8] {
        crypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmRC4), 0, key, nil, data)
    }

    private static func aes(_ encrypt: Bool, _ key: [UInt8], _ iv: [UInt8], _ data: [UInt8], padding: Bool) -> [UInt8] {
        crypt(CCOperation(encrypt ? kCCEncrypt : kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(padding ? kCCOptionPKCS7Padding : 0), key, iv, data)
    }

    private static func crypt(_ op: CCOperation, _ algorithm: CCAlgorithm, _ options: CCOptions, _ key: [UInt8], _ iv: [UInt8]?, _ data: [UInt8]) -> [UInt8] {
        if data.isEmpty && options == 0 { return [] }
        var out = [UInt8](repeating: 0, count: data.count + 16)
        var moved = 0
        let status = CCCrypt(op, algorithm, options, key, key.count, iv, data, data.count, &out, out.count, &moved)
        return status == kCCSuccess ? Array(out.prefix(moved)) : []
    }

    // MARK: One object's strings and stream

    private func run(_ encrypt: Bool, _ method: Method, _ number: Int, _ generation: Int, _ data: [UInt8]) -> [UInt8] {
        if method == .none { return data }
        var k = key
        if method != .aes256 {
            let salt = [UInt8(number & 255), UInt8(number >> 8 & 255), UInt8(number >> 16 & 255), UInt8(generation & 255), UInt8(generation >> 8 & 255)]
            k = Array(Self.md5(key + salt + (method == .aes128 ? [0x73, 0x41, 0x6C, 0x54] : [])).prefix(min(16, key.count + 5)))
        }
        if method == .rc4 { return Self.rc4(k, data) }
        if encrypt {
            let iv = (0..<16).map { _ in UInt8.random(in: 0...255) } // SystemRandomNumberGenerator: cryptographically secure
            return iv + Self.aes(true, k, iv, data, padding: true)
        }
        guard data.count >= 32 else { return [] }
        return Self.aes(false, k, Array(data[0..<16]), Array(data[16...]), padding: true)
    }

    private func change(_ encrypt: Bool, _ node: Node, _ n: Int, _ g: Int) -> Node {
        switch node {
        case .raw: return node
        case .string(let b): return .string(run(encrypt, strings, n, g, b))
        case .array(let items): return .array(items.map { change(encrypt, $0, n, g) })
        case .dict(let entries):
            let signature = entries.contains { $0.0 == "/ByteRange" } // its /Contents is never encrypted
            return .dict(entries.map { ($0.0, signature && $0.0 == "/Contents" ? $0.1 : change(encrypt, $0.1, n, g)) })
        }
    }

    /// An object of the protected file, readable.
    func open(_ node: PDFNode, _ stream: [UInt8]?, _ n: Int, _ g: Int) -> (node: PDFNode, stream: [UInt8]?) {
        // the tables of contents are never encrypted
        if node["/Type"]?.text == "/XRef" { return (node, stream) }
        return (change(false, node, n, g), stream.map { change(false, stream: $0, of: node, n, g) })
    }

    private func change(_ encrypt: Bool, stream: [UInt8], of dict: Node, _ n: Int, _ g: Int) -> [UInt8] {
        if !encryptMetadata, dict["/Type"]?.text == "/Metadata" { return stream }
        return run(encrypt, streams, n, g, stream)
    }

    private var dictionary: Node {
        var d: [(String, Node)] = [("/Filter", .raw("/Standard")), ("/V", .raw("\(v)")), ("/R", .raw("\(r)")), ("/P", .raw("\(p)")),
                                   ("/Length", .raw("\(length * 8)")), ("/O", .string(o)), ("/U", .string(u))]
        for (name, value) in [("/OE", oe), ("/UE", ue), ("/Perms", perms)] where !value.isEmpty { d.append((name, .string(value))) }
        if v >= 4 {
            var filters: [(String, Node)] = []
            func filter(_ m: Method, _ name: String) -> Node {
                guard m != .none else { return .raw("/Identity") }
                let cfm = m == .rc4 ? "/V2" : m == .aes128 ? "/AESV2" : "/AESV3"
                if !filters.contains(where: { $0.0 == name }) {
                    filters.append((name, .dict([("/Type", .raw("/CryptFilter")), ("/AuthEvent", .raw("/DocOpen")), ("/CFM", .raw(cfm)), ("/Length", .raw("\(length)"))])))
                }
                return .raw(name)
            }
            d.append(("/StmF", filter(streams, "/StdCF")))
            d.append(("/StrF", filter(strings, strings == streams ? "/StdCF" : "/StrCF")))
            d.append(("/CF", .dict(filters)))
            if !encryptMetadata { d.append(("/EncryptMetadata", .raw("false"))) }
        }
        return .dict(d)
    }

    // MARK: Rewriting a file PDFKit saved

    /// `data` without encryption. PDFKit picks its own when it saves a protected file, so that is read from the copy.
    /// Nil when it can't be taken off.
    static func open(_ data: Data, passwords: [String]) -> Data? {
        guard encryption(in: [UInt8](data)) != nil else { return data }
        for pw in passwords { if let p = PDFProtection(data: data, password: pw) { return rewrite(data, from: p, to: nil) } }
        return nil
    }

    /// `plain` with this protection: the same passwords and permissions as the file it was read from.
    func protect(_ plain: Data) -> Data? { Self.rewrite(plain, from: nil, to: self) }

    /// Copies every object of a file with a plain cross-reference table (what PDFKit and Core Graphics write).
    private static func rewrite(_ data: Data, from: PDFProtection?, to: PDFProtection?) -> Data? {
        let b = [UInt8](data)
        guard let s = lastRange(of: [UInt8]("startxref".utf8), in: b, before: b.count) else { return nil }
        var parser = Parser(b, at: s + 9)
        guard let start = parser.node()?.int, start < b.count else { return nil }
        parser = Parser(b, at: start)
        guard parser.node()?.text == "xref" else { return nil }
        var offsets: [(n: Int, g: Int, at: Int)] = []
        var trailer: Node?
        while let head = parser.node() {
            if head.text == "trailer" { trailer = parser.node(); break }
            guard let first = head.int, let count = parser.node()?.int else { return nil }
            for i in 0..<count {
                guard let at = parser.node()?.int, let g = parser.node()?.int, let kind = parser.node()?.text else { return nil }
                if kind == "n" { offsets.append((first + i, g, at)) }
            }
        }
        guard let trailer, trailer["/Prev"] == nil, let root = trailer["/Root"] else { return nil }
        let positions = Dictionary(offsets.map { ($0.n, $0.at) }, uniquingKeysWith: { a, _ in a })
        let oldEncrypt = trailer["/Encrypt"]?.reference

        var out = Data(b.prefix(while: { $0 != 0x0A && $0 != 0x0D }))
        out.append(contentsOf: [0x0A, 0x25, 0xE2, 0xE3, 0xCF, 0xD3, 0x0A])
        var written: [Int: (at: Int, g: Int)] = [:]
        func object(_ at: Int) -> (Node, Parser)? {
            guard at < b.count else { return nil }
            var p = Parser(b, at: at)
            guard p.node()?.int != nil, p.node()?.int != nil, p.node()?.text == "obj", let node = p.node() else { return nil }
            return (node, p)
        }
        for (n, g, at) in offsets where n != oldEncrypt {
            guard var (node, p) = object(at) else { return nil }
            var stream: [UInt8]?
            if case .dict = node, p.stream() {
                var length = node["/Length"]?.int
                if let ref = node["/Length"]?.reference { length = positions[ref].flatMap { object($0)?.0.int } }
                guard let length, length >= 0, p.at + length <= b.count else { return nil }
                stream = Array(b[p.at..<p.at + length])
            }
            if let from {
                stream = stream.map { from.change(false, stream: $0, of: node, n, g) }
                node = from.change(false, node, n, g)
            }
            if let to {
                stream = stream.map { to.change(true, stream: $0, of: node, n, g) }
                node = to.change(true, node, n, g)
            }
            written[n] = (out.count, g)
            out.append(contentsOf: "\(n) \(g) obj\n".utf8)
            if let stream {
                node.set("/Length", .raw("\(stream.count)"))
                node.write(to: &out)
                out.append(contentsOf: "\nstream\n".utf8); out.append(contentsOf: stream); out.append(contentsOf: "\nendstream".utf8)
            } else {
                node.write(to: &out)
            }
            out.append(contentsOf: "\nendobj\n".utf8)
        }
        var size = (offsets.map(\.n).max() ?? 0) + 1
        var end: [(String, Node)] = [("/Root", root)]
        if let info = trailer["/Info"] { end.append(("/Info", info)) }
        if let to {
            written[size] = (out.count, 0)
            out.append(contentsOf: "\(size) 0 obj\n".utf8); to.dictionary.write(to: &out); out.append(contentsOf: "\nendobj\n".utf8)
            end.append(("/Encrypt", .raw("\(size) 0 R")))
            // the key was made from the first part of the ID, so it stays; the second names this version of the file
            end.append(("/ID", .array([.string(to.id), .string((0..<16).map { _ in UInt8.random(in: 0...255) })])))
            size += 1
        } else if let id = trailer["/ID"] { end.append(("/ID", id)) }
        end.append(("/Size", .raw("\(size)")))

        let table = out.count
        out.append(contentsOf: "xref\n0 \(size)\n0000000000 65535 f \n".utf8)
        for n in 1..<max(size, 1) {
            let line = written[n].map { String(format: "%010d %05d n \n", $0.at, $0.g) } ?? "0000000000 65535 f \n"
            out.append(contentsOf: line.utf8)
        }
        out.append(contentsOf: "trailer\n".utf8); Node.dict(end).write(to: &out)
        out.append(contentsOf: "\nstartxref\n\(table)\n%%EOF\n".utf8)
        return out
    }

    fileprivate typealias Node = PDFNode
    fileprivate typealias Parser = PDFParser
}
