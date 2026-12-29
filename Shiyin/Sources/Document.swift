import Foundation
import CryptoKit
import Security

enum VowError: LocalizedError, Equatable {
    case invalid(String)
    case mismatch
    case signature
    case missing
    case network
    case limit
    case noKey
    case storage
    case free
    case pending
    var errorDescription: String? {
        switch self {
        case let .invalid(reason): return reason
        case .mismatch: return "链上信息与凭证不一致"
        case .signature: return "签名不匹配，誓言或署名可能被改动。"
        case .missing: return "暂时没有查到这份记录，请稍后再试。"
        case .network: return "暂时无法核对，请联网后重试。"
        case .limit: return "服务繁忙，请稍后重试。"
        case .noKey: return "这份誓言需要签署时的密钥，请在原设备上打开。"
        case .storage: return "本机未能保存，请检查存储空间。"
        case .free: return "服务暂时不接受这次请求，请稍后再试。"
        case .pending: return "正在等待区块确认。"
        }
    }
    static let format = VowError.invalid("凭证格式无效，请确认文件完整。")
}

extension Data {
    var b64: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    init(b64 value: String, max: Int = 32_768) throws {
        guard !value.isEmpty, value.utf8.count <= (max * 4 + 2) / 3 else { throw VowError.format }
        let clean = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let pad = String(repeating: "=", count: (4 - clean.utf8.count % 4) % 4)
        guard let b = Data(base64Encoded: clean + pad), b.count <= max, b.b64 == value else { throw VowError.format }
        self = b
    }
    var sha256: Data { Data(SHA256.hash(data: self)) }
    var sha384: Data { Data(SHA384.hash(data: self)) }
    var hex: String { map { String(format: "%02x", $0) }.joined() }
    init(hex: String) throws {
        let chars = Array(hex.utf8)
        guard !chars.isEmpty, chars.count <= 65536, chars.count % 2 == 0 else { throw VowError.format }
        func digit(_ c: UInt8) throws -> UInt8 {
            switch c {
            case 48...57: return c-48
            case 97...102: return c-87
            default: throw VowError.format
            }
        }
        var b = Data()
        for i in stride(from: 0, to: chars.count, by: 2) {
            b.append(try digit(chars[i]) << 4 | digit(chars[i+1]))
        }
        self = b
    }
    static func randomBytes(_ count: Int) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        guard SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess else {
            throw VowError.invalid("无法生成随机数，请重试。")
        }
        return Data(bytes)
    }
    init<T: FixedWidthInteger>(big value: T) {
        var v = value.bigEndian
        self = Swift.withUnsafeBytes(of: &v) { Data($0) }
    }
    init<T: FixedWidthInteger>(little value: T) {
        var v = value.littleEndian
        self = Swift.withUnsafeBytes(of: &v) { Data($0) }
    }
    func integer<T: FixedWidthInteger>(at pos: Int, as type: T.Type) throws -> T {
        guard pos >= 0, count >= pos + MemoryLayout<T>.size else { throw VowError.format }
        return self.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: pos, as: T.self).bigEndian }
    }
}

extension String {
    var data: Data { Data(utf8) }
    var cleaned: String {
        replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    var abbreviated: String { String(prefix(8)) + "…" + String(suffix(8)) }
}

enum Visibility: String, Codable, Sendable {
    case link
    case everyone = "public"

}

struct SignedVow: Sendable {
    let raw: Data
    let created: String
    let visibility: Visibility
    let key: Data
    let nonce: Data
    let by: String
    // Legacy originals never signed a title. Never reconstruct one for them.
    let title: String?
    let text: String
    let signature: Data
    let digest: Data
    var id: String { digest.hex }
    var displayBy: String { by.isEmpty ? "匿名" : by }
    static let limit = 240
    static let byLimit = 20
    static let defaultTitle = "我的誓言"
    static let titleLimit = 32
    static func effectiveTitle(_ raw: String) -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn:"\u{200b}")))
        return value.isEmpty ? defaultTitle : value
    }
    static func validateTitle(_ value: String) throws {
        guard value.unicodeScalars.count <= titleLimit else {
            throw VowError.invalid("标题最多可写 \(titleLimit) 个字。")
        }
        guard effectiveTitle(value).data == value.data else {throw VowError.format}
        for c in value.unicodeScalars {
            switch c.value {
            case 0...31, 127...159, 0x2028...0x202e, 0x2066...0x2069, 0xfeff:
                throw VowError.invalid("标题请写在一行，去掉换行或不可见的控制符。")
            default: break
            }
        }
        guard value.unicodeScalars.contains(where:{ !$0.properties.isWhitespace && !$0.properties.isDefaultIgnorableCodePoint }) else {
            throw VowError.invalid("请填写可见的标题，或清空以恢复「我的誓言」。")
        }
    }
    static func validate(_ text: String, by: String) throws {
        guard !text.cleaned.isEmpty else { throw VowError.invalid("请先写下你的誓言。") }
        guard text.unicodeScalars.count <= limit else { throw VowError.invalid("誓言最多可写 240 个字。") }
        guard by.unicodeScalars.count <= byLimit, !by.contains("\n") else { throw VowError.invalid("署名请保持在一行，最多 20 个字。") }
        for c in (text+by).unicodeScalars {
            switch c.value {
            case 0...9, 11...31, 127...159, 0x2028...0x202e, 0x2066...0x2069, 0xfeff:
                throw VowError.invalid("请移除不可见的控制符后再试。")
            default: break
            }
        }
    }
    static func validateNew(_ text:String, by:String, title:String = defaultTitle) throws {
        try validateTitle(effectiveTitle(title))
        try validate(text,by:by)
        guard !by.cleaned.isEmpty else {throw VowError.invalid("请填写发誓人的名字或昵称。")}
    }
    static func sign(text: String, by: String, title: String = defaultTitle, visibility: Visibility, using secret: Curve25519.Signing.PrivateKey,
                     at date: Date = Date(), nonce: Data? = nil) throws -> SignedVow {
        let text = text.cleaned, by = by.cleaned, title = effectiveTitle(title)
        try validateTitle(title)
        try validate(text, by: by)
        let salt = try nonce ?? Data.randomBytes(16)
        let time = ISO8601DateFormatter().string(from: date)
        let body = ["SHIYIN/2", "Time: "+time, "Mode: "+visibility.rawValue, "Key: "+secret.publicKey.rawRepresentation.b64,
                    "Nonce: "+salt.b64, "By: "+by, "Title: "+title, "", text].joined(separator: "\n")
        let sig = try secret.signature(for: body.data)
        return try SignedVow(raw: (body + "\n\nSignature: " + sig.b64 + "\n").data)
    }
    init(raw: Data) throws {
        guard raw.count <= 1500, let s = String(data: raw, encoding: .utf8), s.data == raw, !s.contains("\r"),
              let boundary = s.range(of: "\n\nSignature: ", options: .backwards), s.hasSuffix("\n") else { throw VowError.format }
        let body = String(s[..<boundary.lowerBound])
        let parts = body.components(separatedBy: "\n")
        let hasTitle = parts.first == "SHIYIN/2"
        let separator = hasTitle ? 7 : 6
        guard hasTitle || parts.first == "SHIYIN/1", parts.count >= separator + 2,
              parts[separator].isEmpty else { throw VowError.format }
        func field(_ index: Int,_ name: String) throws -> String {
            let prefix = name + ": "
            guard parts[index].utf8.starts(with:prefix.utf8) else { throw VowError.format }
            return String(decoding:parts[index].utf8.dropFirst(prefix.utf8.count),as:UTF8.self)
        }
        created = try field(1,"Time")
        let iso = ISO8601DateFormatter()
        guard created.count == 20, let d = iso.date(from: created), iso.string(from: d) == created,
              let mode = try Visibility(rawValue: field(2,"Mode")) else { throw VowError.format }
        visibility = mode
        key = try Data(b64: field(3,"Key"), max: 32)
        nonce = try Data(b64: field(4,"Nonce"), max: 16)
        by = try field(5,"By")
        title = hasTitle ? try field(6,"Title") : nil
        if let title {try Self.validateTitle(title)}
        text = parts.dropFirst(separator+1).joined(separator:"\n")
        try Self.validate(text, by: by)
        signature = try Data(b64: String(s[boundary.upperBound...].dropLast()), max: 64)
        guard key.count == 32, nonce.count == 16, signature.count == 64,
              by.cleaned.data == by.data, text.cleaned.data == text.data else { throw VowError.format }
        let pub = try Curve25519.Signing.PublicKey(rawRepresentation: key)
        guard pub.isValidSignature(signature, for: body.data) else { throw VowError.signature }
        self.raw = raw
        digest = raw.sha256
    }
}

// Store only the exact signed bytes and portable receipts. Never trust a
// "verified", "owner" or timestamp flag supplied by a sender.
struct Backup: Codable, Sendable {
    var v: Int = 1
    var doc: String
    var tx: String = ""
    var ar: String = ""
    var stamps: [String] = []
    var proof: String = ""
    var bitcoinHeader: LetterHeader?
    var receiptNote:String?
}

struct Record: Identifiable, Sendable {
    static let website = "https://shiyin-vow.zzkws.chatgpt.site/"
    var id: String { vow.id }
    let vow: SignedVow
    var backup: Backup

    /// This supplementary signature records what the original device observed.
    /// No date in it is ever accepted as a service or Bitcoin timestamp.
    private static func noteMessage(_ id:String,_ seconds:String)->Data {
        "SHIYIN-RECEIPT/1\nDocument: \(id)\nReceived: \(seconds)\n".data
    }
    private static func readNote(_ b:Backup,_ vow:SignedVow)throws->Date? {
        guard let note=b.receiptNote else {return nil}
        let ascii=Array(note.utf8)
        guard !b.stamps.isEmpty || !b.proof.isEmpty,ascii.count==98,ascii[0]==116,ascii[11]==95,
              (49...57).contains(ascii[1]),ascii[1...10].allSatisfy({(48...57).contains($0)}),
              let sec=String(bytes:ascii[1...10],encoding:.ascii),let n=Int64(sec),
              let sig=String(bytes:ascii[12...],encoding:.ascii) else {throw VowError.format}
        let publicKey=try Curve25519.Signing.PublicKey(rawRepresentation:vow.key)
        guard publicKey.isValidSignature(try Data(b64:sig,max:64),for:noteMessage(vow.id,sec)) else {
            throw VowError.invalid("设备的回执时间签名不匹配。")
        }
        return Date(timeIntervalSince1970:TimeInterval(n))
    }
    var receiptDate:Date? {try? Self.readNote(backup,vow)}
    mutating func markReceived(_ date:Date,using key:Curve25519.Signing.PrivateKey)throws {
        guard key.publicKey.rawRepresentation==vow.key,backup.receiptNote==nil,!backup.stamps.isEmpty,
              (1_000_000_000..<10_000_000_000).contains(date.timeIntervalSince1970) else {throw VowError.format}
        let seconds=String(Int64(date.timeIntervalSince1970))
        let sig=try key.signature(for:Self.noteMessage(id,seconds))
        var proposed=backup
        proposed.receiptNote="t"+seconds+"_"+sig.b64
        _=try Self.readNote(proposed,vow)
        backup=proposed
    }
    init(new vow: SignedVow) {
        self.vow = vow
        backup = Backup(doc: vow.raw.b64)
    }
    init(backup b: Backup) throws {
        guard b.v == 1, b.stamps.count <= 4 else { throw VowError.format }
        let vow = try SignedVow(raw: Data(b64:b.doc,max:1500))
        if !b.tx.isEmpty { guard try Data(hex:b.tx).count == 32 else { throw VowError.format } }
        if !b.ar.isEmpty { guard vow.visibility == .everyone, try Data(b64:b.ar,max:32).count == 32 else { throw VowError.format } }
        for s in b.stamps { _ = try Data(b64:s,max:4096) }
        if !b.proof.isEmpty { _ = try Data(b64:b.proof) }
        _=try Self.readNote(b,vow)
        try b.bitcoinHeader?.validate(for:vow,proof:b.proof)
        self.vow = vow
        backup = b
    }
    init(json: Data) throws {
        guard json.count < 86000 else { throw VowError.format }
        do { try self.init(backup: JSONDecoder().decode(Backup.self, from:json)) }
        catch let e as VowError { throw e }
        catch { throw VowError.format }
    }
    var json: Data {
        get throws {
            let e = JSONEncoder()
            e.outputFormatting = [.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]
            return try e.encode(backup)
        }
    }
}

