import SwiftUI
import UIKit

struct ComposeView: View {
    let narrow: Bool
    let pageHeight: CGFloat
    @EnvironmentObject private var vault: Vault
    @Environment(\.dynamicTypeSize) private var dynamicSize
    @Environment(\.horizontalSizeClass) private var widthClass
    @State private var sheet: EditorSheet?
    @State private var isEditing = false
    @State private var focusRequest = 0
    @State private var bodyError = false
    @State private var nameError = false
    @State private var writingTitle = false
    @State private var titleRequest = 0
    @FocusState private var signing: Bool
    @ScaledMetric(relativeTo:.body) private var lineHeight: CGFloat = 40
    private var lineCount: Int {
        if dynamicSize.isAccessibilitySize { return 3 }
        let minimum = narrow ? 4 : 5
        guard pageHeight > 0 else { return minimum }
        // Leave room for the name, signing key, privacy notice and review
        // button. Long text can still scroll within the editor.
        let available = pageHeight - (narrow ? 480 : 577)
        let maximum = widthClass == .regular ? 16 : 11
        return min(maximum, max(minimum, Int(available / max(1,lineHeight))))
    }
    private var count: Int { vault.draft.text.cleaned.unicodeScalars.count }
    private var titleCount: Int { vault.draft.effectiveTitle.unicodeScalars.count }
    private var nameCount: Int { vault.draft.by.cleaned.unicodeScalars.count }
    private var hasBodyIssue: Bool { count > SignedVow.limit || (count==0 && bodyError) }
    private var hasNameIssue: Bool { nameCount > SignedVow.byLimit || (nameCount==0 && nameError) }
    private enum EditorSheet: Identifiable {
        case choose
        case confirm(Draft,SigningPlan)
        var id: String { switch self {case .choose:return "keys";case .confirm:return "confirm"} }
    }
    var body: some View {
        VStack(spacing:narrow ? 14:18) {
            VStack(alignment:.leading,spacing:0) {
                PaperDate(date:Date())
                titleEditor.padding(.top,9).padding(.bottom,8)
                if titleCount > SignedVow.titleLimit || (writingTitle && titleCount >= SignedVow.titleLimit-4) {
                    allowance(titleCount,SignedVow.titleLimit,missing:"")
                }
                editor
                if count >= 216 || hasBodyIssue {
                    allowance(count,SignedVow.limit,missing:"请写下你的誓言。")
                }
                VStack(alignment:.leading,spacing:0) {
                    let layout = dynamicSize >= .xxLarge ?
                        AnyLayout(VStackLayout(alignment:.leading,spacing:2)):AnyLayout(HStackLayout(spacing:17))
                    layout {
                        Text("发誓人").font(.body.weight(.medium)).accessibilityHidden(true)
                        TextField("",text:$vault.draft.by,prompt:Text("姓名或昵称").foregroundColor(Palette.muted))
                            .textFieldStyle(.plain).focused($signing)
                            .textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.done)
                            .frame(maxWidth:.infinity,minHeight:46,alignment:.leading)
                            .contentShape(Rectangle()).onTapGesture { signing=true }
                            .onSubmit {endEditing()}
                            .accessibilityLabel("发誓人")
                    }
                    if nameCount>=18 || hasNameIssue {
                        allowance(nameCount,SignedVow.byLimit,missing:"请填写姓名或昵称。").padding(.bottom,6)
                    }
                }.padding(.top,9)
                Divider()
                signature
            }
            .padding(.horizontal,narrow ? 23:27).padding(.top,26).padding(.bottom,13).letter()
            Label {
                Text("仅提交数字指纹，原文由你决定是否分享。")
                    .font(.subheadline).fixedSize(horizontal:false,vertical:true).lineSpacing(3)
            } icon: {
                Image(systemName:"lock").font(.subheadline).accessibilityHidden(true)
            }.foregroundStyle(Palette.muted).frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,6)
            Button("核对誓言",action:review).buttonStyle(RedButton())
                .accessibilityHint("先核对标题、正文、发誓人和签名，此时还可以修改。")
                .disabled(vault.sealing)
        }
        .onChange(of:vault.draft.text) { if count>0 || vault.sealing {bodyError=false} }
        .onChange(of:vault.draft.by) { if nameCount>0 || vault.sealing {nameError=false} }
        .sheet(item:$sheet) { pick in
            switch pick {
            case .choose:
                KeyPickerSheet().presentationDetents(dynamicSize.isAccessibilitySize ? [.large]:[.medium,.large])
            case let .confirm(draft,plan):
                ConfirmSheet(draft:draft,plan:plan){ sheet=nil }
                    .presentationDetents(confirmationSizes(plan))
            }
        }
    }
    private func confirmationSizes(_ plan:SigningPlan)->Set<PresentationDetent> {
        if dynamicSize >= .xxLarge || count>72 || titleCount>14 {return [.large]}
        // The first signature needs room to explain where the key is kept.
        // Let people expand the page if they open the technical explanation.
        let extra:CGFloat=(plan == .first ? 62:0)+(dynamicSize >= .xLarge ? 44:0)
        let lines=CGFloat(min(4,(count+15)/16))
        return [.height(424+extra+lines*30),.large]
    }
    // Keep a real single-line field in the focus chain. When it is not active
    // the heading wraps, so the complete title remains readable at large sizes.
    private var titleEditor:some View {
        ZStack(alignment:.leading) {
            if !writingTitle {
                HStack(alignment:.firstTextBaseline,spacing:9) {
                    Text(verbatim:vault.draft.effectiveTitle).kerning(1)
                        .font(Palette.title(32)).lineLimit(titleCount > SignedVow.titleLimit ? 3:nil)
                        .fixedSize(horizontal:false,vertical:true)
                    Image(systemName:"pencil").font(.body.weight(.medium)).foregroundStyle(Palette.muted)
                }.accessibilityHidden(true).allowsHitTesting(false)
            }
            HStack(spacing:0) {
                TitleInput(value:$vault.draft.title,editing:$writingTitle,focusRequest:titleRequest,
                           rejected:{vault.message=AppIssue("标题过长","请将标题缩短至 32 个字以内，详细内容可以写在正文里。")}) {
                    focusRequest += 1
                }.frame(minHeight:44)
                if writingTitle && vault.draft.title != "" {
                    Button {vault.draft.title = ""} label: {
                        Image(systemName:"xmark.circle.fill").font(.body).foregroundStyle(Palette.muted)
                            .frame(width:44,height:44).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel("清空标题")
                        .accessibilityHint("恢复「我的誓言」。")
                }
            }
        }.frame(maxWidth:.infinity,minHeight:44,alignment:.leading).contentShape(Rectangle())
            .onTapGesture {if !writingTitle {titleRequest += 1}}
    }
    private var editor:some View {
        ZStack(alignment:.topLeading) {
            VStack(spacing:0) {
                ForEach(0..<lineCount,id:\.self) { _ in
                    Rectangle().fill(Palette.rule.opacity(0.70)).frame(height:0.75)
                        .frame(height:lineHeight,alignment:.bottom)
                }
            }.accessibilityHidden(true)
            if vault.draft.text.isEmpty && !isEditing {
                Text(dynamicSize.isAccessibilitySize ? "我愿…":"写下你的誓言…").font(Palette.title(18,bold:false)).foregroundStyle(Palette.muted)
                    .frame(minHeight:lineHeight,alignment:.leading).allowsHitTesting(false).accessibilityHidden(true)
            }
            RuledText(text:$vault.draft.text,editing:$isEditing,focusRequest:focusRequest,lineHeight:lineHeight,
                      needsName:nameCount == 0 || nameCount>SignedVow.byLimit) {
                signing=true
            }
                .frame(height:lineHeight*CGFloat(lineCount))
        }
    }
    private var signature: some View {
        let plan=vault.signingPlan
        let value:String
        if plan == .first {value="签署时自动创建"}
        else if let plan { value=plan.name }
        else if vault.keyMessage != nil { value="重新读取" }
        else if vault.directory == nil { value="正在读取…" }
        else { value="请重新选择" }
        return ActionRow(title:"签名",value:value,tone:plan == nil && vault.directory != nil ? Palette.red:Palette.muted,height:50) {
            endEditing()
            sheet = .choose
        }.accessibilityLabel("选择签名密钥").accessibilityValue(value)
    }
    private func allowance(_ used:Int,_ max:Int,missing:String) ->some View {
        let copy = used==0 ? missing : used>max ? "超过 \(used-max) 个字，最多 \(max) 个字。" : "\(used) / \(max)"
        return Text(verbatim:copy).font(.footnote).monospacedDigit()
            .foregroundStyle(used==0 || used>max ? Palette.red:Palette.muted)
            .frame(maxWidth:.infinity,alignment:used>0 && used<=max ? .trailing:.leading).padding(.top,6)
    }
    private func review() {
        endEditing()
        // Commit marked Chinese text and first-responder changes before making
        // the immutable copy shown on the confirmation sheet.
        Task { @MainActor in
            await Task.yield()
            guard sheet == nil, !vault.sealing else {return}
            if titleCount>SignedVow.titleLimit {titleRequest += 1;return}
            bodyError=count==0
            if hasBodyIssue {focusRequest += 1;return}
            nameError=nameCount==0
            if hasNameIssue {signing=true;return}
            do {
                try SignedVow.validateNew(vault.draft.text.cleaned,by:vault.draft.by.cleaned,title:vault.draft.effectiveTitle)
                guard let plan=vault.signingPlan else {sheet = .choose;return}
                bodyError=false;nameError=false
                sheet = .confirm(vault.draft,plan)
            } catch {vault.message=AppIssue("请检查誓言",error.localizedDescription)}
        }
    }
    private func endEditing() {
        signing=false;isEditing=false
        let scenes=UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for scene in scenes where scene.activationState == .foregroundActive {
            scene.keyWindow?.endEditing(true)
        }
    }
}

// Preselect only the default on entry. Keep the normal iOS cursor and
// selection behaviour for a custom heading, including on iOS 17.
private struct TitleInput:UIViewRepresentable {
    @Binding var value:String?
    @Binding var editing:Bool
    let focusRequest:Int
    let rejected:()->Void
    let next:()->Void
    func makeCoordinator()->Coordinator {Coordinator(self)}
    func makeUIView(context:Context)->UITextField {
        let field=UITextField()
        field.delegate=context.coordinator
        field.addTarget(context.coordinator,action:#selector(Coordinator.changed(_:)),for:.editingChanged)
        field.returnKeyType = .next
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.smartQuotesType = .no
        field.smartDashesType = .no
        field.accessibilityLabel="誓言标题"
        field.accessibilityHint="轻点修改。清空后恢复「我的誓言」。"
        field.adjustsFontForContentSizeCategory=true
        if let font=UIFont(name:"SongtiSC-Bold",size:32) {
            field.font=UIFontMetrics(forTextStyle:.body).scaledFont(for:font)
        } else {
            let base=UIFontDescriptor.preferredFontDescriptor(withTextStyle:.largeTitle)
            let serif=base.withDesign(.serif) ?? base
            field.font=UIFont(descriptor:serif.withSymbolicTraits(.traitBold) ?? serif,size:0)
        }
        field.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        field.setContentHuggingPriority(.defaultLow,for:.horizontal)
        return field
    }
    func updateUIView(_ field:UITextField,context:Context) {
        let focus = context.coordinator.owner.focusRequest != focusRequest
        context.coordinator.owner=self
        field.textColor=editing ? UIColor(Palette.ink):.clear
        field.placeholder=editing ? SignedVow.defaultTitle:nil
        let content=editing ? (value ?? SignedVow.defaultTitle) : SignedVow.effectiveTitle(value ?? "")
        if field.markedTextRange==nil,field.text != content {field.text=content}
        if focus {
            DispatchQueue.main.async { [weak field] in
                guard let field,field.window != nil,!field.isFirstResponder else {return}
                field.becomeFirstResponder()
            }
        }
    }
    final class Coordinator:NSObject,UITextFieldDelegate {
        var owner:TitleInput
        init(_ owner:TitleInput){self.owner=owner}
        func textField(_ field:UITextField,shouldChangeCharactersIn range:NSRange,replacementString text:String)->Bool {
            // Allow over-limit editing, but don't let a huge paste exceed the
            // on-disk draft envelope or grow an unbounded heading.
            let length=(field.text ?? "").utf16.count
            guard text.isEmpty || length-range.length+text.utf16.count<=4096 else {owner.rejected();return false}
            return true
        }
        func textFieldDidBeginEditing(_ field:UITextField) {
            if field.text==SignedVow.defaultTitle {owner.value=nil}
            owner.editing=true
            guard field.text==SignedVow.defaultTitle else {return}
            DispatchQueue.main.async { [weak field] in
                guard let field,field.isFirstResponder,field.markedTextRange==nil,
                      field.text==SignedVow.defaultTitle else {return}
                field.selectedTextRange=field.textRange(from:field.beginningOfDocument,to:field.endOfDocument)
            }
        }
        @objc func changed(_ field:UITextField) {
            if field.markedTextRange==nil {owner.value=field.text}
        }
        func textFieldDidEndEditing(_ field:UITextField) {
            let title=SignedVow.effectiveTitle(field.text ?? "")
            owner.value=title==SignedVow.defaultTitle ? nil:title
            owner.editing=false
        }
        func textFieldShouldReturn(_ field:UITextField)->Bool {
            field.unmarkText()
            field.resignFirstResponder()
            owner.next()
            return false
        }
    }
}

// With a hardware keyboard iOS can leave the accessory floating above
// the tab bar. Only offer it while an on-screen keyboard takes up space.
private final class WritingToolbar:UIToolbar {
    func prepare() {
        sizeToFit()
        present(false)
        NotificationCenter.default.addObserver(self,selector:#selector(frameChanged(_:)),
            name:UIResponder.keyboardWillChangeFrameNotification,object:nil)
        NotificationCenter.default.addObserver(self,selector:#selector(frameChanged(_:)),
            name:UIResponder.keyboardDidChangeFrameNotification,object:nil)
    }
    @objc private func frameChanged(_ note:Notification) {
        guard let rect=note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else {return}
        present(rect.height>max(110,bounds.height*2))
    }
    private func present(_ visible:Bool) {
        alpha=visible ? 1:0
        isUserInteractionEnabled=visible
        accessibilityElementsHidden = !visible
    }
}

// UITextView keeps the native Chinese IME intact. Never truncate a marked
// composition or replace it with a SwiftUI update mid-keystroke.
struct RuledText: UIViewRepresentable {
    @Binding var text: String
    @Binding var editing: Bool
    let focusRequest:Int
    let lineHeight: CGFloat
    let needsName: Bool
    let next: ()->Void
    func makeCoordinator() -> Delegate { Delegate(self) }
    func makeUIView(context: Context) -> UITextView {
        let v = UITextView()
        v.delegate = context.coordinator
        // A multi-line editor needs Return for line breaks. Keep its one
        // contextual action with the keyboard, including on compact phones.
        let toolbar=WritingToolbar()
        let action=UIBarButtonItem(title:needsName ? "下一项":"完成",style:.done,
                                   target:context.coordinator,action:#selector(Delegate.advance))
        action.accessibilityHint=needsName ? "前往发誓人，填写姓名或昵称。":"收起键盘，继续核对誓言。"
        toolbar.items=[UIBarButtonItem(systemItem:.flexibleSpace),action]
        toolbar.prepare()
        v.inputAccessoryView=toolbar
        context.coordinator.editor=v
        context.coordinator.action=action
        v.backgroundColor = .clear; v.textContainer.lineFragmentPadding = 0
        v.isScrollEnabled = true; v.showsVerticalScrollIndicator = true
        v.autocorrectionType = .no; v.smartQuotesType = .no
        v.keyboardDismissMode = .interactive;v.textAlignment = .natural
        v.accessibilityLabel = "誓言正文"
        v.accessibilityHint = "写下你的誓言，最多 240 个字"
        v.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        v.text = text
        style(v)
        return v
    }
    private func style(_ v: UITextView) {
        let fontSize = max(17,lineHeight*0.455)
        let font = UIFont(name:"SongtiSC-Regular",size:fontSize) ?? UIFont.systemFont(ofSize:fontSize)
        let para = NSMutableParagraphStyle()
        para.minimumLineHeight = lineHeight
        para.maximumLineHeight = lineHeight
        para.lineBreakMode = .byWordWrapping
        let style: [NSAttributedString.Key:Any] = [
            .font:font, .foregroundColor:UIColor(Palette.ink),
            .paragraphStyle:para, .baselineOffset:(lineHeight-font.lineHeight)*0.45
        ]
        v.textContainerInset = .zero
        if v.textStorage.length>0 { v.textStorage.setAttributes(style,range:NSRange(location:0,length:v.textStorage.length)) }
        v.typingAttributes = style
    }
    func updateUIView(_ v:UITextView,context:Context) {
        let request=context.coordinator.owner.focusRequest != focusRequest
        let prev=context.coordinator.owner.lineHeight
        if needsName != context.coordinator.owner.needsName {
            context.coordinator.action?.title=needsName ? "下一项":"完成"
            context.coordinator.action?.accessibilityHint=needsName ? "前往发誓人，填写姓名或昵称。":"收起键盘，继续核对誓言。"
        }
        context.coordinator.owner=self
        if v.markedTextRange == nil {
            if !v.isFirstResponder && v.text != text { v.text=text;style(v) }
            else if prev != lineHeight { style(v) }
        }
        // Focus is a one-shot instruction. Mirroring isFirstResponder on
        // every redraw can make the two fields steal focus from one another.
        if request {
            DispatchQueue.main.async { [weak v] in
                guard let v,v.window != nil,!v.isFirstResponder else {return}
                v.becomeFirstResponder()
            }
        }
    }
    final class Delegate: NSObject, UITextViewDelegate {
        var owner: RuledText
        weak var editor:UITextView?
        weak var action:UIBarButtonItem?
        init(_ owner: RuledText){ self.owner=owner }
        @objc func advance() {
            guard let editor,editor.isFirstResponder else {return}
            editor.unmarkText()
            let move=owner.needsName
            editor.resignFirstResponder()
            if move {owner.next()}
        }
        func textViewDidChange(_ textView: UITextView) {
            guard textView.markedTextRange == nil else { return }
            owner.text=textView.text
        }
        func textViewDidBeginEditing(_ textView: UITextView) { owner.editing=true }
        func textViewDidEndEditing(_ textView: UITextView) { owner.text=textView.text;owner.editing=false }
        func textView(_ textView:UITextView,shouldChangeTextIn range:NSRange,replacementText text:String) -> Bool {
            textView.textStorage.length - range.length + text.utf16.count <= 8000
        }
    }
}
struct ConfirmSheet: View {
    let draft: Draft
    let plan: SigningPlan
    let finish: () -> Void
    @EnvironmentObject private var vault:Vault
    @State private var committing = false
    @State private var problem = ""
    var body: some View {
        SheetFrame(title:"核对誓言",cancelLabel:"返回修改") {
            VStack(alignment:.leading,spacing:16) {
                Text(verbatim:draft.effectiveTitle).font(Palette.title(25)).fixedSize(horizontal:false,vertical:true)
                    .accessibilityAddTraits(.isHeader)
                Text(verbatim:draft.text.cleaned).font(Palette.title(20,bold:false)).lineSpacing(7)
                    .fixedSize(horizontal:false,vertical:true)
                Text(verbatim:"发誓人　"+draft.by.cleaned)
                    .font(Palette.title(17,bold:false)).multilineTextAlignment(.trailing)
                    .frame(maxWidth:.infinity,alignment:.trailing)
            }.padding(20).background(Palette.soft.opacity(0.65),in:RoundedRectangle(cornerRadius:15))
            VStack(alignment:.leading,spacing:8) {
                if case let .use(key)=plan {
                    Label {Text(verbatim:"使用「"+key.name+"」签署").fixedSize(horizontal:false,vertical:true)}
                        icon:{Image(systemName:"key.horizontal")}
                        .accessibilityIdentifier("confirmed-signing-key")
                } else {
                    Label("将创建「我的签名」",systemImage:"key.horizontal")
                    Text("密钥留在本机。以后认领这份誓言，需要保留签署时的设备和 App。").noteText()
                }
                Text("签署后，标题、正文和署名不能修改。").font(.body.weight(.medium)).fixedSize(horizontal:false,vertical:true).padding(.top,4)
            }
            DisclosureGroup {
                VStack(alignment:.leading,spacing:12) {
                    if case let .use(key)=plan {
                        Text(verbatim:"签名密钥指纹　"+key.shortID).noteText()
                    }
                    Text("原件会存入本机的誓言簿。App 只把数字指纹交给时间戳服务，收到回执后由你决定是否分享。").noteText()
                    Text("比特币记录满 6 次确认并核验通过后，就能保存完整凭证。可能需要几小时，期间可以离开。").noteText()
                }.padding(.top,10)
            } label: {
                Text("签署后会发生什么？").frame(minHeight:44)
            }.font(.subheadline).tint(Palette.muted).foregroundStyle(Palette.muted)
            if !problem.isEmpty {Text(verbatim:problem).font(.callout).foregroundStyle(Palette.red)}
            Button {
                guard !committing else {return}
                committing=true
                Task {
                    defer {committing=false}
                    do {
                        try await vault.seal(.link,confirmed:draft,with:plan)
                        finish()
                    } catch {problem=error.localizedDescription}
                }
            } label:{
                if committing {ProgressView().tint(.white).accessibilityLabel("正在签署")}
                else {Text("签署誓言")}
            }.buttonStyle(RedButton()).disabled(committing)
        }.disabled(committing).interactiveDismissDisabled(committing)
    }
}

struct HelpSheet: View {
    let showExample: () -> Void
    var body: some View {
        SheetFrame(title:"关于誓言印章") {
            Text("为誓言盖章").font(Palette.title(25))
            Text("写下誓言，填上发誓人，核对后签署。轻点「我的誓言」即可改标题，清空后恢复默认。").fixedSize(horizontal:false,vertical:true)
            Button("查看示例凭证",action:showExample).buttonStyle(LineButton())
            NavigationLink {
                DataPrivacy()
            } label: {
                Label("数据与隐私",systemImage:"hand.raised")
                    .frame(maxWidth:.infinity,minHeight:44,alignment:.leading)
                Image(systemName:"chevron.right").font(.footnote).accessibilityHidden(true)
            }.foregroundStyle(Palette.red)
#if SHIYIN_DAY
            SupportMenuItem(document:.support)
#endif
            Divider()
            TransferGuide()
            section("签完可以离开吗？","收到回执后，可以先离开。使用 App 时会自动更新进度。完整证明可能需要几小时。没收到回执就打开原件，点「重新提交」，不用再签一次。")
            section("为什么要确认 6 次？","OpenTimestamps 把多份指纹合并，写入一笔比特币交易。收录这笔交易算第 1 次，后面再接 5 个区块。凭证还需要完整证明和核验结果。点「证明过程」可查看每一步。")
            section("别人能看到什么？","签署时只向时间戳服务提交数字指纹。你创建进度链接时，App 才把签名原件和时间证明发给分享网站核对。网站加密保存所需信息。拿到链接的人能看标题、正文、署名、时间和进度，也能转发。")
            section("怎样停用链接？","在凭证右上角点「分享」，再点「停用进度链接」。旧链接和二维码会一起失效。已保存的内容无法收回。")
            section("如何保存和打开凭证？","凭证生成后点「保存凭证」，选择「文件」里的位置。可以用浏览器打开 HTML，或在「誓言簿」点「导入凭证」。App 只用本机程序核对原件和证明，不运行来路不明的文件脚本。")
            section("凭证可以证明什么？","签名绑定标题、正文、发誓人和设备落款。主网核验通过，说明这份签名原件最迟在相应区块形成时已经存在。区块时间是近似值，设备时间可调整。署名由本人填写，需要另行确认身份。")
            section("离线核验和联网复核有什么区别？","离线可核对原文、署名、签名和随附的区块证明。联网复核会查询公开区块高度，确认区块是否与当前比特币主网一致。只要有来源不一致，就会明确提示。")
            section("如何选择签名密钥？","签署第一份誓言时自动创建。点「签名」可只为这份誓言更换密钥。「我的密钥」可创建、改名、核对或设为默认。更换默认密钥不会改变以前的誓言。")
            section("如何认领和核对签署人？","点凭证上的署名，选择「认领这份誓言」，用本机原密钥完成一次核对。别人可以发来核对码，请你用签署时的密钥回应。私钥只在原设备，不随文件转移。请不要把设备交给不信任的人。")
#if SHIYIN_DAY
            Divider()
            NavigationLink {
                OpenSourceNotices()
            } label: {
                Text("开源组件与许可").frame(maxWidth:.infinity,minHeight:44,alignment:.leading)
                Image(systemName:"chevron.right").font(.footnote).accessibilityHidden(true)
            }.foregroundStyle(Palette.muted)
#endif
            Text(verbatim:"誓言印章 "+(Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "")+" · iOS").noteText()
        }
    }
    private func section(_ heading:String,_ text:String)->some View {
        VStack(alignment:.leading,spacing:4) {
            Divider()
            DisclosureGroup { Text(text).noteText().padding(.top,5) } label: {
                Text(heading).frame(minHeight:48)
            }.font(.body.weight(.medium)).tint(Palette.muted)
        }
    }
}

struct TransferGuide: View {
    var body: some View {
        DisclosureGroup {
            VStack(alignment:.leading,spacing:12) {
                Label("请先保留原来的 App",systemImage:"key.horizontal")
                    .font(.body.weight(.semibold)).foregroundStyle(Palette.ink)
                Text("在原来的 App 打开已完成的誓言，点「保存凭证」把 HTML 存到「文件」。也可以从「更多操作」导出完整的 JSON 备份。")
                Text("在这里打开「誓言簿」，点「导入凭证」。选好文件，核对后点「收进誓言簿」。")
                Text("文件不含私钥或链接管理权限。认领旧誓言、回应核对码或停用原链接，仍需使用原设备上签署时的 App。同名密钥也不能代替原密钥。")
            }.noteText().frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,6)
        } label: {
            Text("怎样带回旧誓言？").frame(minHeight:48)
        }.font(.body.weight(.medium)).tint(Palette.muted)
    }
}

private struct DataPrivacy: View {
    var body: some View {
        SheetFrame(title:"数据与隐私",pushed:true) {
            Text("原文何时会离开设备？").font(Palette.title(23))
            Text("签署时只提交数字指纹。只有你选择分享，别人才能通过你发出的文件或链接看到原文。")
                .fixedSize(horizontal:false,vertical:true)
#if SHIYIN_DAY
            SupportMenuItem(document:.privacy)
#endif
            item("iphone","保存在本机","草稿和誓言簿保存在 App 内。签名私钥保存在这台设备的钥匙串里，凭证、完整备份和核对回应都不含私钥。")
            item("clock","时间证明","App 向 OpenTimestamps 服务提交数字指纹，随后查询回执和区块。比特币网络记录合并后的指纹，不能从中找回你的原文。")
            item("checkmark.shield","核验凭证","导入后使用本机程序检查签名和证明。选择联网复核时，会向公开区块查询服务发送区块高度，不发送你的原文或署名。")
            item("link","分享进度","创建链接或二维码时，分享服务会收到签名原件和证明。拿到链接的人都能读到标题、正文、署名、时间和进度，也能转发链接。")
            item("xmark.circle","停用与移除","从原来的 App 打开誓言，点「分享」再点「停用进度链接」。旧链接和二维码会一起失效。移除本机记录前请先处理链接，别人已经保存的副本无法收回。")
#if SHIYIN_DAY
            item("gearshape","App Fair","打开设置里的 App Fair 介绍时，组件会联网更新应用目录。目录请求不包含你的誓言或密钥。")
#endif
            Text("联网时，接收请求的服务可以看到 IP 地址。导出文件后，保存位置和访问权限由你选择的应用或云盘管理。").noteText()
        }
    }
    private func item(_ symbol:String,_ title:String,_ detail:String)->some View {
        VStack(alignment:.leading,spacing:6) {
            Divider().padding(.bottom,6)
            Label(title,systemImage:symbol).font(.headline).accessibilityAddTraits(.isHeader)
            Text(detail).noteText()
        }
    }
}
