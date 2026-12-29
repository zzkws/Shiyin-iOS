import SwiftUI
import UIKit
import WebKit

// Cover WebKit's initially blank canvas. A load failure has no bearing on
// the signature or the independent proof already verified by the app.
@MainActor
private final class PageLoad:ObservableObject {
    enum State { case loading,visible,failed }
    @Published var state:State = .loading
}
private struct ReaderFrame<Content:View>:View {
    let caption:String
    @ViewBuilder let page:(PageLoad)->Content
    @State private var attempt=0
    var body:some View {
        Attempt(caption:caption,page:page,retry:{attempt += 1}).id(attempt)
    }
    private struct Attempt:View {
        let caption:String
        let page:(PageLoad)->Content
        let retry:()->Void
        @StateObject private var load=PageLoad()
        var body:some View {
            ZStack {
                if load.state != .failed {
                    page(load).accessibilityHidden(load.state == .loading)
                }
                switch load.state {
                case .loading:
                    ProgressView(caption).tint(Palette.red)
                        .frame(maxWidth:.infinity,maxHeight:.infinity)
                        .background(Palette.paper)
                case .visible:EmptyView()
                case .failed:
                    ContentUnavailableView {
                        Label("页面未能打开",systemImage:"doc.badge.ellipsis")
                    } description:{
                        Text("誓言原件没有改变。你可以重新打开，或返回查看。")
                    } actions:{
                        Button("重新打开",action:retry).buttonStyle(.borderedProminent)
                    }
                }
            }
            .task(id:load.state) {
                guard load.state == .loading else {return}
                do {try await Task.sleep(for:.seconds(25))} catch {return}
                if !Task.isCancelled && load.state == .loading {load.state = .failed}
            }
        }
    }
}

@MainActor
private class ReaderNavigation:NSObject,WKNavigationDelegate {
    let load:PageLoad
    init(_ load:PageLoad){ self.load=load }
    func webView(_ webView:WKWebView,didFailProvisionalNavigation navigation:WKNavigation!,withError error:Error) {
        if (error as NSError).code != NSURLErrorCancelled {load.state = .failed}
    }
    func webView(_ webView:WKWebView,didFail navigation:WKNavigation!,withError error:Error) {
        if (error as NSError).code != NSURLErrorCancelled {load.state = .failed}
    }
    func webViewWebContentProcessDidTerminate(_ webView:WKWebView){load.state = .failed}
}

// Only our bundled, reconstructed template loads here. The sender's scripts,
// URLs and styles are never executed. The bridge can request a read-only refresh
// of *this* record. It cannot submit, sign, change a record, or open a URL.
struct LetterViewer: View {
    @ObservedObject var model:ReceiptModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var file:Page?
    @State private var failed=false
    @State private var sharing=false
    @State private var storedGrant=false
    @State private var claiming=false
    private struct Page {let revision:String;let html:String}
    private var revision:String {
        let b=model.record.backup
        let head=b.bitcoinHeader?.hash ?? ""
        let tail=b.bitcoinHeader?.successors?.last ?? ""
        return [model.record.id,String(b.stamps.count),String(b.proof.count),head,tail].joined(separator:"|")
    }
    private var packet:String {
        var state:[String:Any]=[
            "id":model.record.id,"sending":model.sending,"checking":model.checking,
            "canPublish":model.canRetry || model.sending,"failed":model.invalidProof,"conflict":model.hasReviewConflict,
            "unreachable":model.unreachable,"polling":model.bitcoinPending,
            "time":model.lastResult.map {displayTime($0)} ?? ""]
        if let review=model.review {state["review"]=review.packet}
        if let q=model.closestBatch {
            var batch:[String:Any]=["confirmations":q.confirmations,"target":q.target,"txid":q.txid]
            if let height=q.height {batch["height"]=height}
            if let hash=q.hash {batch["hash"]=hash}
            state["batch"]=batch
        }
        if let p=model.path {state["path"]=["root":p.readableRoot]}
        if let b=model.bitcoin {
            var block:[String:Any]=["height":b.height,"hash":b.hash,"header":b.header.hex,
                "time":ISO8601DateFormatter().string(from:b.time),"confirmations":b.confirmations,
                "sources":b.sources,"providers":b.sourceNames,"headerRoot":b.headerRoot]
            if let txid=b.txid {block["txid"]=txid}
            if let rows=b.successors {block["successors"]=rows}
            state["block"]=block
        }
        guard let data=try? JSONSerialization.data(withJSONObject:state,options:.sortedKeys) else {return "{}"}
        return String(decoding:data,as:UTF8.self)
    }
    var body:some View {
        NavigationStack {
            Group {
                if let file {
                    ReaderFrame(caption:"正在打开凭证…") { load in
                        TrustedLetter(html:file.html,payload:packet,load:load,refresh:{model.refresh()})
                    }.id(file.revision)
                } else if failed {
                    ContentUnavailableView("无法生成 HTML",systemImage:"doc.badge.ellipsis",description:Text("请返回凭证页查看签名原件。"))
                } else {ProgressView("正在打开誓言…")}
            }
            .frame(maxWidth:.infinity,maxHeight:.infinity)
            .background(Palette.paper)
            .navigationTitle("凭证预览").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction){
                    Button {dismiss()} label:{Image(systemName:"xmark").frame(minWidth:34,minHeight:44)}.accessibilityLabel("关闭预览")
                }
                ToolbarItemGroup(placement:.topBarTrailing){
                    if !model.invalidProof {
                        Button {claiming=true} label:{Image(systemName:"signature").frame(minWidth:34,minHeight:44)}
                            .accessibilityLabel("签名详情")
                    }
                    if model.canExportHTML {
                        Button {sharing=true} label:{Image(systemName:"square.and.arrow.up").frame(minWidth:34,minHeight:44)}
                            .accessibilityLabel("分享")
                    }
                }
            }
            .task(id:revision) {
                do {
                    let raw=try Letter.make(model.record,block:model.bitcoin?.complete==true ? model.bitcoin:nil)
                    guard let doc=String(data:raw,encoding:.utf8),let range=doc.range(of:"<body>") else {throw VowError.format}
                    file=Page(revision:revision,html:doc.replacingCharacters(in:range,with:"<body data-shiyin-reader>"))
                    failed=false
                } catch {file=nil;failed=true}
            }
            .task(id:phase == .active && model.bitcoinPending) {
                if phase == .active && model.bitcoinPending {await model.listenForBlocks()}
            }
            .task(id:phase) {
                guard phase == .active else {return}
                while !Task.isCancelled {
                    do {try await Task.sleep(nanoseconds:90_000_000_000)} catch {return}
                    if !Task.isCancelled && model.bitcoinPending {model.refreshIfNeeded()}
                }
            }
            .sheet(isPresented:$claiming){SignerCheckSheet(model:model)}
            .sheet(isPresented:$sharing){SharingSheet(model:model,storedGrant:$storedGrant)}
        }.tint(Palette.red)
    }
}

private struct TrustedLetter:UIViewRepresentable {
    let html:String
    let payload:String
    let load:PageLoad
    let refresh:()->Void
    func makeCoordinator()->Policy{Policy(load,refresh)}
    func makeUIView(context:Context)->WKWebView {
        let settings=WKWebViewConfiguration()
        settings.websiteDataStore = .nonPersistent()
        settings.preferences.javaScriptCanOpenWindowsAutomatically=false
        settings.userContentController.add(context.coordinator,name:"shiyin")
        let view=WKWebView(frame:.zero,configuration:settings)
        view.navigationDelegate=context.coordinator
        view.allowsLinkPreview=false
        view.isOpaque=false
        view.backgroundColor=UIColor(Palette.paper)
        context.coordinator.pending=payload
        view.loadHTMLString(html,baseURL:nil)
        return view
    }
    func updateUIView(_ view:WKWebView,context:Context){
        context.coordinator.pending=payload
        context.coordinator.deliver(view)
    }
    static func dismantleUIView(_ view:WKWebView,coordinator:Policy) {
        view.stopLoading()
        view.configuration.userContentController.removeScriptMessageHandler(forName:"shiyin")
        view.navigationDelegate=nil
    }
    @MainActor final class Policy:ReaderNavigation,WKScriptMessageHandler {
        var ready=false
        var pending="",last=""
        let refresh:()->Void
        init(_ load:PageLoad,_ request:@escaping ()->Void){refresh=request;super.init(load)}
        func userContentController(_ userContentController: WKUserContentController,didReceive message:WKScriptMessage) {
            guard message.frameInfo.isMainFrame,message.name=="shiyin",message.body as? String=="refresh" else {return}
            refresh()
        }
        func webView(_ view:WKWebView,didFinish navigation:WKNavigation!){
            ready=true;last="";deliver(view);load.state = .visible
        }
        func deliver(_ view:WKWebView) {
            guard ready,pending != last else {return}
            last=pending
            view.callAsyncJavaScript("window.shiyinReceive(JSON.parse(packet));return true",
                arguments:["packet":pending],in:nil,in:.page,completionHandler:nil)
        }
        func webView(_ webView:WKWebView,decidePolicyFor action:WKNavigationAction,
                     decisionHandler:@escaping (WKNavigationActionPolicy)->Void) {
            guard let url=action.request.url else {decisionHandler(.cancel);return}
            if action.navigationType == .other && url.scheme=="about" {decisionHandler(.allow);return}
            decisionHandler(.cancel)
            if action.navigationType == .linkActivated, url.scheme=="https",
               let host=url.host,["mempool.space","opentimestamps.org","shiyin-vow.zzkws.chatgpt.site"].contains(host) {
                UIApplication.shared.open(url)
            }
        }
    }
}
final class ShareArtifact:Identifiable {
    let id=UUID()
    let url:URL
    init(record:Record,block:Bitcoin.Block?)throws{
        guard record.backup.bitcoinHeader?.hasSix==true,block==nil || Letter.ready(record,block:block) else {throw VowError.pending}
        _ = try SigningKeys.device.matching(record.vow.key)
        let directory=FileManager.default.temporaryDirectory
            .appendingPathComponent("Shiyin-"+id.uuidString,isDirectory:true)
        url=directory.appendingPathComponent(Letter.filename(record))
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        do {try Letter.make(record,block:block).write(to:url,options:[.atomic,.completeFileProtection])}
        catch {try? FileManager.default.removeItem(at:directory);throw error}
    }
    deinit {try? FileManager.default.removeItem(at:url.deletingLastPathComponent())}
}
struct SharePresentation:UIViewControllerRepresentable {
    let artifact:ShareArtifact
    func makeUIViewController(context:Context)->UIActivityViewController{
        let strongRef=artifact
        let vc=UIActivityViewController(activityItems:[strongRef.url],applicationActivities:nil)
        vc.completionWithItemsHandler={_,_,_,_ in _=strongRef.url}
        return vc
    }
    func updateUIViewController(_ controller:UIActivityViewController,context:Context){}
}

// The proof reader is part of the application. It has no message bridge,
// accepts no imported markup, and never creates an exportable file.
struct TraceViewer:View {
    @ObservedObject var model:ReceiptModel
    @Environment(\.dismiss) private var dismiss
    private struct Report:Encodable {
        struct Batch:Encodable {
            let txid:String
            let height:Int?
            let hash:String?
            let confirmations:Int
        }
        var record:Backup
        let batch:Batch?
        let online:Bool
        let confirmations:Int?
        let exportable:Bool
    }
    private var payload:String? {
        guard !model.invalidProof else {return nil}
        let b=model.bitcoin
        var backup=model.record.backup
        if let b {
            backup.proof=b.proof.b64
            if backup.bitcoinHeader?.hasSix != true || b.successors != nil {
                backup.bitcoinHeader=LetterHeader(b)
            }
        }
        let q=model.closestBatch.map {
            Report.Batch(txid:$0.txid,height:$0.height,hash:$0.hash,confirmations:$0.confirmations)
        }
        let summary=Report(record:backup,batch:q,online:model.bitcoinComplete,
                           confirmations:b?.confirmations,exportable:model.canExportHTML)
        let encoder=JSONEncoder()
        encoder.outputFormatting=[.sortedKeys,.withoutEscapingSlashes]
        return (try? encoder.encode(summary))?.b64
    }
    var body:some View {
        Group {
                if let payload,let template=TraceReader.template {
                    ReaderFrame(caption:"正在核对证明…") { load in
                        TraceReader(template:template,payload:payload,load:load)
                    }
                } else {
                    ContentUnavailableView("暂时无法重算",systemImage:"doc.badge.ellipsis",
                        description:Text("请返回凭证页核对原件。"))
                }
            }
            .frame(maxWidth:.infinity,maxHeight:.infinity).background(Palette.paper)
            .navigationTitle("从原文到区块").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if model.hasLocator && !model.hasSix {
                    ToolbarItem(placement:.primaryAction) {
                        Button {model.refresh()} label:{Label("更新进度",systemImage:"arrow.clockwise")}
                            .disabled(model.busy)
                    }
                }
            }
    }
}
private struct TraceReader:UIViewRepresentable {
    static let template:String? = {
        guard let url=Bundle.oathResources.url(forResource:"TraceKit",withExtension:"html"),
              let html=try? String(contentsOf:url,encoding:.utf8),
              html.components(separatedBy:"%%SY_TRACE%%").count==2 else {return nil}
        return html
    }()
    let template:String
    let payload:String
    let load:PageLoad
    func makeCoordinator()->Policy { Policy(load) }
    func makeUIView(context:Context)->WKWebView {
        let settings=WKWebViewConfiguration()
        settings.websiteDataStore = .nonPersistent()
        settings.preferences.javaScriptCanOpenWindowsAutomatically=false
        let view=WKWebView(frame:.zero,configuration:settings)
        view.navigationDelegate=context.coordinator
        view.allowsLinkPreview=false
        view.isOpaque=false
        view.backgroundColor=UIColor(Palette.paper)
        context.coordinator.current=payload
        context.coordinator.next=payload
        view.loadHTMLString(template.replacingOccurrences(of:"%%SY_TRACE%%",with:payload),baseURL:nil)
        return view
    }
    func updateUIView(_ view:WKWebView,context:Context){
        context.coordinator.next=payload
        context.coordinator.send(view)
    }
    static func dismantleUIView(_ view:WKWebView,coordinator:Policy){
        view.stopLoading()
        view.navigationDelegate=nil
    }
    @MainActor final class Policy:ReaderNavigation {
        var ready=false
        var current="",next=""
        func webView(_ view:WKWebView,didFinish navigation:WKNavigation!){ready=true;send(view);load.state = .visible}
        func send(_ view:WKWebView){
            guard ready,next != current else {return}
            current=next
            view.callAsyncJavaScript("window.shiyinTrace(packet);return true",
                arguments:["packet":current],in:nil,in:.page,completionHandler:nil)
        }
        func webView(_ view:WKWebView,decidePolicyFor action:WKNavigationAction,
                     decisionHandler:@escaping (WKNavigationActionPolicy)->Void){
            decisionHandler(action.navigationType == .other && action.request.url?.scheme=="about" ? .allow:.cancel)
        }
    }
}

