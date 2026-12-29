import Foundation

/// The signature, timestamp submission, block depth and portable copy are
/// independent facts. A calendar hint must never grant export permission.
struct ReceiptState: Equatable {
    enum Tone { case signed, waiting, attention, danger, done }
    enum Action { case none, retry, refresh, save, keep, review, authorize }
    let title:String
    let message:String
    let progress:String
    let tone:Tone
    let action:Action
    init(_ title:String,_ message:String,_ progress:String,_ tone:Tone,_ action:Action = .none) {
        self.title=title;self.message=message;self.progress=progress;self.tone=tone;self.action=action
    }
    static func current(_ state:Bitcoin.Presentation,
                        original:Bool, inBook:Bool, example:Bool,
                        preview:Bool, export:Bool, retry:Bool,
                        locked:Bool, checking:Bool, saved:Bool) -> Self {
        let back=inBook ? "可以先离开，稍后到誓言簿查看。" : "稍后可以再次查看进度。"
        let signNote=original ? "原件已存入誓言簿。" : "原件签名有效。"
        if state.phase == .bad {
            return Self("证明未通过核验","请核对原件后再试。已暂停导出和分享。","查看依据",.danger,.refresh)
        }
        if locked {
            return Self("主网记录不一致","已暂停导出和分享。离线证明仍可查看。","离线证明",.danger,.review)
        }
        if preview {
            if example {return Self("离线核验通过","这份示例的原文和署名与随附的证明一致。","已核对 6 个区块",.done,inBook ? .none:.keep)}
            if original && inBook {
                if !export && !checking {
                    return Self("离线核验通过","这份凭证还需在本机联网复核一次，之后就能保存。","已核对 6 个区块",.done,.authorize)
                }
                return Self(saved ? "凭证已存到「文件」":"凭证已生成",
                    saved ? "保存的文件可以离线核对原文和署名。" :
                    checking ? "正在联网复核。完成后可保存凭证。" :
                    "保存到「文件」，以后离线也能核对原文和署名。",
                    "比特币已确认 6 次",.done,export ? .save:.none)
            }
            return Self("离线核验通过","原文和署名与随附的证明一致。","已核对 6 个区块",.done,inBook ? .none:.keep)
        }
        switch state.phase {
        case .send:
            return Self("已签署",signNote+"正在提交数字指纹。","提交中",.signed)
        case .absent:
            if original {
                return Self("已签署，尚未收到回执",signNote+"联网后重试，无需重新签署。","未收到回执",.attention,retry ? .retry:.none)
            }
            return Self("仅有签名原件","还没有时间证明。可向发誓人索取进度链接。","尚无回执",.waiting,inBook ? .none:.keep)
        case .ask,.pending:
            return Self("已签署，等待比特币记录",back,"已收到回执",.signed)
        case .unclear:
            return Self("已签署，暂时查不到进度","已收到回执，无需重新提交。"+back,"暂时无法更新",.attention,.refresh)
        case .batch:
            guard let batch=state.batch,batch.height != nil else {
                return Self("已签署，等待交易收录",back,"交易已发出",.waiting)
            }
            let n=max(0,batch.confirmations)
            if n>=Bitcoin.Confirmations.required || batch.outstanding==0 {
                let note=batch.target>n ? "时间戳服务还需等到第 \(batch.target) 次确认。" : "收到证明后，App 会核对原文和署名。"
                return Self("正在等完整证明",note,"比特币已确认 \(n) 次",.waiting)
            }
            return Self("已签署，正在确认",back,"比特币已确认 \(n) / 6 次",.waiting)
        case .verify:
            return Self("正在核对比特币记录",back,"已取得时间证明",.waiting)
        case .offline:
            return Self("已有证明，等待联网核验","已保留这份原件。恢复网络后可继续核验。","等待联网",.attention,.refresh)
        case .confirming:
            let n=min(6,max(0,state.block?.confirmations ?? 0))
            let title=(state.block?.sources ?? 0)<2 ? "等待更多来源核对":"比特币正在确认"
            return Self(title,back,"比特币已确认 \(n) / 6 次",.waiting)
        case .ok:
            return Self("正在准备离线凭证","主网核验通过，正在补齐随附的区块记录。","比特币已确认 6 次",.waiting)
        case .local:
            return Self("正在核对凭证","已取得时间证明，正在确认主网记录。","核验中",.waiting)
        case .bad:
            return Self("证明未通过核验","请检查原始文件。","核验失败",.danger)
        }
    }
    static func depth(_ n:Int) ->String { n>=6 ? "等待完整证明":"确认中 · \(max(0,n)) / 6" }
}

/// Remember only a negative result. This marker can restrict an action, never
/// turn a valid signature into a mainnet verification or grant permission.
struct ReviewWarning: Codable,Equatable {
    let height:Int
    let hash:String
    let sources:[String]
    let observed:Date
    init?(_ q:MainnetReview.Report, at time:Date = Date()) {
        let names=q.conflicts.map{$0.source.name}
        guard !names.isEmpty else {return nil}
        height=q.target.height;hash=q.target.hash;sources=names;observed=time
    }
    func applies(to header:LetterHeader?) -> Bool {
        guard let header,let expected=try? MainnetReview.Target(header) else {return false}
        return height==expected.height && hash==expected.hash && !sources.isEmpty &&
            sources.count<=MainnetReview.Source.allCases.count &&
            sources.allSatisfy(MainnetReview.Source.allCases.map(\.name).contains)
    }
    static func next(_ old:Self?, report:MainnetReview.Report, verified:Bool, now:Date=Date()) -> Self? {
        if let issue=Self(report,at:now) {return issue}
        if verified && report.passed {return nil}
        return old
    }
}

