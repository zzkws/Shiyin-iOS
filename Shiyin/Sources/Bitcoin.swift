import Foundation
import CryptoKit

/// OpenTimestamps, detached SHA-256 Bitcoin subset. Bounds are applied before
/// evaluation. A URI in a receipt is never fetched unless it is a known calendar.
enum Bitcoin {
    static let calendars = [
        "https://alice.btc.calendar.opentimestamps.org",
        "https://bob.btc.calendar.opentimestamps.org",
        "https://finney.calendar.eternitywall.com"
    ]
    static let providers = ["https://mempool.space/api","https://blockstream.info/api"]
    static let mime = "application/vnd.opentimestamps.v1"
    static let magic = "004f70656e54696d657374616d7073000050726f6f6600bf89e2e884e892940108"
    static let invalid = VowError.invalid("时间证明格式无效。")
    static func name(_ server: String) -> String {
        guard let i = calendars.firstIndex(of:server) else { return "未识别的回执" }
        return ["Alice","Bob","Finney"][i]
    }
    struct Step: Sendable {
        let tag: UInt8
        let size: Int
        let hash: Data?
    }
    struct Route: Sendable {
        let steps: [Step]
        var hashCount: Int { steps.filter{$0.tag==8}.count }
        // Only a terminal series of standard Bitcoin branch operations is
        // eligible. Do not show a txid until checked with a block index.
        var candidate: (txid:String,levels:Int)? {
            var i = steps.count - 1, levels = 0
            while i >= 2,steps[i].tag==8,steps[i-1].tag==8,
                  [0xf0,0xf1].contains(steps[i-2].tag),steps[i-2].size==64 {
                levels += 1; i -= 3
            }
            guard i>=2,steps[i].tag==8,steps[i-1].tag==8,steps[i-2].size>=70,
                  let hash=steps[i].hash else { return nil }
            return (Data(hash.reversed()).hex,levels)
        }
    }
    enum Progress: Sendable {
        case calendar(String,String)
        case path(Proof)
        case batch(Batch)
        case review(MainnetReview.Report)
    }
    struct Pending: Sendable {
        let server: String; let message: Data; let path: Data; let data: Data; let route: Route
        // Only decode the public calendar's lookup index when the actual
        // operations match the 4 + 32 + 8 layout. It is not a block time.
        var calendarAt: Date? {
            let s=route.steps,n=s.count
            guard message.count==44,n>=3,s[n-3].tag==8,s[n-3].size==32,
                  s[n-3].hash==message.subdata(in:4..<36),
                  s[n-2].tag==0xf1,s[n-2].size==36,s[n-1].tag==0xf0,s[n-1].size==44 else {return nil}
            let seconds=message.prefix(4).reduce(UInt32(0)){($0 << 8) | UInt32($1)}
            return Date(timeIntervalSince1970:TimeInterval(seconds))
        }
    }
    struct Proof: Sendable {
        let height: Int; let root: Data; let data: Data; let route: Route
        var readableRoot: String { Data(root.reversed()).hex }
    }
    struct Block: Sendable {
        let height: Int
        let hash: String
        let time: Date
        var confirmations: Int
        var sources: Int
        let proof: Data
        let header: Data
        var sourceNames: [String] = []
        var txid: String?
        var levels: Int?
        var successors:[String]?
        var headerRoot: String { Data(header.subdata(in:36..<68).reversed()).hex }
    }
    struct Cursor {
        let raw: Data
        var i = 0
        init(_ data: Data) { raw = Data(data) }
        mutating func take(_ n: Int) throws -> Data {
            guard n >= 0, n <= raw.count - i else { throw invalid }
            defer { i += n }
            return raw.subdata(in:i..<i+n)
        }
        mutating func one() throws -> UInt8 {
            guard i < raw.count else { throw invalid }
            defer { i += 1 }
            return raw[i]
        }
        mutating func variable() throws -> Int {
            var n = 0
            for shift in 0..<5 {
                let value = try one()
                n |= Int(value & 0x7f) << (shift*7)
                if value < 128 {
                    guard shift == 0 || value > 0 else { throw invalid }
                    return n
                }
            }
            throw invalid
        }
        mutating func chunk(_ limit: Int) throws -> Data {
            let n = try variable()
            guard n <= limit else { throw invalid }
            return try take(n)
        }
        func finish() throws { guard i == raw.count else { throw invalid } }
    }
    struct Tree {
        var pending: [Pending] = []
        var proofs: [Proof] = []
        private var steps = 0
        init(_ raw: Data, digest: Data) throws {
            guard raw.count <= 32768, digest.count == 32 else { throw invalid }
            var cursor = Cursor(raw)
            try visit(&cursor,msg:digest,path:Data(),depth:0,trace:[])
            try cursor.finish()
            guard !pending.isEmpty || !proofs.isEmpty else { throw invalid }
        }
        private mutating func visit(_ c: inout Cursor, msg: Data, path: Data, depth: Int,trace:[Step]) throws {
            guard depth <= 160, msg.count <= 4096 else { throw invalid }
            var more: Bool
            repeat {
                steps += 1
                guard steps <= 320, pending.count + proofs.count < 16 else { throw invalid }
                var tag = try c.one()
                more = tag == 0xff
                if more { tag = try c.one() }
                let start = c.i - 1
                if tag == 0 {
                    let kind = try c.take(8).hex
                    var payload = Cursor(try c.chunk(1024))
                    let data = path + c.raw.subdata(in:start..<c.i)
                    switch kind {
                    case "0588960d73d71901":
                        let height = try payload.variable()
                        try payload.finish()
                        guard (1...10_000_000).contains(height), msg.count == 32 else { throw invalid }
                        proofs.append(Proof(height:height,root:msg,data:data,route:Route(steps:trace)))
                    case "83dfe30d2ef90c8e":
                        guard let server = String(data:try payload.chunk(200),encoding:.ascii),
                              calendars.contains(server), (1...128).contains(msg.count) else { throw invalid }
                        try payload.finish()
                        pending.append(Pending(server:server,message:msg,path:path,data:data,route:Route(steps:trace)))
                    default: break
                    }
                } else {
                    let next: Data
                    switch tag {
                    case 0x08: next = msg.sha256
                    case 0xf0,0xf1:
                        let bytes = try c.chunk(4096)
                        guard !bytes.isEmpty, bytes.count + msg.count <= 4096 else { throw invalid }
                        next = tag == 0xf0 ? msg + bytes : bytes + msg
                    case 0xf2: next = Data(msg.reversed())
                    case 0xf3: next = msg.hex.data
                    default: throw invalid
                    }
                    let newPath = path + c.raw.subdata(in:start..<c.i)
                    let step = Step(tag:tag,size:next.count,hash:tag==8 ? next:nil)
                    try visit(&c,msg:next,path:newPath,depth:depth+1,trace:trace + [step])
                }
            } while more
        }
    }
    static func detached(_ r: Record) throws -> Data {
        let s = r.backup.proof.isEmpty ? (r.backup.stamps.first ?? "") : r.backup.proof
        guard !s.isEmpty else { throw VowError.pending }
        let proof = try Data(b64:s)
        _ = try Tree(proof,digest:r.vow.digest)
        return try Data(hex:magic) + r.vow.digest + proof
    }
    /// Exactly one POST per explicit submission. Checking an existing receipt
    /// never goes through this entry point. A manual retry can use a different
    /// calendar if a service was unavailable. Prior multi-calendar files still read.
    static func submissionServer(attempt: Int) -> String {
        let order = [1, 0, 2]
        return calendars[order[max(attempt,0) % order.count]]
    }
    static func submitOnce(_ r:Record, attempt:Int=0) async throws -> String {
        if let value=r.backup.stamps.first {return value}
        guard r.backup.proof.isEmpty else {throw invalid}
        return try await stamp(r.vow,server:submissionServer(attempt:attempt))
    }
    private static func stamp(_ vow: SignedVow, server: String) async throws -> String {
        guard calendars.contains(server) else { throw invalid }
        let response = try await Transport.get(server+"/digest",body:vow.digest,mime:"application/octet-stream",accept:mime,max:4096)
        guard let p = try Tree(response,digest:vow.digest).pending.first(where:{$0.server==server}) else { throw invalid }
        return p.data.b64
    }
    /// A calendar's advisory only identifies a candidate batch. Indexes can
    /// confirm its network status, not the membership of the signed document.
    /// Never serialize it, use it for proof selection, or make a Block from it.
    struct Batch: Sendable {
        let name: String
        let txid: String
        let target: Int
        let confirmations: Int
        let height: Int?
        let hash: String?
        let sources: [String]
        var outstanding:Int? {
            guard height != nil, (1...144).contains(target),confirmations>=0 else {return nil}
            return max(0,target-confirmations)
        }
        var confirmedLabel:String {
            if let outstanding,outstanding>0 {return "已确认 \(confirmations) / \(target)"}
            return "\(confirmations) 次确认"
        }
        var shortProgress:String {
            guard height != nil else {return "等待比特币收录"}
            if let outstanding,outstanding>0 {return "比特币确认 \(confirmations)/\(target)"}
            return "等待完整证明"
        }
        var label: String {
            if height == nil {return "交易尚未入块，等待 \(target) 次确认"}
            if confirmations >= target {return "交易已有 \(confirmations) 次确认，等待服务返回证明"}
            return "交易已有 \(confirmations) 次确认，服务要求 \(target) 次"
        }
    }
    static func announced(_ bytes:Data) -> (txid:String,target:Int)? {
        guard bytes.count<=256,let text=String(data:bytes,encoding:.ascii)?.cleaned else {return nil}
        let parts=text.components(separatedBy:" ")
        guard parts.count==8,let target=Int(parts[6]),(1...144).contains(target) else {return nil}
        let id=String(parts[3].dropLast())
        guard id.utf8.count==64,id==id.lowercased(),(try? Data(hex:id).count)==32,
              text == "Timestamped by transaction \(id); waiting for \(target) confirmations" else {return nil}
        return (id,target)
    }
    static func lookupBatch(_ advisory:Data, name:String) async -> Batch? {
        guard let (id,target)=announced(advisory),!Task.isCancelled else {return nil}
        return await withTaskGroup(of:Batch?.self) { group in
            for provider in providers {
                group.addTask {
                    guard let status=try? await Transport.json(provider+"/tx/"+id+"/status",TxStatus.self,timeout:7,max:1200),
                          let source=URL(string:provider)?.host,!Task.isCancelled else {return nil}
                    guard status.confirmed else {
                        guard status.block_height==nil,status.block_hash==nil else {return nil}
                        return Batch(name:name,txid:id,target:target,confirmations:0,height:nil,hash:nil,sources:[source])
                    }
                    guard let h=status.block_height,(1...10000000).contains(h),let hash=status.block_hash,
                          (try? Data(hex:hash).count)==32,
                          let raw=try? await Transport.get(provider+"/blocks/tip/height",timeout:6,max:32),
                          let text=String(data:raw,encoding:.ascii),let tip=Int(text.cleaned),(h...10000000).contains(tip)
                    else {return nil}
                    return Batch(name:name,txid:id,target:target,confirmations:tip-h+1,height:h,hash:hash,sources:[source])
                }
            }
            var reports=[Batch]()
            for await result in group {if let result {reports.append(result)}}
            guard let first=reports.first, reports.allSatisfy({$0.height==first.height && $0.hash==first.hash}),
                  let lowest=reports.map(\.confirmations).min(),!Task.isCancelled else {return nil}
            return Batch(name:name,txid:id,target:target,confirmations:lowest,height:first.height,hash:first.hash,
                         sources:reports.flatMap(\.sources).sorted())
        }
    }
    static func upgrade(_ stamp: String, digest: Data,progress:@escaping @Sendable (Progress) async -> Void = {_ in}) async throws -> Proof {
        let initial = try Tree(Data(b64:stamp,max:4096),digest:digest)
        guard let p = initial.pending.first else { throw invalid }
        let rest = try await Transport.get(p.server+"/timestamp/"+p.message.hex,accept:mime,timeout:12,max:28500,onMissing:{ advisory in
            if let observed=await lookupBatch(advisory,name:name(p.server)) {await progress(.batch(observed))}
        })
        let final = try Tree(p.path + rest,digest:digest)
        guard let proof = final.proofs.first else { throw VowError.pending }
        return proof
    }
    static func match(_ proof: Proof, header: Data, hash: String, tip: Int) throws -> Block {
        guard tip >= proof.height, tip <= 10000000, header.count == 80,
              Data(header.sha256.sha256.reversed()).hex == hash, header.subdata(in:36..<68) == proof.root else { throw VowError.mismatch }
        let timestamp = try header.integer(at:68,as:UInt32.self).byteSwapped
        return Block(height:proof.height,hash:hash,time:Date(timeIntervalSince1970:TimeInterval(timestamp)),
                     confirmations:tip-proof.height+1,sources:1,proof:proof.data,header:header)
    }
    static func check(_ proof: Proof, provider: String) async throws -> Block {
        guard providers.contains(provider) else { throw invalid }
        async let tipRead = Transport.text(provider+"/blocks/tip/height",max:32)
        let id = try await Transport.text(provider+"/block-height/"+String(proof.height),max:128)
        guard (try? Data(hex:id).count) == 32 else { throw VowError.network }
        let raw = try await Transport.text(provider+"/block/"+id+"/header",max:256)
        guard let tip = try await Int(tipRead) else { throw VowError.network }
        var value=try match(proof,header:Data(hex:raw),hash:id,tip:tip)
        guard try LetterHeader.headerID(value.header)==value.hash else {throw VowError.mismatch}
        value.sourceNames=[URL(string:provider)?.host ?? provider]
        return value
    }
    private struct TxStatus: Decodable {
        let confirmed: Bool
        let block_height: Int?
        let block_hash: String?
    }
    private static func bind(_ id:String,to block:Block) async -> Bool {
        await withTaskGroup(of:Bool.self) { group in
            for provider in providers {
                group.addTask {
                    guard let status = try? await Transport.json(provider+"/tx/"+id+"/status",TxStatus.self,timeout:7,max:1200) else {return false}
                    return status.confirmed && status.block_height==block.height && status.block_hash==block.hash
                }
            }
            for await matched in group where matched { group.cancelAll();return true }
            return false
        }
    }
    static func pending(_ r: Record) -> [Pending] {
        r.backup.stamps.compactMap { s in
            guard let raw = try? Data(b64:s,max:4096),let tree=try? Tree(raw,digest:r.vow.digest) else {return nil}
            return tree.pending.first
        }
    }
    static func verify(_ r: Record, progress:@escaping @Sendable (Progress) async -> Void = {_ in}) async throws -> Block {
        let proof: Proof
        if !r.backup.proof.isEmpty {
            let tree = try Tree(Data(b64:r.backup.proof),digest:r.vow.digest)
            guard let first = tree.proofs.first else { throw invalid }
            proof = first
        } else {
            guard !r.backup.stamps.isEmpty else { throw VowError.missing }
            proof = try await withThrowingTaskGroup(of:Proof.self) { group in
                for stamp in r.backup.stamps {
                    group.addTask {
                        let tree = try Tree(Data(b64:stamp,max:4096),digest:r.vow.digest)
                        guard let source=tree.pending.first else {throw invalid}
                        let title=name(source.server)
                        do {
                            let result=try await upgrade(stamp,digest:r.vow.digest,progress:progress)
                            await progress(.calendar(title,"已返回证明"))
                            return result
                        } catch {
                            guard !Task.isCancelled else {throw CancellationError()}
                            let e=error as? VowError
                            let label = e == .missing || e == .pending ? "未返回证明" : (e == invalid ? "回执异常":"暂未查到")
                            await progress(.calendar(title,label));throw error
                        }
                    }
                }
                var waiting = false, malformed = false
                while let result = await group.nextResult() {
                    switch result {
                    case let .success(p): group.cancelAll();return p
                    case let .failure(e):
                        switch e as? VowError {
                        case .missing,.pending: waiting = true
                        case .invalid: malformed = true
                        default: break
                        }
                    }
                }
                if waiting { throw VowError.pending }
                if malformed { throw invalid }
                throw VowError.network
            }
        }
        await progress(.path(proof))
        if let h=r.backup.bitcoinHeader,h.hasSix {
            return try await MainnetReview.verify(r,proof:proof,header:h,progress:progress)
        }
        let b=try await verifyBlock(proof)
        if let local=r.backup.bitcoinHeader,!local.matches(b) {throw VowError.mismatch}
        return b
    }
    static func verifyBlock(_ proof: Proof) async throws -> Block {
        var block = try await withThrowingTaskGroup(of:Block.self) { group in
            for service in providers { group.addTask { try await check(proof,provider:service) } }
            var valid: [Block] = []
            while let result = await group.nextResult() {
                switch result {
                case let .success(b): valid.append(b)
                case let .failure(e): if (e as? VowError) == .mismatch { throw VowError.mismatch }
                }
            }
            guard var first = valid.first else { throw VowError.network }
            guard valid.allSatisfy({ $0.hash == first.hash }) else { throw VowError.mismatch }
            first.sources = valid.count
            first.sourceNames = valid.flatMap(\.sourceNames).sorted()
            first.confirmations = valid.map(\.confirmations).min() ?? 1
            return first
        }
        let confirmed=block
        async let rows=Confirmations.fetchSnapshot(confirmed)
        if let candidate=proof.route.candidate, await bind(candidate.txid,to:block) {
            block.txid=candidate.txid
            block.levels=candidate.levels
        }
        block.successors=await rows
        return block
    }
}

// The signed date is shown above three user-visible stages, each derived from evidence.
// A calendar's advisory never counts as proof of inclusion.
extension Bitcoin {
    struct Presentation {
        enum Phase: String {
            case send, absent, ask, pending, unclear, batch, verify, offline, local, confirming, ok, bad
        }
        enum Mark { case done, ongoing, waiting, later, failed }
        static let titles=["OpenTimestamps","比特币记录","离线凭证"]
        private var receivedAt: Date?
        private var calendarAt: Date?
        private var hasSlip=false
        struct Stage:Identifiable {
            let id:Int
            let title:String
            let mark:Mark
            let status:String
            let detail:String
        }
        // Every visible stage follows the same check as the final verdict.
        // A calendar message can only update the middle stage.
        var stages:[Stage] {
            let status:String, final:String, middle:String, end:String
            switch phase {
            case .send:
                status="提交中";middle="原件已保存，正在提交数字指纹。"
                final="待生成";end="收到回执即可分享进度链接。"
            case .absent:
                status="未提交成功";middle=note
                final="待生成";end=""
            case .ask:
                status="查询中";middle="已收到回执，无需再次提交。"
                final="待生成";end="完成六次确认并核对原件后，将生成 HTML。"
            case .pending,.unclear:
                status=phase == .unclear ? "待查询":"等待中";middle=phase == .unclear ? "暂时查不到最新进度，稍后会自动再查。":"还没收到交易进度，暂时无法显示确认次数。"
                final="待生成";end="完成六次确认并核对原件后，将生成 HTML。"
            case .batch:
                if batch?.outstanding==0 {
                    status="已确认";middle=""
                } else if let left=batch?.outstanding {
                    status="确认中";middle="交易已收录，还需 "+String(left)+" 个新区块。"
                } else {status="待收录";middle="合并交易已发出，等待区块收录。"}
                final="待生成";end=batch?.outstanding==0 ? "正在等待完整证明，收到后自动核对原文和署名。":"完成六次确认并核对原件后，将生成 HTML。"
            case .verify:
                status="已有证明";middle=""
                final="核验中";end="正在核对比特币主网记录。"
            case .offline:
                status="已有证明";middle=""
                final="待联网";end="联网后会自动核验，无需再次发誓。"
            case .local:
                status="已附区块";middle=""
                final="离线通过";end=note
            case .confirming:
                status=marks[1] == .done ? "已记录":"确认中";middle=""
                final="待复核";end=note
            case .ok:
                status="已记录";middle=""
                final=block?.successors?.count==5 ? "可导出":"准备中";end=block?.successors?.count==5 ? note:"主网核验通过，正在补齐离线所需的区块。"
            case .bad:
                status=marks[1] == .done ? "已有证明":"异常";middle=""
                final="未通过";end=note
            }
            let first:Stage
            let needsReceipt = phase == .send || phase == .absent
            if needsReceipt {
                first=Stage(id:0,title:Self.titles[0],mark:phase == .send ? .ongoing:.waiting,
                    status:phase == .send ? "提交中":"未收回执",detail:phase == .send ? "正在提交原件的数字指纹。":note)
            } else if phase == .bad {
                first=Stage(id:0,title:Self.titles[0],mark:.failed,status:"待核对",detail:"")
            } else {
                let arrival=receivedAt.map{"设备接收时间　"+Self.localTime($0)} ??
                    calendarAt.map{"回执时间索引　"+Self.localTime($0)} ?? "未附设备接收时间。"
                first=Stage(id:0,title:Self.titles[0],mark:.done,status:hasSlip ? "已收回执":"已有证明",detail:arrival)
            }
            return [first,Stage(id:1,title:Self.titles[1],mark:needsReceipt ? .later:marks[1],status:needsReceipt ? "待收录":status,detail:needsReceipt ? "":middle),
              Stage(id:2,title:Self.titles[2],mark:phase == .bad ? .failed : (phase == .ok && block?.successors?.count != 5 ? .ongoing : marks[2]),status:final,detail:end)]
        }
        private static func localTime(_ time:Date)->String {
            let f=DateFormatter()
            f.locale=Locale(identifier:"zh_CN")
            f.timeZone=TimeZone(secondsFromGMT:28800)
            f.dateFormat="yyyy.MM.dd HH:mm:ss"
            return f.string(from:time)
        }
        let phase:Phase
        let headline:String
        let note:String
        let marks:[Mark]
        var block:Block?
        var batch:Batch?
        var local:LetterHeader?
        init(hasReceipt:Bool,attached:Bool,sending:Bool,checking:Bool,canRetry:Bool,
             failed:Bool,unreachable:Bool,path:Proof?,block:Block?,batch:Batch?,local:LetterHeader?=nil,receivedAt:Date?=nil,calendarAt:Date?=nil) {
            self.receivedAt=receivedAt
            self.calendarAt=calendarAt
            self.hasSlip=hasReceipt || receivedAt != nil
            if failed {
                phase = .bad;headline="证明核验未通过"
                note="凭证与核验结果不符。请核对原始文件。"
                marks=path == nil ? [.done,.failed,.later]:[.done,.done,.failed];return
            }
            if let b=block {
                self.block=b
                if b.complete {
                    phase = .ok;headline="比特币主网核验通过"
                    note="这份誓言和署名在该区块形成前就已存在。"
                    marks=[.done,.done,.done]
                } else {
                    phase = .confirming;marks=b.confirmations<6 ? [.done,.waiting,.later]:[.done,.done,.waiting]
                    if b.sources<2 {
                        headline="等待第二个来源核对";note="一个来源已匹配，联网后将自动复核。"
                    } else {
                        headline="等待更多区块确认";note="已匹配区块，达到 6 次确认后再完成核验。"
                    }
                }
                return
            }
            if let local,attached,(try? local.validatedRows()) != nil {
                self.local=local;phase = .local;headline="离线核验通过"
                note="原文和署名与所附区块的证明一致。"+(checking ? "正在联网复核主网。":unreachable ? "联网复核暂不可用。":"尚未联网复核主网。")
                marks=[.done,.done,.done];return
            }
            if path != nil || attached {
                if checking {
                    phase = .verify;headline="正在核对比特币主网";note="已取得时间证明，正在核对区块记录。"
                    marks=[.done,.done,.ongoing]
                } else {
                    phase = .offline;headline="等待联网核验";note="文件附有时间证明，联网后将重新核对。"
                    marks=[.done,.done,.waiting]
                }
                return
            }
            if !hasReceipt {
                if sending {
                    phase = .send;headline="誓言已签署";note="正在提交数字指纹。"
                    marks=[.done,.ongoing,.later]
                } else {
                    phase = .absent;headline="只有签名，尚无回执"
                    note=canRetry ? "联网后点「重新提交」，无需重签。":"请向发誓人索取进度链接。"
                    marks=[.done,.waiting,.later]
                }
                return
            }
            if let q=batch {
                self.batch=q;phase = .batch;marks=[.done,.waiting,.later]
                if q.height != nil {
                    if q.outstanding==0 {
                        headline="等待完整证明";note="合并交易已达到确认要求。收到证明后会自动核对这份誓言。"
                    } else {
                        headline="合并交易已入块";note="这笔交易被收录算第 1 次，之后每接一个区块加 1 次。"
                    }
                } else {
                    headline="合并交易已发出";note="正在等比特币收录这笔交易，随后还要核对这份誓言。"
                }
            } else if checking {
                phase = .ask;headline="正在查询时间证明";note="已收到回执，无需再次提交。"
                marks=[.done,.ongoing,.later]
            } else if unreachable {
                phase = .unclear;headline="已收到回执";note="暂时查不到最新进度。稍后重新打开进度链接即可。"
                marks=[.done,.waiting,.later]
            } else {
                phase = .pending;headline="等待比特币证明";note="已收到回执，可以先离开。打开进度链接会自动查询。"
                marks=[.done,.waiting,.later]
            }
        }
    }

    // This feed carries public blocks only. A signal triggers an ordinary
    // verification. No feed content is ever used as evidence.
    struct Tip:Decodable,Sendable,Equatable {
        let height:Int
        let id:String
        let stale:Bool?
        var valid:Bool {stale != true && (1..<10_000_000).contains(height) && id.utf8.count==64 && (try? Data(hex:id).count)==32}
    }
    private struct Notice:Decodable { let blocks:[Tip]?;let block:Tip? }
    static func tip(_ bytes:Data)->Tip? {
        guard bytes.count<=262144,let note=try? JSONDecoder().decode(Notice.self,from:bytes) else {return nil}
        let tips=note.blocks ?? [note.block].compactMap{$0}
        guard tips.count<=32 else {return nil}
        return tips.filter(\.valid).max{$0.height<$1.height}
    }
    static func listen(onBlock:@escaping @Sendable () async -> Void) async {
        guard let url=URL(string:"wss://mempool.space/api/v1/ws") else {return}
        var previous:String?,lastSignal=Date.distantPast
        var backoff:UInt64=5
        while !Task.isCancelled {
            let socket=Transport.session.webSocketTask(with:url)
            socket.maximumMessageSize=262144
            await withTaskCancellationHandler(operation:{
                defer {socket.cancel(with:.goingAway,reason:nil)}
                if Task.isCancelled {return}
                socket.resume()
                do {
                    try await socket.send(.string(#"{"action":"want","data":["blocks"]}"#))
                    while !Task.isCancelled {
                        let raw:Data
                        switch try await socket.receive() {
                        case let .string(s): raw=s.data
                        case let .data(d): raw=d
                        @unknown default: continue
                        }
                        guard let next=tip(raw) else {continue}
                        backoff=5
                        let prior=previous;previous=next.id
                        guard let prior,prior != next.id,Date().timeIntervalSince(lastSignal)>10 else {continue}
                        lastSignal=Date()
                        try await Task.sleep(nanoseconds:1_500_000_000)
                        guard !Task.isCancelled else {return}
                        await onBlock()
                        try await Task.sleep(nanoseconds:15_500_000_000)
                        guard !Task.isCancelled else {return}
                        await onBlock()
                    }
                } catch {return}
            },onCancel:{socket.cancel(with:.goingAway,reason:nil)})
            if Task.isCancelled {return}
            do {try await Task.sleep(nanoseconds:backoff*1_000_000_000)} catch {return}
            backoff=min(120,backoff*2)
        }
    }
}
extension Bitcoin.Block {
    var complete: Bool { sources>=2 && confirmations>=Bitcoin.Confirmations.required }
}

// The six markers describe depth on the Bitcoin chain. They are never a
// substitute for the timestamp path or the independently checked block.
extension Bitcoin {
    struct Confirmations: Sendable,Equatable {
        static let required=6
        let height:Int?
        let hash:String?
        let count:Int?
        let serviceTarget:Int?
        let hasProof:Bool
        let offline:Bool
        let embedded:[Detail]?
        static func fetchSnapshot(_ b:Block)async->[String]? {
            guard b.complete else {return nil}
            let query=Confirmations(height:b.height,hash:b.hash,count:required)
            guard let details=await query.times(),details.count==required,details.first?.raw==b.header else {return nil}
            return details.dropFirst().map{$0.raw.hex}
        }
        private init(height:Int,hash:String,count:Int){
            self.height=height;self.hash=hash;self.count=count
            offline=false;hasProof=true;embedded=nil;serviceTarget=nil
        }
        init?(_ state:Presentation) {
            switch state.phase {
            case .absent,.send,.bad:return nil
            default:break
            }
            let b=state.block,q=state.batch
            let h=state.local ?? b.map(LetterHeader.init)
            hasProof=(b != nil || state.local != nil)
            offline=state.phase == .local
            embedded=h?.hasSix==true ? try? h?.validatedRows():nil
            height=b?.height ?? q?.height ?? h?.height
            hash=b?.hash ?? q?.hash ?? h?.hash
            count=offline ? embedded?.count:(b?.confirmations ?? q?.confirmations)
            serviceTarget=q?.target
        }
        var reached:Int { min(Self.required,max(0,count ?? 0)) }
        var next:Int? {
            guard let count,count>=0,count<Self.required,let height else {return nil}
            return height+count
        }
        var status:String {
            guard let count else {return "进度待查"}
            if offline {return "已核对 6 / 6 个区块"}
            if count==0 {return "等待收录"}
            return "已确认 \(reached) / 6"
        }
        var caption:String {
            if offline {return "文件内的 6 个区块依次相连，已逐个核对。"}
            guard let count else {return "收到区块信息后，这里会显示实际进度。"}
            guard count>0,let height else {return "交易被收录时算第 1 次。"}
            if let next {return "还需 \(Self.required-count) 个新区块 · 下一块 #\(next)"}
            if !hasProof,let target=serviceTarget,target>count {return "已达 6 次，服务要求 \(target) 次确认。"}
            if !hasProof {return "累计 \(count) 次确认，等待完整证明。"}
            if count==Self.required, embedded?.count==Self.required {return "区块 #\(height) · 已核对前 6 次确认"}
            return "区块 #\(height) · 累计 \(count) 次确认"
        }
        var explanation:String {
            if offline {return "以上核对使用文件随附的区块头。当前主网的复核结果在下方单独显示。"}
            if let target=serviceTarget,target != Self.required {
                return "这份回执要求 \(target) 次确认。誓言印章至少等 6 次，还会用完整证明核对誓言和署名。"
            }
            return "OpenTimestamps 默认等 6 次。后面接的区块越多，原来的记录就越难被替换。誓言印章还会用完整证明核对誓言和署名。"
        }
        struct Row:Sendable,Equatable,Identifiable {
            let id:Int
            let height:Int?
            let reached:Bool
            let pending:Bool
            let known:Bool
            var label:String {id==1 ? "交易被区块收录":"接上第 \(id-1) 个新区块"}
            var status:String {!known ? "待核对":reached ? "已确认":pending ? "等待中":"待确认"}
        }
        var rows:[Row] {
            (1...Self.required).map {i in
                Row(id:i,height:height.map{$0+i-1},reached:i<=reached,pending:count != nil && i==reached+1,known:count != nil)
            }
        }
        var lookupKey:String? {
            guard let height,let hash,hash.utf8.count==64,reached>0 else {return nil}
            return "\(height):\(hash):\(reached)"
        }
        // Read the six heights for an export, or a smaller prefix on demand.
        struct HeaderInfo:Decodable,Sendable {
            let height:Int
            let id,previousblockhash,merkle_root:String
            let timestamp,version,nonce,bits:UInt32
            var raw:Data? {
                guard let prev=try? Data(hex:previousblockhash),prev.count==32,
                      let root=try? Data(hex:merkle_root),root.count==32 else {return nil}
                var data=Data(little:version)
                data.append(contentsOf:prev.reversed());data.append(contentsOf:root.reversed())
                data+=Data(little:timestamp);data+=Data(little:bits);data+=Data(little:nonce)
                return data
            }
            var valid:Bool {
                guard let raw else {return false}
                return (try? LetterHeader.headerID(raw))==id
            }
        }
        struct Detail:Sendable,Equatable {
            let id:String
            let date:Date
            let raw:Data
        }
        func checked(_ entries:[HeaderInfo])->[Detail]? {
            guard let height,let hash,lookupKey != nil,entries.count<=32,entries.count>=reached else {return nil}
            var result=[Detail]()
            for (offset,header) in entries.prefix(reached).reversed().enumerated(){
                guard header.height==height+offset,header.valid,let raw=header.raw,
                      offset==0 || header.height%2016==0 || raw.subdata(in:72..<76)==result.last?.raw.subdata(in:72..<76),
                      offset==0 ? header.id==hash : header.previousblockhash==result.last?.id else {return nil}
                result.append(Detail(id:header.id,date:Date(timeIntervalSince1970:Double(header.timestamp)),raw:raw))
            }
            return result
        }
        func times()async->[Detail]? {
            if let embedded,embedded.count>=reached {return Array(embedded.prefix(reached))}
            guard !offline,let height,(1...10000000).contains(height),lookupKey != nil,!Task.isCancelled else {return nil}
            return await withTaskGroup(of:[Detail]?.self) { group in
                for base in Bitcoin.providers {
                    group.addTask {
                        guard let list=try? await Transport.json(base+"/blocks/"+String(height+reached-1),
                            [HeaderInfo].self,timeout:8,max:32768),!Task.isCancelled else {return nil}
                        return checked(list)
                    }
                }
                var replies=[[Detail]]()
                for await details in group {if let details{replies.append(details)}}
                guard !Task.isCancelled,replies.count==2,replies[0]==replies[1] else {return nil}
                return replies[0]
            }
        }
    }
}
