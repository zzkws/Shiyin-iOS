import Foundation
import Combine

struct AppIssue:Identifiable {
    let id=UUID()
    let title:String
    let detail:String
    init(_ title:String,_ detail:String){self.title=title;self.detail=detail}
}

enum Files {
    static let directory: URL = {
        let base = FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
        return base.appendingPathComponent(Bundle.main.bundleIdentifier ?? "Shiyin",isDirectory:true)
    }()
    static let archive = directory.appendingPathComponent("Records",isDirectory:true)
    static let draft = directory.appendingPathComponent("Draft.v1")
    static func timeline(_ id: String) -> URL { directory.appendingPathComponent(id+".events") }
    static func ensure() throws {
        try FileManager.default.createDirectory(at:archive,withIntermediateDirectories:true)
    }
    static func save(_ data: Data, at url: URL) throws {
        try ensure()
        #if targetEnvironment(macCatalyst)
        try data.write(to:url,options:.atomic)
        #else
        try data.write(to:url,options:[.atomic,.completeFileProtection])
        #endif
    }
    static func file(_ id: String) -> URL { archive.appendingPathComponent(id+".json") }
    static func read(_ url: URL,limit:Int=86000) throws -> Data {
        let handle = try FileHandle(forReadingFrom:url)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount:limit), data.count < limit else { throw VowError.format }
        return data
    }
    static func letter(_ r:Record) -> URL {
        archive.appendingPathComponent(r.id+".html")
    }
    static func alreadyPrepared(_ r:Record)->Bool {
        guard r.backup.bitcoinHeader?.hasSix==true,
              let html=try? read(letter(r),limit:Letter.maxSize+1),
              let saved=try? Letter.read(html) else {return false}
        return saved.id==r.id && saved.backup.proof==r.backup.proof &&
               saved.backup.bitcoinHeader==r.backup.bitcoinHeader
    }
    static func warningFile(_ id:String) -> URL {directory.appendingPathComponent(id+".review-warning")}
    static func warning(_ r:Record) ->ReviewWarning? {
        guard let data=try? read(warningFile(r.id),limit:4096),
              let result=try? JSONDecoder().decode(ReviewWarning.self,from:data),
              result.applies(to:r.backup.bitcoinHeader) else {return nil}
        return result
    }
    static func noteFirstCheck(_ r:Record) {
        let file=timeline(r.id)
        var events=(try? JSONDecoder().decode([String:Date].self,from:read(file))) ?? [:]
        guard events.count<32,events["比特币主网核验通过"]==nil else {return}
        events["比特币主网核验通过"]=Date()
        if let data=try? JSONEncoder().encode(events) {try? save(data,at:file)}
    }
    static func grantFile(_ id:String) -> URL { directory.appendingPathComponent(id+".share") }
    @MainActor static func progressGrant(_ r:Record,create:Bool=true) throws -> ProgressGrant {
        let url=grantFile(r.id)
        let key=try SigningKeys.device.matching(r.vow.key)
        let prior=FileManager.default.fileExists(atPath:url.path) ?
            String(decoding:try read(url,limit:128),as:UTF8.self) : nil
        guard prior != nil || create else {throw VowError.invalid("本机没有保存这条分享授权。")}
        let grant=try ProgressGrant(r,with:key,prior:prior)
        if prior==nil {try save(grant.grant.data,at:url)}
        return grant
    }
    static func sample() throws -> Record {
        guard let url = Bundle.oathResources.url(forResource:"sample",withExtension:"json") else { throw VowError.format }
        return try Record(json:read(url))
    }
}

@MainActor
final class Vault: ObservableObject {
    @Published var records: [Record] = []
    @Published var draft = Draft()
    @Published private(set) var directory: KeyDirectory?
    @Published private(set) var keyMessage: String?
    @Published private(set) var sealing = false
    private var keyRead = 0
    var signingPlan: SigningPlan? { directory?.plan(selected:draft.signingPublicKey) }
    func reloadKeys() async {
        keyRead += 1
        let current = keyRead
        do {
            let value = try await SigningService.shared.load()
            guard current==keyRead else {return}
            directory=value
            keyMessage=nil
        } catch {
            guard current==keyRead else {return}
            directory=nil
            keyMessage=error.localizedDescription
        }
    }
    func createKey(_ name:String,select:Bool) async throws {
        let created = try await SigningService.shared.create(name)
        if select {choose(created)}
        await reloadKeys()
    }
    func choose(_ profile:SigningProfile) {
        draft.signingPublicKey=profile.publicKey
        flush()
    }
    func setDefault(_ profile:SigningProfile) async throws {
        try await SigningService.shared.prefer(profile)
        await reloadKeys()
    }
    func rename(_ profile:SigningProfile,to name:String) async throws {
        try await SigningService.shared.rename(profile,to:name)
        await reloadKeys()
    }
    @Published var target: ReceiptModel?
    @Published var message:AppIssue?
    @Published var busyIDs = Set<String>()
    @Published private(set) var warnings:[String:ReviewWarning]=[:]
    @Published private(set) var bookProblems:[String:String]=[:]
    @Published private(set) var preparedIDs=Set<String>()
    func remember(_ warning:ReviewWarning?,for id:String) {
        guard records.contains(where:{$0.id==id}) else {return}
        guard warnings[id] != warning else {return}
        warnings[id]=warning
        do {
            let url=Files.warningFile(id)
            if let warning { try Files.save(try JSONEncoder().encode(warning),at:url) }
            else if FileManager.default.fileExists(atPath:url.path) {try FileManager.default.removeItem(at:url)}
        } catch { message=AppIssue("未能保存复核结果","请重新打开凭证并联网复核。") }
    }
    private func needsProgress(_ r:Record) -> Bool {
        r.backup.bitcoinHeader?.hasSix != true && (!r.backup.stamps.isEmpty || !r.backup.proof.isEmpty)
    }
    var pendingIDs:[String] {records.filter{needsProgress($0) && !busyIDs.contains($0.id)}.map(\.id)}
    @Published private(set) var checkingBookID:String?
    @Published private(set) var bookUpdates:[String:Int]=[:]
    private var lastBookCheck:[String:Date]=[:]
    @Published private(set) var bookBatches:[String:Bitcoin.Batch]=[:]
    private var incomingBookBatches:[String:Bitcoin.Batch]=[:]
    private func recordBatch(_ batch:Bitcoin.Batch,id:String){
        guard checkingBookID==id, target==nil,!Task.isCancelled else {return}
        // Compare only fresh observations. A reorg may reduce the depth.
        incomingBookBatches[batch.name]=batch
        bookBatches[id]=incomingBookBatches.values.max{$0.confirmations < $1.confirmations}
    }
    // Read-only network requests for pending entries while the app is active.
    // Process one at a time. Never re-sign or submit and never trust saved badges.
    func refreshBook() async {
        guard target==nil,checkingBookID==nil else {return}
        let ids=pendingIDs
        defer {checkingBookID=nil}
        for id in ids {
            guard !Task.isCancelled,target==nil else {return}
            guard !busyIDs.contains(id),let r=records.first(where:{$0.id==id}),needsProgress(r),
                  (!r.backup.proof.isEmpty || !Bitcoin.pending(r).isEmpty),Date().timeIntervalSince(lastBookCheck[id] ?? .distantPast)>=90 else {continue}
            checkingBookID=id
            incomingBookBatches.removeAll()
            lastBookCheck[id]=Date()
            do {
                let block=try await Bitcoin.verify(r) { [weak self] state in
                    if case let .batch(q)=state {await self?.recordBatch(q,id:id)}
                }
                guard !Task.isCancelled,target==nil else {return}
                bookProblems[id]=nil
                bookBatches[id]=nil
                guard block.complete,!busyIDs.contains(id),var saved=records.first(where:{$0.id==id}),
                      needsProgress(saved),saved.backup.proof==r.backup.proof,saved.backup.stamps==r.backup.stamps else {continue}
                saved.backup.proof=block.proof.b64
                saved.backup.bitcoinHeader=LetterHeader(block)
                let verified=try Record(backup:saved.backup)
                do {
                    try store(verified,verified:block)
                    if verified.backup.bitcoinHeader?.hasSix==true {Files.noteFirstCheck(verified)}
                    bookUpdates[id]=block.height;bookBatches[id]=nil;bookProblems[id]=nil
                } catch {message=AppIssue("未能保存时间证明","原件还在誓言簿。请打开这份誓言，重新核验。")}
            } catch {
                // A temporary error or missing proof leaves the original intact.
                guard !Task.isCancelled,target==nil else {return}
                if incomingBookBatches.isEmpty {bookBatches[id]=nil}
                if let reason=error as? VowError {
                    switch reason {
                    case .mismatch,.signature,.invalid: bookProblems[id]="核验未通过"
                    case .pending: bookProblems[id]=nil
                    default: break
                    }
                }
            }
        }
    }
    private var jobs: [String:ReceiptModel] = [:]
    private var saveDraft: Task<Void,Never>?
    init() {
        do {
            try Files.ensure()
            if FileManager.default.fileExists(atPath:Files.draft.path) {
                draft = try JSONDecoder().decode(Draft.self,from:Files.read(Files.draft))
            }
            let urls = try FileManager.default.contentsOfDirectory(at:Files.archive,includingPropertiesForKeys:nil)
            var damaged = 0
            for url in urls where url.pathExtension == "json" {
                guard let r = try? Record(json:Files.read(url)), url.lastPathComponent == r.id+".json" else {
                    damaged += 1; continue
                }
                records.append(r)
                if r.backup.bitcoinHeader?.hasSix==true,FileManager.default.fileExists(atPath:Files.letter(r).path) {
                    // Only a list hint. Opening the entry always rechecks the entire file.
                    preparedIDs.insert(r.id)
                }
                if let issue=Files.warning(r) {warnings[r.id]=issue}
            }
            records.sort { $0.vow.created > $1.vow.created }
            if damaged > 0 { message=AppIssue("有 \(damaged) 份誓言未能显示","文件格式或签名无效，请从原始备份重新导入。") }
        } catch { message=AppIssue("暂时无法读取誓言簿","请解锁设备或检查本机存储后重试。") }
    }
    func scheduleDraft() {
        saveDraft?.cancel()
        saveDraft = Task { [weak self] in
            try? await Task.sleep(nanoseconds:400_000_000)
            if !Task.isCancelled { self?.flush() }
        }
    }
    func flush() {
        do {
            if draft.text.isEmpty && draft.by.isEmpty && (draft.title ?? "").isEmpty && draft.signingPublicKey==nil {
                if FileManager.default.fileExists(atPath:Files.draft.path) { try FileManager.default.removeItem(at:Files.draft) }
            } else {
                try Files.save(try JSONEncoder().encode(draft),at:Files.draft)
            }
        } catch { message=AppIssue("草稿未能保存","请检查本机的可用存储空间。") }
    }
    func store(_ r: Record,verified block:Bitcoin.Block?=nil) throws {
        try Files.save(try r.json,at:Files.file(r.id))
        // Only a fully checked record gets a portable HTML copy.
        // The private HTML cache is written only after live mainnet verification.
        if Letter.ready(r,block:block),
           SigningKeys.device.hasKey(r.vow.key) {
            do {try Files.save(try Letter.make(r,block:block),at:Files.letter(r));preparedIDs.insert(r.id)}
            catch {message=AppIssue("未能保留离线副本","原件已保存。请在凭证页点「保存凭证」。")}
        }
        if let index = records.firstIndex(where:{$0.id == r.id}) { records[index] = r }
        else { records.append(r); records.sort { $0.vow.created > $1.vow.created } }
    }
    func remove(_ id: String) throws {
        guard let entry = records.first(where:{$0.id==id}), jobs[id] == nil else { throw VowError.storage }
        try FileManager.default.removeItem(at:Files.file(entry.id))
        try? FileManager.default.removeItem(at:Files.timeline(id))
        try? FileManager.default.removeItem(at:Files.grantFile(id))
        try? FileManager.default.removeItem(at:Files.warningFile(id))
        warnings[id]=nil;bookProblems[id]=nil;preparedIDs.remove(id)
        try? FileManager.default.removeItem(at:Files.letter(entry))
        records.removeAll { $0.id==id }
        bookUpdates[id]=nil;bookBatches[id]=nil;lastBookCheck[id]=nil
        target = nil
    }
    func seal(_ visibility:Visibility,confirmed input:Draft,with plan:SigningPlan) async throws {
        guard !sealing,jobs.isEmpty else { throw VowError.invalid("上一份誓言还在提交中，请等它完成再试。") }
        guard draft==input,signingPlan==plan else {throw VowError.invalid("草稿或密钥有变化，请返回确认。")}
        sealing=true
        defer {sealing=false}
        let vow:SignedVow
        do {
            vow = try await SigningService.shared.sign(input,plan:plan,visibility:visibility)
        } catch {
            await reloadKeys()
            throw error
        }
        if case .first=plan {await reloadKeys()}
        guard draft==input else {throw VowError.invalid("草稿有变化，请返回确认。")}
        let r = Record(new:vow)
        // A durable local copy must exist before any request leaves the device.
        try store(r)
        draft = Draft(); saveDraft?.cancel(); flush()
        let model = ReceiptModel(r,origin:.mine,owner:self)
        model.justSigned=true
        target = model
        model.observe("签名原件已保存在本机")
        model.submit()
    }
    func open(_ r: Record, origin: Origin = .mine) {
        if origin == .mine, let active = jobs[r.id] { target = active; return }
        target = ReceiptModel(r,origin:origin,owner:self)
    }
    func example() {
        do { open(try Files.sample(),origin:.example) }
        catch { message=AppIssue("未能打开示例",error.localizedDescription) }
    }
    func importFile(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            if ["html","htm"].contains(url.pathExtension.lowercased()) {
                let copied=try Letter.read(Files.read(url,limit:Letter.maxSize+1))
                open(copied,origin:.shared)
                target?.showLetterOnArrival=copied.backup.bitcoinHeader != nil
                target?.localFirst=copied.backup.bitcoinHeader != nil
            } else {open(try Record(json:Files.read(url)),origin:.shared)}
        }
        catch { message=AppIssue("凭证未通过验证",error.localizedDescription) }
    }
    func checkedInDetail(_ id:String,block:Bitcoin.Block?,batch:Bitcoin.Batch?,invalid:Bool) {
        guard records.contains(where:{$0.id==id}) else {return}
        bookBatches[id]=batch
        bookProblems[id]=invalid ? "核验未通过":nil
        lastBookCheck[id]=Date()
        if let block,block.complete {bookUpdates[id]=block.height}
        else {bookUpdates[id]=nil}
    }
    func begin(_ model: ReceiptModel) { jobs[model.record.id] = model;busyIDs.insert(model.record.id) }
    func end(_ model: ReceiptModel) { jobs[model.record.id] = nil;busyIDs.remove(model.record.id) }
    func updateIfSaved(_ r: Record,verified block:Bitcoin.Block?=nil) throws {
        guard records.contains(where:{$0.id==r.id}) else { return }
        try store(r,verified:block)
    }
}

enum Origin {
    case mine, example, shared
    var label: String {
        switch self {case .mine: return "誓言凭证"; case .example: return "示例凭证"; case .shared: return "分享的誓言"}
    }
}

enum Evidence: Equatable {
    case none(String), checking(String), waiting(String), confirmed(String), failed(String)
    var label: String {
        switch self {
        case let .none(s),let .checking(s),let .waiting(s),let .confirmed(s),let .failed(s):return s
        }
    }
    var marker: String {
        switch self {
        case .confirmed: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.circle.fill"
        case .checking: return "arrow.triangle.2.circlepath"
        case .none,.waiting: return "clock"
        }
    }
}

@MainActor
final class ReceiptModel: ObservableObject, Identifiable, Hashable {
    nonisolated let id = UUID()
    nonisolated static func ==(lhs:ReceiptModel,rhs:ReceiptModel)->Bool { lhs.id==rhs.id }
    nonisolated func hash(into hasher:inout Hasher){hasher.combine(id)}
    // A file kept in the book is not proof that its recipient owns the key.
    let ownsSigningKey:Bool
    @Published private(set) var claimed=false
    var profile:SigningProfile? {owner?.directory?.profile(for:record.vow.key)}
    func claim() async throws {
        claimed=false
        guard ownsSigningKey,!invalidProof else {throw VowError.noKey}
        try await SigningService.shared.claim(record.vow)
        claimed=true
    }
    var justSigned=false
    var playedSeal=false
    var showLetterOnArrival=false
    var localFirst=false
    private var preparedHere=false
    private weak var owner: Vault?
    @Published private(set) var record: Record
    @Published private(set) var origin: Origin
    @Published private(set) var checking = false
    @Published private(set) var sending = false
    @Published private(set) var canRetry = false
    @Published private(set) var btc: Evidence = .none("暂无时间戳回执")
    @Published var note:AppIssue?
    @Published private(set) var bookNotice:String?
    @Published private(set) var bitcoin: Bitcoin.Block?
    @Published private(set) var review: MainnetReview.Report?
    @Published private(set) var warning:ReviewWarning?
    var hasReviewConflict:Bool {warning != nil || review?.conflicts.isEmpty==false}
    var isOwner:Bool {origin == .mine && ownsSigningKey}
    var hasSix:Bool {record.backup.bitcoinHeader?.hasSix==true}
    var canOfferLink:Bool {isOwner && hasLocator && !invalidProof && !hasReviewConflict && !(hasSix && checking)}
    func summary(saved:Bool) ->ReceiptState {
        ReceiptState.current(display,original:isOwner,inBook:origin == .mine || bookNotice != nil,example:origin == .example,
                             preview:canPreviewHTML,export:canExportHTML,retry:canRetry,
                             locked:hasReviewConflict,checking:checking,saved:saved)
    }
    private func recordReview(_ q:MainnetReview.Report,verified:Bool) {
        let issue=ReviewWarning.next(warning,report:q,verified:verified)
        if issue != warning {
            warning=issue
            owner?.remember(issue,for:record.id)
        }
    }
    @Published private(set) var path: Bitcoin.Proof?
    @Published private(set) var batches: [String:Bitcoin.Batch] = [:]
    private var incomingBatches:[String:Bitcoin.Batch]=[:]
    @Published private(set) var localEvents: [String:Date] = [:]
    @Published private(set) var lastResult: Date?
    @Published private(set) var lastBitcoinCheck: Date?
    @Published private(set) var submittingStamps = false
    private var lastChecked: Date?
    private var stampFailure: String?
    private var submissionAttempt=0
    var busy: Bool { checking || sending }
    init(_ record: Record,origin: Origin,owner: Vault) {
        self.record = record; self.origin = origin; self.owner = owner
        ownsSigningKey = SigningKeys.device.hasKey(record.vow.key)
        warning=owner.warnings[record.id] ?? Files.warning(record)
        preparedHere = origin == .mine && Files.alreadyPrepared(record)
        localFirst = record.backup.bitcoinHeader?.hasSix==true
        if !localFirst,let hint=owner.bookBatches[record.id] {batches[hint.name]=hint}
        if origin == .mine,let data=try? Files.read(Files.timeline(record.id)),
           let events=try? JSONDecoder().decode([String:Date].self,from:data),events.count<=32 {
            localEvents=events
            if record.backup.receiptNote==nil,let when=events["收到时间戳回执"],
               !record.backup.stamps.isEmpty,!Bitcoin.pending(record).isEmpty,
               let key=try? SigningKeys.device.matching(record.vow.key) {
                // Backfill only an observation made on this device. Never use
                // opening time, block time, or a timestamp supplied by a link.
                try? self.record.markReceived(when,using:key)
            }
        }
    }
    // First observations on this device never establish a block time. Only
    // receipt arrival may be shared as a separately signed device observation.
    func observe(_ event:String) {
        guard localEvents[event]==nil,localEvents.count<32 else { return }
        localEvents[event]=Date()
        if origin == .mine,owner?.records.contains(where:{$0.id==record.id}) == true {
            if let data=try? JSONEncoder().encode(localEvents){try? Files.save(data,at:Files.timeline(record.id))}
        }
    }
    private func progress(_ update:Bitcoin.Progress) {
        switch update {
        case .calendar: break
        case let .review(report):
            review=report
            if !report.conflicts.isEmpty {recordReview(report,verified:false)}
        case let .batch(batch):
            guard path == nil else {return}
            incomingBatches[batch.name]=batch
            batches=incomingBatches
            if batch.height != nil {observe("合并交易已入块，待核对这份誓言")}
        case let .path(proof):
            incomingBatches.removeAll();batches.removeAll()
            path=proof
            observe("取得时间证明")
            btc = .checking("正在向区块查询服务核对区块头")
        }
    }
    private func persist() {
        guard origin == .mine else { return }
        do { try owner?.updateIfSaved(record,verified:bitcoin) }
        catch { note=AppIssue("未能更新本机备份","请检查可用存储空间，稍后再试。") }
    }
    func keep() {
        guard let owner else { return }
        do {
            if var stored = owner.records.first(where:{$0.id==record.id}) {
                if let bitcoin, bitcoin.complete, !owner.busyIDs.contains(stored.id) {
                    stored.backup.proof=bitcoin.proof.b64;stored.backup.bitcoinHeader=LetterHeader(bitcoin);try owner.store(stored,verified:bitcoin)
                }
                bookNotice="誓言簿里已有这份誓言。"
            } else {
                try owner.store(record,verified:bitcoin);origin = .mine;owner.remember(warning,for:record.id)
                if ownsSigningKey {preparedHere=Files.alreadyPrepared(record)}
                bookNotice="已收进誓言簿。"
            }
        } catch { note=AppIssue("未能收进誓言簿",VowError.storage.localizedDescription) }
    }
    func remove() {
        guard !busy else { return }
        do { try owner?.remove(record.id) } catch { note=AppIssue("未能移除誓言",error.localizedDescription) }
    }
    func retry() {
        guard canRetry,origin == .mine,!busy else { return }
        guard owner?.busyIDs.isEmpty == true else {note=AppIssue("正在提交另一份誓言","请等上一次提交完成后再试。");return}
        submit()
    }
    func submit() {
        guard !busy,origin == .mine else {return}
        do { _ = try SigningKeys.device.matching(record.vow.key) }
        catch {note=AppIssue("无法使用签名密钥",error.localizedDescription);canRetry=ownsSigningKey;return}
        sending = true; canRetry = false
        owner?.begin(self)
        btc = .checking("正在提交指纹…")
        stampFailure=nil
        Task {
            await self.submitStamps()
            self.sending = false
            self.owner?.end(self)
            if self.hasLocator {
                self.refresh()
            } else {
                self.canRetry=true
            }
        }
    }
    private func submitStamps() async {
        guard record.backup.stamps.isEmpty && record.backup.proof.isEmpty else { return }
        submittingStamps=true
        defer {submittingStamps=false}
        observe("开始提交誓言指纹")
        do {
            let value=try await Bitcoin.submitOnce(record,attempt:submissionAttempt)
            record.backup.stamps=[value]
            observe("收到时间戳回执")
            if let when=localEvents["收到时间戳回执"],
               let key=try? SigningKeys.device.matching(record.vow.key) {try? record.markReceived(when,using:key)}
            btc = .waiting("已收到回执，等待比特币证明")
            persist()
        } catch {
            submissionAttempt += 1
            stampFailure = "还没收到回执，请联网后重试"
            btc = .waiting("还没收到回执，请联网后重试")
        }
    }
    func refreshIfNeeded() {
        guard !localFirst,!hasSix else {return}
        if let lastChecked,Date().timeIntervalSince(lastChecked)<60 { return }
        refresh()
    }
    var hasLocator:Bool { !record.backup.proof.isEmpty || !Bitcoin.pending(record).isEmpty }
    var invalidProof:Bool {if case .failed = btc {return true};return false}
    var bitcoinComplete:Bool {bitcoin?.complete == true && !invalidProof}
    var canPreviewHTML:Bool {
        guard !invalidProof else {return false}
        // Reading the validated attachment never grants export permission.
        return hasSix
    }
    var canExportHTML:Bool {
        isOwner && canPreviewHTML && !hasReviewConflict && !checking &&
            (preparedHere || Letter.ready(record,block:bitcoin))
    }
    var bitcoinPending:Bool {
        // A sealed file is rechecked only on request. Keep its latest verdict
        // on screen instead of replacing it with another background attempt.
        !localFirst && record.backup.bitcoinHeader?.hasSix != true && hasLocator && !sending && !invalidProof && !canPreviewHTML
    }
    var closestBatch:Bitcoin.Batch? {
        guard path == nil,bitcoin == nil,!invalidProof else {return nil}
        return batches.values.sorted{
            if $0.confirmations != $1.confirmations {return $0.confirmations > $1.confirmations}
            return $0.txid < $1.txid
        }.first
    }
    @Published private(set) var unreachable=false
    var display:Bitcoin.Presentation {
        let slips=Bitcoin.pending(record)
        return Bitcoin.Presentation(hasReceipt:!slips.isEmpty,attached:!record.backup.proof.isEmpty,
           sending:sending,checking:checking,canRetry:canRetry || sending,failed:invalidProof,unreachable:unreachable,
           path:path,block:bitcoin,batch:closestBatch,local:record.backup.bitcoinHeader,receivedAt:record.receiptDate ?? localEvents["收到时间戳回执"],
           calendarAt:slips.count==1 ? slips[0].calendarAt:nil)
    }
    func listenForBlocks() async {
        guard bitcoinPending else {return}
        await Bitcoin.listen { [weak self] in await self?.onBlock() }
    }
    private func onBlock(){
        guard bitcoinPending,!busy,owner?.target === self else {return}
        refresh()
    }
    var shouldPoll:Bool { bitcoinPending }
    func refresh() {
        guard !busy else { return }
        let r = record
        // A sealed receipt is checked only at the reader's request. Never
        // keep the previous counts or time while a retry is in progress.
        localFirst=r.backup.bitcoinHeader?.hasSix==true
        if localFirst {
            bitcoin=nil
            lastResult=nil
            review=r.backup.bitcoinHeader.flatMap{try? MainnetReview.Target($0)}.map(MainnetReview.Report.init)
        }
        checking = true
        lastChecked = Date()
        if bitcoin == nil { btc = r.backup.stamps.isEmpty && r.backup.proof.isEmpty ? .none(stampFailure ?? "暂无时间戳回执") : .checking("正在查询证明路径…") }
        incomingBatches.removeAll()
        // Leave the previous read visible while a new query is in flight.
        // Only fresh replies survive completion, including a lower count after a reorg.
        if bitcoin == nil {path=nil}
        unreachable=false
        Task {
            await self.checkBitcoin(r)
            self.lastResult=Date()
            self.checking = false
            self.canRetry=false
            if self.origin == .mine && r.backup.proof.isEmpty && r.backup.stamps.isEmpty {
                self.canRetry = SigningKeys.device.hasKey(r.vow.key)
            }
        }
    }
    private func failed(_ error: Error) -> Evidence {
        if let e = error as? VowError {
            switch e {
            case .mismatch,.invalid,.signature: return .failed(e.localizedDescription)
            default: return .waiting(e.localizedDescription)
            }
        }
        return .waiting("暂时无法核对，请稍后重试。")
    }
    private func checkBitcoin(_ r: Record) async {
        guard !r.backup.proof.isEmpty || !r.backup.stamps.isEmpty else { return }
        defer {
            batches=incomingBatches
            if origin == .mine {owner?.checkedInDetail(r.id,block:bitcoin,batch:closestBatch,invalid:invalidProof)}
        }
        do {
            let value = try await Bitcoin.verify(r) { [weak self] state in
                await self?.progress(state)
            }
            if let included=r.backup.bitcoinHeader {
                guard included.matches(value) else {throw VowError.mismatch}
                if let expected=included.successors,let actual=value.successors,expected != actual {throw VowError.mismatch}
            }
            let header=LetterHeader(value)
            try header.validate(for:record.vow,proof:value.proof.b64)
            bitcoin = value
            if let review, value.complete {recordReview(review,verified:true)}
            lastBitcoinCheck=Date()
            if bitcoinComplete {observe("比特币主网核验通过")}
            else {preparedHere=false}
            btc = .confirmed(displayTime(value.time) + " · 区块 \(value.height) · " + "\(value.sources) 家来源一致")
            if value.complete && (header.hasSix || r.backup.bitcoinHeader?.hasSix != true) && (record.backup.proof != value.proof.b64 || record.backup.bitcoinHeader != header || !preparedHere) {
                record.backup.proof=value.proof.b64
                record.backup.bitcoinHeader=header
                persist()
                if origin == .mine {preparedHere=Files.alreadyPrepared(record)}
            }
        } catch VowError.pending { bitcoin=nil;btc = .waiting("时间戳服务尚未返回完整证明") }
        catch {
            bitcoin=nil
            // A network disagreement does not invalidate the local signature.
            // Keep the offline reader, show the conflict and suspend export.
            if review?.conflicts.isEmpty==false {
                btc = .waiting("联网复核结果不一致")
                unreachable=false
            } else {
                btc=failed(error)
                unreachable = !invalidProof
            }
        }
    }

}

func displayTime(_ date: Date,dayOnly: Bool = false) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier:"zh_CN")
    f.timeZone=TimeZone(secondsFromGMT:28800)
    f.dateFormat = dayOnly ? "yyyy.MM.dd" : "yyyy.MM.dd HH:mm:ss"
    return f.string(from:date)
}
func displayTime(_ iso: String,dayOnly: Bool = false) -> String {
    guard let d = ISO8601DateFormatter().date(from:iso) else { return iso }
    return displayTime(d,dayOnly:dayOnly)
}

