import Foundation
import CryptoKit

/// Process-local test double. Never contacts the user's keychain or a calendar.
private final class TestKeychain: KeyStorage {
    typealias Secret=Curve25519.Signing.PrivateKey
    var records: [String:Secret]=[:]
    var labels: [String:String]=[:]
    var preference: Data?
    var locked = false
    var reads = [String]()
    func entries() throws -> [KeyInfo] {
        if locked {throw VowError.storage}
        // Tied creation dates exercise stable defaults independently of sort order.
        return records.keys.map{KeyInfo(account:$0,label:labels[$0],created:Date(timeIntervalSince1970:100))}
    }
    func read(_ account:String) throws -> Secret {
        reads.append(account)
        if locked {throw VowError.storage}
        guard let key=records[account] else {throw VowError.noKey}
        return key
    }
    func insert(_ account:String,name:String,key:Secret) throws {
        guard records[account]==nil,!locked else {throw VowError.storage}
        records[account]=key;labels[account]=name
    }
    func rename(_ account:String,name:String) throws {
        guard records[account] != nil,!locked else {throw VowError.storage}
        labels[account]=name
    }
    func preferredKey() throws -> Data? {preference}
    func setPreferredKey(_ publicKey:Data) throws {
        if locked {throw VowError.storage}
        preference=publicKey
    }
}

enum KeyTests {
    static func run(_ check:(String,Bool)throws->Void) throws {
        func reject(_ name:String,_ run:() throws ->Void) throws {
            do {try run()} catch {try check(name,true);return}
            throw Assertion(description:name)
        }
        let mem=TestKeychain(),ring=SigningKeys(storage:mem)
        let empty=try ring.directory()
        let oldDraft=try JSONDecoder().decode(Draft.self,from:#"{"text":"为你写一封信。","by":"小树"}"#.data)
        try check("1.9 loads unsigned older drafts",oldDraft.signingPublicKey==nil)
        try check("1.9 empty state has no side effects",empty.plan(selected:nil) == .first && mem.records.isEmpty)
        try reject("blank draft creates no key") {_=try ring.sign(Draft(),confirmed:.first,visibility:.link)}
        var invalidTitle=oldDraft
        invalidTitle.title=String(repeating:"长",count:SignedVow.titleLimit+1)
        try reject("invalid title refused before key creation") {_=try ring.sign(invalidTitle,confirmed:.first,visibility:.link)}
        try check("no key on invalid input",mem.records.isEmpty)
        try check("untitled old draft gets the writing default",oldDraft.title==nil && oldDraft.effectiveTitle=="我的誓言")
        let titleOnly=Draft(title:"春日之约")
        try check("a title-only draft round-trips",try JSONDecoder().decode(Draft.self,from:JSONEncoder().encode(titleOnly))==titleOnly)
        let a=try ring.sign(oldDraft,confirmed:.first,visibility:.link)
        try check("default title is signed by the actual signing service",a.title=="我的誓言")
        let keyA=try ring.matching(a.key)
        try check("1.9 first confirmed signature creates exactly one matching key",mem.records.count==1 && keyA.publicKey.rawRepresentation==a.key)
        try reject("stale first-key confirmation is refused") {_=try ring.sign(oldDraft,confirmed:.first,visibility:.link)}
        for name in ["  ","\n",String(repeating:"树",count:17),"a\nb","姓名\u{202e}标签","\u{200D}",SigningProfile.firstName] {
            try reject("invalid or duplicate label never creates a key") {_=try ring.create(name:name)}
        }
        try check("rejected labels leave original key intact",mem.records.count==1)
        let b=try ring.create(name:"  写给家人  ")
        let c=try ring.create(name:"旅行")
        try check("different names get different keys",Set([a.key,b.publicKey,c.publicKey]).count==3 && b.name=="写给家人")
        mem.reads.removeAll()
        let initial=try ring.directory()
        try check("metadata enumeration reads no private values for new items",mem.reads.isEmpty)
        try check("adding a key does not replace the default",initial.preferred==a.key)
        try reject("renaming to a duplicate is refused"){try ring.rename(c,to:b.name)}
        var draft=oldDraft
        draft.signingPublicKey=b.publicKey
        let saved=try JSONEncoder().encode(draft)
        try check("draft stores only the public selection",try JSONDecoder().decode(Draft.self,from:saved)==draft)
        try ring.setDefault(c)
        let refreshed=try ring.directory()
        try check("explicit draft choice survives a default change",refreshed.plan(selected:b.publicKey) == .use(b))
        try check("an untouched draft follows the default",refreshed.plan(selected:nil) == .use(c))
        try reject("an old confirmation cannot silently switch keys"){_=try ring.sign(draft,confirmed:.use(c),visibility:.link)}
        let signedB=try ring.sign(draft,confirmed:.use(b),visibility:.link)
        let signedC=try ring.sign(oldDraft,confirmed:.use(c),visibility:.link)
        try check("same text and signer can use different public keys",signedB.key==b.publicKey && signedC.key==c.publicKey && signedB.by==signedC.by && signedB.text==signedC.text)
        try check("distinct key and document fingerprints",Set([a.id,signedB.id,signedC.id]).count==3)
        let raw=String(decoding:signedB.raw,as:UTF8.self)
        let secret=try ring.matching(b.publicKey)
        try check("no alias or secret in exported record",!raw.contains(b.name) && !raw.contains(secret.rawRepresentation.b64) && raw.contains(b.publicKey.b64))
        let prior=try Record(new:signedB).json
        try ring.rename(b,to:"纪念日")
        try check("renaming leaves the signed record intact",try Record(json:prior).vow.raw==signedB.raw && ring.directory().profile(for:b.publicKey)?.name=="纪念日")
        try reject("stale alias does not approve signing") {_=try ring.sign(draft,confirmed:.use(b),visibility:.link)}
        for doc in [a,signedB,signedC] {
            try ring.claim(doc)
            let challenge=try SignerCheck(doc)
            let reply=try SignerCheck.answer(doc,request:challenge.request,with:ring.matching(doc.key))
            try challenge.check(reply)
            try reject("a claim response is single-use") {try challenge.check(reply)}
            try reject("same display name cannot answer for another key") {
                _=try SignerCheck.answer(doc,request:challenge.request,with:ring.matching(doc.key==a.key ? c.publicKey:a.key))
            }
        }
        let visitor=SigningKeys(storage:TestKeychain())
        _=try visitor.create(name:"纪念日")
        try reject("same local alias cannot claim someone else's vow") {try visitor.claim(signedB)}
        try check("receipt holders still verify the signature",try Record(json:prior).vow.key==b.publicKey)
        let accountB=SigningKeys.prefix+b.publicKey.hex
        mem.records[accountB]=keyA
        try reject("an incorrect secret behind a matching account cannot claim"){try ring.claim(signedB)}
        mem.records[accountB]=nil
        try reject("missing original key cannot be silently replaced"){try ring.claim(signedB)}
        try check("missing selected key has no fallback",try ring.directory().plan(selected:b.publicKey)==nil)
        mem.locked=true
        try reject("unavailable keychain cannot trigger auto-creation"){_=try ring.sign(oldDraft,confirmed:.first,visibility:.link)}
        try check("locked operation did not insert any key",mem.records.count==2)
        let legacy=TestKeychain(),migrated=SigningKeys(storage:legacy)
        legacy.records[SigningKeys.legacy]=keyA
        guard let priorKey=try migrated.directory().profiles.first else {throw VowError.noKey}
        try check("an existing legacy key is used in place",priorKey.publicKey==a.key && legacy.records.count==1)
        try migrated.rename(priorKey,to:"原来的签名")
        let second=try migrated.create(name:"工作")
        try migrated.setDefault(second)
        try migrated.claim(a)
        try check("old key survives rename, enrollment and default change",try migrated.matching(a.key).publicKey.rawRepresentation==a.key && legacy.labels[SigningKeys.legacy]=="原来的签名")
        let original=try SignedVow(raw:a.raw)
        try check("legacy identity and new default remain distinct",original.key != second.publicKey && legacy.preference==second.publicKey)
        try reject("wrong public key cannot use a legacy item"){_=try migrated.matching(signedB.key)}
        try reject("incomplete public key is never eligible for key lookup"){_=try migrated.matching(Data(a.key.prefix(8)))}
    }
}
