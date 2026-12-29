import Foundation

extension Bundle {
    // Xcode copies resources to the main bundle. The Day host links this
    // same source as a Swift package with its own resource bundle.
    static var oathResources: Bundle {
#if SHIYIN_DAY
        .module
#else
        .main
#endif
    }
}

/// The device can check an attached header without a network connection.
/// Only fresh network results determine the mainnet status.
struct LetterHeader: Codable, Sendable, Equatable {
    let height: Int
    let hash: String
    let header: String
    var successors: [String]?
    var hasSix:Bool {successors?.count==Bitcoin.Confirmations.required-1}
    var date:Date? { (try? validatedRows())?.first?.date }
    init(_ block: Bitcoin.Block) {
        height=block.height
        hash=block.hash
        header=block.header.hex
        successors=block.successors
    }
    func matches(_ b:Bitcoin.Block)->Bool {
        height==b.height && hash==b.hash && header==b.header.hex
    }
    // Verify a mainnet header's stated proof of work with a 256-bit
    // big-endian comparison. This does not establish best-chain membership.
    static func headerID(_ raw:Data)throws->String {
        guard raw.count==80 else {throw VowError.mismatch}
        let bytes=Array(raw),degree=Int(bytes[75])
        let mantissa=Int(bytes[72]) | (Int(bytes[73])<<8) | (Int(bytes[74])<<16)
        guard (3...29).contains(degree), (0x8000..<0x800000).contains(mantissa),
              degree<29 || mantissa<=0xffff else {throw VowError.mismatch}
        var target=[UInt8](repeating:0,count:32)
        for i in 0..<3 {target[32-degree+i]=bytes[74-i]}
        let digest=Data(raw.sha256.sha256.reversed())
        guard !target.lexicographicallyPrecedes(digest) else {throw VowError.mismatch}
        return digest.hex
    }
    func validatedRows() throws -> [Bitcoin.Confirmations.Detail] {
        guard (1...10_000_000).contains(height),successors==nil || hasSix else {throw VowError.mismatch}
        var rows=[Bitcoin.Confirmations.Detail]()
        for (offset,encoded) in ([header]+(successors ?? [])).enumerated(){
            guard encoded.utf8.count==160,encoded==encoded.lowercased(),height+offset<=10_000_000 else {throw VowError.mismatch}
            let raw=try Data(hex:encoded)
            let id=try Self.headerID(raw)
            if let prior=rows.last {
                guard Data(raw.subdata(in:4..<36).reversed()).hex==prior.id,
                      (height+offset)%2016==0 || raw.subdata(in:72..<76)==prior.raw.subdata(in:72..<76) else {throw VowError.mismatch}
            } else if id != hash {throw VowError.mismatch}
            let stamp=try raw.integer(at:68,as:UInt32.self).byteSwapped
            rows.append(.init(id:id,date:Date(timeIntervalSince1970:Double(stamp)),raw:raw))
        }
        return rows
    }
    func validate(for vow:SignedVow, proof:String) throws {
        guard let path = try Bitcoin.Tree(Data(b64:proof),digest:vow.digest).proofs.first,
              path.height == height else { throw VowError.mismatch }
        _ = try Bitcoin.match(path,header:Data(hex:header),hash:hash,tip:height)
        _ = try validatedRows()
    }
}

/// Portable HTML envelope. All substitutions are made in the original template,
/// never in the user's text. Import reads bytes only. It cannot run scripts.
enum Letter {
    static let maxSize=1_800_000
    static let template: Data? = {
        guard let url=Bundle.oathResources.url(forResource:"LetterKit",withExtension:"html") else {return nil}
        return try? Data(contentsOf:url,options:.mappedIfSafe)
    }()
    static func date(_ iso:String) throws -> String {
        guard let d=ISO8601DateFormatter().date(from:iso) else { throw VowError.format }
        let f=DateFormatter()
        f.locale=Locale(identifier:"en_US_POSIX")
        f.timeZone=TimeZone(secondsFromGMT:28800)
        f.dateFormat="yyyy.MM.dd HH:mm:ss"
        return f.string(from:d)
    }
    static func escape(_ s:String)->String {
        s.replacingOccurrences(of:"&",with:"&amp;").replacingOccurrences(of:"<",with:"&lt;")
          .replacingOccurrences(of:">",with:"&gt;").replacingOccurrences(of:"\"",with:"&quot;")
          .replacingOccurrences(of:"'",with:"&#39;")
    }
    // Stable across devices. Keep the public name, never the vow text or a path.
    static func fileBase(_ r:Record)->String {
        let day=String(((try? date(r.vow.created)) ?? r.vow.created).prefix(10))
            .replacingOccurrences(of:".",with:"-")
        var name=""
        for u in r.vow.by.precomposedStringWithCanonicalMapping.unicodeScalars {
            switch u.properties.generalCategory {
            case .uppercaseLetter,.lowercaseLetter,.titlecaseLetter,.modifierLetter,.otherLetter,
                 .decimalNumber,.letterNumber,.otherNumber,.otherSymbol:
                name.unicodeScalars.append(u)
            case .nonspacingMark,.spacingMark,.enclosingMark:
                if !name.isEmpty {name.unicodeScalars.append(u)}
            default:
                if u.value==0x00B7 {
                    if !name.isEmpty {name.unicodeScalars.append(u)}
                } else if !name.isEmpty && !name.hasSuffix("_") {name.append("_")}
            }
        }
        name=name.trimmingCharacters(in:CharacterSet(charactersIn:"_·"))
        if name.isEmpty {name=r.vow.by.isEmpty ? "匿名":"已署名"}
        return "誓言印章-"+day+"-"+name+"-"+r.id.prefix(12).uppercased()
    }
    static func filename(_ r:Record)->String {fileBase(r)+".html"}
    private static func fields(_ r:Record) throws -> [(String,String,String)] {
        [("TITLE","vow-title",escape(r.vow.title ?? "")),("TEXT","oath",escape(r.vow.text)),("BY","signer",escape(r.vow.displayBy)),
         ("DATE","created",try date(r.vow.created)),("SERIAL","serial",String(r.id.prefix(12)).uppercased())]
    }
    static func make(_ r:Record,block:Bitcoin.Block?=nil,kit:Data?=template) throws -> Data {
        guard let kit,kit.count<=maxSize else {throw VowError.invalid("未找到 HTML 模板。")}
        var record=r
        if let block {
            guard r.backup.proof==block.proof.b64 else {throw VowError.mismatch}
            var snapshot=LetterHeader(block)
            if let included=r.backup.bitcoinHeader {
                guard included.matches(block) else {throw VowError.mismatch}
                if snapshot.successors==nil && block.confirmations>=6 {snapshot.successors=included.successors}
            }
            try snapshot.validate(for:r.vow,proof:r.backup.proof)
            record.backup.bitcoinHeader=snapshot
        }
        let encoder=JSONEncoder()
        encoder.outputFormatting=[.sortedKeys,.withoutEscapingSlashes]
        let pack=try encoder.encode(record.backup).b64
        var inserts=try fields(record).map{($0.0,$0.2)}
        let hint:String
        if let h=record.backup.bitcoinHeader,h.hasSix,let time=h.date {
            let stamp=try date(ISO8601DateFormatter().string(from:time))
            hint="文件附有区块 #\(h.height) 至 #\(h.height+5) 的区块头。首个区块时间约为 \(stamp)（北京时间）。"
        } else {
            hint = !record.backup.proof.isEmpty ? "文件附有时间证明。" :
                !record.backup.stamps.isEmpty ? "文件附有回执，可查询进度。" : "文件只含签名原件。"
        }
        inserts.append(("HINT",hint))
        inserts.append(("PACK",pack))
        var patches:[(Range<Int>,Data)]=[]
        for (key,value) in inserts {
            let marker="%%SY_\(key)%%".data
            guard let range=kit.range(of:marker) else {throw VowError.format}
            patches.append((range,value.data))
        }
        var output=Data()
        output.reserveCapacity(kit.count+pack.utf8.count)
        var offset=0
        for (range,value) in patches.sorted(by:{$0.0.lowerBound<$1.0.lowerBound}) {
            output.append(kit[offset..<range.lowerBound])
            output.append(value)
            offset=range.upperBound
        }
        output.append(kit[offset...])
        guard output.count<=maxSize else {throw VowError.format}
        return output
    }
    static func ready(_ r:Record,block:Bitcoin.Block?)->Bool {
        guard let b=block,b.complete,b.proof.b64==r.backup.proof,
              let h=r.backup.bitcoinHeader,h.matches(b),h.hasSix,
              h.successors==b.successors else {return false}
        do {try h.validate(for:r.vow,proof:r.backup.proof);return true} catch {return false}
    }
    static func read(_ raw:Data) throws -> Record {
        guard raw.count<=maxSize else {throw VowError.format}
        let key="<meta name=\"shiyin-proof\" content=\"".data
        guard let start=raw.range(of:key),
              raw.range(of:key,options:.backwards)==start,
              let stop=raw.range(of:"\">".data,in:start.upperBound..<raw.endIndex),
              stop.lowerBound-start.upperBound<=114_667,
              let token=String(data:raw[start.upperBound..<stop.lowerBound],encoding:.ascii)
        else {throw VowError.invalid("请选择由誓言印章生成的 HTML 凭证。")}
        let r=try Record(json:Data(b64:token,max:86000))
        for (_,id,value) in try fields(r) {
            let prefix=" id=\"\(id)\">".data
            // Pre-title HTML has no heading, which is valid only for a v1 original.
            if id=="vow-title",r.vow.title==nil,raw.range(of:prefix)==nil {continue}
            let check=(value+"</").data
            guard let found=raw.range(of:prefix),
                  raw.range(of:prefix,options:.backwards)==found,
                  raw[found.upperBound...].starts(with:check)
            else {throw VowError.invalid("页面显示与签名原件不一致，请索取原始文件。")}
        }
        return r
    }
}
