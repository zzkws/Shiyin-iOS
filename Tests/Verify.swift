import Foundation
import CryptoKit

struct Assertion: Error, CustomStringConvertible { var description: String }
@main enum Verify {
    static func main() async throws {
        var total = 0
        func check(_ label: String, _ condition: Bool) throws {
            if !condition { throw Assertion(description:label) }
            total += 1;print("PASS",label)
        }
        func rejects(_ label:String,_ action:()throws->Void) throws {
            do { try action() }
            catch { try check(label,true);return }
            throw Assertion(description:"expected rejection: "+label)
        }
        try KeyTests.run(check)
        let demo = try Record(json:Data(contentsOf:URL(fileURLWithPath:"Shiyin/Resources/sample.json")))
        try check("Current demo has its original signed identity and all six headers",demo.vow.by=="小满（测试）" && demo.backup.bitcoinHeader?.hasSix==true)
        let sample = try Record(json:Data(contentsOf:URL(fileURLWithPath:"Tests/signed-legacy-sample.json")))
        let v = sample.vow
        try check("Web-signed UTF-8 sample",v.id == "016c267fbacfc6fe772ee127d396a6401e9113ca86e4239a649c03c071371e23")
        try check("signed bytes retained in backup",try Record(json:sample.json).vow.raw == v.raw)
        try check("portable JSON roundtrip",try Record(json:sample.json).backup.ar == sample.backup.ar)
        try check("detached OpenTimestamps header",try Bitcoin.detached(sample).subdata(in:33..<65)==v.digest)
        for entry in sample.backup.stamps {
            let data = try Data(b64:entry)
            let tree = try Bitcoin.Tree(data,digest:v.digest)
            try check("safe calendar path",tree.pending.count==1)
            if let p=tree.pending.first {
                let ts=p.message.prefix(4).map{Int64($0)}.reduce(0){$0*256+$1}
                try check("Recognize current calendar layout",p.calendarAt?.timeIntervalSince1970==Double(ts))
                let shorter=Bitcoin.Pending(server:p.server,message:p.message.dropLast(),path:p.path,data:p.data,route:p.route)
                try check("Do not read another layout as calendar time",shorter.calendarAt==nil)
            }
            try rejects("receipt truncation"){ _ = try Bitcoin.Tree(data.dropLast(),digest:v.digest) }
            var fake = data
            fake[fake.count-1] = 48
            try rejects("calendar allowlist"){ _ = try Bitcoin.Tree(fake,digest:v.digest) }
        }
        try rejects("depth limit") { _ = try Bitcoin.Tree(Data(repeating:8,count:165),digest:v.digest) }
        for (old,new) in [("海","山"),("示例","某人"),("2026","2023"),("public","link"),("fdES","adES")] {
            let changed = String(decoding:v.raw,as:UTF8.self).replacingOccurrences(of:old,with:new)
            try rejects("tamper "+old){ _ = try SignedVow(raw:changed.data) }
        }
        let key = Curve25519.Signing.PrivateKey()
        let kit=try Data(contentsOf:URL(fileURLWithPath:"Shiyin/Resources/LetterKit.html"))
        // Task 12. Read only the ephemeral Android fixtures in the project
        // check's temporary copy. No device, signing credentials or network.
        if let folder=ProcessInfo.processInfo.environment["SHIYIN_ANDROID_DIR"] {
            func android(_ name:String)throws->Data {
                try Data(contentsOf:URL(fileURLWithPath:folder,isDirectory:true).appendingPathComponent(name))
            }
            let fresh=try Record(json:android("android.json"))
            try check("Swift reads Android SHIYIN/2",fresh.vow.title=="春日之约" && fresh.vow.by=="印章测试" &&
                      fresh.vow.text=="我愿每年春天种一棵树。\n<春天>&🌱")
            let page=try android("android.html")
            let imported=try Letter.read(page)
            try check("Swift validates Android six-block reader",imported.backup.bitcoinHeader?.hasSix==true &&
                      imported.id=="4265b251075de0081df0137402111a4f87ddbb04c82e533180eda65334f65dc0")
            try check("Swift and Android export the same HTML",try Letter.make(imported,kit:kit)==page)
            let share=try JSONDecoder().decode([String:String].self,from:android("share.json"))
            let stop=try JSONDecoder().decode([String:String].self,from:android("stop.json"))
            guard let doc=share["doc"],let grant=share["grant"],let revoked=stop["stop"] else {throw Assertion(description:"Android grant missing")}
            let signed=try SignedVow(raw:Data(b64:doc,max:1500))
            let publicKey=try Curve25519.Signing.PublicKey(rawRepresentation:signed.key)
            let id=signed.digest.hex
            try ProgressGrant.validate(grant,id:id,with:publicKey)
            let message="SHIYIN-REVOKE/1\nDocument: \(id)\nGrant: \(grant)\n".data
            let signature=try Data(b64:revoked,max:64)
            try check("Swift accepts Android authorization and revocation",stop["grant"]==grant &&
                      stop["id"]==id && publicKey.isValidSignature(signature,for:message))
        }
        let html=try Letter.make(sample,kit:kit)
        try check("HTML contains exact signed record",try Letter.read(html).vow.raw == v.raw)
        try check("HTML keeps all receipts",try Letter.read(html).backup.stamps == sample.backup.stamps)
        try check("HTML Beijing clock",try Letter.date(v.created)=="2026.12.19 18:23:54")
        try rejects("new vows require signer") {try SignedVow.validateNew("誓言",by:"  ")}
        try SignedVow.validateNew("认真填写",by:"昵称")
        do {
            // The title is an authenticated field, never editable metadata.
            try check("v1 remains untitled",v.title==nil && demo.vow.title==nil)
            let oldPage=String(decoding:html,as:UTF8.self)
            let heading="<h2 dir=\"auto\" id=\"vow-title\"></h2>"
            try check("pre-title HTML remains readable",try Letter.read(oldPage.replacingOccurrences(of:heading,with:"").data).vow.raw==v.raw)
            try rejects("an invented title on a v1 page") {
                _=try Letter.read(oldPage.replacingOccurrences(of:heading,with:"<h2 id=\"vow-title\">伪造</h2>").data)
            }
            let custom="春日 <约> & %%SY_TEXT%% 🌱"
            let fixedTime=Date(timeIntervalSince1970:1_797_690_000),fixedNonce=Data(repeating:1,count:16)
            func titled(_ title:String)throws->SignedVow {
                try .sign(text:"同一正文",by:"印章测试",title:title,visibility:.link,using:key,at:fixedTime,nonce:fixedNonce)
            }
            let one=try titled("  "+custom+"\n"),two=try titled("另一个标题")
            let blank=try titled("\t  \u{3000}\n"),explicit=try titled("我的誓言")
            // CryptoKit can produce distinct valid signatures for the same payload.
            func payload(_ v:SignedVow)->Data { v.raw.prefix(upTo:v.raw.range(of:"\n\nSignature: ".data,options:.backwards)!.lowerBound) }
            try check("whitespace-only title uses exact signed default",payload(blank)==payload(explicit) && blank.title=="我的誓言")
            try check("title alone binds signature and digest",one.title==custom && payload(one) != payload(two) && one.digest != two.digest && !key.publicKey.isValidSignature(one.signature,for:payload(two)))
            try check("canonical v2 header",String(decoding:one.raw,as:UTF8.self).hasPrefix("SHIYIN/2\n"))
            let exact=String(decoding:one.raw,as:UTF8.self)
            for (a,b) in [(custom,"新标题"),("SHIYIN/2","SHIYIN/1"),("Title: "+custom+"\n",""),("Title: ","Title:  ")] {
                try rejects("edited signed title "+a){_=try SignedVow(raw:exact.replacingOccurrences(of:a,with:b).data)}
            }
            for bad in ["甲\nBy: 乙","甲\r乙","甲\u{2028}乙","甲\u{202E}乙","\u{200d}","甲\t乙",String(repeating:"誓",count:33)] {
                try rejects("invalid title of \(bad.unicodeScalars.count) scalars"){_=try titled(bad)}
            }
            let largest=try SignedVow.sign(text:String(repeating:"🌱",count:240),by:String(repeating:"🍂",count:20),
                title:String(repeating:"🌷",count:32),visibility:.everyone,using:key)
            try check("maximum UTF-8 fields fit unchanged envelope",largest.raw.count<=1500 && largest.title?.unicodeScalars.count==32)
            let newPage=try Letter.make(Record(new:one),kit:kit)
            let original=String(decoding:newPage,as:UTF8.self)
            let element="<h2 dir=\"auto\" id=\"vow-title\">"+Letter.escape(custom)+"</h2>"
            try check("title HTML escapes once and preserves literal markers",original.contains(element) && original.contains("&lt;约&gt; &amp; %%SY_TEXT%%"))
            try check("HTML round-trips title and bytes",try Letter.read(newPage).vow.raw==one.raw)
            for replacement in ["",element+element,element.replacingOccurrences(of:"春日",with:"夏日")] {
                try rejects("missing, duplicate or changed visible title"){_=try Letter.read(original.replacingOccurrences(of:element,with:replacement).data)}
            }
            if let out=ProcessInfo.processInfo.environment["SHIYIN_TITLE_HTML"] {try newPage.write(to:URL(fileURLWithPath:out))}
            if let source=ProcessInfo.processInfo.environment["SHIYIN_WEB_TITLE_HTML"] {
                let imported=try Letter.read(Data(contentsOf:URL(fileURLWithPath:source)))
                try check("Swift reads v2 JS letter",imported.vow.title==custom && imported.vow.text=="同一正文")
            }
        }
        let safe=try SignedVow.sign(text:"<script>这只是正文</script> & %%SY_BY%%\n不改字",by:"甲&乙<甲>",visibility:.link,using:key)
        try check("Safe document name matches web",Letter.filename(sample)=="誓言印章-2026-12-19-誓印示例-016C267FBACF.html")
        let cleanName=Letter.filename(Record(new:safe))
        try check("Clean signer, no content",cleanName.contains("-甲_乙_甲-") && !cleanName.contains("正文"))
        let unsafe=try SignedVow.sign(text:"测试",by:"../:*?<>",visibility:.link,using:key)
        try check("Name stays inside folder",Letter.filename(Record(new:unsafe)).contains("-已署名-"))
        let arrival=Date(timeIntervalSince1970:1_797_690_000)
        var observed=Record(new:safe)
        try check("No unsigned event time",observed.receiptDate==nil)
        try rejects("no arrival without receipt"){try observed.markReceived(arrival,using:key)}
        observed.backup.stamps=Array(sample.backup.stamps.prefix(1))
        try rejects("a different device cannot attest arrival"){try observed.markReceived(arrival,using:Curve25519.Signing.PrivateKey())}
        try observed.markReceived(arrival,using:key)
        let signedCopy=try Record(json:observed.json)
        // Local registration, independent key comparison, and two distinct
        // signatures. A challenge must never be valid as a publication grant.
        let wrongKey=Curve25519.Signing.PrivateKey()
        try SignatureIdentity.checkDevice(key,expected:safe.key)
        try rejects("no possession with another key"){try SignatureIdentity.checkDevice(wrongKey,expected:safe.key)}
        try check("known public key", SignatureIdentity.matches(safe.key.b64,publicKey:safe.key))
        try check("full SHA-256", SignatureIdentity.matches(safe.key.sha256.hex.uppercased(),publicKey:safe.key))
        try check("no short public key", !SignatureIdentity.matches(String(safe.key.sha256.hex.prefix(8)),publicKey:safe.key))
        try check("wrong key is not this signer", !SignatureIdentity.matches(wrongKey.publicKey.rawRepresentation.b64,publicKey:safe.key))
        let request1=try SignerCheck(safe), request2=try SignerCheck(safe)
        let reply1=try SignerCheck.answer(safe,request:request1.request,with:key)
        try check("challenge format and randomness",request1.request.count==71 && request1.request != request2.request && request1.request.hasPrefix("SYQ1."+safe.digest.b64+"."))
        try check("well formed reply",reply1.count==91 && reply1.hasPrefix("SYA1."))
        try rejects("second session will not accept old reply"){try request2.check(reply1)}
        try rejects("wrong private key cannot make reply"){_=try SignerCheck.answer(safe,request:request1.request,with:wrongKey)}
        try rejects("different document, same signing key"){_=try SignerCheck.answer(unsafe,request:request1.request,with:key)}
        try rejects("invalid request length"){_=try SignerCheck.answer(safe,request:request1.request+".",with:key)}
        try rejects("old signature as challenge response"){try request1.check("SYA1."+safe.signature.b64)}
        try request1.check(reply1)
        try check("consumed challenge verdict",!request1.active())
        try rejects("can only confirm once"){try request1.check(reply1)}
        let expired=try SignerCheck(safe)
        try check("no clock rollback after deadline",!expired.active(at:expired.expiry) && !expired.active())
        try check("a past clock invalidates challenge",!request2.active(at:.distantPast))
        let publicShare=try ProgressGrant(signedCopy,with:key)
        try check("app-only grant exactly the same for this record",publicShare.code == (try ProgressGrant(observed,with:key,prior:publicShare.grant)).code)
        try rejects("reject substituted local share grant"){_=try ProgressGrant(observed,with:key,prior:safe.signature.b64)}
        try rejects("reject malformed owner grant"){_=try ProgressGrant(observed,with:key,prior:"bad")}
        try check("link is only an opaque code",publicShare.code.utf8.count==43 && publicShare.url.absoluteString==Record.website+"s#"+publicShare.code)
        try check("no signed bytes or evidence in the URL",![observed.backup.doc,safe.signature.b64,safe.key.b64,safe.id,publicShare.grant,publicShare.stamp].contains(where:{publicShare.url.absoluteString.contains($0)}))
        let parts=publicShare.grant.components(separatedBy:".")
        try check("grant includes a fresh 16-byte nonce",try parts.count==2 && Data(b64:parts[0]).count==16)
        try check("grant has the intended purpose",try key.publicKey.isValidSignature(Data(b64:parts[1]),for:"SHIYIN-SHARE/2\nDocument: \(safe.id)\nNonce: \(parts[0])\n".data))
        try check("different authorizations are unlinkable by URL",try ProgressGrant(observed,with:key).url != publicShare.url)
        let stopped=try publicShare.stopRequest(with:key)
        try check("stopping the link has a separate signature",try key.publicKey.isValidSignature(Data(b64:stopped.stop),for:"SHIYIN-REVOKE/1\nDocument: \(safe.id)\nGrant: \(stopped.grant)\n".data))
        try rejects("only the original key can stop the link"){_=try publicShare.stopRequest(with:wrongKey)}
        try rejects("altered share nonce"){_=try ProgressGrant(observed,with:key,prior:Data.randomBytes(16).b64+"."+parts[1])}
        let earlier=try key.signature(for:"SHIYIN-SHARE/1\nDocument: \(safe.id)\n".data).b64
        let earlierGrant=try ProgressGrant(observed,with:key,prior:earlier)
        try check("pending shares remain valid",earlierGrant.grant==earlier)
        try check("stop request does not include text or raw document",!String(decoding:try JSONEncoder().encode(stopped),as:UTF8.self).contains(publicShare.doc))
        try check("publication cannot count as reply",!SignerCheck.matches(safe,request:request1.request,answer:"SYA1."+parts[1]))
        try rejects("cannot publish using a different key"){_=try ProgressGrant(signedCopy,with:wrongKey)}
        try rejects("no progress link before the first receipt"){_=try ProgressGrant(Record(new:safe),with:key)}
        let jsonShare=String(decoding:try JSONEncoder().encode(publicShare),as:UTF8.self)
        try check("private key never in a grant, answer or request",![jsonShare,reply1,request1.request].contains(where:{$0.contains(key.rawRepresentation.b64)}))
        try check("signed local time survives storage",signedCopy.receiptDate==arrival && signedCopy.vow.raw==safe.raw)
        try check("signed arrival survives JSON",try Record(json:observed.json).receiptDate==arrival)
        try check("signed arrival does not prove mainnet",!Letter.ready(observed,block:nil))
        try rejects("duplicate arrival cannot be silently substituted"){try observed.markReceived(Date(),using:key)}
        try rejects("altered device time"){_=try Record(json:String(decoding:observed.json,as:UTF8.self).replacingOccurrences(of:"t1797690000_",with:"t1797690001_").data)}
        var other=sample.backup
        other.receiptNote=observed.backup.receiptNote
        try rejects("receipt observation is bound to one document"){_=try Record(backup:other)}
        let reader=try String(contentsOf:URL(fileURLWithPath:"Shiyin/Resources/TraceKit.html"),encoding:.utf8)
        try check("trace viewer only embeds a data envelope",reader.components(separatedBy:"%%SY_TRACE%%").count==2 && !reader.contains("%%SY_PACK%%"))
        try check("trace has embedded verifier and no imported script",reader.contains("script-src 'sha256-") && !reader.contains("<script src="))
        let encoded=try Letter.make(Record(new:safe),kit:kit)
        try check("escaped HTML with literal template markers",encoded.range(of:"&lt;script&gt;这只是正文&lt;/script&gt; &amp; %%SY_BY%%".data) != nil && encoded.range(of:"甲&amp;乙&lt;甲&gt;".data) != nil)
        try check("original HTML bytes restore signer",try Letter.read(encoded).vow.raw==safe.raw)
        try check("pending file cannot claim completion",try Letter.read(encoded).backup.proof.isEmpty)
        let src=String(decoding:html,as:UTF8.self)
        for (a,b) in [("去看海","去看山"),("誓印示例","另一个人"),("18:23:54","18:13:54"),("016C267FBACF","116C267FBACF")] {
            try rejects("visible tamper "+a){_=try Letter.read(src.replacingOccurrences(of:a,with:b).data)}
        }
        try rejects("oversized HTML") { _=try Letter.read(Data(repeating:0,count:Letter.maxSize+1)) }
        try rejects("multiple packs") { _=try Letter.read(html+"<meta name=\"shiyin-proof\" content=\"xxx\">".data) }
        try check("import reads no outside scripts",try Letter.read(html+"<script>void(0)</script>".data).vow.raw == v.raw)
        if let out=ProcessInfo.processInfo.environment["SHIYIN_TEST_HTML"] {
            try html.write(to:URL(fileURLWithPath:out))
        }
        if let source=ProcessInfo.processInfo.environment["SHIYIN_WEB_HTML"] {
            let imported=try Letter.read(Data(contentsOf:URL(fileURLWithPath:source)))
            try check("cross-read Web HTML on Swift",imported.vow.digest==sample.vow.digest && imported.backup.proof==sample.backup.proof)
        }
        // The distribution includes one untouched activity export from the
        // signing simulator. The App target never depends on the fixture.
        let folder=ProcessInfo.processInfo.environment["SHIYIN_SIGNED_FIXTURE"] ?? "../示例凭证/签名实测"
        if FileManager.default.fileExists(atPath:folder) || ProcessInfo.processInfo.environment["SHIYIN_SIGNED_FIXTURE"] != nil {
            let dir=URL(fileURLWithPath:folder,isDirectory:true)
            func fixture(_ name:String) throws -> Data {try Data(contentsOf:dir.appendingPathComponent(name))}
            let legacyFilename="誓印-2026-12-20-小树_测试-82E6EE19287E.html"
            let filename="誓言印章-2026-12-20-小树_测试-82E6EE19287E.html"
            let historic="原始导出-1.7/"+legacyFilename
            let both=FileManager.default.fileExists(atPath:dir.appendingPathComponent(historic).path)
            let data=try fixture(both ? historic:legacyFilename)
            try check("1.7 exact iOS share-sheet file",data.sha256.hex=="52b344365979285f75aa95b38e4c0015f81e23ca021bdaf6b67332e84e9f180d")
            let original=try Letter.read(data)
            if both {
                let upgraded=try fixture(filename)
                let newer=try Letter.read(upgraded)
                let rebuilt=try Letter.make(original,kit:kit)
                let previous="原始导出-1.8/"+legacyFilename
                if FileManager.default.fileExists(atPath:dir.appendingPathComponent(previous).path) {
                    let v18=try fixture(previous)
                    try check("1.8 unsigned reader bytes preserved with original signature",v18.sha256.hex=="2a4328932a34fb62d50b1aa209fe9889a3f2183b868509cb020b009d3ac8d368" && (try Letter.read(v18)).vow.raw==original.vow.raw)
                    let v19=try fixture("原始导出-1.9/"+legacyFilename)
                    try check("1.9 archived receipt still authenticates",v19.sha256.hex=="dd33d3e6b455edf6fa7e2430c0bc5377d6d0beb09acd90e0545a416fad30a5db" && (try Letter.read(v19)).vow.raw==original.vow.raw)
                    let v192path="原始导出-1.9.2/"+filename
                    if FileManager.default.fileExists(atPath:dir.appendingPathComponent(v192path).path) {
                        let v192=try fixture(v192path)
                        let old=try Letter.read(v192)
                        try check("1.9.2 archive intact",v192.sha256.hex=="8802b69d4922c546fce4a0a2bd30de48a2e9e506f6861d52b224240f8925785b")
                        try check("2.1 preserves the signed document, receipt and independent proof",
                                  old.vow.raw==newer.vow.raw && old.backup.receiptNote==newer.backup.receiptNote &&
                                  old.backup.proof==newer.backup.proof && old.backup.bitcoinHeader==newer.backup.bitcoinHeader)
                        try check("2.1 reproducible export from 1.9.2 import",try Letter.make(old,kit:kit)==upgraded)
                        let v20path="原始导出-2.0/"+filename
                        if FileManager.default.fileExists(atPath:dir.appendingPathComponent(v20path).path) {
                            let v20=try fixture(v20path)
                            let prior=try Letter.read(v20)
                            try check("2.0 archive unchanged",v20.sha256.hex=="38b3d55fad890df13f9e9177dd81dc6f4d6c11e01ac550c244ad717e4962dbac")
                            try check("no retroactive title on 2.0",prior.vow.title==nil && prior.vow.raw==newer.vow.raw && newer.vow.title==nil)
                            try check("2.1 reproducible export from 2.0 import",try Letter.make(prior,kit:kit)==upgraded)
                        }
                    }
                    try check("Current exported copy uses same signed proof and canonical envelope",upgraded != v19 && upgraded==rebuilt && String(decoding:upgraded,as:UTF8.self).contains("<h1>誓言印章</h1>"))
                    try check("Current preview directs unsupported readers to the oath book",String(decoding:upgraded,as:UTF8.self).contains("「誓言簿」里点「导入凭证」"))
                } else {
                    try check("1.8 archive preserved",upgraded.sha256.hex=="2a4328932a34fb62d50b1aa209fe9889a3f2183b868509cb020b009d3ac8d368")
                }
                try check("Re-export retains signature, receipt, proof and header chain",newer.vow.raw==original.vow.raw && newer.backup.receiptNote==original.backup.receiptNote && newer.backup.stamps==original.backup.stamps && newer.backup.proof==original.backup.proof && newer.backup.bitcoinHeader==original.backup.bitcoinHeader)
                try check("Re-export retains independent timestamp",try Bitcoin.detached(newer)==fixture("sample.txt.ots"))
            }
            let content=original.vow
            try check("1.7 original public signing key",content.key.sha256.hex=="31ad4bb96716a5b0640e9b8afdf4a514038e7111941375024b0695c7042deabe")
            try check("1.7 public identity and text",content.by=="小树（测试）" && content.text=="我发誓，每年春天都和你一起种一棵树。")
            try check("Re-export of 1.7 uses new brand and signed name and ID",Letter.filename(original)==filename)
            try check("1.7 detached signed document",try fixture("sample.txt")==content.raw)
            try check("1.7 standard timestamp",try Bitcoin.detached(original)==fixture("sample.txt.ots"))
            let archived=try Record(json:fixture("sample.json"))
            try check("1.7 signed receipt and proof survive export",archived.vow.raw==content.raw && archived.backup.receiptNote==original.backup.receiptNote && archived.backup.proof==original.backup.proof && archived.backup.bitcoinHeader==original.backup.bitcoinHeader)
            let slips=Bitcoin.pending(original)
            try check("1.7 signed receipt time",original.receiptDate==Date(timeIntervalSince1970:1797710418))
            try check("1.7 one receipt",slips.count==1 && slips.first?.route.steps.count==16)
            let tree=try Bitcoin.Tree(Data(b64:original.backup.proof),digest:content.digest)
            guard let proof=tree.proofs.first,let header=original.backup.bitcoinHeader else {throw Assertion(description:"1.7 missing receipt materials")}
            let rows=try header.validatedRows()
            try check("1.7 six real headers",header.height==980838 && rows.count==6 && rows.last?.id=="0000000000000000000073453fddb0b139cbc22798aedf6516cf9746c352a9c2")
            try check("1.7 transaction and thirteen levels",proof.route.candidate?.txid=="e0da44db2c7fc25320cf26e6144a29f73c1db39a9b6e73be245db5ef6f5de32d" && proof.route.candidate?.levels==13)
            try check("1.7 path to the Merkle root",proof.route.steps.count==82 && proof.readableRoot=="4657e47d2a5de7e79e57d754fea194e0f1c21fb5d4dcd2327f37008b5b15a333")
            let changed=String(decoding:data,as:UTF8.self)
            for (before,after) in [("春天","冬天"),("小树（测试）","他人（测试）")] {
                try rejects("1.7 changed visible field "+before){_=try Letter.read(changed.replacingOccurrences(of:before,with:after).data)}
            }
            var swapped=header
            swapped.successors?.swapAt(1,2)
            try rejects("1.7 out-of-order confirmations"){_=try swapped.validatedRows()}
            try rejects("1.7 receiving key cannot manage link"){_=try ProgressGrant(original,with:wrongKey)}
            try check("1.7 receipt-only check never equals a current mainnet result",!Letter.ready(original,block:nil))
            if CommandLine.arguments.contains("--online") {
                let result=try await Bitcoin.verify(original){ step in
                    if case let .review(report)=step,report.pending==0 {
                        print("REVIEW",report.target.height,"matches",report.matched.count,"disagreed",report.conflicts.count,"unreachable",report.offline,"other",report.other)
                    }
                }
                try check("1.8 mainnet results come from separate allowlisted providers",Set(result.sourceNames).count==result.sources && Set(result.sourceNames).isSubset(of:Set(MainnetReview.Source.allCases.map(\.id))))
                try check("1.7 live agreement on published block",result.complete && result.sources>=2 && result.hash==header.hash && result.height==header.height && result.headerRoot==proof.readableRoot)
                try check("1.7 live agreement on all six headers",Letter.ready(original,block:result))
            }
        }
        // End-to-end fixture exported with the Files picker from the signing
        // simulator. It is optional for a standalone checkout of the iOS folder.
        let titleFolder=ProcessInfo.processInfo.environment["SHIYIN_TITLE_FIXTURE"] ?? "../示例凭证/2.1实测"
        if FileManager.default.fileExists(atPath:titleFolder) || ProcessInfo.processInfo.environment["SHIYIN_TITLE_FIXTURE"] != nil {
            let directory=URL(fileURLWithPath:titleFolder,isDirectory:true)
            func data(_ name:String)throws->Data { try Data(contentsOf:directory.appendingPathComponent(name)) }
            let name="誓言印章-2026-12-25-印章测试-4265B251075D.html"
            let export=try data(name)
            try check("2.1 exact signed iOS export",export.sha256.hex=="522173ead7575762e9e28b3b5356df420d04a5707b08ba9ad100b4a138393641")
            let saved=try Letter.read(export)
            try check("2.1 original digest",saved.id=="4265b251075de0081df0137402111a4f87ddbb04c82e533180eda65334f65dc0")
            try check("2.1 title, text and signer",saved.vow.title=="春日之约" && saved.vow.text=="我愿每年春天种一棵树。" && saved.vow.by=="印章测试")
            try check("2.1 detached original",try data("sample.txt")==saved.vow.raw)
            try check("2.1 single receipt",saved.backup.stamps.count==1 && saved.receiptDate != nil)
            try check("2.1 standard OTS proof",try Bitcoin.detached(saved)==data("sample.txt.ots"))
            try check("2.1 deterministic filename",Letter.filename(saved)==name)
            try check("2.1 full HTML reproducible after import",try Letter.make(saved,kit:kit)==export)
            let tree=try Bitcoin.Tree(Data(b64:saved.backup.proof),digest:saved.vow.digest)
            guard let proof=tree.proofs.first,let head=saved.backup.bitcoinHeader else {throw Assertion(description:"2.1 missing receipt")}
            let rows=try head.validatedRows()
            try check("2.1 transaction from original path",proof.route.candidate?.txid=="24f91ea44b0e907b23b10f0a0f5cdd31e817601aa56d80e5198742639d38d37d")
            try check("2.1 original block",head.height==981536 && head.hash=="000000000000000000004958b30fcd058c554a27fdb5a0e99a1d5880915cc3e8")
            try check("2.1 exact six confirmations",rows.count==6 && rows.last?.id=="00000000000000000001f2e4c0301ea8ea0259c4f2ac3bac42c9a0299eb306bc")
            try check("2.1 cached record needs fresh review before sending",!Letter.ready(saved,block:nil))
            let page=String(decoding:export,as:UTF8.self)
            let heading=" id=\"vow-title\">春日之约</"
            try check("2.1 title appears as visible text",page.contains(heading))
            for (kind,value) in [("renamed"," id=\"vow-title\">夏日之约</"),("missing","</"),("repeated",heading+heading)] {
                try rejects("2.1 "+kind+" visible title") { _=try Letter.read(page.replacingOccurrences(of:heading,with:value).data) }
            }
            if CommandLine.arguments.contains("--online") {
                let result=try await Bitcoin.verify(saved){ step in
                    if case let .review(report)=step,report.pending==0 {
                        print("REVIEW",report.target.height,"matches",report.matched.count,"disagreed",report.conflicts.count,"unreachable",report.offline,"other",report.other)
                    }
                }
                try check("2.1 live agreement on all six headers",Letter.ready(saved,block:result))
                try check("2.1 real mainnet result",result.complete && result.hash==head.hash && result.headerRoot==proof.readableRoot)
            }
        }
        let hidden = try SignedVow.sign(text:"  我发誓\r\n照顾好自己 🌱  ",by:"",visibility:.link,using:key)
        try check("normalized line endings",hidden.text=="我发誓\n照顾好自己 🌱")
        let full = try SignedVow.sign(text:String(repeating:"🌊",count:240),by:String(repeating:"叶",count:20),visibility:.link,using:key)
        try check("240 Unicode scalar limit",try Record(json:Record(new:full).json).vow.raw == full.raw)
        try rejects("reject too-long text"){ try SignedVow.validate(full.text+"超",by:"") }
        try rejects("reject bidi override"){ try SignedVow.validate("a\u{202e}",by:"") }
        try rejects("reject empty vow"){ try SignedVow.validate("   \n ",by:"") }
        try rejects("no raw link as backup"){ _ = try Record(json:publicShare.url.absoluteString.data) }
        try rejects("reject oversized backup") { _ = try Record(json:Data(repeating:0,count:86001)) }
        struct Vector: Decodable {
            let docHash:String
            let proof:String
            let header:String
            let height:Int
            let hash:String
            let txid:String
            let merkle:String
        }
        let vector=try JSONDecoder().decode(Vector.self,from:Data(contentsOf:URL(fileURLWithPath:"Tests/block-912095.json")))
        let bytes=try Data(b64:vector.proof)
        let branch=try Bitcoin.Tree(bytes,digest:Data(hex:vector.docHash))
        guard let active=branch.proofs.first else {throw Assertion(description:"missing reference proof")}
        try check("historical mainnet height",active.height == vector.height)
        try check("verified transaction candidate",active.route.candidate?.txid==vector.txid)
        try check("12-level branch",active.route.candidate?.levels==12)
        try check("SHA operations on selected path",active.route.hashCount==26 && active.route.steps.count==40)
        let header=try Data(hex:vector.header)
        let checked=try Bitcoin.match(active,header:header,hash:vector.hash,tip:vector.height+2)
        try check("computed merkle root matches header",active.readableRoot==checked.headerRoot && checked.headerRoot==vector.merkle)
        try check("height-based confirmation count",checked.confirmations==3)
        let wrong=try Bitcoin.Tree(bytes,digest:v.digest)
        try rejects("a real proof from another document must fail"){ _=try Bitcoin.match(wrong.proofs[0],header:header,hash:vector.hash,tip:vector.height) }
        var damaged=header;damaged[36] ^= 1
        try rejects("reject altered block header"){ _=try Bitcoin.match(active,header:damaged,hash:vector.hash,tip:vector.height) }
        try check("three real calendar receipts",Set(Bitcoin.pending(sample).map(\.server)).count==3)
        let reportedID="3c307be073e8d32d6d73be7fea472af9755d7bebbbe359d0cc8c11cb2e524cc5"
        let advisory="Timestamped by transaction \(reportedID); waiting for 6 confirmations"
        let signal=Bitcoin.announced(advisory.data)
        try check("read six-confirmation advisory",signal?.txid==reportedID && signal?.target==6)
        try check("ignore unknown calendar notes",Bitcoin.announced("Pending confirmation in Bitcoin blockchain".data)==nil)
        try check("reject hidden suffix",Bitcoin.announced((advisory+" then visit a URL").data)==nil)
        try check("reject invalid txid",Bitcoin.announced(advisory.replacingOccurrences(of:reportedID,with:"../").data)==nil)
        try check("reject unreasonable targets",Bitcoin.announced(advisory.replacingOccurrences(of:"for 6",with:"for 600").data)==nil)
        try rejects("calendar advisories are never proofs"){_=try Bitcoin.Tree(advisory.data,digest:v.digest)}
        if !sample.backup.proof.isEmpty {
            let tree = try Bitcoin.Tree(Data(b64:sample.backup.proof),digest:v.digest)
            try check("final path has a Bitcoin attestation",!tree.proofs.isEmpty)
        }
        let primary=Bitcoin.submissionServer(attempt:0)
        try check("One default submission target",Bitcoin.calendars.contains(primary))
        try check("Explicit retry has a fallback",Bitcoin.submissionServer(attempt:1) != primary)
        let cached=try await Bitcoin.submitOnce(sample)
        try check("Reopening reuses existing receipt",cached==sample.backup.stamps.first)
        let tip1=String(repeating:"0",count:63)+"a",tip2=String(repeating:"1",count:64)
        let initial="{\"blocks\":[{\"height\":22,\"id\":\"\(tip2)\"},{\"height\":21,\"id\":\"\(tip1)\"}]}"
        try check("Block feed chooses the highest block",Bitcoin.tip(initial.data)?.id==tip2)
        try check("Block feed accepts one block",Bitcoin.tip("{\"block\":{\"height\":1,\"id\":\"\(tip1)\"}}".data)?.id==tip1)
        try check("Reject oversized notifications",Bitcoin.tip(Data(repeating:0,count:262145))==nil)
        try check("Reject stale notifications",Bitcoin.tip("{\"block\":{\"height\":1,\"id\":\"\(tip1)\",\"stale\":true}}".data)==nil)
        try check("Reject untrusted block ID",Bitcoin.tip("{\"block\":{\"height\":1,\"id\":\"foo\"}}".data)==nil)
        let mined=Bitcoin.Batch(name:"Hidden",txid:reportedID,target:6,confirmations:1,height:980820,hash:nil,sources:["a","b"])
        let unmined=Bitcoin.Batch(name:"Hidden",txid:reportedID,target:6,confirmations:0,height:nil,hash:nil,sources:["a","b"])
        let threshold=Bitcoin.Batch(name:"Hidden",txid:reportedID,target:6,confirmations:6,height:980820,hash:nil,sources:["a","b"])
        let oversized=Bitcoin.Batch(name:"Hidden",txid:reportedID,target:Int.max,confirmations:1,height:980820,hash:nil,sources:["a","b"])
        let batch=Bitcoin.Batch(name:"Hidden",txid:reportedID,target:6,confirmations:9,height:980788,hash:nil,sources:["a","b"])
        try check("No remaining-block count on an unmined batch",unmined.outstanding==nil && unmined.shortProgress=="等待比特币收录")
        try check("Bound the meter size",oversized.outstanding==nil)
        try check("Countdown starts at the inclusion block",mined.outstanding==5 && mined.confirmedLabel=="已确认 1 / 6")
        try check("Book and detail agree",mined.shortProgress=="比特币确认 1/6")
        try check("Count at the target is not a proof",threshold.outstanding==0 && threshold.shortProgress=="等待完整证明")
        try check("Never display an overfilled fraction",batch.outstanding==0 && batch.confirmedLabel=="9 次确认")
        func present(receipt:Bool=true,attached:Bool=false,sending:Bool=false,checking:Bool=false,
                     failed:Bool=false,network:Bool=false,path:Bitcoin.Proof?=nil,block:Bitcoin.Block?=nil,advice:Bitcoin.Batch?=nil)->Bitcoin.Presentation {
            Bitcoin.Presentation(hasReceipt:receipt,attached:attached,sending:sending,checking:checking,canRetry:true,failed:failed,
              unreachable:network,path:path,block:block,batch:advice)
        }
        try check("No receipt is not submitted",present(receipt:false).phase == .absent)
        try check("Signed file exists before reply",present(receipt:false,sending:true).phase == .send)
        try check("Receipt alone has one completed step",present().marks == [.done,.waiting,.later])
        try check("Offline waiting is explicit",present(network:true).phase == .unclear)
        try check("An advisory with nine confirmations is still pending",present(advice:batch).marks == [.done,.waiting,.later])
        try check("Threshold is a wait for a proof",present(advice:threshold).headline=="等待完整证明" && present(advice:threshold).marks == [.done,.waiting,.later])
        try check("No calendar names rendered",!present(advice:batch).note.contains("Hidden"))
        typealias Trail=Bitcoin.Confirmations
        let sixJSON=try Data(contentsOf:URL(fileURLWithPath:"Tests/confirmation-headers.json"))
        let six=try JSONDecoder().decode([Trail.HeaderInfo].self,from:sixJSON)
        guard let first=six.last,let unknown=Trail(present()),let initialTx=Trail(present(advice:unmined)) else {throw Assertion(description:"missing confirmation trail")}
        try check("Six headers carry their actual hashes",six.count==6 && six.allSatisfy{$0.valid})
        try check("Pending receipt without a reported transaction explains the missing depth",present().stages[1].detail.contains("暂时无法显示确认次数") && !present().stages[1].detail.contains("0 / 6"))
        try check("No confirmation numbers when the index is unknown",unknown.count==nil && unknown.rows.allSatisfy{!$0.known && !$0.reached && $0.height==nil})
        try check("An unmined transaction waits for block one",initialTx.count==0 && initialTx.rows.first?.pending==true && initialTx.next==nil)
        try check("No confirmation panel if proof verification failed",Trail(present(failed:true))==nil)
        func snapshot(_ depth:Int)->Bitcoin.Batch {
            Bitcoin.Batch(name:"Hidden",txid:reportedID,target:6,confirmations:depth,height:first.height,hash:first.id,sources:["a","b"])
        }
        for depth in 1...6 {
            guard let plan=Trail(present(advice:snapshot(depth))) else {throw Assertion(description:"missing batch")}
            let values=plan.checked(Array(six.suffix(depth)))
            try check("Marker count \(depth)",plan.rows.filter{$0.reached}.count==depth && plan.rows.filter{$0.pending}.count==(depth<6 ? 1:0))
            try check("Heights count from inclusion \(depth)",plan.rows.compactMap{$0.height}==six.map{$0.height}.reversed())
            try check("Next height \(depth)",plan.next==(depth<6 ? first.height+depth:nil))
            try check("Visible times only for mined blocks \(depth)",values?.count==depth && values?.first?.id==first.id && values?.last?.id==six[6-depth].id)
            try check("Progress is never a finished proof \(depth)",present(advice:snapshot(depth)).phase == .batch)
        }
        guard let finalTrail=Trail(present(advice:snapshot(125))) else {throw Assertion(description:"missing trail")}
        try check("Only first six shown, real depth retained",finalTrail.reached==6 && finalTrail.count==125 && finalTrail.status=="已确认 6 / 6" && finalTrail.caption.contains("125"))
        guard let path=try Bitcoin.Tree(Data(b64:sample.backup.proof),digest:v.digest).proofs.first,
              let raw=first.raw,let sixRows=finalTrail.checked(six) else {throw Assertion(description:"missing real sample proof")}
        var verified=try Bitcoin.match(path,header:raw,hash:first.id,tip:first.height+5)
        verified.sources=2
        verified.successors=sixRows.dropFirst().map{$0.raw.hex}
        var packaged=sample
        packaged.backup.proof=verified.proof.b64
        let attachment=LetterHeader(verified)
        packaged.backup.bitcoinHeader=attachment
        typealias Review=MainnetReview
        let target=try Review.Target(attachment)
        let providers=Review.Source.allCases
        let h=target.height,z=target.hash,prior=target.previous
        try check("Review reference is number six",target.height==first.height+5 && z==sixRows[5].id && prior==sixRows[4].id)
        let urls=providers.compactMap{$0.url(height:h)}
        try check("Five different hosts",Set(urls.compactMap(\.host)).count==5 && urls.count==5)
        try check("Public height only, no signature or record",urls.allSatisfy{
            $0.scheme=="https" && $0.path.hasSuffix(String(h)) && !$0.absoluteString.contains(v.id) && !$0.absoluteString.contains(z)
        })
        try check("Out-of-range heights rejected",providers.allSatisfy{$0.url(height:0)==nil && $0.url(height:10_000_001)==nil})
        for source in providers {
            func parse(_ data:String)->Review.State { Review.parse(data.data,from:source,target:target).state }
            let value:String
            switch source {
            case .blockchain: value=#"[{"height":\#(h),"hash":"\#(prior)","mainchain":false},{"height":\#(h),"hash":"\#(z)","mainchain":true,"previous":"\#(prior)"}]"#
            case .cypher:value=#"{"chain":"BTC.main","height":\#(h),"hash":"\#(z)","prev_block":"\#(prior)"}"#
            default:value=z.uppercased()+"\n"
            }
            try check("Review reads "+source.name,parse(value) == .match)
            try check("Review detects conflicting "+source.name,parse(value.replacingOccurrences(of:z,with:prior,options:.caseInsensitive)) == .mismatch)
            try check("Non-record from "+source.name,parse("<html>temporary response</html>") == .invalid && parse("") == .invalid)
            try check("Bounded record from "+source.name,parse(String(repeating:" ",count:8193)+value) == .invalid)
            if source == .blockchain || source == .cypher {
                try check("Wrong height from "+source.name,parse(value.replacingOccurrences(of:String(h),with:String(h-1))) == .height)
                try check("Wrong previous block from "+source.name,parse(value.replacingOccurrences(of:prior,with:z)) == .different)
            }
            if source == .cypher {
                try check("No testnet votes",parse(value.replacingOccurrences(of:"BTC.main",with:"BTC.test3")) == .invalid)
            }
        }
        let outcomes:[Review.State]=[.match,.mismatch,.offline,.invalid]
        var consistent=true
        for mask in 0..<1024 {
            var report=Review.Report(target)
            let chosen=(0..<5).map{outcomes[(mask>>($0*2))&3]}
            for (i,s) in providers.enumerated() {
                let state=chosen[i]
                report.add(Review.Reply(s,state,state == .match ? z:state == .mismatch ? prior:nil))
                if i<4 && report.passed {consistent=false}
            }
            let good=chosen.filter{$0 == .match}.count,bad=chosen.filter{$0 == .mismatch}.count
            let ok=good>=2 && bad==0
            if report.passed != ok || report.found != good+bad || report.conflicts.count != bad ||
                report.offline != chosen.filter({$0 == .offline}).count ||
                report.other != chosen.filter({$0 == .invalid}).count {consistent=false}
        }
        try check("All 1024 combinations include the last source, reject any conflict and tolerate up to three outages",consistent)
        var duplicate=Review.Report(target)
        for _ in 0..<5 {duplicate.add(.init(.mempool,.match,z))}
        try check("Duplicate results count once",!duplicate.passed && duplicate.pending==4 && duplicate.matched.count==1)
        let late=await Review.run(target,query:{ source,t in
            if source == .cypher {
                try? await Task.sleep(nanoseconds:25_000_000)
                return .init(source,.mismatch,t.previous)
            }
            return .init(source,.match,t.hash)
        })
        try rejects("One conflicting reply blocks four matching answers"){try late.requireAgreement()}
        try check("The conflicting source is retained",late.matched.count==4 && late.conflicts.first?.source == .cypher && late.found==5)
        let fresh=await Review.run(target,query:{ source,t in
            switch source {
            case .btcscan,.blockchain:return .init(source,.match,t.hash)
            default:return .init(source,.timeout)
            }
        })
        try fresh.requireAgreement()
        try check("Three timeouts including both original sources can still verify",fresh.offline==3 && fresh.found==2 && fresh.passed)
        let down=await Review.run(target,query:{provider,_ in .init(provider,.offline)})
        try rejects("Zero sources cannot verify"){try down.requireAgreement()}
        try check("Offline preserves distinct results",down.offline==5 && down.matched.isEmpty && down.conflicts.isEmpty)
        let one=await Review.run(target,query:{source,t in
            source == .blockchain ? .init(source,.match,t.hash):.init(source,.limited)
        })
        try rejects("Only one response cannot cross-check"){try one.requireAgreement()}
        try check("Rate limit is not a hash discrepancy",one.offline==0 && one.other==4 && one.conflicts.isEmpty)
        try check("Receipt precedes Bitcoin and file",present().stages.map(\.title)==["OpenTimestamps","比特币记录","离线凭证"])
        try check("No export for an advisory or receipt",!Letter.ready(packaged,block:nil) && present(advice:threshold).stages.last?.status=="待生成")
        try check("Full file requires six matching headers and proof",Letter.ready(packaged,block:verified))
        try check("Native HTML has all six checks",try Letter.read(Letter.make(packaged,block:verified,kit:kit)).backup.bitcoinHeader?.validatedRows()==sixRows)
        let local=Bitcoin.Presentation(hasReceipt:true,attached:true,sending:false,checking:false,canRetry:false,failed:false,unreachable:false,path:nil,block:nil,batch:nil,local:attachment)
        try check("Local success is separate from current mainnet",local.phase == .local && local.headline=="离线核验通过" && local.stages.last?.status=="离线通过")
        try check("Offline time and depth come from embedded bytes",await Trail(local)?.times()==sixRows)
        try check("No receipt or cached flag can supply an online result",local.block==nil && local.note.contains("尚未联网"))
        func summary(_ state:Bitcoin.Presentation,_ original:Bool=true,_ inBook:Bool=true,
                     preview:Bool=false,export:Bool=false,locked:Bool=false,checking:Bool=false,saved:Bool=false,example:Bool=false) -> ReceiptState {
            ReceiptState.current(state,original:original,inBook:inBook,example:example,
                                 preview:preview,export:export,retry:original && inBook,
                                 locked:locked,checking:checking,saved:saved)
        }
        try check("Progress is not an instruction to sign again",summary(present()).action == .none)
        try check("Submit in progress has no second submission",summary(present(receipt:false,sending:true)).action == .none)
        try check("Owner can retry submission without resigning",summary(present(receipt:false)).action == .retry)
        try check("Receiving a document never resubmits a receipt",summary(present(receipt:false),false,false).action == .keep)
        try check("An advisory with nine confirmations cannot offer export",summary(present(advice:batch)).action == .none)
        try check("Show the actual observed number of confirmations",summary(present(advice:batch)).progress.contains("9 次"))
        try check("Network failure only suggests read-only refresh",summary(present(network:true)).action == .refresh)
        try check("A signed receipt is distinct from mainnet completion",summary(present()).progress=="已收到回执")
        try check("Valid owner can save completed file",summary(local,preview:true,export:true).action == .save)
        try check("Saving changes copy only on confirmation",summary(local,preview:true,export:true,saved:true).title.contains("文件"))
        try check("Local only reader cannot export",summary(local,false,false,preview:true).action == .keep)
        try check("Book reader cannot claim ownership",summary(local,false,true,preview:true).action == .none)
        try check("Existing full file cannot be sent during a recheck",summary(local,preview:true,checking:true).action == .none)
        let demoSummary=summary(local,false,false,preview:true,example:true)
        try check("Never assign ownership to an example",demoSummary.message.contains("示例") && demoSummary.action == .keep)
        try check("A restored document needs online approval before re-export",summary(local,preview:true,export:false).action == .authorize)
        try check("Local conflict stops sharing even with complete attachment",summary(local,preview:true,export:true,locked:true).action == .review)
        try check("Failure overrides even a previously complete display",summary(present(failed:true),preview:true,export:true).tone == .danger)
        guard let warning=ReviewWarning.next(nil,report:late,verified:false) else {throw Assertion(description:"Conflict marker missing")}
        try check("Conflict marker is bound to this block",warning.applies(to:attachment) && !warning.applies(to:nil))
        try check("A marker roundtrips without storing a private key",try JSONDecoder().decode(ReviewWarning.self,from:JSONEncoder().encode(warning))==warning)
        try check("Timeout must not erase a prior conflict",ReviewWarning.next(warning,report:down,verified:false)==warning)
        try check("One service cannot erase a prior conflict",ReviewWarning.next(warning,report:one,verified:false)==warning)
        try check("An unverified response cannot clear a previous conflict",ReviewWarning.next(warning,report:fresh,verified:false)==warning)
        try check("Only a fully verified retry clears the warning",ReviewWarning.next(warning,report:fresh,verified:true)==nil)
        var tooSoon=verified;tooSoon.confirmations=5
        try check("No export on fifth confirmation",!Letter.ready(packaged,block:tooSoon))
        tooSoon=verified;tooSoon.sources=1
        try check("No export on single source",!Letter.ready(packaged,block:tooSoon))
        tooSoon=verified;tooSoon.successors=nil
        try check("No export if block collection incomplete",!Letter.ready(packaged,block:tooSoon))
        for pos in 0..<5 {
            var changed=sixRows[pos+1].raw;changed[79]^=1
            var broken=attachment;broken.successors?[pos]=changed.hex
            var fake=packaged.backup;fake.bitcoinHeader=broken
            try rejects("Reject altered successor \(pos+1)"){_=try Record(backup:fake)}
        }
        var swapped=attachment;swapped.successors?.swapAt(1,2)
        try rejects("Reject swapped real successors"){_=try swapped.validatedRows()}
        var truncated=attachment;truncated.successors?.removeLast()
        try rejects("Reject truncated attachment"){_=try truncated.validatedRows()}
        var pendingCopy=sample;pendingCopy.backup.proof="";pendingCopy.backup.bitcoinHeader=nil
        pendingCopy.backup.stamps=[sample.backup.stamps[0]]
        let reopened=try Record(json:pendingCopy.json)
        try check("Pending copy retains one receipt without a status",reopened.id==sample.id && reopened.backup.stamps==pendingCopy.backup.stamps && reopened.backup.proof.isEmpty && reopened.backup.bitcoinHeader==nil)
        try check("Later proof never hides the signed time",try Letter.date(packaged.vow.created)==Letter.date(reopened.vow.created))
        let changedTimes=String(decoding:sixJSON,as:UTF8.self).replacingOccurrences(of:String(six[1].timestamp),with:String(six[1].timestamp+1))
        let altered=try JSONDecoder().decode([Trail.HeaderInfo].self,from:changedTimes.data)
        try check("Incorrect time rejected",finalTrail.checked(altered)==nil)
        try check("Discontinuous heights rejected",finalTrail.checked(six.reversed())==nil)
        try check("Missing headers rejected",finalTrail.checked(Array(six.dropFirst()))==nil)
        try check("Reorg reduces confirmed rows",Trail(present(advice:snapshot(3)))?.rows[4].reached==false)

        try check("An attached path is not an online result",present(attached:true,path:active).phase == .offline)
        try check("A proof is re-checked",present(checking:true,path:active).phase == .verify)
        var live=try Bitcoin.match(active,header:Data(hex:vector.header),hash:vector.hash,tip:active.height+5)
        try check("One provider cannot complete verification",present(path:active,block:live).phase == .confirming)
        live.sources=2;live.confirmations=5
        try check("Five confirmations are not final",present(path:active,block:live).phase == .confirming)
        live.confirmations=6
        try check("Two sources and six confirmations",present(path:active,block:live).marks == [.done,.done,.done])
        try check("Mismatch overrides prior success",present(failed:true,path:active,block:live).phase == .bad)
        if CommandLine.arguments.contains("--online") {
            let oldBlock=try await Bitcoin.verifyBlock(active)
            try check("real past mainnet block",oldBlock.hash==vector.hash && oldBlock.headerRoot==active.readableRoot)
            try check("indexed transaction belongs to same mainnet block",oldBlock.txid==vector.txid)
            do {
                let block = try await Bitcoin.verify(sample) { step in
                    if case let .batch(b)=step {print(b.name,b.label,b.height ?? 0,b.sources)}
                }
                try check("Bitcoin header and merkle root",block.sources>=1)
                var updated=sample
                updated.backup.proof=block.proof.b64
                let withHeader=try Letter.make(updated,block:block,kit:kit)
                let imported=try Letter.read(withHeader)
                try check("HTML verifies real mainnet header",imported.backup.bitcoinHeader?.hash==block.hash)
                if let out=ProcessInfo.processInfo.environment["SHIYIN_TEST_HTML"] {
                    try withHeader.write(to:URL(fileURLWithPath:out))
                }
                let badHeader=block.header.hex
                var tampered=String(decoding:try imported.json,as:UTF8.self)
                tampered=tampered.replacingOccurrences(of:badHeader,with:String(repeating:"0",count:160))
                try rejects("attached header tamper"){_=try Record(json:tampered.data)}
                print("Bitcoin",block.height,block.hash,block.time)
            } catch VowError.pending { print("Pending Bitcoin calendar receipt") }
        }
        print(total,"checks passed")
    }
}
