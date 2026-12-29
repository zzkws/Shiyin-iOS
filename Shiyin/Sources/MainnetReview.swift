import Foundation

/// Rechecking a sealed receipt sends only the public height of its final
/// header. Verify the signature, timestamp, work and links locally first.
/// The initial OpenTimestamps upgrade still needs raw headers from indexes.
enum MainnetReview {
    static let minimum=2
    enum Source: String, CaseIterable, Sendable, Identifiable {
        case mempool="mempool.space"
        case blockstream="blockstream.info"
        case btcscan="btcscan.org"
        case blockchain="api.blockchain.info"
        case cypher="api.blockcypher.com"
        var id:String {rawValue}
        var name:String {
            switch self {
            case .mempool:return "mempool.space"
            case .blockstream:return "Blockstream"
            case .btcscan:return "BTCScan"
            case .blockchain:return "Blockchain.com"
            case .cypher:return "BlockCypher"
            }
        }
        func url(height:Int) -> URL? {
            guard (Bitcoin.Confirmations.required...10_000_000).contains(height) else {return nil}
            let path:String
            switch self {
            case .mempool,.blockstream,.btcscan:path="/api/block-height/\(height)"
            case .blockchain:path="/haskoin-store/btc/block/height/\(height)?notx=true"
            case .cypher:path="/v1/btc/main/blocks/\(height)?txstart=1&limit=1"
            }
            return URL(string:"https://"+rawValue+path)
        }
    }
    enum State:String,Sendable {
        case pending,match,mismatch,height,different,offline,timeout,limited,missing,invalid,service
        var conflict:Bool {self == .mismatch || self == .height || self == .different}
        var disconnected:Bool {self == .timeout || self == .offline}
        var label:String {
            switch self {
            case .pending:return "查询中"
            case .match:return "一致"
            case .mismatch:return "不一致"
            case .height:return "高度不一致"
            case .different:return "记录不一致"
            case .offline:return "未连上"
            case .timeout:return "连接超时"
            case .limited:return "请求受限"
            case .missing:return "未查到"
            case .invalid:return "响应无效"
            case .service:return "服务不可用"
            }
        }
    }
    struct Reply:Sendable,Identifiable {
        let source:Source
        let state:State
        let hash:String?
        var id:String {source.id}
        init(_ source:Source,_ state:State,_ hash:String?=nil){
            self.source=source;self.state=state;self.hash=hash
        }
        var packet:[String:String] {
            var item=["id":id,"state":state.rawValue]
            if let hash {item["hash"]=hash}
            return item
        }
    }
    struct Target:Sendable {
        let height:Int
        let hash:String
        let previous:String
        init(_ header:LetterHeader)throws {
            let rows=try header.validatedRows()
            guard header.hasSix,rows.count==Bitcoin.Confirmations.required,
                  let last=rows.last,let prior=rows.dropLast().last else {throw VowError.mismatch}
            height=header.height+rows.count-1
            hash=last.id;previous=prior.id
        }
    }
    struct Report:Sendable {
        let target:Target
        private(set) var rows=Source.allCases.map{Reply($0,.pending)}
        init(_ target:Target){self.target=target}
        mutating func add(_ reply:Reply) {
            guard let index=rows.firstIndex(where:{$0.source==reply.source}),
                  rows[index].state == .pending else {return}
            var value=reply
            if reply.state == .match {
                if let hash=reply.hash {
                    if hash != target.hash {value=Reply(reply.source,.mismatch,hash)}
                } else {value=Reply(reply.source,.invalid)}
            }
            rows[index]=value
        }
        var matched:[Reply] {rows.filter{$0.state == .match}}
        var conflicts:[Reply] {rows.filter{$0.state.conflict}}
        var found:Int {matched.count+conflicts.count}
        var offline:Int {rows.filter{$0.state.disconnected}.count}
        var pending:Int {rows.filter{$0.state == .pending}.count}
        var other:Int {rows.count-found-offline-pending}
        var passed:Bool {pending==0 && conflicts.isEmpty && matched.count>=minimum}
        var packet:[String:Any] {["height":target.height,"rows":rows.map(\.packet)]}
        func requireAgreement() throws {
            guard conflicts.isEmpty else {throw VowError.mismatch}
            guard passed else {throw VowError.network}
        }
    }

    private struct BlockchainEntry:Decodable {
        let mainchain:Bool
        let height:Int
        let hash:String
        let previous:String?
    }
    private struct CypherEntry:Decodable {
        let chain:String
        let height:Int
        let hash:String
        let prev_block:String?
    }
    private static func digest(_ value:String)->String? {
        let text=value.lowercased()
        guard text.utf8.count==64,(try? Data(hex:text))?.count==32 else {return nil}
        return text
    }
    static func parse(_ data:Data,from source:Source,target:Target)->Reply {
        let invalid=Reply(source,.invalid)
        guard data.count<=8192 else {return invalid}
        let height:Int,raw:String,previous:String?
        do {
            switch source {
            case .mempool,.blockstream,.btcscan:
                guard let text=String(data:data,encoding:.utf8) else {return invalid}
                raw=text.trimmingCharacters(in:.whitespacesAndNewlines)
                height=target.height;previous=nil
            case .blockchain:
                let all=try JSONDecoder().decode([BlockchainEntry].self,from:data)
                guard all.count<=32 else {return invalid}
                let main=all.filter(\.mainchain)
                guard let item=main.first else {return all.isEmpty ? Reply(source,.missing):invalid}
                guard main.count==1 else {return Reply(source,.different)}
                raw=item.hash;height=item.height;previous=item.previous
            case .cypher:
                let item=try JSONDecoder().decode(CypherEntry.self,from:data)
                guard item.chain=="BTC.main" else {return invalid}
                raw=item.hash;height=item.height;previous=item.prev_block
            }
        } catch {return invalid}
        guard let hash=digest(raw),(1...10_000_000).contains(height) else {return invalid}
        guard height==target.height else {return Reply(source,.height,hash)}
        guard hash==target.hash else {return Reply(source,.mismatch,hash)}
        if let previous {
            guard let id=digest(previous) else {return invalid}
            guard id==target.previous else {return Reply(source,.different,hash)}
        }
        return Reply(source,.match,hash)
    }

    private final class DirectOnly:NSObject,URLSessionTaskDelegate {
        func urlSession(_ session:URLSession,task:URLSessionTask,
                        willPerformHTTPRedirection response:HTTPURLResponse,
                        newRequest request:URLRequest,completionHandler:@escaping (URLRequest?)->Void) {
            completionHandler(nil)
        }
    }
    private static let session:URLSession = {
        let config=URLSessionConfiguration.ephemeral
        config.httpCookieStorage=nil
        config.urlCredentialStorage=nil
        config.httpShouldSetCookies=false
        config.urlCache=nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForResource=8
        config.timeoutIntervalForRequest=8
        config.waitsForConnectivity=false
        return URLSession(configuration:config)
    }()
    static func lookup(_ source:Source,_ target:Target) async -> Reply {
        guard let url=source.url(height:target.height) else {return Reply(source,.invalid)}
        do {
            let request=URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:8)
            let (body,response)=try await session.bytes(for:request,delegate:DirectOnly())
            guard let http=response as? HTTPURLResponse,http.url==url else {return Reply(source,.invalid)}
            switch http.statusCode {
            case 200: break
            case 404:return Reply(source,.missing)
            case 401,403,429:return Reply(source,.limited)
            default:return Reply(source,.service)
            }
            guard http.expectedContentLength<=8192 else {return Reply(source,.invalid)}
            var data=Data()
            for try await byte in body {
                guard data.count<8192 else {return Reply(source,.invalid)}
                data.append(byte)
            }
            return parse(data,from:source,target:target)
        } catch let e as URLError where e.code == .timedOut {return Reply(source,.timeout)}
        catch {return Reply(source,.offline)}
    }

    typealias Query = @Sendable (Source,Target) async -> Reply
    static func run(_ target:Target,query:@escaping Query={await lookup($0,$1)},
                    update:@escaping @Sendable (Report) async -> Void={_ in}) async -> Report {
        await withTaskGroup(of:Reply.self) { group in
            var result=Report(target)
            await update(result)
            for source in Source.allCases {
                group.addTask {
                    let reply=await query(source,target)
                    return reply.source==source ? reply:Reply(source,.invalid)
                }
            }
            // Never finish early at quorum: a slower source could disagree.
            for await reply in group {
                result.add(reply)
                await update(result)
            }
            return result
        }
    }
    static func verify(_ receipt:Record,proof:Bitcoin.Proof,header:LetterHeader,
                       progress:@escaping @Sendable (Bitcoin.Progress) async -> Void) async throws -> Bitcoin.Block {
        try header.validate(for:receipt.vow,proof:receipt.backup.proof)
        let target=try Target(header)
        var block=try Bitcoin.match(proof,header:Data(hex:header.header),hash:header.hash,tip:target.height)
        guard block.proof.b64==receipt.backup.proof,block.height==header.height else {throw VowError.mismatch}
        let result=await run(target,update:{report in await progress(.review(report))})
        try Task.checkCancellation()
        try result.requireAgreement()
        block.successors=header.successors
        block.sourceNames=result.matched.map(\.id)
        block.sources=result.matched.count
        // No transaction request was made. The proof viewer independently
        // derives the transaction from the attached timestamp.
        return block
    }
}
