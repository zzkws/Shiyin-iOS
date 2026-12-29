import SwiftUI
import UIKit
import CoreImage
import CoreImage.CIFilterBuiltins

@MainActor
enum ShareAccess {
    // The file is permission to manage a link, not evidence that publishing
    // succeeded. Never infer a live URL from this file alone.
    static func hasGrant(_ record:Record)->Bool {
        FileManager.default.fileExists(atPath:Files.grantFile(record.id).path)
    }
    static func revoke(_ original:Record) async throws {
        let permission=try Files.progressGrant(original,create:false)
        let file=Files.grantFile(original.id)
        try await permission.stopSharing(with:SigningKeys.device.matching(original.vow.key))
        // A concurrent re-share must not lose its ability to revoke.
        if let current=try? Files.read(file,limit:128),current==permission.grant.data {
            try FileManager.default.removeItem(at:file)
        }
        if hasGrant(original) {throw VowError.invalid("分享状态已变化，请重新查看进度链接。")}
    }
}

struct SharingSheet:View {
    @ObservedObject var model:ReceiptModel
    @Binding var storedGrant:Bool
    @State private var publishedURL:URL?
    @State private var copied=false
    @State private var working=false
    @State private var revoking=false
    @State private var revoked=false
    @State private var showStop=false
    @State private var error:String?
    @State private var sending:ShareArtifact?
    @State private var showLink=false
    @State private var showQR=false
    private enum LinkAction { case share,copy,qr }
    private var busy:Bool {working || revoking}
    var body:some View {
        SheetFrame(title:"分享") {
            if model.canOfferLink {
                VStack(alignment:.leading,spacing:10) {
                    Label("进度链接",systemImage:"link").font(.headline)
                    Text("收到链接的人可以查看誓言内容、署名、时间和进度，不能下载凭证。").noteText()
                    Text("创建链接会将整份誓言和证明提交给分享服务。请只发给信任的人。")
                        .font(.footnote).foregroundStyle(Palette.muted).fixedSize(horizontal:false,vertical:true)
                    if revoked {
                        Text("已停用原链接和二维码。").foregroundStyle(Palette.good).font(.callout)
                    }
                    Button {requestLink(.share)} label:{
                        HStack {
                            if working {ProgressView().tint(.white)}
                            Text(working ? "正在准备链接…":storedGrant ? "分享进度链接":"创建并分享链接")
                        }
                    }.buttonStyle(RedButton(compact:true)).padding(.top,4)
                    VStack(spacing:0){
                        ActionRow(title:copied ? "链接已复制":storedGrant ? "复制链接":"创建并复制链接",
                                  symbol:copied ? "checkmark":"doc.on.doc",chevron:false,height:48){requestLink(.copy)}
                        Divider()
                        ActionRow(title:storedGrant ? "显示二维码":"创建进度二维码",symbol:"qrcode",height:48){requestLink(.qr)}
                    }
                }
                .navigationDestination(isPresented:$showQR){
                    if let publishedURL {QRSheet(url:publishedURL)}
                }
            } else if model.hasReviewConflict || model.invalidProof {
                Text("暂时不能分享。你仍可停用之前的链接。").noteText()
            } else if model.checking {
                ProgressView("正在复核，稍后即可分享。")
            } else {
                Text("收到回执后，就可以分享进度。").noteText()
            }
            if model.canExportHTML {
                Divider()
                VStack(alignment:.leading,spacing:8) {
                    Label("完整凭证",systemImage:"doc.richtext").font(.headline)
                    Text("HTML 文件含原文、署名、签名公钥和完整证明。对方可永久保存，发送后无法撤回。").noteText()
                    Button {
                        guard model.canExportHTML else {return}
                        do {sending=try ShareArtifact(record:model.record,block:model.bitcoin)}
                        catch {self.error=error.localizedDescription}
                    } label:{Label("发送凭证文件",systemImage:"square.and.arrow.up")}
                        .buttonStyle(LineButton())
                }
            }
            if storedGrant && model.isOwner {
                Divider()
                Button(role:.destructive) {showStop=true} label:{
                    Text(revoking ? "正在停用…":"停用进度链接")
                        .font(.body).foregroundStyle(Palette.red).frame(maxWidth:.infinity,minHeight:46)
                }
            }
        }
        .interactiveDismissDisabled(busy).disabled(busy)
        .onAppear{storedGrant=ShareAccess.hasGrant(model.record)}
        .sensoryFeedback(.success,trigger:copied){_,new in new}
        .alert("停用进度链接？",isPresented:$showStop) {
            Button("停用链接",role:.destructive){stop()}
            Button("取消",role:.cancel){}
        } message:{
            Text("原链接和二维码将失效。已保存的内容、凭证文件和比特币记录不受影响。再次分享会生成新链接。")
        }
        .alert("分享未完成",isPresented:Binding(get:{error != nil},set:{if !$0 {error=nil}})){
            Button("好",role:.cancel){}
        } message:{ Text(error ?? "") }
        .sheet(isPresented:$showLink){ if let publishedURL {ProgressLinkSheet(url:publishedURL)} }
        .sheet(item:$sending){ SharePresentation(artifact:$0) }
        .tint(Palette.ink)
    }
    private func expose(_ url:URL,as purpose:LinkAction) {
        switch purpose {
        case .share:showLink=true
        case .copy:
            UIPasteboard.general.setItems([["public.utf8-plain-text":url.absoluteString]],options:[.localOnly:true])
            copied=true
            Task {try? await Task.sleep(nanoseconds:1_800_000_000);copied=false}
        case .qr:showQR=true
        }
    }
    private func requestLink(_ purpose:LinkAction) {
        // Called only by an explicit create/share/copy/QR tap. Opening or
        // dismissing this sheet alone must never disclose a signed document.
        guard model.canOfferLink,!busy else {return}
        if let publishedURL {expose(publishedURL,as:purpose);return}
        working=true
        let original=model.record
        Task {
            defer {working=false}
            do {
                let grant=try Files.progressGrant(original)
                storedGrant=true
                let url=try await grant.publish()
                guard model.record.id==original.id,model.canOfferLink else {return}
                revoked=false;publishedURL=url
                expose(url,as:purpose)
            } catch { self.error=error.localizedDescription }
        }
    }
    private func stop() {
        guard !busy,storedGrant,model.isOwner else {return}
        revoking=true
        Task {
            defer {revoking=false}
            do {
                try await ShareAccess.revoke(model.record)
                publishedURL=nil;storedGrant=false;revoked=true;copied=false
            } catch { self.error=error.localizedDescription }
        }
    }
}

private struct ProgressLinkSheet:UIViewControllerRepresentable {
    let url:URL
    func makeUIViewController(context:Context)->UIActivityViewController {
        UIActivityViewController(activityItems:[url],applicationActivities:nil)
    }
    func updateUIViewController(_ controller:UIActivityViewController,context:Context){}
}

struct QRSheet: View {
    let url: URL
    private func makeQR() -> UIImage? {
        let data = url.absoluteString.data
        guard data.count <= 2900 else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message=data;filter.correctionLevel = data.count>2100 ? "L":"M"
        guard let raw = filter.outputImage else { return nil }
        let image=raw.transformed(by:.init(scaleX:8,y:8))
        guard let cg=CIContext().createCGImage(image,from:image.extent) else { return nil }
        return UIImage(cgImage:cg)
    }
    var body: some View {
        SheetFrame(title:"进度二维码",pushed:true) {
            if let code = makeQR() {
                Image(uiImage:code).interpolation(.none).resizable().scaledToFit().padding(16)
                    .background(.white).frame(maxWidth:365).frame(maxWidth:.infinity)
                    .accessibilityLabel("查看誓言进度的二维码")
            } else { Text("暂时无法生成二维码，请分享进度链接。").noteText() }
            Text("扫码只显示誓言、署名、时间和进度。请只分享给信任的人。").noteText()
            ShareLink(item:url) { Label("分享链接",systemImage:"square.and.arrow.up") }.buttonStyle(RedButton())
        }
    }
}
