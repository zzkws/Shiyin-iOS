import SwiftUI
import UIKit

// A profile contains only a local alias and a public key. The secret never
// enters view state, the pasteboard or an exported receipt.
struct KeyManagementView: View {
    @EnvironmentObject private var vault: Vault
    @Environment(\.dynamicTypeSize) private var size
    @State private var selected: SigningProfile?
    @State private var creating = false
    @State private var notice = ""

    var body: some View {
        VStack(alignment:.leading,spacing:17) {
            HStack(spacing:9) {
                Text("我的密钥").font(Palette.title(30)).accessibilityAddTraits(.isHeader)
                Spacer(minLength:0)
                if let keys=vault.directory, !keys.profiles.isEmpty {
                    Button { notice="";creating=true } label: {
                        Image(systemName:"plus").font(.title3.weight(.medium))
                            .frame(width:44,height:44).background(Palette.soft,in:Circle())
                    }.foregroundStyle(Palette.ink).accessibilityLabel("创建密钥")
                }
            }
            if let directory=vault.directory {
                if directory.profiles.isEmpty {
                    Text("第一次签署时，会自动为你创建签名密钥。你也可以现在创建，给它起个名字。").noteText()
                    Button { notice="";creating=true } label: {
                        Label("创建密钥",systemImage:"plus")
                    }.buttonStyle(LineButton())
                } else {
                    VStack(spacing:0) {
                        ForEach(directory.profiles) { profile in
                            let count=vault.records.filter{$0.vow.key==profile.publicKey}.count
                            Divider()
                            Button { selected=profile; notice="" } label: {
                                KeyRow(profile:profile,isDefault:directory.preferred==profile.publicKey,
                                       count:count,selected:nil)
                            }.buttonStyle(.plain).accessibilityLabel("管理密钥，"+profile.name)
                                .accessibilityValue((directory.preferred==profile.publicKey ? "默认，":"")+"\(count) 份誓言")
                        }
                        Divider()
                    }
                }
                if !notice.isEmpty { KeyNotice(text:notice) }
                VStack(alignment:.leading,spacing:8) {
                    Label("私钥只保存在这台设备上",systemImage:"lock")
                        .font(.subheadline.weight(.medium))
                    Text("凭证和备份不含私钥。认领旧誓言时，请使用原设备上签署时的 App。").noteText()
                }.padding(.vertical,4)
            } else { KeyLoadStatus() }
        }
        .padding(23).frame(maxWidth:.infinity,alignment:.leading).letter(false)
        .sheet(isPresented:$creating) {
            KeyNameSheet(mode:.new,select:false) { name in notice="已创建「"+name+"」。" }
                .presentationDetents(size.isAccessibilitySize ? [.large]:[.medium,.large])
        }
        .sheet(item:$selected){key in
            KeyDetails(initial:key)
        }
    }
}

struct KeyLoadStatus: View {
    @EnvironmentObject private var vault: Vault
    var body: some View {
        if let problem=vault.keyMessage {
            KeyNotice(text:problem,problem:true)
            Button("重新读取密钥") {Task{await vault.reloadKeys()}}.buttonStyle(LineButton())
        } else {ProgressView("正在读取密钥…").frame(minHeight:50)}
    }
}

private struct KeyNotice: View {
    let text:String
    var problem=false
    var body:some View {
        Label {Text(verbatim:text).fixedSize(horizontal:false,vertical:true)}
            icon:{Image(systemName:problem ? "exclamationmark.circle":"checkmark.circle.fill")}
            .font(.callout.weight(.medium)).foregroundStyle(problem ? Palette.red:Palette.good)
            .accessibilityIdentifier("key-status")
    }
}

private struct KeyRow:View {
    let profile:SigningProfile
    let isDefault:Bool
    let count:Int?
    let selected:Bool?
    @Environment(\.dynamicTypeSize) private var size
    var body:some View {
        HStack(spacing:13) {
            if size < .xxLarge {
                Image(systemName:"key.horizontal").font(.system(size:19,weight:.medium))
                    .foregroundStyle(Palette.red).frame(width:41,height:41)
                    .background(Palette.red.opacity(0.07),in:Circle()).accessibilityHidden(true)
            }
            VStack(alignment:.leading,spacing:6) {
                let layout = size.isAccessibilitySize ?
                    AnyLayout(VStackLayout(alignment:.leading,spacing:4)):AnyLayout(HStackLayout(spacing:7))
                layout {
                    Text(verbatim:profile.name).font(.body.weight(.semibold)).fixedSize(horizontal:false,vertical:true)
                    if isDefault {
                        Text("默认").font(.caption.weight(.medium)).foregroundStyle(Palette.red).fixedSize()
                            .padding(.horizontal,7).padding(.vertical,2)
                            .background(Palette.red.opacity(0.08),in:RoundedRectangle(cornerRadius:5))
                    }
                }
                if let count {
                    Text(verbatim:"已签署 \(count) 份誓言")
                        .font(.footnote).monospacedDigit().foregroundStyle(Palette.muted)
                        .fixedSize(horizontal:false,vertical:true)
                }
            }.multilineTextAlignment(.leading)
            Spacer(minLength:1)
            if let selected {
                Image(systemName:selected ? "checkmark.circle.fill":"circle")
                    .font(.title3).foregroundStyle(selected ? Palette.red:Palette.rule)
            } else {
                Image(systemName:"chevron.right").font(.footnote.weight(.medium)).foregroundStyle(Palette.muted)
            }
        }
        .padding(.vertical,15).contentShape(Rectangle())
    }
}

struct KeyPickerSheet:View {
    @Environment(\.dynamicTypeSize) private var size
    @EnvironmentObject private var vault:Vault
    @Environment(\.dismiss) private var dismiss
    @State private var creating=false
    var body:some View {
        SheetFrame(title:"选择签名密钥") {
            if let directory=vault.directory {
                if directory.profiles.isEmpty {
                    Text("首次签署时会自动创建。想提前命名，也可以现在创建。").noteText()
                } else {
                    Text("选择只对这份誓言生效。密钥名称仅自己可见。").noteText()
                    VStack(spacing:0) {
                        ForEach(directory.profiles) { key in
                            let picked=vault.signingPlan?.publicKey==key.publicKey
                            Divider()
                            Button {
                                vault.choose(key)
                                dismiss()
                            } label: {
                                KeyRow(profile:key,isDefault:directory.preferred==key.publicKey,count:nil,selected:picked)
                            }.buttonStyle(.plain)
                                .accessibilityLabel("选择密钥，"+key.name)
                                .accessibilityValue((directory.preferred==key.publicKey ? "默认密钥，":"")+"指纹 "+key.shortID)
                                .accessibilityAddTraits(picked ? .isSelected:[])
                        }
                        Divider()
                    }
                }
                Button {creating=true} label: {
                    Label("创建密钥",systemImage:"plus")
                }.buttonStyle(LineButton())
                .navigationDestination(isPresented:$creating){
                    KeyNameSheet(mode:.new,select:true,pushed:true){ _ in dismiss() }
                }
            } else { KeyLoadStatus() }
        }
    }
}

private struct KeyNameSheet: View {
    enum Mode {
        case new
        case rename(SigningProfile)
    }
    let mode:Mode
    let select:Bool
    var pushed=false
    let done:(String)->Void
    @State private var name=""
    @State private var saving=false
    @State private var error=""
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var vault:Vault
    private var existing:SigningProfile? {
        if case let .rename(key)=mode{return key}
        return nil
    }
    private var suggestion:String { vault.directory?.suggestion ?? SigningProfile.firstName }
    private var button:String { existing != nil ? "保存名称":select ? "创建并使用":"创建" }
    var body:some View {
        SheetFrame(title:existing==nil ? "创建密钥":"修改密钥名称",pushed:pushed) {
            VStack(alignment:.leading,spacing:9) {
                Text("密钥名称").font(.subheadline.weight(.medium))
                TextField(suggestion,text:$name).textInputAutocapitalization(.never)
                    .autocorrectionDisabled().font(.body).submitLabel(.done)
                    .padding(.horizontal,14).frame(minHeight:50)
                    .background(Palette.soft.opacity(0.6),in:RoundedRectangle(cornerRadius:10))
                    .overlay(RoundedRectangle(cornerRadius:10).stroke(Palette.rule,lineWidth:0.8))
                    .accessibilityLabel("密钥名称")
                    .onChange(of:name){error=""}
                Text("最多 16 个字，只在本机显示。不会写进誓言。").noteText()
            }
            if !error.isEmpty {KeyNotice(text:error,problem:true)}
            if existing==nil {
                Text("公钥会随誓言保存。私钥保存在本机钥匙串里，换手机时不会自动转移。").noteText()
            } else {
                Text("修改名称会保留原来的密钥，已签署的誓言不受影响。").noteText()
            }
            Button(saving ? "正在保存…":button){save()}.buttonStyle(RedButton(compact:true))
                .disabled(saving || (existing != nil && name.cleaned.isEmpty))
        }
        .onAppear {if let existing {name=existing.name}}
        .interactiveDismissDisabled(saving)
    }
    private func save(){
        guard !saving else{return}
        let chosen = name.cleaned.isEmpty && existing==nil ? suggestion : name.cleaned
        saving=true
        Task {
            defer {saving=false}
            do {
                if let existing { try await vault.rename(existing,to:chosen) }
                else { try await vault.createKey(chosen,select:select) }
                done(chosen)
                if !select {dismiss()}
            } catch {self.error=error.localizedDescription}
        }
    }
}

private struct KeyDetails:View {
    @Environment(\.dynamicTypeSize) private var size
    let initial:SigningProfile
    @EnvironmentObject private var vault:Vault
    @State private var editing=false
    @State private var notice=""
    @State private var problem=false
    @State private var working=false
    @State private var checked=false
    private var key:SigningProfile { vault.directory?.profile(for:initial.publicKey) ?? initial }
    private var isDefault:Bool {vault.directory?.preferred==key.publicKey}
    private var count:Int {vault.records.filter{$0.vow.key==key.publicKey}.count}
    var body:some View {
        SheetFrame(title:"密钥详情") {
            VStack(alignment:.leading,spacing:12) {
                Text(verbatim:key.name).font(Palette.title(23)).fixedSize(horizontal:false,vertical:true)
                Text(verbatim:(isDefault ? "默认密钥"+(size >= .xxLarge ? "\n":"　·　"):"")+"已签署 \(count) 份誓言")
                    .font(.subheadline).foregroundStyle(Palette.muted).fixedSize(horizontal:false,vertical:true)
            }.padding(17).frame(maxWidth:.infinity,alignment:.leading)
                .background(Palette.soft.opacity(0.65),in:RoundedRectangle(cornerRadius:13))
            if !notice.isEmpty {KeyNotice(text:notice,problem:problem)}
            if !isDefault {
                Button("设为默认密钥") {
                    run {
                        try await vault.setDefault(key)
                        show(vault.draft.signingPublicKey==nil ? "已设为默认，写誓言时仍可切换。":"已设为默认。这份草稿仍用你选的密钥。")
                    }
                }.buttonStyle(RedButton(compact:true)).disabled(working)
            }
            VStack(spacing:0) {
                ActionRow(title:"修改名称",symbol:"pencil"){editing=true}.disabled(working)
                    .navigationDestination(isPresented:$editing) {
                        KeyNameSheet(mode:.rename(key),select:false,pushed:true){_ in show("名称已修改，原来的签名仍然有效。")}
                    }
                Divider()
                ActionRow(title:checked ? "再次核对密钥":"核对密钥",symbol:"checkmark.shield",chevron:false) {
                    run {
                        try await SigningService.shared.test(key)
                        checked=true;show("公钥与本机私钥配对成功。")
                    }
                }.disabled(working)
                Divider()
                DisclosureGroup {
                    VStack(alignment:.leading,spacing:12) {
                        Text("签名公钥").noteText()
                        Text(verbatim:key.publicKey.b64).font(.system(.footnote,design:.monospaced))
                            .textSelection(.enabled).fixedSize(horizontal:false,vertical:true).accessibilityIdentifier("my-public-key")
                        Button {
                            UIPasteboard.general.setItems([["public.utf8-plain-text":key.publicKey.b64]],options:[.localOnly:true])
                            show("公钥已复制。")
                        } label:{Label("复制公钥",systemImage:"doc.on.doc").font(.callout.weight(.medium)).frame(minHeight:44)}
                        Text("公钥指纹 · SHA-256").noteText()
                        Text(verbatim:key.fingerprint).font(.system(.footnote,design:.monospaced))
                            .textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                        Text("使用同一公钥签署的多份完整凭证可能被关联。").noteText()
                    }.padding(.top,8)
                } label: {Label("公钥与指纹",systemImage:"key.horizontal").font(.body.weight(.medium)).frame(minHeight:52)}
                    .tint(Palette.muted)
            }
            Divider()
            Text("怎样认领誓言？").font(.body.weight(.medium))
            Text("从誓言簿打开誓言，点发誓人的署名，再点「认领这份誓言」。App 会找到当时使用的密钥。").noteText()
        }
    }
    private func show(_ message:String,failed:Bool=false){notice=message;problem=failed}
    private func run(_ action:@escaping () async throws ->Void) {
        guard !working else{return}
        working=true;notice=""
        Task {defer{working=false};do{try await action()}catch{show(error.localizedDescription,failed:true)}}
    }
}
