import SwiftUI

struct ProofSheet:View {
    @ObservedObject var model:ReceiptModel
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var trace=false
    @State private var data=false
    var body:some View {
        ScrollViewReader { proxy in
            SheetFrame(title:"证明过程") {
                VStack(alignment:.leading,spacing:6) {
                    Text("设备签署时间（北京时间）").font(.subheadline.weight(.medium))
                    Text(verbatim:displayTime(model.record.vow.created))
                        .font(.subheadline).foregroundStyle(Palette.muted)
                        .monospacedDigit().fixedSize(horizontal:false,vertical:true)
                }
                Divider()
                ProofTimeline(model:model) {
                    withAnimation(reduce ? nil:.easeOut(duration:0.24)) {
                        proxy.scrollTo("confirmation-rows",anchor:.top)
                    }
                }
                if let first=model.localEvents["比特币主网核验通过"],model.hasSix && !model.invalidProof {
                    Text(verbatim:"本机首次核验通过　"+displayTime(first))
                        .font(.footnote).foregroundStyle(Palette.muted)
                        .monospacedDigit().fixedSize(horizontal:false,vertical:true)
                }
                if model.hasReviewConflict {
                    Label("最近一次发现的主网记录差异仍未排除。",systemImage:"exclamationmark.triangle")
                        .font(.callout).foregroundStyle(Palette.red)
                }
                if !model.hasSix && model.hasLocator && !model.invalidProof {
                    Button { model.refresh() } label:{
                        HStack {
                            if model.checking { ProgressView().controlSize(.small) }
                            Text(model.checking ? "正在更新…":"更新进度")
                        }
                    }.buttonStyle(LineButton()).disabled(model.busy)
                }
                VStack(spacing:0) {
                    Divider()
                    if !model.invalidProof {
                        ActionRow(title:"从原文到区块",symbol:"point.topleft.down.to.point.bottomright.curvepath") {trace=true}
                        Divider()
                    }
                    ActionRow(title:"凭证详情",symbol:"doc.text.magnifyingglass") {data=true}
                    Divider()
                }
                .navigationDestination(isPresented:$trace){TraceViewer(model:model)}
                .navigationDestination(isPresented:$data){DetailSheet(model:model)}
                ProofExplanation(model:model)
            }
        }
    }
}

struct ReviewSheet:View {
    @ObservedObject var model:ReceiptModel
    var body:some View {
        SheetFrame(title:"联网复核") {
            Text("向公开来源查询区块记录。不会发送誓言和署名。").noteText()
            if let issue=model.warning, model.review?.conflicts.isEmpty != false {
                VStack(alignment:.leading,spacing:6){
                    Label("上次的差异仍未排除",systemImage:"exclamationmark.triangle.fill")
                        .font(.body.weight(.medium)).foregroundStyle(Palette.red)
                    Text(verbatim:issue.sources.joined(separator:"、")+" 曾返回不同的区块记录。在复核通过前，不能导出或分享。").noteText()
                }
            }
            MainnetReviewCard(model:model)
        }
        .onAppear {
            if model.review == nil && !model.busy && !model.hasReviewConflict && model.hasSix {model.refresh()}
        }
    }
}

struct DetailSheet: View {
    @ObservedObject var model: ReceiptModel
    private var r: Record { model.record }
    var body: some View {
        SheetFrame(title:"凭证详情",pushed:true) {
            if let title=r.vow.title {field("标题",title)}
            field("署名（自填）",r.vow.displayBy)
            field("设备签署时间 · UTC",r.vow.created)
            field("文件指纹 · SHA-256",r.id)
            if !model.invalidProof,let value=model.path {
                field("从誓言重算的默克尔根",value.readableRoot)
                if let b=model.bitcoin {
                    field("从比特币区块头读取的默克尔根",b.headerRoot)
                    field("核对来源",b.sourceNames.joined(separator:" · "))
                }
            }
            field("签名公钥 · Ed25519",r.vow.key.b64)
            field("签名",r.vow.signature.b64)
            if let b = model.bitcoin {
                if let id=b.txid {
                    field("比特币交易",id)
                    external("核对主网交易","https://mempool.space/zh/tx/"+id)
                }
                field("比特币区块 \(b.height) · \(b.confirmations) 次确认",b.hash)
                Text(ISO8601DateFormatter().string(from:b.time)).noteText()
                external("查看比特币区块","https://mempool.space/zh/block/"+b.hash)
            } else if let h=r.backup.bitcoinHeader,!model.invalidProof {
                field("所附区块 #"+String(h.height),h.hash)
                if let rows=try? h.validatedRows(),rows.count==6,let tail=rows.last {
                    field("第 6 次确认的区块 #"+String(h.height+5),tail.id)
                }
            } else if let q=model.closestBatch {
                field("合并交易 · 待核对这份誓言",q.txid)
                external("查看合并交易","https://mempool.space/zh/tx/"+q.txid)
            } else {field("比特币时间证明",model.display.headline)}
            Text("本机从签名原件计算到区块默克尔根，并向公开服务核对区块头。要独立验证时间，请一并保存 .txt 原件和 .ots 时间证明。").noteText()
            external("使用 OpenTimestamps 核验","https://opentimestamps.org/")
        }
    }
    private func field(_ title:String,_ text:String) -> some View {
        VStack(alignment:.leading,spacing:6) {
            Text(title).font(.subheadline.weight(.semibold))
            Text(verbatim:text).font(.system(.footnote,design:.monospaced))
                .foregroundStyle(Palette.muted).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
            Divider().padding(.top,4)
        }
    }
    @ViewBuilder private func external(_ title:String,_ link:String) -> some View {
        if let url = URL(string:link) { Link(title,destination:url).font(.body).foregroundStyle(Palette.red).frame(minHeight:44) }
    }
}

