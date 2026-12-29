import SwiftUI
import UniformTypeIdentifiers

#if !SHIYIN_DAY
@main
struct ShiyinApp: App {
    @StateObject private var vault = Vault()
    var body: some Scene {
        WindowGroup {
            Home().environmentObject(vault)
                .tint(Palette.red).environment(\.locale,Locale(identifier:"zh_CN"))
                .onOpenURL { url in
                    if url.isFileURL && ["json","html","htm"].contains(url.pathExtension.lowercased()) { vault.importFile(url) }
                }
        }
    }
}
#endif

enum SectionID: Int,CaseIterable,Identifiable {
    case write,book,keys
    var id: Int { rawValue }
    var title: String { switch self { case .write:"写誓言";case .book:"誓言簿";case .keys:"我的密钥" } }
    var symbol: String { switch self {case .write:"square.and.pencil";case .book:"book.closed";case .keys:"key.horizontal"} }
}
struct Home: View {
#if SHIYIN_DAY
    let entry: String
    let request: Int
    @State private var lastRequest = 0
#endif
    @EnvironmentObject var vault: Vault
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.scenePhase) var scenePhase
    @State private var tab: SectionID = .write
    @State private var narrow = false
    @State private var help = false
    @State private var requestedExample=false
    @State private var importing = false
    @State private var search = ""
    @State private var paper = PaperWindow.Metrics()
    var body: some View {
        NavigationStack {
            TabView(selection:$tab) {
                page(.write) {
                    ComposeView(narrow:narrow,pageHeight:paper.height)
                }
                page(.book) {book}
                page(.keys) {KeyManagementView()}
            }
            .onGeometryChange(for:Bool.self) { $0.size.width < 380 } action: { narrow=$0 }
            .navigationBarHidden(true)
            .task(id: (scenePhase == .active && vault.target == nil) ? vault.pendingIDs:[]) {
                // The signed originals stay local. Poll only records that
                // already have a receipt and still lack a complete proof.
                while !Task.isCancelled && scenePhase == .active && vault.target == nil && !vault.pendingIDs.isEmpty {
                    await vault.refreshBook()
                    do {try await Task.sleep(nanoseconds:90_000_000_000)} catch {return}
                }
            }
            .navigationDestination(item:$vault.target) { model in ReceiptView(model:model) }
            .onChange(of:vault.target) { old,new in
                if new==nil,old?.justSigned==true {
                    search=""
                    tab = .book
                }
            }
            .sheet(isPresented:$help,onDismiss:{
                if requestedExample {requestedExample=false;vault.example()}
            }) {
                HelpSheet {requestedExample=true;help=false}
            }
            .task(id:scenePhase) {
                if scenePhase == .active {await vault.reloadKeys()}
            }
            .fileImporter(isPresented:$importing,allowedContentTypes:[.html,.json]) { result in
                if case .success(let url) = result { vault.importFile(url) }
                else if case .failure(let error) = result,(error as NSError).code != NSUserCancelledError {
                    vault.message=AppIssue("未能导入凭证",error.localizedDescription)
                }
            }
            .alert(item:$vault.message) { issue in
                Alert(title:Text(issue.title),message:Text(verbatim:issue.detail),dismissButton:.default(Text("好")))
            }
            .onChange(of:vault.draft.title) { vault.scheduleDraft() }
            .onChange(of:vault.draft.text) { vault.scheduleDraft() }
            .onChange(of:vault.draft.by) { vault.scheduleDraft() }
            .onChange(of:scenePhase) {
                if scenePhase == .background { vault.flush() }
                if scenePhase == .active { vault.target?.refreshIfNeeded() }
            }
        }
        .background {
#if SHIYIN_DAY
            Desk()
#endif
            PaperWindow(metrics:$paper)
                .ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
        }
        .environment(\.paperBleed, paper.bleed)
#if SHIYIN_DAY
        .onChange(of:request,initial:true) {
            guard request != lastRequest else { return }
            lastRequest = request
            let url = entry.hasPrefix("/") ? URL(fileURLWithPath:entry) : URL(string:entry)
            if let url, url.isFileURL {
                guard ["json","html","htm"].contains(url.pathExtension.lowercased()) else { return }
                vault.importFile(url)
                return
            }
            // A shortcut must never discard a review, an import or a receipt.
            guard !vault.sealing, vault.target == nil, !help, !importing else { return }
            switch entry {
            case "write": tab = .write
            case "book": tab = .book
            case "keys": tab = .keys
            case "example": vault.example()
            default: break
            }
        }
#endif
    }
    private var hasChoices:Bool { (vault.directory?.profiles.count ?? 0)>1 }
    private var searchHint:String { hasChoices ? "搜索标题、正文、署名或密钥":"搜索标题、正文或署名" }
    private func localName(_ r:Record) -> String? {
        guard hasChoices else {return nil}
        return vault.directory?.profile(for:r.vow.key)?.name
    }
    private var matches: [Record] {
        let query=search.cleaned
        if query.isEmpty {return vault.records}
        return vault.records.filter { record in
            record.vow.title?.localizedCaseInsensitiveContains(query) == true ||
            record.vow.text.localizedCaseInsensitiveContains(query) ||
            record.vow.by.localizedCaseInsensitiveContains(query) ||
            localName(record)?.localizedCaseInsensitiveContains(query)==true
        }
    }
    private func page<Content:View>(_ item:SectionID,@ViewBuilder content:()->Content)->some View {
        ScrollView {
            VStack(spacing:0) {
                if item == .write {
                    HStack(spacing:5) {
                        Brand()
                        Spacer(minLength:0)
#if SHIYIN_DAY
                        Button { DayBridge.openSettings() } label:{
                            Image(systemName:"gearshape").font(.title3)
                                .dynamicTypeSize(...DynamicTypeSize.xxxLarge).frame(width:44,height:44)
                        }.foregroundStyle(Palette.ink).accessibilityLabel("设置")
                            .accessibilityIdentifier("shiyin-settings")
#endif
                        Button { help=true } label:{
                            Image(systemName:"questionmark.circle").font(.title3)
                                .dynamicTypeSize(...DynamicTypeSize.xxxLarge).frame(width:44,height:44)
                        }.foregroundStyle(Palette.ink).accessibilityLabel("使用说明")
                    }.padding(.leading,4).padding(.top,7).padding(.bottom,narrow ? 11:17)
                }
                content().padding(.top,item == .write ? 0:19)
            }.padding(.horizontal,narrow ? 15:18).padding(.bottom,28)
                .frame(maxWidth:680).frame(maxWidth:.infinity)
        }.scrollBounceBehavior(.basedOnSize).scrollDismissesKeyboard(.interactively)
            .foregroundStyle(Palette.ink).background {Desk()}
            .toolbar(paper.shortenedForKeyboard ? .hidden : .automatic, for:.tabBar)
            .tabItem {Label(item.title,systemImage:item.symbol)}.tag(item)
    }
    private func recordDate(_ r:Record)->some View {
        let layout=textSize >= .xxLarge ? AnyLayout(VStackLayout(alignment:.leading,spacing:4)) :
            AnyLayout(HStackLayout(spacing:9))
        return layout {
            if let date=ISO8601DateFormatter().date(from:r.vow.created) {PaperDate(date:date).monospacedDigit()}
            if let name=localName(r) {
                Label {Text(verbatim:name).fixedSize(horizontal:false,vertical:true)}
                    icon:{Image(systemName:"key.horizontal")}.accessibilityLabel("签名密钥，"+name)
            } else if let keys=vault.directory, keys.profile(for:r.vow.key)==nil {
                Text("收到的凭证")
            }
        }.font(.footnote).foregroundStyle(Palette.muted)
    }
    private var book:some View {
        let visible=matches
        return VStack(alignment:.leading,spacing:15) {
            let layout=textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment:.leading,spacing:8)):AnyLayout(HStackLayout())
            layout {
                Text("誓言簿").font(Palette.title(30)).accessibilityAddTraits(.isHeader)
                if !textSize.isAccessibilitySize {Spacer(minLength:4)}
                Button {importing=true} label:{
                    Label("导入凭证",systemImage:"square.and.arrow.down").font(.callout.weight(.medium)).frame(minHeight:44)
                }.foregroundStyle(Palette.red)
            }
            if vault.records.isEmpty {
                VStack(spacing:13) {
                    Image(systemName:"book.closed").font(.system(size:36,weight:.light)).foregroundStyle(Palette.muted)
                        .accessibilityHidden(true).padding(.top,14)
                    Text("你的誓言会收在这里").font(Palette.title(20))
                    Text("签署后，随时回来查看进度和凭证。").noteText()
                    Button("写下誓言"){tab = .write}.buttonStyle(RedButton(compact:true)).padding(.top,9)
                    Button("查看示例凭证"){vault.example()}.buttonStyle(QuietButton())
                }.multilineTextAlignment(.center).frame(maxWidth:.infinity).padding(.vertical,16)
                Divider()
                TransferGuide()
            } else {
                HStack(spacing:9) {
                    if !textSize.isAccessibilitySize {Image(systemName:"magnifyingglass").foregroundStyle(Palette.muted).accessibilityHidden(true)}
                    TextField("",text:$search,prompt:Text(textSize.isAccessibilitySize ? "搜索":searchHint).foregroundColor(Palette.muted))
                        .textFieldStyle(.plain).accessibilityLabel(searchHint).submitLabel(.search)
                        .autocorrectionDisabled().frame(minHeight:46)
                    if !search.isEmpty {
                        Button {search=""} label:{
                            Image(systemName:"xmark.circle.fill").foregroundStyle(Palette.muted).frame(width:44,height:44)
                        }.accessibilityLabel("清空搜索")
                    }
                }.padding(.leading,13).padding(.trailing,6).background(Palette.soft,in:RoundedRectangle(cornerRadius:13))
                if visible.isEmpty {Text("没有找到相关誓言").noteText().padding(.vertical,18)}
                LazyVStack(spacing:0) {
                    ForEach(visible) {r in
                        if r.id != visible.first?.id {Divider()}
                        entry(r)
                    }
                }
                if visible.count>1 && search.isEmpty {
                    Text(verbatim:"本机保存 · \(vault.records.count) 份").font(.footnote)
                        .foregroundStyle(Palette.muted).frame(maxWidth:.infinity)
                }
            }
        }.padding(.horizontal,narrow ? 19:23).padding(.vertical,22).letter(false)
    }
    private func entry(_ r:Record)->some View {
        let status=summary(r)
        return Button {vault.open(r)} label:{
            HStack(spacing:14) {
                VStack(alignment:.leading,spacing:8) {
                    recordDate(r)
                    if let title=r.vow.title {
                        Text(verbatim:title).font(Palette.title(20))
                            .lineLimit(textSize.isAccessibilitySize ? 4:2)
                    }
                    Text(verbatim:r.vow.text).font(r.vow.title == nil ? Palette.title(19):.body)
                        .foregroundStyle(r.vow.title == nil ? Palette.ink:Palette.muted)
                        .lineLimit(textSize.isAccessibilitySize ? 4:2).lineSpacing(4)
                    let by=Text(verbatim:r.vow.displayBy).foregroundStyle(Palette.muted)
                        .fixedSize(horizontal:false,vertical:true)
                    let stage=Text(verbatim:status.0).foregroundStyle(status.1).fontWeight(.medium)
                        .fixedSize(horizontal:false,vertical:true)
                    AdaptiveLine(gap:14,rowGap:5,spread:false) {by;stage}.font(.subheadline)
                }
                Spacer(minLength:1)
                if !textSize.isAccessibilitySize {
                    if vault.checkingBookID == r.id {ProgressView().controlSize(.small).frame(width:42)}
                    else {Wax(size:42)}
                }
            }.frame(maxWidth:.infinity,alignment:.leading).multilineTextAlignment(.leading)
                .padding(.vertical,16).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityElement(children:.combine)
    }
    private func summary(_ r:Record)->(String,Color) {
        if vault.warnings[r.id] != nil {return ("记录不一致",Palette.red)}
        if let problem=vault.bookProblems[r.id] {return (problem,Palette.red)}
        if vault.busyIDs.contains(r.id) {return ("已签署，正在提交",Palette.muted)}
        if r.backup.bitcoinHeader?.hasSix==true {
            if vault.preparedIDs.contains(r.id) && vault.directory?.profile(for:r.vow.key) != nil {return ("凭证已生成",Palette.good)}
            return ("可离线核验",Palette.good)
        }
        if let q=vault.bookBatches[r.id] {
            if q.height != nil {return (ReceiptState.depth(q.confirmations),Palette.wait)}
            return ("等待交易收录",Palette.wait)
        }
        if !r.backup.proof.isEmpty {return ("核验中",Palette.wait)}
        if !r.backup.stamps.isEmpty {return ("等待比特币记录",Palette.wait)}
        return (vault.directory?.profile(for:r.vow.key) == nil ? "仅有签名原件":"未收到回执",Palette.wait)
    }
}
