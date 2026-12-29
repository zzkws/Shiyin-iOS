import SwiftUI
import UniformTypeIdentifiers

struct ReceiptView: View {
    @ObservedObject var model:ReceiptModel
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.verticalSizeClass) private var verticalSize
    @Environment(\.scenePhase) private var phase
    @State private var sheet:Modal?
    @State private var preview=false
    @State private var saved=false
    @State private var stamping:Bool
    init(model:ReceiptModel) {
        self.model=model
        _stamping=State(initialValue:!model.justSigned || model.playedSeal)
    }
    @State private var appeared=false
    @State private var storedGrant=false
    @State private var stopping=false
    @State private var removing=false
    @State private var exportChoice=false
    @State private var exported=false
    @State private var file:FilePayload?
    @State private var contentType:UTType = .json
    @State private var filename=""
    private enum Modal:String,Identifiable {
        case proof,review,signer,share
        var id: String {rawValue}
    }
    private var r:Record {model.record}
    private var canManageLink:Bool {model.isOwner && storedGrant}
    private var state:ReceiptState {model.summary(saved:saved)}
    private var statusFirst:Bool { size.isAccessibilitySize || verticalSize == .compact }
    private var showMore:Bool {
        model.origin == .mine || (!model.hasSix && model.hasLocator && state.action != .refresh)
        || (state.action != .keep && !model.invalidProof && model.bookNotice==nil)
    }
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:18) {
                // With large type or a short landscape window a single
                // signed paragraph can push even the verdict offscreen.
                if statusFirst {
                    status
                    original
                    VStack(spacing:0) { details(state) }
                        .padding(.horizontal,20).padding(.vertical,10).letter(false)
                } else {
                    original
                    status
                }
                if stopping {ProgressView("正在停用链接…")}
            }
            .padding(.horizontal,17).padding(.top,12).padding(.bottom,26)
            .frame(maxWidth:680).frame(maxWidth:.infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .foregroundStyle(Palette.ink).background {Desk()}
        .navigationBarTitleDisplayMode(.inline)
        .navigationTitle(model.origin.label)
        .toolbar(.visible,for:.navigationBar)
        .toolbar {
            ToolbarItemGroup(placement:.topBarTrailing) {
                if model.canOfferLink || model.canExportHTML || canManageLink {
                    Button {sheet = .share} label:{Image(systemName:"square.and.arrow.up").frame(minWidth:34,minHeight:44)}
                        .accessibilityLabel("分享").disabled(stopping)
                }
                if showMore {more}
            }
        }
        .onAppear(perform:arrive)
        .sensoryFeedback(.success,trigger:stamping) {_,fresh in fresh}
        .task(id:phase == .active && model.bitcoinPending && !preview) {
            if phase == .active && model.bitcoinPending && !preview {await model.listenForBlocks()}
        }
        .task(id:phase) {
            guard phase == .active else {return}
            while !Task.isCancelled {
                do {try await Task.sleep(nanoseconds:90_000_000_000)} catch {return}
                if !Task.isCancelled && model.shouldPoll {model.refreshIfNeeded()}
            }
        }
        .fullScreenCover(isPresented:$preview) { LetterViewer(model:model) }
        .sheet(item:$sheet) { which in
            switch which {
            case .signer: SignerCheckSheet(model:model)
            case .proof: ProofSheet(model:model)
            case .review: ReviewSheet(model:model)
            case .share: SharingSheet(model:model,storedGrant:$storedGrant)
            }
        }
        .alert(item:$model.note) { issue in
            Alert(title:Text(issue.title),message:Text(verbatim:issue.detail),dismissButton:.default(Text("好")))
        }
        .sensoryFeedback(.success,trigger:model.bookNotice){_,value in value != nil}
        .alert("从本机移除这份誓言？",isPresented:$removing) {
            if canManageLink {
                Button("移除并停用链接",role:.destructive){revokeAndRemove()}
            }
            Button(canManageLink ? "移除但保留链接":"仅从本机移除",role:.destructive){model.remove()}
            Button("取消",role:.cancel){}
        } message:{
            Text(canManageLink ?
                 "请先保存原件。保留链接后，别人仍可查看誓言，你将无法再停用链接。":
                 "移除后，无法从比特币找回原文。请先确认这份誓言已另行保存。")
        }
        .confirmationDialog("导出备份",isPresented:$exportChoice,titleVisibility:.visible) {
            Button("完整备份 (.json)"){export(.json)}
            Button("签名原件 (.txt)"){export(.plainText)}
            if model.hasLocator {Button("时间证明 (.ots)"){export(.data)}}
            Button("取消",role:.cancel){}
        } message:{Text("可在另一台设备导入完整备份。签名原件和时间证明可交给 OpenTimestamps 独立核验。备份不含私钥。")}
        .fileExporter(isPresented:$exported,document:file,contentType:contentType,defaultFilename:filename){ result in
            switch result {
            case .success:
                if contentType == .html {saved=true}
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError {model.note=AppIssue("未能保存文件",error.localizedDescription)}
            }
            file=nil
        }
        // Preserve the system's destructive role. Brand red on every button
        // would make Cancel look like another way to remove the original.
        .tint(Palette.ink)
    }
    private func arrive() {
        storedGrant=ShareAccess.hasGrant(r)
        model.refreshIfNeeded()
        guard !appeared else {return}
        appeared=true
        if model.justSigned && !model.playedSeal {
            model.playedSeal=true
            withAnimation(reduce ? nil:.spring(response:0.42,dampingFraction:0.70)){stamping=true}
        }
        if model.showLetterOnArrival && model.canPreviewHTML {
            model.showLetterOnArrival=false;preview=true
        }
    }
    private var original:some View {
        VStack(alignment:.leading,spacing:20) {
            if let date=ISO8601DateFormatter().date(from:r.vow.created) {PaperDate(date:date)}
            if let title=r.vow.title {
                Text(verbatim:title).font(Palette.title(28)).fixedSize(horizontal:false,vertical:true)
                    .textSelection(.enabled).accessibilityAddTraits(.isHeader)
            }
            Text(verbatim:r.vow.text).font(r.vow.title == nil ? Palette.title(23):Palette.title(21,bold:false)).lineSpacing(9)
                .fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
                .frame(maxWidth:.infinity,alignment:.leading)
            Button {sheet = .signer} label:{
                HStack(spacing:12) {
                    VStack(alignment:.trailing,spacing:6) {
                        Text(verbatim:r.vow.displayBy).font(Palette.title(20,bold:false))
                            .multilineTextAlignment(.trailing).fixedSize(horizontal:false,vertical:true)
                        if !model.invalidProof {
                            HStack(spacing:5) {
                                Text(model.claimed ? "已认领":"已签署")
                                Image(systemName:"chevron.right").font(.caption2.weight(.bold))
                            }.font(.subheadline).foregroundStyle(Palette.muted)
                        }
                    }
                    if !size.isAccessibilitySize {
                        let visible = stamping || reduce
                        Wax(size:68).scaleEffect(visible ? 1:1.44).opacity(visible ? 1:0.12)
                    }
                }.frame(maxWidth:.infinity,alignment:.trailing).frame(minHeight:50).contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(model.invalidProof)
            .accessibilityLabel("签名详情").accessibilityValue(Text(verbatim:"发誓人，"+r.vow.displayBy+(model.claimed ? "，已认领":"，已签署")))
            .accessibilityHint(model.ownsSigningKey ? "查看签名或认领这份誓言":"查看签名或核对签署人")
        }.padding(.horizontal,27).padding(.top,28).padding(.bottom,24).letter()
    }
    private var status:some View {
        let s=state
        return VStack(alignment:.leading,spacing:0) {
            VStack(alignment:.leading,spacing:9) {
                HStack(alignment:.firstTextBaseline,spacing:8) {
                    Image(systemName:icon(s.tone)).foregroundStyle(tone(s.tone)).accessibilityHidden(true)
                    Text(s.title).foregroundStyle(s.tone == .danger ? Palette.red:Palette.ink)
                        .fixedSize(horizontal:false,vertical:true).accessibilityAddTraits(.isHeader)
                }.font(.title3.weight(.semibold))
                Text(s.message).noteText()
            }.padding(.top,2).padding(.bottom,16)
            if let notice=model.bookNotice {
                Label(notice,systemImage:"book.closed").font(.callout).foregroundStyle(Palette.good).padding(.bottom,12)
            }
            primary(s)
            if !statusFirst { details(s) }
        }
        .padding(.horizontal,20).padding(.top,19).padding(.bottom,7).letter(false)
    }
    @ViewBuilder private func details(_ s:ReceiptState) -> some View {
        if model.canPreviewHTML {
            ActionRow(title:"预览凭证",symbol:"doc.richtext"){ preview=true }
            Divider()
        } else if !statusFirst { Divider() }
        ActionRow(title:"证明过程",value:s.progress,symbol:"list.bullet"){sheet = .proof}
        if model.hasSix && !model.invalidProof && s.action != .review && s.action != .authorize {
            Divider()
            ActionRow(title:"联网复核",value:reviewOutcome,symbol:"globe",tone:reviewColor) {sheet = .review}
                .accessibilityHint("查询主网区块，不发送原文或署名")
        }
    }
    @ViewBuilder private func primary(_ s:ReceiptState) -> some View {
        switch s.action {
        case .save:
            if saved {
                Button("再存一份"){export(.html)}.buttonStyle(LineButton())
            } else {
                Button("保存凭证"){export(.html)}.buttonStyle(RedButton())
                    .accessibilityHint("将 HTML 文件存到你选择的位置")
            }
        case .keep:
            Button("收进誓言簿"){model.keep()}.buttonStyle(RedButton()).disabled(model.busy).padding(.bottom,8)
        case .retry:
            Button("重新提交"){model.retry()}.buttonStyle(RedButton()).disabled(model.busy).padding(.bottom,15)
        case .refresh:
            Button(model.busy ? "正在更新…":"重新查询"){model.refresh()}.buttonStyle(LineButton()).disabled(model.busy).padding(.bottom,15)
        case .authorize:
            Button("联网复核"){sheet = .review}.buttonStyle(RedButton())
        case .review:
            Button("查看复核结果"){sheet = .review}.buttonStyle(RedButton())
        case .none: EmptyView()
        }
    }
    private func icon(_ t:ReceiptState.Tone)->String {
        switch t {
        case .done,.signed:return "checkmark.circle.fill"
        case .waiting:return "clock"
        case .attention,.danger:return "exclamationmark.triangle.fill"
        }
    }
    private func tone(_ t:ReceiptState.Tone)->Color {
        switch t {
        case .done,.signed:return Palette.good
        case .waiting,.attention:return Palette.wait
        case .danger:return Palette.red
        }
    }
    private var reviewOutcome:String {
        if model.checking {return "复核中…"}
        if model.hasReviewConflict {return "不一致"}
        guard let q=model.review else {return "可选"}
        if q.passed {return "已通过 · \(q.matched.count) 家一致"}
        return q.matched.isEmpty ? "复核失败":"复核失败 · 仅 1 家一致"
    }
    private var reviewColor:Color {
        if model.hasReviewConflict {return Palette.red}
        if model.checking || model.review == nil {return Palette.muted}
        return model.review?.passed==true ? Palette.good:Palette.wait
    }
    private var more:some View {
        Menu {
            if !model.hasSix && model.hasLocator && state.action != .refresh {
                Button {model.refresh()} label:{Label("更新进度",systemImage:"arrow.clockwise")}.disabled(model.busy)
            }
            if model.origin != .mine && model.bookNotice==nil && state.action != .keep && !model.invalidProof {
                Button {model.keep()} label:{Label("收进誓言簿",systemImage:"book.closed")}.disabled(model.busy)
            }
            if model.canExportHTML {
                Button {exportChoice=true} label:{Label("导出备份",systemImage:"archivebox")}
            }
            if model.origin == .mine {
                Button(role:.destructive) {
                    storedGrant=ShareAccess.hasGrant(r);removing=true
                } label:{Label("从本机移除",systemImage:"trash")}.disabled(model.busy || stopping)
            }
        } label:{ Image(systemName:"ellipsis").frame(minWidth:34,minHeight:44) }
            .accessibilityLabel("更多操作")
    }
    private func revokeAndRemove() {
        guard canManageLink,!stopping,!model.busy else {return}
        stopping=true
        let original=r
        Task {
            defer {stopping=false}
            do {
                try await ShareAccess.revoke(original)
                storedGrant=false
                guard original.id==r.id,!model.busy else {
                    model.note=AppIssue("链接已停用","正在核验，原件仍在本机。请稍后再移除。");return
                }
                model.remove()
            } catch {model.note=AppIssue("未能移除誓言",error.localizedDescription)}
        }
    }
    private func export(_ type:UTType) {
        guard model.canExportHTML else {return}
        do {
            let base = Letter.fileBase(r)
            if type == .html {
                file=FilePayload(try Letter.make(r,block:model.bitcoin));filename=Letter.filename(r);contentType = .html
            } else if type == .json {
                file=FilePayload(try r.json);filename=base+".json"; contentType = .json
            } else if type == .plainText {
                file=FilePayload(r.vow.raw);filename=base+".txt"; contentType = .plainText
            } else {
                file=FilePayload(try Bitcoin.detached(r));filename=base+".txt.ots"
                contentType = UTType(filenameExtension:"ots") ?? .data
            }
            exported=true
        } catch { model.note=AppIssue("未能生成文件",error.localizedDescription) }
    }
}
