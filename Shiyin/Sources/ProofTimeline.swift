import SwiftUI

// The signed date is above the three public stages. The Bitcoin step alone shows depth.
struct ProofTimeline: View {
    @ObservedObject var model:ReceiptModel
    let onExpand:()->Void
    @Environment(\.dynamicTypeSize) private var typeSize
    var body:some View {
        let view=model.display
        VStack(alignment:.leading,spacing:0){
            ForEach(view.stages) { step in
                HStack(alignment:.top,spacing:10) {
                    VStack(spacing:3) {
                        mark(step.mark)
                        if step.id<2 { Rectangle().fill(Palette.rule).frame(width:1).padding(.vertical,1) }
                    }.frame(width:21)
                    VStack(alignment:.leading,spacing:0) {
                        stageTitle(step)
                        if step.id==0 && typeSize >= .accessibility3 {
                            Text("OpenTimestamps").font(.footnote).lineLimit(1).minimumScaleFactor(0.78)
                                .foregroundStyle(Palette.muted).padding(.top,4)
                        }
                        if step.id==1,let time=view.block?.time ?? view.local?.date,
                           let height=view.block?.height ?? view.local?.height {
                            Text(verbatim:"区块 #"+String(height)+"  ·  "+displayTime(time))
                                .font(.footnote).foregroundStyle(Palette.muted)
                                .monospacedDigit().padding(.top,6).fixedSize(horizontal:false,vertical:true)
                        }
                        if step.id==2 && view.phase == .local && model.review != nil {
                            Text("已在本机核对原件、署名和文件随附的区块证明。").noteText().padding(.top,5)
                        } else if !step.detail.isEmpty {
                            Text(verbatim:step.detail).noteText().padding(.top,5)
                        }
                    }.frame(maxWidth:.infinity,alignment:.leading).padding(.bottom,step.id==0 || (step.id==1 && Bitcoin.Confirmations(view)?.count==nil) ? 14:0)
                }.fixedSize(horizontal:false,vertical:true)
                if step.id==1,let trail=Bitcoin.Confirmations(view),trail.count != nil {
                    ConfirmationTrail(progress:trail,tone:(view.phase == .ok || view.phase == .local) ? Palette.good:Palette.wait,onExpand:onExpand)
                        .id("confirmation-rows").padding(.bottom,15)
                }
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    private func stageTitle(_ step:Bitcoin.Presentation.Stage)->some View {
        let name=step.id==0 && typeSize >= .accessibility3 ? "时间戳服务":step.title
        let title=Text(verbatim:name).font(.body.weight(.semibold)).foregroundStyle(Palette.ink)
            .fixedSize(horizontal:false,vertical:true)
        let state=step.id==2 && step.status=="可导出" && !model.canExportHTML ? "已核对":step.status
        let status=Text(verbatim:state).font(.subheadline.weight(.medium)).foregroundStyle(step.mark.tint)
        return AdaptiveLine(gap:10,rowGap:3){title;status}.accessibilityElement(children:.combine)
    }
    private func mark(_ mark:Bitcoin.Presentation.Mark)->some View {
        ZStack {
            Circle().fill(mark == .done ? Palette.good:mark == .later ? Palette.paper:mark.tint.opacity(0.08))
            if mark == .done {
                Image(systemName:"checkmark").font(.system(size:10,weight:.bold)).foregroundStyle(Palette.typeOnStatus)
            } else if mark == .ongoing {
                ProgressView().controlSize(.small).tint(Palette.wait)
            } else {
                Circle().stroke(mark == .later ? Palette.rule:mark.tint,lineWidth:1)
                Image(systemName:mark == .failed ? "exclamationmark":mark == .waiting ? "clock":"circle.fill")
                    .font(.system(size:mark == .later ? 4:11,weight:.medium)).foregroundStyle(mark.tint)
            }
        }.frame(width:20,height:20).accessibilityHidden(true)
    }
}
extension Bitcoin.Presentation.Mark {
    var tint:Color {
        switch self {case .done:Palette.good;case .failed:Palette.red;case .later:Palette.muted;default:Palette.wait}
    }
}

struct ProofExplanation:View {
    @ObservedObject var model:ReceiptModel
    var body:some View {
        DisclosureGroup {
            VStack(alignment:.leading,spacing:14){
                let fields = model.record.vow.title == nil ? "正文、署名" : "标题、正文、署名"
                row(0,"设备把\(fields)和随机数一起签署，再提交原件的数字指纹。回执表示服务已接收。接收时间由签署设备记录，不能代替区块时间。")
                row(1,"多份指纹逐层合并，合并指纹放入交易的数据输出（OP_RETURN）。交易被收录算第 1 次，后面再接 5 个区块。")
                row(2,"完成六次确认并核对原件后，才能导出 HTML。打开文件时先在本地核对原件与区块，点「联网复核」可核对主网。")
                if !model.hasSix {
                    Text("完整证明可能需要几小时。有些服务只在证明完成时返回交易信息。拿到证明后，即可回看各次确认。").noteText()
                }
                if let id=model.bitcoin?.txid ?? model.closestBatch?.txid,let url=URL(string:"https://mempool.space/zh/tx/"+id){
                    Link("查看比特币交易 ↗",destination:url).font(.body).foregroundStyle(Palette.red).frame(minHeight:44)
                    if !model.bitcoinComplete {Text("交易进度仅供参考，还需核对这份誓言。").noteText()}
                }
                Text("单靠文件无法确认所附区块属于当前主网。可以联网复核，或与独立可信的区块哈希比对。").noteText()
                Text("署名由用户填写，不能证明真实身份。设备时间可调整，区块时间为近似值。").noteText()
                if let t=model.lastResult { Text(verbatim:"最近核对  "+displayTime(t)).font(.footnote).foregroundStyle(Palette.muted) }
            }.padding(.vertical,12)
        } label: {
            Text("如何核验这份誓言？").frame(minHeight:44)
        }.font(.body.weight(.medium)).tint(Palette.muted)
    }
    private func row(_ index:Int,_ explanation:String)->some View {
        VStack(alignment:.leading,spacing:4){
            Text(verbatim:Bitcoin.Presentation.titles[index]).font(.subheadline.weight(.semibold))
            Text(explanation).noteText()
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
}

private struct ConfirmationTrail: View {
    typealias Trail=Bitcoin.Confirmations
    let progress:Trail
    let tone:Color
    let onExpand:()->Void
    @State private var expanded=false
    @State private var details=[Trail.Detail]()
    @State private var loaded:String?
    @State private var loading=false
    @Environment(\.dynamicTypeSize) private var size

    var body:some View {
        VStack(alignment:.leading,spacing:0){
            Button {
                expanded.toggle()
            } label: {
                VStack(alignment:.leading,spacing:9){
                    AdaptiveLine(gap:12){count;title}.font(.subheadline)
                    if progress.count != nil {
                        numberedBoxes.accessibilityHidden(true)
                    }
                }.frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,11).contentShape(Rectangle())
            }.buttonStyle(.plain)
            .accessibilityLabel("比特币确认，"+progress.status+"。"+progress.caption)
            .accessibilityValue(expanded ? "已展开":"已收起")
            .accessibilityHint(expanded ? "收起逐次记录":"查看六次确认的含义、区块号和时间")
            if expanded { expandedContent }
        }
        .foregroundStyle(tone).monospacedDigit().padding(.horizontal,11)
        .background(tone.opacity(0.075),in:RoundedRectangle(cornerRadius:11)).padding(.top,8)
        .onChange(of:expanded){ if expanded { onExpand() } }
        .task(id:expanded ? progress.lookupKey:nil){
            guard expanded,let key=progress.lookupKey,key != loaded else { return }
            loading=true
            let values=await progress.times()
            guard !Task.isCancelled else { return }
            loading=false;loaded=values == nil ? nil:key;details=values ?? []
        }
    }
    private var numberedBoxes:some View {
        let layout=size.isAccessibilitySize ? AnyLayout(VStackLayout(spacing:6)):AnyLayout(HStackLayout(spacing:5))
        return layout {
            HStack(spacing:5) {ForEach(progress.rows.prefix(3)) {marker($0)}}
            HStack(spacing:5) {ForEach(progress.rows.dropFirst(3)) {marker($0)}}
        }
    }
    private func marker(_ row:Trail.Row)->some View {
        let text:Color=row.reached ? Palette.typeOnStatus : (row.pending ? tone:Palette.muted)
        let bg:Color=row.reached ? tone:Palette.paper.opacity(0.76)
        let stroke:Color=row.reached ? .clear : (row.pending ? tone:Palette.rule)
        let shape=RoundedRectangle(cornerRadius:6)
        return Text(verbatim:String(row.id)).font(.subheadline.weight(.semibold))
            .frame(maxWidth:.infinity,minHeight:29).foregroundStyle(text)
            .background(bg,in:shape).overlay(shape.stroke(stroke,lineWidth:1))
    }
    @ViewBuilder private var expandedContent:some View {
        Divider()
        Text(progress.caption).font(.footnote.weight(.medium)).padding(.top,10)
        Text("这笔交易只写入一次。收录它的区块算第 1 次，之后每接一个区块再加 1 次。")
            .noteText().padding(.vertical,11)
        ForEach(progress.rows){ row in
            Divider()
            let detail=detailFor(row)
            if !progress.offline,let detail,let url=URL(string:"https://mempool.space/zh/block/"+detail.id) {
                Link(destination:url){ rowView(row,detail) }.buttonStyle(.plain)
            } else { rowView(row,detail) }
        }
        Divider()
        if progress.lookupKey != nil {
            Text(detailsReady ? "按区块顺序计数。时间由矿工填写，可能与手机时钟有偏差。"+(progress.offline ? "":"点按可查看区块。"):
                  loading ? "正在核对区块时间…":"区块时间暂不可用，确认数来自本次查询。")
                .font(.footnote).foregroundStyle(Palette.muted).padding(.top,9).fixedSize(horizontal:false,vertical:true)
        } else if progress.count == nil {
            Text("暂未查到区块信息，以上仅说明每次确认的含义。").noteText().padding(.top,9)
        }
        Text(progress.explanation).noteText().padding(.vertical,10)
        Button("收起确认详情"){expanded=false}.buttonStyle(.plain).font(.subheadline.weight(.medium))
            .frame(maxWidth:.infinity,minHeight:46)
    }
    private var detailsReady:Bool {
        loaded != nil && loaded==progress.lookupKey && details.count==progress.reached
    }
    private func detailFor(_ row:Trail.Row)->Trail.Detail? {
        guard row.reached,detailsReady,details.indices.contains(row.id-1) else {return nil}
        return details[row.id-1]
    }
    private var count:some View {
        Text(verbatim:progress.status).fontWeight(.semibold).fixedSize(horizontal:false,vertical:true)
    }
    private var title:some View {
        HStack(spacing:4){
            Text(expanded ? "收起确认详情":progress.count == nil ? "6 次确认怎么算？":(progress.count ?? 0)>6 ? "查看前 6 次":"查看每次确认").font(.footnote.weight(.medium))
            Image(systemName:expanded ? "chevron.up":"chevron.down").font(.caption2.bold())
        }.fixedSize(horizontal:false,vertical:true)
    }
    private func rowView(_ row:Trail.Row,_ detail:Trail.Detail?)->some View {
        VStack(alignment:.leading,spacing:5){
            AdaptiveLine(gap:10,rowGap:2) {label(row);state(row)}
            if let height=row.height {
                let prefix=(row.reached ? "区块 #":"等待区块 #")+String(height)
                let stamp=detail.map{"  ·  "+String(displayTime($0.date).suffix(14))+(progress.offline ? "":" ↗")} ?? ""
                Text(verbatim:prefix+stamp).font(.footnote).foregroundStyle(detail != nil ? tone:Palette.muted)
                    .multilineTextAlignment(.leading).fixedSize(horizontal:false,vertical:true)
            }
        }.frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,10).contentShape(Rectangle())
          .accessibilityElement(children:.combine)
    }
    private func label(_ row:Trail.Row)->some View {
        Text(verbatim:"第 \(row.id) 次　"+row.label).font(.subheadline.weight(.medium)).foregroundStyle(Palette.ink)
    }
    private func state(_ row:Trail.Row)->some View{
        Text(verbatim:progress.offline ? "已核对":row.status).font(.footnote.weight(.medium)).foregroundStyle(row.reached || row.pending ? tone:Palette.muted)
    }
}

// The number of network services is deliberately outside the Bitcoin
// confirmation trail. One counts sources, the other counts linked blocks.
struct MainnetReviewCard:View {
    @ObservedObject var model:ReceiptModel
    @State private var expanded=false
    @Environment(\.dynamicTypeSize) private var typeSize
    private var rechecking:Bool {model.checking}
    var body:some View {
        VStack(alignment:.leading,spacing:8){
            Divider()
            if let report=model.review {
                let waiting=rechecking || report.pending>0
                let fail = !report.conflicts.isEmpty
                let tint=fail ? Palette.red:waiting ? Palette.muted:report.passed ? Palette.good:Palette.red
                Label(waiting ? "正在联网复核":report.passed ? "联网复核成功":"联网复核失败",
                      systemImage:waiting ? "clock":report.passed ? "checkmark.circle.fill":"exclamationmark.circle.fill")
                    .font(.body.weight(.semibold)).foregroundStyle(tint).padding(.top,4).accessibilityAddTraits(.isHeader)
                Text(verbatim:reason(report,waiting:waiting))
                    .font(.footnote).foregroundStyle(fail ? Palette.red:Palette.muted)
                    .fixedSize(horizontal:false,vertical:true)
                Text(verbatim:status(report)).font(.footnote).foregroundStyle(Palette.ink)
                    .monospacedDigit().fixedSize(horizontal:false,vertical:true)
                let layout=typeSize.isAccessibilitySize ?
                    AnyLayout(VStackLayout(spacing:6)):AnyLayout(HStackLayout(spacing:0))
                layout {
                    amount(report.matched.count,"一致",Palette.good)
                    Divider()
                    amount(report.conflicts.count,"不一致",Palette.red)
                    Divider()
                    amount(report.offline,"未连上",Palette.wait)
                }
                .fixedSize(horizontal:false,vertical:true)
                .padding(.vertical,10)
                .background(Palette.soft.opacity(0.8),in:RoundedRectangle(cornerRadius:10))
                if report.other>0 {
                    Text(verbatim:"另有 \(report.other) 家已响应，但没有返回有效记录。").noteText()
                }
                if !waiting,let when=model.lastResult {
                    Text(verbatim:"北京时间  "+displayTime(when))
                        .monospacedDigit().font(.caption).foregroundStyle(Palette.muted)
                }
                DisclosureGroup(isExpanded:$expanded){
                    VStack(alignment:.leading,spacing:9){
                        ForEach(report.rows){row in
                            Divider()
                            sourceRow(row)
                        }
                        Divider()
                        Text(verbatim:"本次查询第 6 个区块 #\(report.target.height)。它与前 5 个区块逐一相连，这些连接已在本机核对。").noteText()
                        Text("凭证中的区块哈希").font(.footnote.weight(.medium))
                        hash(report.target.hash,tint:Palette.muted)
                        Text("至少 2 家一致，且没有任何一家返回冲突记录，才算复核成功。网络超时或服务不可用不算不一致。").noteText()
                        Text("只查询公开的区块高度，不发送誓言和署名。").noteText()
                    }.padding(.vertical,9)
                } label: {
                    Text("查看各家结果").font(.body.weight(.medium)).frame(minHeight:44)
                }.tint(Palette.muted)
                Button {model.refresh()} label:{
                    HStack(spacing:8){
                        if waiting {ProgressView().controlSize(.small)}
                        else {Image(systemName:"arrow.clockwise")}
                        Text(waiting ? "复核中…":"再次联网复核")
                    }
                }.buttonStyle(LineButton()).disabled(model.busy)
                .accessibilityLabel(waiting ? "复核中":"再次联网复核")
            } else {
                Button {model.refresh()} label:{
                    HStack(spacing:7){
                        Label("联网复核",systemImage:"globe").font(.subheadline.weight(.medium))
                        Spacer(minLength:2)
                        Text(verbatim:"\(MainnetReview.Source.allCases.count) 家来源").font(.footnote).foregroundStyle(Palette.muted)
                        Image(systemName:"arrow.clockwise").font(.footnote)
                    }.frame(minHeight:44).contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(Palette.red).disabled(model.busy)
                .accessibilityLabel("联网复核")
                .accessibilityHint("向五家来源查询区块高度，不发送誓言和署名")
            }
        }
    }
    private func status(_ q:MainnetReview.Report)->String {
        let suffix=q.pending>0 ? "，\(q.pending) 家查询中":""
        return "共查 \(q.rows.count) 家，\(q.found) 家查到记录"+suffix+"。"
    }
    private func reason(_ q:MainnetReview.Report,waiting:Bool)->String {
        if !q.conflicts.isEmpty {
            let bad=q.conflicts.map{$0.source.name}.joined(separator:"、")
            return bad+" 与凭证不一致。"+(waiting ? "仍在等待其他来源。":"即使其他来源一致，本次也不通过。")
        }
        if waiting {return "等各家返回结果或超时后，再给出结论。"}
        if q.passed {return "凭证中的 6 个区块与主网记录一致。"}
        if q.matched.count==1 {return "仅 1 家与凭证一致，至少需要 \(MainnetReview.minimum) 家才能交叉确认。"}
        return "没有查到有效的主网记录。离线核验结果仍然保留。"
    }
    private func amount(_ value:Int,_ name:String,_ tone:Color)->some View {
        let layout=typeSize.isAccessibilitySize ?
            AnyLayout(HStackLayout(spacing:8)):AnyLayout(VStackLayout(spacing:3))
        return layout {
            Text(verbatim:"\(value) 家").monospacedDigit().font(.body.weight(.semibold))
            Text(verbatim:name).font(.footnote)
        }
        .frame(maxWidth:.infinity)
        .foregroundStyle(value>0 ? tone:Palette.muted)
        .accessibilityElement(children:.ignore).accessibilityLabel("\(value) 家\(name)")
    }
    private func hash(_ value:String,tint:Color)->some View {
        Text(verbatim:value).font(.system(.caption2,design:.monospaced)).foregroundStyle(tint)
            .textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
            .padding(9).frame(maxWidth:.infinity,alignment:.leading)
            .background(Palette.soft,in:RoundedRectangle(cornerRadius:7))
    }
    private func sourceRow(_ item:MainnetReview.Reply)->some View {
        let layout=typeSize.isAccessibilitySize ?
            AnyLayout(VStackLayout(alignment:.leading,spacing:3)):AnyLayout(HStackLayout(spacing:5))
        let color=item.state.conflict ? Palette.red:item.state == .match ? Palette.good:Palette.muted
        let icon=item.state.conflict ? "exclamationmark.circle":item.state == .match ? "checkmark.circle":""
        return VStack(alignment:.leading,spacing:5){
            layout{
                VStack(alignment:.leading,spacing:2) {
                    Text(verbatim:item.source.name).font(.subheadline.weight(.medium))
                    if item.id != item.source.name {
                        Text(verbatim:item.id).foregroundStyle(Palette.muted).font(.caption)
                    }
                }.fixedSize(horizontal:false,vertical:true)
                if !typeSize.isAccessibilitySize {Spacer(minLength:0)}
                HStack(spacing:4){
                    if !icon.isEmpty {Image(systemName:icon)}
                    Text(verbatim:item.state.label).fixedSize(horizontal:false,vertical:true)
                }.font(.footnote.weight(.medium)).foregroundStyle(color)
            }
            if item.state == .mismatch,let id=item.hash {
                hash(id,tint:Palette.red)
            }
            if item.state == .different {
                Text(item.hash==nil ? "同一高度返回了多条主链记录。":"与前一区块的连接不符。")
                    .font(.caption).foregroundStyle(Palette.red).fixedSize(horizontal:false,vertical:true)
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
}
