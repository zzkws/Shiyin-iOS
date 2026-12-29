import SwiftUI
import UIKit

struct SignerCheckSheet:View {
    @ObservedObject var model:ReceiptModel
    private var vow:SignedVow {model.record.vow}
    private var canRespond:Bool {model.ownsSigningKey && !model.invalidProof}
    private var keyName:String {model.profile?.name ?? "原签名密钥"}
    @State private var working=false
    @State private var claimProblem=""
    @State private var trustedKey=""
    @State private var keyResult:Bool?
    @State private var reply=false
    @State private var matched=false
    @State private var session:SignerCheck?
    @State private var inbound=""
    @State private var outbound=""
    @State private var notice=""
    @State private var tone=Palette.muted
    @State private var signing=false
    private enum Field:Hashable {case known,code}
    @FocusState private var editing:Field?

    var body:some View {
        SheetFrame(title:"签名详情") {
            VStack(alignment:.leading,spacing:9) {
                Label("签名有效",systemImage:"checkmark.seal.fill")
                    .foregroundStyle(Palette.good).font(.body.weight(.semibold))
                if let title=vow.title {
                    Text(verbatim:title).font(Palette.title(23)).fixedSize(horizontal:false,vertical:true)
                        .accessibilityAddTraits(.isHeader)
                }
                Text(verbatim:vow.text).font(Palette.title(20,bold:vow.title == nil)).fixedSize(horizontal:false,vertical:true)
                let name=Text(verbatim:vow.displayBy).fontWeight(.medium).fixedSize(horizontal:false,vertical:true)
                AdaptiveLine(gap:12,rowGap:5) {
                    Text("发誓人").noteText()
                    name
                }
                Text("署名由发誓人填写，真实身份需另行确认。").noteText()
                if canRespond {
                    Divider()
                    Label {Text(verbatim:keyName+"　·　"+vow.key.sha256.hex.prefix(8).uppercased())}
                        icon:{Image(systemName:"key.horizontal")}
                        .font(.subheadline.weight(.medium)).fixedSize(horizontal:false,vertical:true)
                        .accessibilityIdentifier("original-signing-key")
                }
            }.padding(16).background(Palette.soft.opacity(0.68),in:RoundedRectangle(cornerRadius:12))
            if canRespond {
                if !reply {claimPanel;Divider()}
                DisclosureGroup(isExpanded:$reply) {
                    VStack(alignment:.leading,spacing:12) { respond }.padding(.top,10)
                } label: {Text("回应对方的核对码").frame(minHeight:46)}
                .onChange(of:reply){reset()}
            } else {
                ask
            }
            if !notice.isEmpty {
                Text(verbatim:notice).font(.callout.weight(.medium)).foregroundStyle(tone)
                    .fixedSize(horizontal:false,vertical:true).padding(13).frame(maxWidth:.infinity,alignment:.leading)
                    .background(tone.opacity(0.07),in:RoundedRectangle(cornerRadius:10))
                    .accessibilityIdentifier("signer-check-status")
            }
            if !canRespond && (session != nil || matched) {
                Button(matched ? "再次核对":"重新生成核对码"){begin()}.buttonStyle(QuietButton())
            }
            Divider()
            DisclosureGroup {
                VStack(alignment:.leading,spacing:10) {
                    Text("公钥指纹 · SHA-256").noteText()
                    Text(verbatim:vow.key.sha256.hex).font(.system(.caption,design:.monospaced))
                        .textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                    Text("从你信任的渠道取得对方的公钥，对照原件里的签名公钥。").noteText()
                    TextField("粘贴公钥或完整公钥指纹",text:$trustedKey,axis:.vertical)
                        .lineLimit(2...4).autocorrectionDisabled().textInputAutocapitalization(.never)
                        .keyboardType(.asciiCapable).font(.system(.body,design:.monospaced))
                        .padding(12).background(Palette.paper,in:RoundedRectangle(cornerRadius:9))
                        .overlay(RoundedRectangle(cornerRadius:9).stroke(Palette.rule))
                        .focused($editing,equals:.known)
                        .accessibilityLabel("已知公钥")
                        .onChange(of:trustedKey){
                            keyResult=nil
                            if trustedKey.utf8.count>256 {trustedKey=String(trustedKey.prefix(130))}
                        }
                    Button("比对公钥") {
                        editing=nil
                        keyResult=SignatureIdentity.matches(trustedKey,publicKey:vow.key)
                    }.buttonStyle(LineButton()).disabled(trustedKey.cleaned.isEmpty)
                    if let match=keyResult {
                        Text(match ? "公钥一致，原件签名有效。":"公钥不匹配，请核对来源和完整内容。")
                            .font(.callout.weight(.medium)).foregroundStyle(match ? Palette.good:Palette.red)
                            .fixedSize(horizontal:false,vertical:true)
                    }
                }.padding(.top,8)
            } label:{Text("核对已知公钥").frame(minHeight:46)}
            .font(.callout.weight(.medium))
            if canRespond {
                Text("私钥始终留在本机。向别人证明时，只需发回这一次的回应码。").noteText()
            }
        }
        .toolbar {
            ToolbarItemGroup(placement:.keyboard) {
                Spacer()
                Button("完成"){editing=nil}
            }
        }
        .sensoryFeedback(.success,trigger:matched){_,value in value}
        .task(id:session?.request){
            guard let current=session else {return}
            do {try await Task.sleep(for:.seconds(300))}catch{return}
            if current === session && !current.active(){
                session=nil;inbound="";status(SignerCheck.expired.localizedDescription,Palette.red)
            }
        }
        .onDisappear {reset();trustedKey="";keyResult=nil}
        .alert("用这台设备签名回应？",isPresented:$signing) {
            Button("确认签名") {sign()}
            Button("取消",role:.cancel){}
        }message:{
            Text("只用于核对「\(vow.displayBy)」签署的这份誓言。不会修改原件或发起交易。")
        }
    }
    @ViewBuilder private var claimPanel:some View {
        if model.claimed {
            VStack(alignment:.leading,spacing:7) {
                Label("认领成功",systemImage:"checkmark.circle.fill")
                    .font(.body.weight(.semibold)).foregroundStyle(Palette.good)
                Text("本机刚用原私钥签名，已通过这份誓言的公钥核验。").noteText()
                Text("本次结果只在当前页面显示。").font(.footnote).foregroundStyle(Palette.muted)
            }.padding(15).frame(maxWidth:.infinity,alignment:.leading)
                .background(Palette.good.opacity(0.07),in:RoundedRectangle(cornerRadius:12))
        } else {
            Text("签署已经完成。需要认领时，可用本机的原密钥再次核对，不会改动原件。").noteText()
        }
        if !claimProblem.isEmpty {Text(verbatim:claimProblem).font(.callout).foregroundStyle(Palette.red)}
        if !model.claimed {
            Button {claim()} label: {
                Label(working ? "正在核对…":"认领这份誓言",systemImage:"signature")
            }.buttonStyle(RedButton(compact:true)).disabled(working)
        }
    }
    private func claim(){
        guard !working else{return}
        working=true;claimProblem=""
        Task {
            defer{working=false}
            do {try await model.claim()}
            catch {claimProblem=error.localizedDescription}
        }
    }
    private func reset(){editing=nil;matched=false;session=nil;inbound="";outbound="";notice="";signing=false}
    private func status(_ text:String,_ color:Color){notice=text;tone=color}
    private func input(_ label:String,_ prompt:String)->some View {
        VStack(alignment:.leading,spacing:8){
            Text(label).font(.subheadline.weight(.medium))
            TextField(prompt,text:$inbound,axis:.vertical)
                .lineLimit(2...6).autocorrectionDisabled().textInputAutocapitalization(.never)
                .keyboardType(.asciiCapable).font(.system(.body,design:.monospaced))
                .focused($editing,equals:.code).padding(12)
                .background(Palette.paper,in:RoundedRectangle(cornerRadius:9))
                .overlay(RoundedRectangle(cornerRadius:9).stroke(Palette.rule))
                .accessibilityLabel(label)
                .onChange(of:inbound) {
                    if inbound.utf8.count>256 {inbound=String(inbound.prefix(130))}
                    notice="";outbound=""
                }
        }
    }
    private func copyable(_ code:String,_ name:String)->some View {
        VStack(alignment:.leading,spacing:10){
            Text(verbatim:code).font(.system(.footnote,design:.monospaced)).textSelection(.enabled)
                .fixedSize(horizontal:false,vertical:true).padding(13)
                .frame(maxWidth:.infinity,alignment:.leading)
                .background(Palette.soft,in:RoundedRectangle(cornerRadius:9))
            Button {
                UIPasteboard.general.setItems([["public.utf8-plain-text":code]],
                    options:[.localOnly:true,.expirationDate:Date().addingTimeInterval(300)])
                status(name+"已复制。",Palette.good)
            } label:{ Label("复制"+name,systemImage:"doc.on.doc") }.buttonStyle(LineButton())
        }
    }
    private func begin() {
        reset()
        do {session=try SignerCheck(vow)}
        catch {status("暂时无法生成核对码，请重试。",Palette.red)}
    }
    @ViewBuilder private var ask:some View {
        if let session {
            Text("① 把核对码发给对方").font(.subheadline.weight(.medium))
            copyable(session.request,"核对码")
            Text("请对方在签署时的设备上打开这份誓言，轻点署名，选择「回应对方的核对码」。").noteText()
            Text("核对码 5 分钟内有效。请保持本页打开，生成新码会让旧码失效。").noteText()
            input("② 粘贴对方的回应码","SYA1. 开头")
            Button("核对回应"){verify()}.buttonStyle(RedButton(compact:true)).disabled(inbound.cleaned.isEmpty)
        } else if !matched {
            Text("想确认对方还能使用这份誓言的签名密钥？把一次性核对码发给对方，请对方签名回应。").noteText()
            Button("生成核对码"){begin()}.buttonStyle(RedButton(compact:true))
        }
    }
    @ViewBuilder private var respond:some View {
        if outbound.isEmpty {
            Text("请只回应你认识的人。对方会用回应码核对你的签名。").noteText()
            input("对方发来的核对码","SYQ1. 开头")
            Button(working ? "正在签名…":"签名并生成回应码"){editing=nil;signing=true}
                .buttonStyle(RedButton(compact:true)).disabled(inbound.cleaned.isEmpty || working)
        } else {
            Label("回应码已生成",systemImage:"checkmark.circle.fill")
                .font(.body.weight(.semibold)).foregroundStyle(Palette.good)
            Text("把这段回应码发回给提出核对的人。").noteText()
            copyable(outbound,"回应码")
            Button("回应另一条核对码"){reset()}.buttonStyle(QuietButton())
        }
    }
    private func verify(){
        editing=nil
        guard let current=session else {return}
        do {
            try current.check(inbound)
            session=nil;matched=true
            status("核对通过。对方刚用签署这份誓言的原密钥作了回应。本次核对码已失效。",Palette.good)
        }catch{
            if !current.active(){session=nil}
            status(error.localizedDescription,Palette.red)
        }
    }
    private func sign(){
        guard !working,canRespond else{return}
        let query=inbound
        working=true
        Task {
            defer{working=false}
            do {
                let result=try await SigningService.shared.reply(vow,to:query)
                guard reply,query==inbound else{return}
                outbound=result
                notice=""
            } catch {outbound="";status(error.localizedDescription,Palette.red)}
        }
    }
}
