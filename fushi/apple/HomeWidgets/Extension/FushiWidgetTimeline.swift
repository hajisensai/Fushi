import AppIntents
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

enum FushiPalette {
  static let accent = Color(red: 0.357, green: 0.357, blue: 0.839)
  static let study = Color(red: 0.886, green: 0.447, blue: 0.357)
  static let listen = Color(red: 0.184, green: 0.620, blue: 0.431)
  static let newCard = Color(red: 0.357, green: 0.553, blue: 0.937)
}

struct FushiWidgetTag: View {
  let text: String
  var body: some View {
    HStack(spacing: 5) {
      RoundedRectangle(cornerRadius: 3.5)
        .fill(FushiPalette.accent)
        .frame(width: 13, height: 13)
        .widgetAccentable()
      Text(text)
        .font(.caption2.weight(.semibold))
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
  }
}

struct FushiCoverImage: View {
  /// App Group 里的相对路径；空串 / nil = 没有封面。
  let path: String?
  let kind: String
  var cornerRadius: CGFloat = 8
  /// 解码上限（点）：按显示尺寸降采样，避免整张原图进小组件的内存配额。
  var maxPoint: CGFloat = 220

  var body: some View {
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
        ZStack {
          LinearGradient(
            colors: [FushiPalette.accent.opacity(0.55), FushiPalette.accent.opacity(0.25)],
            startPoint: .topLeading, endPoint: .bottomTrailing)
          Image(systemName: FushiKindSymbol.name(kind))
            .font(.title3)
            .foregroundStyle(.white.opacity(0.9))
        }
      }
    }
    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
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
  var tint: Color = FushiPalette.accent
  var height: CGFloat = 5

  var body: some View {
    GeometryReader { proxy in
      ZStack(alignment: .leading) {
        Capsule().fill(.quaternary)
        Capsule()
          .fill(tint)
          .frame(width: max(height, proxy.size.width * min(max(value, 0), 1)))
          .widgetAccentable()
      }
    }
    .frame(height: height)
  }
}

/// 没有快照（从没打开过 app / 没签 App Group 的侧载包）时的占位。
struct FushiEmptyState: View {
  let snapshot: FushiWidgetSnapshot?
  var body: some View {
    VStack(spacing: 6) {
      Image(systemName: "sparkles")
        .font(.title3)
        .foregroundStyle(FushiPalette.accent)
        .widgetAccentable()
      Group {
        if let text = snapshot?.labels["openToSetUp"], !text.isEmpty {
          Text(text)
        } else {
          Text(FushiGallery.empty)
        }
      }
      .font(.caption)
      .multilineTextAlignment(.center)
      .foregroundStyle(.secondary)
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
    guard let url = FushiAppGroup.resolve(path),
      let source = CGImageSourceCreateWithURL(url as CFURL, nil)
    else { return nil }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceShouldCacheImmediately: true,
      kCGImageSourceThumbnailMaxPixelSize: max(1, Int(maxPoint * scale)),
    ]
    guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
      return nil
    }
    return Image(decorative: cgImage, scale: scale)
  }
}

extension View {
  /// 统一底色；`.buttonStyle(.plain)` 让 `Link` 里的文字保持自己的正文 / 次要色（默认样式会把
  /// 整块染成链接强调色）。需要强调样式的按钮（接着听）自己设 `.borderedProminent`，内层优先。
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
