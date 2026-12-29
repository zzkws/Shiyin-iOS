import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum Palette {
    private static func adaptive(_ day:UInt32,_ night:UInt32,contrast:(UInt32,UInt32)?=nil) ->Color {
        Color(uiColor:UIColor { traits in
            let colors = traits.accessibilityContrast == .high ? contrast ?? (day,night) : (day,night)
            let hex = traits.userInterfaceStyle == .dark ? colors.1:colors.0
            return UIColor(red:CGFloat((hex>>16)&255)/255,green:CGFloat((hex>>8)&255)/255,
                           blue:CGFloat(hex&255)/255,alpha:1)
        })
    }
    static let ink = adaptive(0x261F19,0xFFF7ED,contrast:(0x100C09,0xFFFFFF))
    static let muted = adaptive(0x584E42,0xD8CCBE,contrast:(0x32291F,0xF6F0E9))
    static let typeOnStatus=adaptive(0xFFFFFF,0x211D19)
    static let red = adaptive(0x982018,0xFFA595,contrast:(0x741107,0xFFCCC2))
    static let deep = adaptive(0x911D19,0x8F231D)
    static let lacquer = adaptive(0xA8271D,0xB02922)
    static let good = adaptive(0x16593D,0xA0E5C0,contrast:(0x0A452D,0xBEF4D6))
    static let wait = adaptive(0x764610,0xF6C584,contrast:(0x603503,0xFFE0B8))
    static let paper = adaptive(0xFFFCF7,0x2B2723)
    static let edge = adaptive(0xFCF9F2,0x27231F)
    static let soft = adaptive(0xF5EFE6,0x39322B)
    static let rule = adaptive(0xD9CCB8,0x5A4E43,contrast:(0x978875,0xAC9B8B))
    static let desk = adaptive(0xEFEAE0,0x171513)
    static func title(_ size: CGFloat = 28, bold: Bool = true) -> Font {
        let face = bold ? "SongtiSC-Bold" : "SongtiSC-Regular"
        if UIFont(name:face,size:size) != nil { return .custom(face,size:size,relativeTo:.body) }
        // A fixed-size fallback would leave the oath tiny beside its metadata
        // when Songti is absent and the reader uses an accessibility size.
        let style:Font.TextStyle
        switch size {
        case ...18:style = .body
        case ...20:style = .title3
        case ...24:style = .title2
        case ...30:style = .title
        default:style = .largeTitle
        }
        return .system(style,design:.serif,weight:bold ? .semibold:.regular)
    }
    static func image(_ name: String,_ ext: String) -> UIImage? {
        guard let url = Bundle.oathResources.url(forResource:name,withExtension:ext) else { return nil }
        return UIImage(contentsOfFile:url.path)
    }
    static let wax = image("wax","png")
    static let background = image("desk","jpg")
}
// Read the containing window, including an iPad window that is being resized.
// SwiftUI's proposal can shrink with the keyboard. It must not determine how
// many lines of paper are shown or which scene's insets to use.
struct PaperWindow: UIViewRepresentable {
    struct Metrics: Equatable {
        var height: CGFloat = 0
        var bleed = EdgeInsets()
        var shortenedForKeyboard = false
    }
    @Binding var metrics: Metrics

    final class Gauge: UIView {
        var publish: ((Metrics) -> Void)?
        override func didMoveToWindow() { super.didMoveToWindow(); setNeedsLayout() }
        override func safeAreaInsetsDidChange() { super.safeAreaInsetsDidChange(); setNeedsLayout() }
        override func layoutSubviews() {
            super.layoutSubviews()
            guard let window, bounds.height > 0 else { return }
            let area = window.safeAreaInsets
            var value = Metrics(height: max(0,window.bounds.height - area.top - area.bottom))
#if SHIYIN_DAY
            // A newly mounted Day controller can initially be inset. Extend
            // the texture only, never the controls, across the exposed edges.
            let frame = convert(bounds, to:window)
            // Day resizes its controller for a docked keyboard. Unlike a
            // WindowGroup this moves the tab bar on top of the writing area.
            value.shortenedForKeyboard = frame.height + 110 < value.height
            value.bleed = EdgeInsets(
                top: -min(area.top,max(0,frame.minY)),
                leading: -min(area.left,max(0,frame.minX)),
                bottom: -min(area.bottom,max(0,window.bounds.maxY-frame.maxY)),
                trailing: -min(area.right,max(0,window.bounds.maxX-frame.maxX)))
#endif
            let result = value
            DispatchQueue.main.async { [weak self] in self?.publish?(result) }
        }
    }
    func makeUIView(context: Context) -> Gauge {
        let gauge = Gauge()
        gauge.isUserInteractionEnabled = false
        gauge.publish = { if $0 != metrics { metrics = $0 } }
        return gauge
    }
    func updateUIView(_ uiView: Gauge, context: Context) {}
}

private enum PaperBleedKey: EnvironmentKey {
    static let defaultValue = EdgeInsets()
}
extension EnvironmentValues {
    var paperBleed: EdgeInsets {
        get { self[PaperBleedKey.self] }
        set { self[PaperBleedKey.self] = newValue }
    }
}
struct Desk: View {
    @Environment(\.paperBleed) private var bleed
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    var body: some View {
        GeometryReader { geo in
            ZStack {
                Palette.desk
                if let bg = Palette.background {
                    Image(uiImage:bg).resizable().scaledToFill()
                        .frame(width:geo.size.width,height:geo.size.height,alignment:geo.size.width<600 ? .topLeading:.center)
                        .clipped().opacity(opaque || contrast == .increased ? 0:colorScheme == .dark ? 0.055:0.40)
                }
                RadialGradient(colors:[Palette.paper.opacity(0.38),Palette.paper.opacity(0)],center:.center,
                               startRadius:0,endRadius:max(geo.size.width,geo.size.height)*0.72)
            }
        }.padding(bleed).ignoresSafeArea().accessibilityHidden(true).allowsHitTesting(false)
    }
}
struct Wax: View {
    var size: CGFloat
    var body: some View {
        Group {
            if let img = Palette.wax { Image(uiImage:img).resizable().scaledToFit() }
            else { Image(systemName:"seal.fill").resizable().scaledToFit().foregroundStyle(Palette.red) }
        }
        .frame(width:size,height:size).rotationEffect(.degrees(-9))
        .shadow(color:Palette.deep.opacity(0.26),radius:2,x:1,y:3)
        .accessibilityHidden(true).allowsHitTesting(false)
    }
}
struct LetterStyle: ViewModifier {
    var framed: Bool
    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius:18,style:.continuous)
                    .fill(LinearGradient(colors:[Palette.paper,Palette.edge],startPoint:.topLeading,endPoint:.bottomTrailing))
                    .shadow(color:.black.opacity(0.075),radius:2,y:2).shadow(color:.black.opacity(0.06),radius:9,y:5)
                    .overlay {
                        if framed {
                            RoundedRectangle(cornerRadius:11,style:.continuous)
                                .stroke(Palette.rule.opacity(0.69),lineWidth:0.8).padding(9)
                        }
                    }
            }
    }
}
extension View {
    func letter(_ framed: Bool = true) -> some View { modifier(LetterStyle(framed:framed)) }
    func noteText() -> some View { self.font(.subheadline).foregroundStyle(Palette.muted).lineSpacing(4).fixedSize(horizontal:false,vertical:true) }
}
struct RedButton: ButtonStyle {
    var compact = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) var enabled
    func makeBody(configuration:Configuration) -> some View {
        configuration.label.font(.system(.body,design:.default,weight:.semibold))
            .frame(maxWidth:.infinity).frame(minHeight:compact ? 49:54)
            .padding(.horizontal,12).padding(.vertical,typeSize.isAccessibilitySize ? 10:1)
            .multilineTextAlignment(.center).foregroundStyle(Color.white)
            .background(RoundedRectangle(cornerRadius:13)
                .fill(LinearGradient(colors:[Palette.lacquer,Palette.deep],startPoint:.topLeading,endPoint:.bottomTrailing)))
            .shadow(color:Palette.lacquer.opacity(0.11),radius:5,y:3)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.974:1)
            .opacity(enabled ? (configuration.isPressed ? 0.86:1):0.48)
    }
}
struct LineButton: ButtonStyle {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.isEnabled) var enabled
    func makeBody(configuration:Configuration) -> some View {
        configuration.label.font(.callout.weight(.medium))
            .multilineTextAlignment(.center).padding(.horizontal,9)
            .frame(maxWidth:.infinity).frame(minHeight:49)
            .padding(.vertical,typeSize.isAccessibilitySize ? 9:0)
            .foregroundStyle(Palette.ink)
            .background(Palette.paper.opacity(0.95),in:RoundedRectangle(cornerRadius:12))
            .overlay { RoundedRectangle(cornerRadius:12).stroke(Palette.rule,lineWidth:0.8) }
            .opacity(enabled ? (configuration.isPressed ? 0.7:1):0.45)
    }
}
// Sheets represent a single task. Detail screens push within the same
// navigation stack, keeping a familiar Back gesture and one way to close.
struct SheetFrame<Content: View>: View {
    let title:String
    var pushed=false
    var cancelLabel="关闭"
    @ViewBuilder var content:()->Content
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        if pushed { page }
        else {
            NavigationStack {
                page.toolbar {
                    ToolbarItem(placement:.cancellationAction) {
                        Button {dismiss()} label: {
                            if cancelLabel=="返回修改" {Text(cancelLabel).frame(minHeight:44)}
                            else {Image(systemName:"xmark").frame(width:34,height:44)}
                        }.accessibilityLabel(Text(cancelLabel))
                    }
                }
            }
            .tint(Palette.ink).presentationDragIndicator(.visible)
        }
    }
    private var page:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:16,content:content)
                .frame(maxWidth:.infinity,alignment:.leading)
                .padding(.horizontal,22).padding(.top,16).padding(.bottom,28)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .foregroundStyle(Palette.ink)
        .background(Palette.paper.ignoresSafeArea())
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible,for:.navigationBar)
    }
}

/// Lay out the same text views side by side, or top to bottom when they
/// need more room. This keeps their identity and reading order stable when
/// text size changes. No hidden copies, truncation or scaling down.
struct AdaptiveLine:Layout {
    var gap:CGFloat=10
    var rowGap:CGFloat=4
    var spread=true

    private func measure(_ items:Subviews,_ width:CGFloat?) -> (row:Bool,size:CGSize,parts:[CGSize]) {
        let ideal=items.map{$0.sizeThatFits(.unspecified)}
        let natural=ideal.reduce(CGFloat(0)){$0+$1.width}+CGFloat(max(0,items.count-1))*gap
        let limit=width.flatMap{$0.isFinite ? max(0,$0):nil} ?? natural
        if natural<=limit+0.1 {
            return (true,CGSize(width:spread ? limit:natural,height:ideal.map(\.height).max() ?? 0),ideal)
        }
        let sizes=items.map{$0.sizeThatFits(ProposedViewSize(width:limit,height:nil))}
        let used=sizes.reduce(CGFloat(0)){$0+$1.height}+CGFloat(max(0,items.count-1))*rowGap
        return (false,CGSize(width:spread ? limit:min(limit,sizes.map(\.width).max() ?? 0),height:used),sizes)
    }
    func sizeThatFits(proposal:ProposedViewSize,subviews:Subviews,cache:inout ()) ->CGSize {
        measure(subviews,proposal.width).size
    }
    func placeSubviews(in bounds:CGRect,proposal:ProposedViewSize,subviews:Subviews,cache:inout ()) {
        let line=measure(subviews,bounds.width)
        var x=bounds.minX, y=bounds.minY
        for (index,view) in subviews.enumerated() {
            let part=line.parts[index]
            if line.row {
                if spread && index>0 && index==subviews.count-1 {x=bounds.maxX-part.width}
                view.place(at:CGPoint(x:x,y:bounds.midY),anchor:.leading,proposal:ProposedViewSize(part))
                x+=part.width+gap
            } else {
                view.place(at:CGPoint(x:bounds.minX,y:y),anchor:.topLeading,
                           proposal:ProposedViewSize(width:bounds.width,height:part.height))
                y+=part.height+rowGap
            }
        }
    }
}

struct Brand: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    private var productName: some View {
        Text("誓言印章").kerning(2.5).font(Palette.title(24)).foregroundStyle(Palette.ink)
    }
    private var tagline: some View {
        Text("为誓言盖章").kerning(1).font(.subheadline.weight(.medium)).foregroundStyle(Palette.muted)
    }
    var body: some View {
        HStack(spacing:9) {
            Image("BrandIcon",bundle:.oathResources).resizable().interpolation(.high).scaledToFit()
                .frame(width:40,height:40).clipShape(RoundedRectangle(cornerRadius:10,style:.continuous))
                .shadow(color:Palette.ink.opacity(0.12),radius:2,y:1)
                .accessibilityHidden(true)
            if typeSize.isAccessibilitySize {
                // Keep the wordmark to one line. Nothing on the sheet of
                // paper inherits the cap, including the editable title.
                productName.dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    .lineLimit(1).minimumScaleFactor(0.8)
            } else {
                AdaptiveLine(gap:16,rowGap:3,spread:false) {
                    productName
                    tagline
                }
            }
        }.accessibilityElement(children:.combine)
    }
}
struct FilePayload: FileDocument {
    static var readableContentTypes: [UTType] { [.html,.json,.plainText,.data] }
    let data: Data
    init(_ data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw VowError.format }
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents:data)
    }
}


// A plain drill-down row. At larger sizes the value moves below the
// label instead of competing with it for space or disappearing.
struct ActionRow: View {
    let title: String
    var value: String = ""
    var symbol: String? = nil
    var tone: Color = Palette.muted
    var chevron = true
    var height: CGFloat = 52
    let action: () -> Void
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action:action) {
            HStack(spacing:10) {
                if let symbol, !size.isAccessibilitySize {
                    Image(systemName:symbol).font(.body).foregroundStyle(tone)
                        .frame(width:22).accessibilityHidden(true)
                }
                AdaptiveLine(gap:16) {
                    caption
                    if !value.isEmpty {detail}
                }
                if chevron {
                    Image(systemName:"chevron.right").font(.caption.weight(.semibold))
                        .foregroundStyle(Palette.muted).accessibilityHidden(true)
                }
            }.multilineTextAlignment(.leading)
                .padding(.vertical,5).frame(minHeight:height).contentShape(Rectangle())
        }.buttonStyle(.plain).opacity(enabled ? 1:0.56)
            .accessibilityLabel(Text(title)).accessibilityValue(Text(verbatim:value))
    }
    private var caption: some View {
        Text(title).font(.body.weight(.medium)).foregroundStyle(Palette.ink).fixedSize(horizontal:false,vertical:true)
    }
    private var detail: some View {
        Text(verbatim:value).font(.subheadline).foregroundStyle(tone).fixedSize(horizontal:false,vertical:true)
    }
}

struct PaperDate: View {
    // Match the Beijing calendar day printed in the file and proof.
    private static let calendarDay:DateFormatter = {
        let f=DateFormatter()
        f.locale=Locale(identifier:"zh_CN")
        f.timeZone=TimeZone(secondsFromGMT:28800)
        f.dateFormat="yyyy年M月d日"
        return f
    }()
    let date: Date
    var body: some View {
        let day=Self.calendarDay.string(from:date)
        let pieces=day.split(separator:"年",maxSplits:1)
        return AdaptiveLine(gap:0,rowGap:2,spread:false) {
            if pieces.count==2 {
                Text(verbatim:String(pieces[0])+"年")
                Text(verbatim:String(pieces[1]))
            } else {Text(verbatim:day)}
        }.font(.subheadline).foregroundStyle(Palette.muted)
            .accessibilityRepresentation {Text(verbatim:day).font(.subheadline)}
    }
}

struct QuietButton: ButtonStyle {
    @Environment(\.isEnabled) var enabled
    func makeBody(configuration:Configuration) -> some View {
        configuration.label.font(.body.weight(.medium)).foregroundStyle(Palette.ink)
            .multilineTextAlignment(.center).frame(maxWidth:.infinity,minHeight:46)
            .contentShape(Rectangle()).opacity(!enabled || configuration.isPressed ? 0.55:1)
    }
}
