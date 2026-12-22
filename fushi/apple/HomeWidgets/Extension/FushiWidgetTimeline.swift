import AppIntents
import CoreText
import ImageIO
import SwiftUI
import WidgetKit

#if os(iOS)
  import UIKit
#else
  import AppKit
#endif

struct FushiWidgetEntry: TimelineEntry {
  let date: Date
  let snapshot: FushiWidgetSnapshot?

  /// 快照里 Dart 预翻译好的文案（跟随 app 语言）；没有快照时用 app 自己的英文（[fushiWidgetLabelFallbacks]）。
  func label(_ key: String) -> String { fushiWidgetLabel(key, in: snapshot?.labels) }

  /// `kind_<kind>` 种类名；app 没有这个种类的文案时首字母大写显示。
  func kindLabel(_ kind: String) -> String { fushiWidgetKindLabel(kind, in: snapshot?.labels) }

  /// [label] 加上配置名（[FushiWidgetSnapshot.withProfile(_:)]）。
  func profileLabel(_ key: String) -> String {
    let title = label(key)
    return snapshot?.withProfile(title) ?? title
  }
}

/// 所有小组件共用一份快照（与 Android Glance 同一份 JSON）。数据变化时 app 主动
/// `reloadAllTimelines()`，这里不轮询。timeline 节点 = 现在 + 复习逐小时预排
/// （`srs.timeline`）+ 下一个统计日边界（`rollover.at`）：不开 app，待复习数也会随卡片到期
/// 上涨，今日 / 连续天数 / 热力图会在零点换日。预排用完（24 小时）再让系统来要一次。
struct FushiSnapshotProvider: TimelineProvider {
  func placeholder(in context: Context) -> FushiWidgetEntry {
    FushiWidgetEntry(date: Date(), snapshot: FushiWidgetPreview.snapshot)
  }

  func getSnapshot(in context: Context, completion: @escaping (FushiWidgetEntry) -> Void) {
    let now = Date()
    let snapshot = FushiWidgetSnapshot.load() ?? (context.isPreview ? FushiWidgetPreview.snapshot : nil)
    completion(FushiWidgetEntry(date: now, snapshot: snapshot?.resolved(at: now)))
  }

  func getTimeline(in context: Context, completion: @escaping (Timeline<FushiWidgetEntry>) -> Void) {
    completion(Self.timeline(snapshot: FushiWidgetSnapshot.load(), now: Date()))
  }

  /// 纯函数（离屏校验也用）：每个节点各自按该时刻 [FushiWidgetSnapshot.resolved(at:)]。
  static func timeline(snapshot: FushiWidgetSnapshot?, now: Date) -> Timeline<FushiWidgetEntry> {
    let horizon = now.addingTimeInterval(24 * 3600)
    guard let snapshot else {
      return Timeline(entries: [FushiWidgetEntry(date: now, snapshot: nil)], policy: .after(horizon))
    }
    let dates = [now] + snapshot.changeDates(after: now, until: horizon)
    let entries = dates.map { FushiWidgetEntry(date: $0, snapshot: snapshot.resolved(at: $0)) }
    return Timeline(entries: entries, policy: .after(horizon))
  }
}

// MARK: - 配置（Profile）

/// 内容随配置变的组件（复习、连续学习）在「编辑小组件」里多一个「配置」选项；不选 = 跟随
/// 激活配置。选项列表来自快照的 `profiles`（app 每次发布都会刷新）。选了配置的实例读
/// [FushiWidgetSnapshot.pinned(to:)]，其余与 [FushiSnapshotProvider] 完全相同。
struct FushiProfileEntity: AppEntity {
  // AppIntents 元数据在编译期从源码里抽取（appintentsmetadataprocessor），这几个静态成员只认
  // 字面量（或字面量参数的初始化器调用）；引用别处的常量（以前的 FushiGallery.profileTitle）会报
  // "must be initialized with a call to its initializer"，整个扩展编不过（iOS / macOS 构建红）。
  // 所以直接写 Localizable.xcstrings 的键：源语言 en 有译文，系统按键本地化。
  static var typeDisplayRepresentation: TypeDisplayRepresentation { "widget.profile.title" }
  static var defaultQuery: FushiProfileQuery { FushiProfileQuery() }

  var id: Int
  var name: String

  var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct FushiProfileQuery: EntityQuery {
  func entities(for identifiers: [Int]) async throws -> [FushiProfileEntity] {
    Self.all().filter { identifiers.contains($0.id) }
  }

  func suggestedEntities() async throws -> [FushiProfileEntity] { Self.all() }

  private static func all() -> [FushiProfileEntity] {
    (FushiWidgetSnapshot.load()?.profiles ?? []).map { FushiProfileEntity(id: $0.id, name: $0.name) }
  }
}

struct FushiProfileIntent: WidgetConfigurationIntent {
  // 同上（FushiProfileEntity）：只能写字面量，键见 Localizable.xcstrings 的 widget.profile.*。
  static var title: LocalizedStringResource { "widget.profile.title" }
  static var description: IntentDescription { IntentDescription("widget.profile.description") }

  @Parameter(title: LocalizedStringResource("widget.profile.title", defaultValue: "Profile"))
  var profile: FushiProfileEntity?
}

struct FushiPinnedSnapshotProvider: AppIntentTimelineProvider {
  func placeholder(in context: Context) -> FushiWidgetEntry {
    FushiWidgetEntry(date: Date(), snapshot: FushiWidgetPreview.snapshot)
  }

  func snapshot(for configuration: FushiProfileIntent, in context: Context) async -> FushiWidgetEntry {
    let now = Date()
    let snapshot =
      FushiWidgetSnapshot.load()?.pinned(to: configuration.profile?.id)
      ?? (context.isPreview ? FushiWidgetPreview.snapshot : nil)
    return FushiWidgetEntry(date: now, snapshot: snapshot?.resolved(at: now))
  }

  func timeline(for configuration: FushiProfileIntent, in context: Context) async -> Timeline<FushiWidgetEntry> {
    FushiSnapshotProvider.timeline(
      snapshot: FushiWidgetSnapshot.load()?.pinned(to: configuration.profile?.id), now: Date())
  }
}

/// 小组件库预览 / 首次添加时的示例数据（文字是虚构的示意）。
enum FushiWidgetPreview {
  static var snapshot: FushiWidgetSnapshot {
    let now = Date().timeIntervalSince1970 * 1000
    return FushiWidgetSnapshot(
      day: "2026-01-01",
      generatedAt: now,
      shelf: [
        .init(kind: "book", id: "preview", title: "Book", subtitle: "Author", progress: 0.63, position: "63%"),
        .init(kind: "game", id: "preview-game", title: "Game", subtitle: ""),
      ],
      today: .init(time: "42 min", chars: "8,400", streak: 17),
      month: .init(
        minutes: (0..<35).map { ($0 * 37 + 11) % 90 }, time: "21 h", activeDays: 29, firstWeekday: 1),
      streak: .init(current: 17, longest: 40, week: [true, true, false, true, true, true, false]),
      srs: .init(
        provider: "fushi", due: 48, newCount: 12, learn: 6, review: 30, reviewedToday: 20,
        etaShort: "9m", etaLong: "~9 min"),
      vocab: [.init(term: "言葉", definition: "word; language")],
      nowPlaying: .init(
        kind: "audiobook", title: "Audiobook", subtitle: "Author", positionMs: 30, durationMs: 100,
        link: FushiLinks.open),
      heatmap: .init(levels: (0..<112).map { ($0 * 7 + 3) % 5 }, firstWeekday: 1, time: "64 h", activeDays: 90))
  }
}

// MARK: - 共用的小件

/// 一个颜色角色：浅色 / 深色各一个值；系统染色（iOS 18 主屏「着色」/ iOS 26 透明，
/// `.accented`）与锁屏（`.vibrant`）下只有不透明度（或亮度）有意义，统一给白色 + [mono]。
/// 颜色在渲染时按环境解析，页面代码不用自己判断 `colorScheme` / `widgetRenderingMode`。
struct FushiTone: ShapeStyle {
  /// 0xRRGGBB。
  var light: UInt32
  var dark: UInt32
  /// 染色 / 锁屏模式下的不透明度。
  var mono: Double = 1
  /// 叠在 [base] 上的比例；1 = 就是自己（热力图的档位用）。
  var amount: Double = 1
  var baseLight: UInt32 = 0
  var baseDark: UInt32 = 0

  func resolve(in environment: EnvironmentValues) -> Color.Resolved {
    guard environment.widgetRenderingMode == .fullColor else {
      return Color.Resolved(red: 1, green: 1, blue: 1, opacity: Float(mono))
    }
    let isDark = environment.colorScheme == .dark
    let top = isDark ? dark : light
    let base = isDark ? baseDark : baseLight
    func channel(_ shift: UInt32) -> Float {
      let t = Float((top >> shift) & 0xff) / 255
      let u = Float((base >> shift) & 0xff) / 255
      return u + (t - u) * Float(amount)
    }
    return Color.Resolved(red: channel(16), green: channel(8), blue: channel(0))
  }
}

/// 小组件的全部颜色：一套中性色 + 一个主题色。封面取色见 [FushiCoverTint]。
enum FushiPalette {
  static let ink = FushiTone(light: 0x1b1822, dark: 0xece8f2)
  static let secondary = FushiTone(light: 0x5f596d, dark: 0xaaa3b7, mono: 0.7)
  static let track = FushiTone(light: 0xe3dcef, dark: 0x36313f, mono: 0.2)
  static let accent = FushiTone(light: 0x5a2fd6, dark: 0xccb8ff)
  /// 实心按钮底 / 按钮上的图形。染色模式下底只留一层薄白，图形才看得见。
  static let button = FushiTone(light: 0x5a2fd6, dark: 0xccb8ff, mono: 0.24)
  static let onButton = FushiTone(light: 0xffffff, dark: 0x32108a)
  /// 主题色铺底（今日复习的整张卡、次要按钮）/ 其上的字。
  static let container = FushiTone(light: 0xdccfff, dark: 0x4a31a0, mono: 0.14)
  static let onContainer = FushiTone(light: 0x24085f, dark: 0xece1ff)

  /// 热力图 0…4 档：主题色按比例叠在轨道色上。
  static func heat(_ level: Int) -> FushiTone {
    let step = max(0, min(4, level))
    return FushiTone(
      light: accent.light, dark: accent.dark, mono: [0.14, 0.36, 0.56, 0.78, 1][step],
      amount: [0, 0.28, 0.48, 0.72, 1][step], baseLight: track.light, baseDark: track.dark)
  }
}

/// 「继续」的卡面底色：从封面取主色相，压到固定亮度，白字对比恒在 9:1 以上。没有封面时
/// 按 `seed`（条目 id）取一个稳定的色相。只解一张 24px 的缩略图，每次渲染不到 1ms。
enum FushiCoverTint {
  /// 整张卡的底色。
  static func card(_ path: String?, seed: String) -> Color {
    color(FushiPlatformImage.thumbnail(path, maxPixel: 24).flatMap(dominant) ?? hue(seed), luminance: 0.055)
  }

  /// 没有封面时排标题的色块。
  static func block(seed: String) -> Color { color(hue(seed), luminance: 0.1) }

  private typealias RGB = (r: Double, g: Double, b: Double)

  private static func hue(_ seed: String) -> RGB {
    let hash = seed.unicodeScalars.reduce(UInt32(2_166_136_261)) { ($0 ^ $1.value) &* 16_777_619 }
    let h = Double(hash % 12) / 12 * 2 * .pi
    return (0.5 + 0.15 * cos(h), 0.5 + 0.15 * cos(h - 2 * .pi / 3), 0.5 + 0.15 * cos(h + 2 * .pi / 3))
  }

  /// 按色度加权的 12 格色相直方图，取最重一格的平均色；近乎黑白的封面回到中性深灰。
  private static func dominant(_ image: CGImage) -> RGB? {
    let width = image.width, height = image.height
    guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
      guard
        let context = CGContext(
          data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
          bytesPerRow: width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return false }
      context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
      return true
    }
    guard drawn else { return nil }
    var bins = [(r: Double, g: Double, b: Double, w: Double)](repeating: (0, 0, 0, 0), count: 12)
    for i in stride(from: 0, to: pixels.count, by: 4) {
      let r = Double(pixels[i]) / 255, g = Double(pixels[i + 1]) / 255, b = Double(pixels[i + 2]) / 255
      let top = max(r, g, b), chroma = top - min(r, g, b)
      guard chroma > 0.08 else { continue }
      var h = top == r ? (g - b) / chroma : top == g ? (b - r) / chroma + 2 : (r - g) / chroma + 4
      if h < 0 { h += 6 }
      let bin = min(11, Int(h * 2))
      bins[bin].r += r * chroma
      bins[bin].g += g * chroma
      bins[bin].b += b * chroma
      bins[bin].w += chroma
    }
    let total = bins.reduce(0) { $0 + $1.w }
    guard total > Double(width * height) * 0.02 else { return (0.36, 0.34, 0.42) }
    // 相邻格各算一半，色相正好落在格子边界上的颜色不会被劈成两份输掉。
    let best = bins.indices.max { score($0, bins.map(\.w)) < score($1, bins.map(\.w)) } ?? 0
    let bin = bins[best]
    return bin.w > 0 ? (bin.r / bin.w, bin.g / bin.w, bin.b / bin.w) : nil
  }

  private static func score(_ i: Int, _ w: [Double]) -> Double {
    w[i] + 0.5 * (w[(i + 11) % 12] + w[(i + 1) % 12])
  }

  /// 保留色相，把相对亮度定到 `luminance`。
  private static func color(_ rgb: RGB, luminance: Double) -> Color {
    func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
    let r = linear(rgb.r), g = linear(rgb.g), b = linear(rgb.b)
    let y = max(0.2126 * r + 0.7152 * g + 0.0722 * b, 0.001)
    // 平均色总比看上去灰，离灰轴再推远一点，压暗后仍认得出是哪张封面。
    func channel(_ v: Double) -> Double { min(1, max(0, v * 1.3 - y * 0.3) * luminance / y) }
    return Color(.sRGBLinear, red: channel(r), green: channel(g), blue: channel(b), opacity: 1)
  }
}

/// 卡片标题行：图标 + 名字，右侧可带一小段次要信息。
struct FushiWidgetTitle: View {
  let text: String
  var symbol: String? = nil
  var trailing: String = ""
  var tone: FushiTone = FushiPalette.secondary

  var body: some View {
    HStack(spacing: 5) {
      if let symbol {
        Image(systemName: symbol).imageScale(.small).accessibilityHidden(true)
      }
      Text(text).lineLimit(1).minimumScaleFactor(0.8)
      if !trailing.isEmpty {
        Spacer(minLength: 8)
        Text(trailing).fontWeight(.medium).lineLimit(1).layoutPriority(1)
      }
    }
    .font(.footnote.weight(.semibold))
    .foregroundStyle(tone)
  }
}

/// 卡片上的大数字；位数多时缩小，不截断。
struct FushiBigNumber: View {
  let value: Int
  var unit: String = ""
  var tone: FushiTone = FushiPalette.ink

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 4) {
      Text(verbatim: "\(value)")
        .font(.system(size: 48, weight: .heavy).monospacedDigit())
        .tracking(-1.5)
        .minimumScaleFactor(0.45)
        .foregroundStyle(tone)
        .widgetAccentable()
      if !unit.isEmpty {
        Text(unit).font(.subheadline.weight(.semibold)).foregroundStyle(FushiPalette.secondary).fixedSize()
      }
    }
    .lineLimit(1)
  }
}

/// 单词用的明朝体。系统的 `.serif` 只管西文，日文会落回黑体；字形不全的词（简体字、韩文）整词退回
/// `.serif`，不在一个词里混两种字体。
enum FushiWordFont {
  private static let mincho = "HiraMinProN-W6"

  static func font(_ word: String, size: CGFloat) -> Font {
    let font = CTFontCreateWithName(mincho as CFString, size, nil)
    var characters = Array(word.utf16)
    var glyphs = [CGGlyph](repeating: 0, count: characters.count)
    let covered = CTFontGetGlyphsForCharacters(font, &characters, &glyphs, characters.count)
    return covered ? .custom(mincho, fixedSize: size) : .system(size: size, weight: .semibold, design: .serif)
  }
}

/// 图形按钮的外观（动作由外层 `Link` / `Button` / `widgetURL` 给）。
struct FushiActionGlyph: View {
  let symbol: String
  var width: CGFloat? = 40
  var height: CGFloat? = 40
  var cornerRadius: CGFloat = 20
  var prominent: Bool = true

  var body: some View {
    Image(systemName: symbol)
      .font(.system(size: 17, weight: .semibold))
      .foregroundStyle(prominent ? FushiPalette.onButton : FushiPalette.onContainer)
      .frame(maxWidth: width ?? .infinity, maxHeight: height ?? .infinity)
      .frame(width: width, height: height)
      .background(
        prominent ? FushiPalette.button : FushiPalette.container,
        in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
  }
}

/// 封面：立正、按原图比例给框（见 [FushiPlatformImage.aspect]）。没有封面时把标题排在取色块上。
struct FushiCoverImage: View {
  @Environment(\.widgetRenderingMode) private var renderingMode
  /// App Group 里的相对路径；空串 / nil = 没有封面。
  let path: String?
  let kind: String
  /// 没有封面时排在色块上的字（已按隐私开关换过）与取色种子。
  var title: String = ""
  var seed: String = ""
  var cornerRadius: CGFloat = 6
  /// 解码上限（点）：按显示尺寸降采样，避免整张原图进小组件的内存配额。
  var maxPoint: CGFloat = 220

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    let fullColor = renderingMode == .fullColor
    Group {
      if let image = FushiPlatformImage.load(path, maxPoint: maxPoint) {
        // `.fill` 的图会按原图比例撑出父框；先用 Color.clear 吃下父级给的框，再把图铺在
        // overlay 里，最后 clipShape 才能真的裁住（BUG：大号「继续」封面溢出盖满整个组件）。
        Color.clear.overlay {
          image
            .resizable()
            .widgetAccentedRenderingModeIfAvailable()
            .aspectRatio(contentMode: .fill)
        }
      } else {
        GeometryReader { proxy in
          let side = min(proxy.size.width, proxy.size.height)
          let inset = max(4, side * 0.1)
          Group {
            if title.isEmpty {
              Image(systemName: FushiKindSymbol.name(kind)).font(.system(size: side * 0.36))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
              Text(title)
                .font(.system(size: min(16, max(10, side * 0.17)), weight: .bold))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
          }
          .foregroundStyle(.white)
          .padding(inset)
        }
        .background(fullColor ? FushiCoverTint.block(seed: seed.isEmpty ? title : seed) : .white.opacity(0.18))
      }
    }
    .clipShape(shape)
    .overlay { if fullColor { shape.strokeBorder(.black.opacity(0.18), lineWidth: 0.5) } }
    .shadow(color: .black.opacity(fullColor ? 0.3 : 0), radius: 4, y: 2)
    .accessibilityHidden(true)
  }
}

enum FushiKindSymbol {
  static func name(_ kind: String) -> String {
    switch kind {
    case "video": return "play.rectangle.fill"
    case "manga": return "book.pages.fill"
    case "audiobook": return "headphones"
    case "music": return "music.note"
    case "game": return "gamecontroller.fill"
    default: return "book.closed.fill"
    }
  }
}

struct FushiProgressBar: View {
  let value: Double
  /// 取色卡上用白条，中性卡上用主题色。
  var onCover: Bool = false
  var height: CGFloat = 4

  var body: some View {
    GeometryReader { proxy in
      ZStack(alignment: .leading) {
        Capsule().fill(onCover ? AnyShapeStyle(.white.opacity(0.27)) : AnyShapeStyle(FushiPalette.track))
        Capsule()
          .fill(onCover ? AnyShapeStyle(.white) : AnyShapeStyle(FushiPalette.accent))
          .frame(width: max(height, proxy.size.width * min(max(value, 0), 1)))
          .widgetAccentable()
      }
    }
    .frame(height: height)
  }
}

/// 空态：图标在上、说明在下，与有内容时同一套对齐。
struct FushiEmptyHint: View {
  let symbol: String
  let text: Text

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Image(systemName: symbol)
        .font(.title2)
        .foregroundStyle(FushiPalette.accent)
        .widgetAccentable()
        .accessibilityHidden(true)
      Spacer(minLength: 6)
      text
        .font(.footnote)
        .foregroundStyle(FushiPalette.secondary)
        .lineLimit(4)
        .minimumScaleFactor(0.8)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }
}

/// 没有快照（从没打开过 app / 没签 App Group 的侧载包）时的占位。
struct FushiEmptyState: View {
  let snapshot: FushiWidgetSnapshot?
  var body: some View {
    if let text = snapshot?.labels["openToSetUp"], !text.isEmpty {
      FushiEmptyHint(symbol: "sparkles", text: Text(text))
    } else {
      FushiEmptyHint(symbol: "sparkles", text: Text(FushiGallery.empty))
    }
  }
}

/// App Group 里的封面缩略图 → SwiftUI Image（iOS UIImage / macOS NSImage）。
enum FushiPlatformImage {
  #if os(iOS)
    static let scale: CGFloat = 3
  #else
    static let scale: CGFloat = 2
  #endif

  /// 按 `maxPoint`（长边，点）用 ImageIO 降采样解码；图的点尺寸 ≤ `maxPoint`。
  /// Live Activity 要求图片不大于所在呈现区域，否则灵动岛紧凑位只画一块灰占位。
  static func load(_ path: String?, maxPoint: CGFloat) -> Image? {
    thumbnail(path, maxPixel: max(1, Int(maxPoint * scale))).map { Image(decorative: $0, scale: scale) }
  }

  static func thumbnail(_ path: String?, maxPixel: Int) -> CGImage? {
    guard let source = source(path) else { return nil }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceShouldCacheImmediately: true,
      kCGImageSourceThumbnailMaxPixelSize: maxPixel,
    ]
    return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
  }

  /// 封面的宽高比（只读文件头，不解码），夹在 0.6…16:9；没有封面时按种类给。视频可能是横版剧照也
  /// 可能是竖版海报，所以以图为准，不按种类猜。
  static func aspect(_ path: String?, kind: String) -> CGFloat {
    if let source = source(path),
      let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = info[kCGImagePropertyPixelWidth] as? CGFloat,
      let height = info[kCGImagePropertyPixelHeight] as? CGFloat, width > 0, height > 0
    {
      return min(max(width / height, 0.6), 16 / 9)
    }
    switch kind {
    case "video": return 16 / 9
    case "game", "audiobook", "music": return 1
    default: return 0.703
    }
  }

  private static func source(_ path: String?) -> CGImageSource? {
    FushiAppGroup.resolve(path).flatMap { CGImageSourceCreateWithURL($0 as CFURL, nil) }
  }
}

/// 自带卡面底色的组件（今日复习 = 主题色，继续 = 封面取色）。nil = 与其余组件同一块系统背景。
protocol FushiTintedWidget: View {
  var widgetSurface: AnyShapeStyle? { get }
}

extension FushiTintedWidget {
  /// 比 `View` 上的同名方法更具体，静态派发到这里。底色仍交给系统容器画：染色 / 透明 / 待机
  /// 模式会把它拿掉，所以内容不能依赖它存在。
  func fushiWidgetBackground() -> some View {
    buttonStyle(.plain).containerBackground(widgetSurface ?? AnyShapeStyle(.background), for: .widget)
  }
}

extension View {
  /// 统一底色；`.buttonStyle(.plain)` 让 `Link` 里的文字保持自己的正文 / 次要色（默认样式会把
  /// 整块染成链接强调色）。
  /// 底色用系统背景 `.background`，与日历 / 提醒事项等原生小组件同一块面（BUG-4932）；
  /// `.fill.*` 是给控件用的半透明填充（Xcode 模板默认值），深色模式下叠出一块偏灰的底。
  func fushiWidgetBackground() -> some View {
    buttonStyle(.plain).containerBackground(.background, for: .widget)
  }
}

extension Image {
  @ViewBuilder
  func widgetAccentedRenderingModeIfAvailable() -> some View {
    if #available(iOS 18.0, macOS 15.0, *) {
      widgetAccentedRenderingMode(.desaturated)
    } else {
      self
    }
  }
}

extension String {
  var fushiURL: URL? { URL(string: self) }
}
