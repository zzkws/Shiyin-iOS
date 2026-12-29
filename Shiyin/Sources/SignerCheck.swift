import Foundation
import CryptoKit

/// Keys are local and stable. This public representation is also the
/// exact "Key" field in the signed document. Never use the name as a key.
enum SignatureIdentity {
    static func matches(_ input:String,publicKey:Data) -> Bool {
        let value=input.cleaned
        guard publicKey.count==32 else {return false}
        if value.utf8.count==43,let decoded=try? Data(b64:value,max:32) {
            return decoded==publicKey
        }
        if value.utf8.count==64,let fingerprint=try? Data(hex:value.lowercased()) {
            return fingerprint==publicKey.sha256
        }
        return false
    }
    static func checkDevice(_ key:Curve25519.Signing.PrivateKey,expected:Data) throws {
        guard expected.count==32,expected==key.publicKey.rawRepresentation else {throw VowError.noKey}
        var challenge = "SHIYIN-DEVICE-CHECK/1\n".data
        challenge.append(try Data.randomBytes(32))
        let sign=try key.signature(for:challenge)
        let verifier=try Curve25519.Signing.PublicKey(rawRepresentation:expected)
        guard verifier.isValidSignature(sign,for:challenge) else {throw VowError.signature}
    }
}

/// One in-memory challenge. A prior reply, a supplied timestamp or a
/// signature already present in a record can never establish a live check.
final class SignerCheck {
    private let vow: SignedVow
    private let opened: Date
    private let start = ContinuousClock.now
    private var used = false
    let request: String
    static let duration: TimeInterval = 300
    static let failed = VowError.invalid("核对未通过。请确认是同一份誓言和本次核对码。")
    static let expired = VowError.invalid("核对码已失效，请重新生成。")
    static let missing = VowError.invalid("请粘贴对方为这份誓言生成的核对码。")
    init(_ original: SignedVow) throws {
        vow = original
        opened = Date()
        request = "SYQ1." + original.digest.b64 + "." + (try Data.randomBytes(16)).b64
    }
    var expiry: Date {opened.addingTimeInterval(Self.duration)}
    func active(at date: Date = Date()) -> Bool {
        if date < opened || date >= expiry || start.duration(to:.now) >= .seconds(300) {used = true}
        return !used
    }
    private static func message(_ v: SignedVow, request: String) throws -> Data {
        let q = request.cleaned
        let parts = q.components(separatedBy:".")
        guard q.utf8.count == 71, parts.count == 3, parts[0] == "SYQ1",
              let id = try? Data(b64:parts[1], max:32), id.count == 32,
              let nonce = try? Data(b64:parts[2], max:16), nonce.count == 16 else {throw missing}
        guard id == v.digest else {throw VowError.invalid("核对码属于另一份誓言，请打开对应的原件。")}
        return "SHIYIN-KEY-CHECK/1\nDocument: \(v.id)\nChallenge: \(nonce.b64)\n".data
    }
    static func answer(_ v: SignedVow, request: String, with key: Curve25519.Signing.PrivateKey) throws -> String {
        let body = try message(v,request:request)
        guard key.publicKey.rawRepresentation == v.key else {throw VowError.noKey}
        let answer = "SYA1." + (try key.signature(for:body)).b64
        guard matches(v,request:request,answer:answer) else {throw failed}
        return answer
    }
    static func matches(_ v: SignedVow,request: String,answer: String) -> Bool {
        let s=answer.cleaned
        guard s.utf8.count == 91,s.hasPrefix("SYA1."),
              let signature=try? Data(b64:String(s.dropFirst(5)), max:64),signature.count==64,
              let key=try? Curve25519.Signing.PublicKey(rawRepresentation:v.key),
              let body=try? message(v,request:request) else {return false}
        return key.isValidSignature(signature,for:body)
    }
    func check(_ answer: String) throws {
        guard active() else {throw Self.expired}
        guard Self.matches(vow,request:request,answer:answer) else {throw Self.failed}
        used=true
    }
}

/// Only the originating device can authorize a new progress share.
/// The signed original, including its public key, is sent only for an
/// explicit progress share. The private signing key stays on the iPhone.
struct ProgressGrant: Encodable {
    let doc:String
    let stamp:String
    let proof:String
    let receiptNote:String
    let grant:String
    init(_ r:Record,with key:Curve25519.Signing.PrivateKey,prior:String?=nil)throws {
        guard r.vow.key==key.publicKey.rawRepresentation else {throw VowError.noKey}
        let checked=try Record(backup:r.backup)
        guard checked.id==r.id else {throw VowError.signature}
        doc=r.backup.doc
        stamp=Bitcoin.pending(checked).first?.data.b64 ?? ""
        proof=r.backup.proof
        guard !stamp.isEmpty || !proof.isEmpty else {throw VowError.pending}
        receiptNote=r.backup.receiptNote ?? ""
        if let prior {
            try Self.validate(prior,id:r.id,with:key.publicKey)
            grant=prior
        } else {
            let nonce=try Data.randomBytes(16).b64
            let msg=Self.message(r.id,nonce:nonce)
            grant=nonce+"."+(try key.signature(for:msg)).b64
        }
    }
    private static func message(_ id:String,nonce:String?) -> Data {
        if let nonce {
            return "SHIYIN-SHARE/2\nDocument: \(id)\nNonce: \(nonce)\n".data
        }
        return "SHIYIN-SHARE/1\nDocument: \(id)\n".data
    }
    // Keep an existing authorization stable across app launches. Even when a
    // signing provider is deterministic, replacing it uses a fresh nonce.
    static func validate(_ grant:String,id:String,with key:Curve25519.Signing.PublicKey) throws {
        let bad=VowError.invalid("无法确认本机保存的分享授权。原件不受影响。")
        let parts=grant.components(separatedBy:".")
        guard (1...2).contains(parts.count),let last=parts.last,
              let sig=try? Data(b64:last,max:64),sig.count==64 else {throw bad}
        let nonce=parts.count==2 ? parts.first:nil
        if let nonce,(try? Data(b64:nonce,max:16).count) != 16 {throw bad}
        guard key.isValidSignature(sig,for:message(id,nonce:nonce)) else {throw bad}
    }
    struct Stop:Encodable {
        let id:String
        let key:String
        let grant:String
        let stop:String
    }
    func stopRequest(with secret:Curve25519.Signing.PrivateKey) throws -> Stop {
        let original=try SignedVow(raw:Data(b64:doc,max:1500))
        guard original.key==secret.publicKey.rawRepresentation else {throw VowError.noKey}
        try Self.validate(grant,id:original.id,with:secret.publicKey)
        let message="SHIYIN-REVOKE/1\nDocument: \(original.id)\nGrant: \(grant)\n".data
        return Stop(id:original.id,key:original.key.b64,grant:grant,stop:try secret.signature(for:message).b64)
    }
    var code:String { "SHIYIN-VIEW/1\nGrant: \(grant)\n".data.sha256.b64 }
    var url:URL { URL(string:Record.website+"s#"+code)! }
    private final class DirectOnly:NSObject,URLSessionTaskDelegate {
        func urlSession(_ session: URLSession,task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?)->Void) { completionHandler(nil) }
    }
    func publish() async throws -> URL {
        try await submit(body:JSONEncoder().encode(self),stopping:false)
        return url
    }
    func stopSharing(with key:Curve25519.Signing.PrivateKey) async throws {
        let withdrawal=try stopRequest(with:key)
        try await submit(body:JSONEncoder().encode(withdrawal),stopping:true)
    }
    private func submit(body:Data,stopping:Bool) async throws {
        let target=URL(string:Record.website+(stopping ? "api/stop":"api/share"))!
        var req=URLRequest(url:target,timeoutInterval:stopping ? 20:40)
        req.httpMethod="POST";req.httpBody=body
        req.setValue("application/json",forHTTPHeaderField:"Content-Type")
        req.setValue("application/json",forHTTPHeaderField:"Accept")
        req.setValue("iOS/1",forHTTPHeaderField:"X-Shiyin-Client")
        struct Response:Decodable {let code:String;let stopped:Bool?}
        do {
            let (stream,raw)=try await Transport.session.bytes(for:req,delegate:DirectOnly())
            guard let res=raw as? HTTPURLResponse,res.url==target,res.statusCode==200,
                  res.expectedContentLength<=180 else {throw VowError.network}
            var data=Data()
            for try await b in stream {
                guard data.count<180 else {throw VowError.network}
                data.append(b)
            }
            let value=try JSONDecoder().decode(Response.self,from:data)
            guard value.code==code,(value.stopped==true)==stopping else {throw VowError.network}
        } catch is CancellationError {throw CancellationError()}
        catch {
            throw VowError.invalid(stopping ?
                "还未确认链接已停用。请联网后再次停用，再移除本机原件。" :
                "暂时无法生成进度链接，请联网后重试。原件仍保存在本机。")
        }
    }
}
