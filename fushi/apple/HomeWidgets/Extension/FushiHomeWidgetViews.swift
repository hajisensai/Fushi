import AppIntents
import SwiftUI
import WidgetKit

// 所有组件吃同一份快照（Dart `buildWidgetSnapshot()`，与 Android Glance 相同），文案取
// `labels`（键见 Dart `kWidgetLabelKeys`），点按一律走 `fushi://widget/...`（[FushiLinks]）。

// MARK: - 1 今日复习（小 + 锁屏圆形 / 矩形 / 内联）

struct FushiSrsWidget: Widget {
  var body: some WidgetConfiguration {
    // 内容随配置变（目标 / 复习去向）：「编辑小组件」可以选配置，不选 = 跟随激活配置。
    AppIntentConfiguration(
      kind: "app.fushi.widgets.srs", intent: FushiProfileIntent.self, provider: FushiPinnedSnapshotProvider()
    ) { entry in
      FushiSrsView(entry: entry).fushiWidgetBackground()
    }
    .configurationDisplayName(Text(FushiGallery.srsName))
    .description(Text(FushiGallery.srsDescription))
    .supportedFamilies(FushiFamilies.srs)
  }
}

struct FushiSrsView: FushiTintedWidget {
  @Environment(\.widgetFamily) private var environmentFamily
  let entry: FushiWidgetEntry
  /// 只给离屏渲染校验用（`widgetFamily` 环境值只读）；小组件里恒为 nil。
  var familyOverride: WidgetFamily? = nil
  private var family: WidgetFamily { familyOverride ?? environmentFamily }

  /// 有计数可看时整张卡铺主题色；没开复习 / 没有快照时是普通卡面。
  var widgetSurface: AnyShapeStyle? {
    guard let snapshot = entry.snapshot, snapshot.srs?.enabled == true, snapshot.moduleEnabled("srs")
    else { return nil }
    return AnyShapeStyle(FushiPalette.container)
  }

  var body: some View {
    if let snapshot = entry.snapshot, let srs = snapshot.srs {
      if srs.enabled && snapshot.moduleEnabled("srs") {
        content(srs: srs).widgetURL(snapshot.tapURL(FushiLinks.review))
      } else {
        // 复习去向是 Anki / 没开内置复习：Fushi 这边没有计数（两个 provider 的数永不混）。
        FushiEmptyHint(symbol: "rectangle.stack", text: Text(entry.profileLabel("srsOff")))
        .widgetURL(snapshot.tapURL(FushiLinks.cardSettings))
      }
    } else {
      FushiEmptyState(snapshot: entry.snapshot)
    }
  }

  @ViewBuilder
  private func content(srs: FushiWidgetSnapshot.Srs) -> some View {
    let label = entry.label
    // 「做完还要多久」只在有待复习卡时显示（Dart 只在那时给文案）。
    let eta = srs.due > 0 ? srs.etaLong : ""
    let etaShort = srs.due > 0 ? srs.etaShort : ""
    switch family {
    #if os(iOS)
      case .accessoryInline:
        Label(
          eta.isEmpty
            ? "\(label("srsDue")) \(srs.due)"
            : "\(label("srsDue")) \(srs.due) · \(eta)",
          systemImage: "rectangle.stack")
      case .accessoryCircular:
        let total = max(srs.due + srs.reviewedToday, 1)
        Gauge(value: Double(min(srs.reviewedToday, total)), in: 0...Double(total)) {
          Image(systemName: "rectangle.stack")
        } currentValueLabel: {
          VStack(spacing: 0) {
            Text("\(srs.due)").minimumScaleFactor(0.6).lineLimit(1)
            if !etaShort.isEmpty {
              Text(etaShort)
                .font(.system(size: 9, weight: .semibold))
                .minimumScaleFactor(0.7)
                .lineLimit(1)
                .accessibilityLabel(Text("\(label("srsEtaHint")) \(eta)"))
            }
          }
        }
        .gaugeStyle(.accessoryCircularCapacity)
        .widgetAccentable()
      case .accessoryRectangular:
        VStack(alignment: .leading, spacing: 2) {
          Label(label("providerFushi"), systemImage: "rectangle.stack")
            .font(.caption2.weight(.semibold))
            .lineLimit(1)
          HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("\(srs.due)")
              .font(.system(size: 22, weight: .bold, design: .rounded))
              .lineLimit(1)
            if !eta.isEmpty {
              FushiSrsEtaLabel(text: eta, hint: label("srsEtaHint"))
                .font(.caption.weight(.semibold))
            } else if srs.due == 0 {
              Text(label("allCaughtUp")).font(.caption).lineLimit(1)
            }
          }
          FushiSrsSplitBar(newCount: srs.newCount, learning: srs.learn, review: srs.review)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .widgetAccentable()
    #endif
    default:
      VStack(alignment: .leading, spacing: 0) {
        FushiWidgetTitle(
          text: entry.profileLabel("providerFushi"), symbol: "rectangle.stack",
          tone: FushiPalette.onContainer)
        Spacer(minLength: 4)
        HStack(spacing: 6) {
          FushiBigNumber(value: srs.due, tone: FushiPalette.onContainer)
          Spacer(minLength: 0)
          // 小号组件整块只有一个点按目标（`widgetURL`），按钮只是外观。
          FushiActionGlyph(symbol: srs.due > 0 ? "play.fill" : "checkmark")
            .accessibilityHidden(true)
        }
        Group {
          if srs.due == 0 {
            Text(label("allCaughtUp"))
          } else if !eta.isEmpty {
            Text(eta).accessibilityLabel(Text("\(label("srsEtaHint")) \(eta)"))
          } else {
            Text("\(label("reviewedToday")) \(srs.reviewedToday)")
          }
        }
        .font(.footnote)
        .foregroundStyle(FushiPalette.onContainer)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

/// 小钟 + 「做完还要多久」（读屏读出完整说明）。
struct FushiSrsEtaLabel: View {
  let text: String
  let hint: String

  var body: some View {
    HStack(spacing: 2) {
      Image(systemName: "clock")
      Text(text).lineLimit(1).minimumScaleFactor(0.7)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text("\(hint) \(text)"))
  }
}

/// 锁屏矩形里的 新 / 学习中 / 复习 比例条（锁屏只看得出明暗，所以按不透明度分）。
struct FushiSrsSplitBar: View {
  let newCount: Int
  let learning: Int
  let review: Int

  var body: some View {
    GeometryReader { proxy in
      let total = max(newCount + learning + review, 1)
      HStack(spacing: 0) {
        Rectangle().fill(FushiPalette.accent)
          .frame(width: proxy.size.width * CGFloat(newCount) / CGFloat(total))
        Rectangle().fill(FushiPalette.accent.opacity(0.65))
          .frame(width: proxy.size.width * CGFloat(learning) / CGFloat(total))
        Rectangle().fill(FushiPalette.accent.opacity(0.35))
      }
      .clipShape(Capsule())
      .widgetAccentable()
    }
    .frame(height: 5)
  }
}

// MARK: - 2 连续学习（小 + 锁屏圆形）

struct FushiStudyWidget: Widget {
  var body: some WidgetConfiguration {
    // 内容随配置变（目标 / 复习去向）：「编辑小组件」可以选配置，不选 = 跟随激活配置。
    AppIntentConfiguration(
      kind: "app.fushi.widgets.study", intent: FushiProfileIntent.self, provider: FushiPinnedSnapshotProvider()
    ) { entry in
      FushiStudyView(entry: entry).fushiWidgetBackground()
    }
    .configurationDisplayName(Text(FushiGallery.studyName))
    .description(Text(FushiGallery.studyDescription))
    .supportedFamilies(FushiFamilies.study)
  }
}

struct FushiStudyView: View {
  @Environment(\.widgetFamily) private var environmentFamily
  let entry: FushiWidgetEntry
  /// 只给离屏渲染校验用（`widgetFamily` 环境值只读）；小组件里恒为 nil。
  var familyOverride: WidgetFamily? = nil
  private var family: WidgetFamily { familyOverride ?? environmentFamily }

  var body: some View {
    if let snapshot = entry.snapshot, let streak = snapshot.streak {
      Group {
        #if os(iOS)
          if family == .accessoryCircular {
            ZStack {
              AccessoryWidgetBackground()
              VStack(spacing: 0) {
                Text("\(streak.current)").font(.system(size: 22, weight: .bold, design: .rounded))
                Text(entry.label("streakDays")).font(.system(size: 9))
              }
            }
          } else {
            small(snapshot: snapshot, streak: streak)
          }
        #else
          small(snapshot: snapshot, streak: streak)
        #endif
      }
      .widgetURL(snapshot.tapURL(FushiLinks.stats))
    } else {
      FushiEmptyState(snapshot: entry.snapshot)
    }
  }

  private func small(snapshot: FushiWidgetSnapshot, streak: FushiWidgetSnapshot.Streak) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      FushiWidgetTitle(text: entry.profileLabel("streak"), symbol: "flame")
      Spacer(minLength: 4)
      FushiBigNumber(value: streak.current, unit: entry.label("streakDays"))
      Group {
        if let today = snapshot.today {
          Text("\(entry.label("today")) \(today.time)")
        } else {
          Text("\(entry.label("longest")) \(streak.longest)")
        }
      }
      .font(.footnote)
      .foregroundStyle(FushiPalette.secondary)
      .lineLimit(1)
      .minimumScaleFactor(0.8)
      // 最近 7 天，最右是今天。
      HStack(spacing: 4) {
        ForEach(Array(streak.week.enumerated()), id: \.offset) { _, active in
          Capsule()
            .fill(active ? FushiPalette.accent : FushiPalette.track)
            .frame(height: 5)
            .widgetAccentable()
        }
      }
      .padding(.top, 8)
      .accessibilityHidden(true)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

// MARK: - 3/4 继续（中 / 大 + 锁屏矩形）

struct FushiContinueWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "app.fushi.widgets.continue", provider: FushiSnapshotProvider()) { entry in
      FushiContinueView(entry: entry).fushiWidgetBackground()
    }
    .configurationDisplayName(Text(FushiGallery.continueName))
    .description(Text(FushiGallery.continueDescription))
    .supportedFamilies(FushiFamilies.continueList)
  }
}

/// 唯一用封面取色作底的卡：深色取色底、白字，深浅外观同一份。
struct FushiContinueView: FushiTintedWidget {
  @Environment(\.widgetFamily) private var environmentFamily
  let entry: FushiWidgetEntry
  /// 只给离屏渲染校验用（`widgetFamily` 环境值只读）；小组件里恒为 nil。
  var familyOverride: WidgetFamily? = nil
  private var family: WidgetFamily { familyOverride ?? environmentFamily }

  var widgetSurface: AnyShapeStyle? { entry.snapshot?.shelf.first.map { AnyShapeStyle(tint($0)) } }

  private func tint(_ item: FushiWidgetSnapshot.Media) -> Color {
    FushiCoverTint.card(item.cover, seed: item.id)
  }

  var body: some View {
    if let snapshot = entry.snapshot {
      if let first = snapshot.shelf.first {
        switch family {
        #if os(iOS)
          case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 2) {
              Text(snapshot.displayTitle(first)).font(.headline).lineLimit(1)
              Text(caption(first)).font(.caption).lineLimit(1)
              if first.progress > 0 {
                ProgressView(value: first.progress).tint(.primary)
              }
            }
            .widgetURL(first.link.fushiURL)
        #endif
        case .systemLarge:
          large(snapshot)
        default:
          medium(snapshot)
        }
      } else {
        FushiEmptyHint(symbol: "books.vertical", text: Text(entry.label("continueEmpty")))
      }
    } else {
      FushiEmptyState(snapshot: nil)
    }
  }

  private var title: String { entry.label("resume") }

  /// 副标题行：作者；没有作者时退到进度 / 剩余时间。
  private func caption(_ item: FushiWidgetSnapshot.Media) -> String {
    if !item.subtitle.isEmpty { return item.subtitle }
    return detail(item)
  }

  /// 进度行：「63% · 还需 2 小时」，没有就空串。
  private func detail(_ item: FushiWidgetSnapshot.Media) -> String {
    [item.position, item.remaining].filter { !$0.isEmpty }.joined(separator: " · ")
  }

  /// 横版剧照与竖版封面分开排，封面不会被硬塞进同一个框里裁成碎片。
  private func isLandscape(_ item: FushiWidgetSnapshot.Media) -> Bool { aspect(item) > 1.2 }

  private func aspect(_ item: FushiWidgetSnapshot.Media) -> CGFloat {
    FushiPlatformImage.aspect(item.cover, kind: item.kind)
  }

  private func link(_ item: FushiWidgetSnapshot.Media) -> URL {
    item.link.fushiURL ?? URL(string: FushiLinks.open)!
  }

  private func cover(_ snapshot: FushiWidgetSnapshot, _ item: FushiWidgetSnapshot.Media, maxPoint: CGFloat)
    -> FushiCoverImage
  {
    FushiCoverImage(
      path: item.cover, kind: item.kind, title: snapshot.displayTitle(item), seed: item.id,
      maxPoint: maxPoint)
  }

  private func medium(_ snapshot: FushiWidgetSnapshot) -> some View {
    let main = snapshot.shelf[0]
    return HStack(spacing: 16) {
      // 没有封面时整张卡就是取色块，标题直接排大，不再摆一块重复标题的假封面。
      if !main.cover.isEmpty {
        cover(snapshot, main, maxPoint: 160)
          .aspectRatio(aspect(main), contentMode: .fit)
      }
      VStack(alignment: .leading, spacing: 2) {
        heading(snapshot, main, titleSize: main.cover.isEmpty ? 22 : 18)
        Spacer(minLength: 4)
        progressBlock(main)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .background(alignment: .bottomTrailing) { kindMark(main) }
    .foregroundStyle(.white)
    .widgetURL(link(main))
  }

  /// 既没有封面也没有进度的卡用一枚很淡的种类图形压角，不留一整块空底（有进度时那里是字，不垫图）。
  @ViewBuilder
  private func kindMark(_ item: FushiWidgetSnapshot.Media) -> some View {
    if item.cover.isEmpty && item.progress <= 0 && item.remaining.isEmpty {
      Image(systemName: FushiKindSymbol.name(item.kind))
        .font(.system(size: 92))
        .foregroundStyle(.white.opacity(0.13))
        .accessibilityHidden(true)
    }
  }

  /// 眉标 → 标题 → 作者。
  @ViewBuilder
  private func heading(
    _ snapshot: FushiWidgetSnapshot, _ item: FushiWidgetSnapshot.Media, titleSize: CGFloat, lines: Int = 2
  ) -> some View {
    Text(title).font(.caption.weight(.medium)).opacity(0.85).lineLimit(1)
    Text(snapshot.displayTitle(item))
      .font(.system(size: titleSize, weight: .bold))
      .lineLimit(lines)
      .minimumScaleFactor(0.85)
    if !item.subtitle.isEmpty {
      Text(item.subtitle).font(.footnote).opacity(0.85).lineLimit(1)
    }
  }

  private func large(_ snapshot: FushiWidgetSnapshot) -> some View {
    let main = snapshot.shelf[0]
    let rest = Array(snapshot.shelf.dropFirst().prefix(3))
    let slot = rest.map { thumbnailSize($0).width }.max() ?? 0
    return VStack(alignment: .leading, spacing: 14) {
      Link(destination: link(main)) {
        // 只有一个在读条目时主卡占满整块，不留半屏空白。
        if isLandscape(main) && !main.cover.isEmpty {
          landscapeHero(snapshot, main, alone: rest.isEmpty)
        } else {
          portraitHero(snapshot, main, alone: rest.isEmpty)
        }
      }
      // 小屏机型（大号组件只有 ~311pt 高）放不下三行就少放一行，不让主卡被挤出顶部。列表先按主卡的
      // 最小高度挑行数，剩下的高度全给主卡。
      if !rest.isEmpty {
        ViewThatFits(in: .vertical) {
          ForEach((0...rest.count).reversed(), id: \.self) { count in
            VStack(spacing: 10) {
              ForEach(rest.prefix(count), id: \.self) { item in
                Link(destination: link(item)) { row(snapshot, item, slot: slot) }
              }
            }
          }
        }
        .layoutPriority(1)
      }
    }
    .foregroundStyle(.white)
  }

  /// 竖版 / 方形封面立在左边，右边标题与进度；只有它一条时占满整张卡并带继续按钮。
  private func portraitHero(
    _ snapshot: FushiWidgetSnapshot, _ main: FushiWidgetSnapshot.Media, alone: Bool
  ) -> some View {
    HStack(alignment: .top, spacing: 16) {
      if !main.cover.isEmpty {
        cover(snapshot, main, maxPoint: 240)
          .aspectRatio(aspect(main), contentMode: .fit)
      }
      VStack(alignment: .leading, spacing: 2) {
        heading(
          snapshot, main, titleSize: !main.cover.isEmpty ? (alone ? 22 : 18) : alone ? 32 : 22,
          lines: alone ? 5 : main.cover.isEmpty ? 3 : 2)
        Spacer(minLength: 6)
        progressBlock(main)
        if alone { playPill(main).padding(.top, 12) }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
    .frame(minHeight: 136, maxHeight: .infinity)
    .background(alignment: .bottomTrailing) { kindMark(main) }
  }

  /// 横版剧照整幅在上，文字排在下面的取色底上。不把字压在图上：染色 / 透明模式下压字的渐变会变成
  /// 一层白雾。
  private func landscapeHero(
    _ snapshot: FushiWidgetSnapshot, _ main: FushiWidgetSnapshot.Media, alone: Bool
  ) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      cover(snapshot, main, maxPoint: 340)
        .frame(minHeight: 104, maxHeight: 200)
        .padding(.bottom, 8)
      if alone {
        heading(snapshot, main, titleSize: 22)
        Spacer(minLength: 6)
        progressBlock(main)
      } else {
        Text(snapshot.displayTitle(main)).font(.system(size: 17, weight: .bold)).lineLimit(1)
          .padding(.bottom, 2)
        progressBlock(main)
      }
    }
  }

  /// 「63%　还需 2 小时」+ 进度条；没有进度时只留剩余时间。
  @ViewBuilder
  private func progressBlock(_ item: FushiWidgetSnapshot.Media) -> some View {
    if item.progress > 0 {
      VStack(alignment: .leading, spacing: 5) {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
          Text(item.position).font(.footnote.weight(.bold).monospacedDigit()).lineLimit(1).layoutPriority(1)
          Spacer(minLength: 0)
          Text(item.remaining).font(.caption).opacity(0.85).lineLimit(1).minimumScaleFactor(0.85)
        }
        FushiProgressBar(value: item.progress, onCover: true, height: 5)
      }
    } else if !item.remaining.isEmpty {
      Text(item.remaining).font(.footnote).opacity(0.85).lineLimit(1)
    }
  }

  private func playPill(_ item: FushiWidgetSnapshot.Media) -> some View {
    FushiCoverPill(text: title, tint: tint(item))
  }

  private func thumbnailSize(_ item: FushiWidgetSnapshot.Media) -> CGSize {
    let ratio = item.cover.isEmpty ? 1 : aspect(item)
    return ratio > 1.2 ? CGSize(width: 52, height: 52 / ratio) : CGSize(width: 40 * ratio, height: 40)
  }

  /// 次要条目：不带底色的一行；缩略图靠左，占本列表最宽那张的宽度，标题对齐。
  private func row(_ snapshot: FushiWidgetSnapshot, _ item: FushiWidgetSnapshot.Media, slot: CGFloat)
    -> some View
  {
    let size = thumbnailSize(item)
    let secondary = [item.subtitle, item.remaining].first { !$0.isEmpty } ?? ""
    return HStack(spacing: 12) {
      FushiCoverImage(
        path: item.cover, kind: item.kind, title: snapshot.displayTitle(item), seed: item.id,
        cornerRadius: 4, maxPoint: 72
      )
      .frame(width: size.width, height: size.height)
      .frame(width: slot, height: 40, alignment: .leading)
      VStack(alignment: .leading, spacing: 2) {
        Text(snapshot.displayTitle(item)).font(.footnote.weight(.semibold)).lineLimit(1)
        if !secondary.isEmpty {
          Text(secondary).font(.caption).opacity(0.8).lineLimit(1)
        }
      }
      Spacer(minLength: 0)
      if !item.position.isEmpty {
        Text(item.position).font(.caption.weight(.semibold).monospacedDigit()).opacity(0.85)
      }
    }
  }
}

/// 取色卡上的白色「继续」胶囊，字用卡面同色；染色模式下换成薄白底 + 白字。
struct FushiCoverPill: View {
  @Environment(\.widgetRenderingMode) private var renderingMode
  let text: String
  let tint: Color

  var body: some View {
    let fullColor = renderingMode == .fullColor
    Label(text, systemImage: "play.fill")
      .font(.subheadline.weight(.bold))
      .lineLimit(1)
      .foregroundStyle(fullColor ? tint : .white)
      .padding(.horizontal, 16)
      .frame(height: 38)
      .background(.white.opacity(fullColor ? 1 : 0.24), in: Capsule())
  }
}

// MARK: - 5 今日一词（小 / 中）

struct FushiWordWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "app.fushi.widgets.word", provider: FushiSnapshotProvider()) { entry in
      FushiWordView(entry: entry).fushiWidgetBackground()
    }
    .configurationDisplayName(Text(FushiGallery.wordName))
    .description(Text(FushiGallery.wordDescription))
    .supportedFamilies([.systemSmall, .systemMedium])
  }
}

struct FushiWordView: View {
  @Environment(\.widgetFamily) private var environmentFamily
  let entry: FushiWidgetEntry
  /// 只给离屏渲染校验用（`widgetFamily` 环境值只读）；小组件里恒为 nil。
  var familyOverride: WidgetFamily? = nil

  var body: some View {
    if let snapshot = entry.snapshot {
      if let word = snapshot.wordOfTheDay {
        content(word, showDefinition: !snapshot.privacy.hideDefinitions)
          .widgetURL(word.link.fushiURL)
      } else {
        FushiEmptyHint(symbol: "character.book.closed", text: Text(entry.label("noVocab")))
      }
    } else {
      FushiEmptyState(snapshot: nil)
    }
  }

  private func content(_ word: FushiWidgetSnapshot.Vocab, showDefinition: Bool) -> some View {
    let small = (familyOverride ?? environmentFamily) == .systemSmall
    // 只显示卡片 / 收藏自带的读音字段；没有就不显示（不做自动注音）。
    let reading = word.reading == word.term ? "" : word.reading
    let layout =
      small
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
      : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 10))
    return VStack(alignment: .leading, spacing: 2) {
      FushiWidgetTitle(text: entry.label("vocabTitle"))
      Spacer(minLength: 2)
      layout {
        Text(word.term)
          .font(FushiWordFont.font(word.term, size: 32))
          .foregroundStyle(FushiPalette.ink)
          .widgetAccentable()
          .lineLimit(small ? 2 : 1)
          .minimumScaleFactor(0.6)
          .layoutPriority(small ? 1 : 0)
        if !reading.isEmpty {
          Text(reading).font(.footnote).foregroundStyle(FushiPalette.secondary).lineLimit(1)
            .minimumScaleFactor(0.8)
        }
      }
      if showDefinition && !word.definition.isEmpty {
        Text(word.definition)
          .font(.footnote)
          .foregroundStyle(FushiPalette.ink)
          .lineLimit(2)
      }
      if !small && showDefinition && !word.sentence.isEmpty {
        Text(word.source.isEmpty ? word.sentence : "\(word.sentence) — \(word.source)")
          .font(.caption)
          .foregroundStyle(FushiPalette.secondary)
          .lineLimit(1)
          .padding(.top, 2)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

// MARK: - 6 学习热力图（中，近 16 周）

struct FushiHeatmapWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "app.fushi.widgets.heatmap", provider: FushiSnapshotProvider()) { entry in
      FushiHeatmapView(entry: entry).fushiWidgetBackground()
    }
    .configurationDisplayName(Text(FushiGallery.heatmapName))
    .description(Text(FushiGallery.heatmapDescription))
    .supportedFamilies([.systemMedium])
  }
}

struct FushiHeatmapView: View {
  let entry: FushiWidgetEntry

  var body: some View {
    if let snapshot = entry.snapshot, let month = snapshot.month {
      VStack(alignment: .leading, spacing: 8) {
        // 16 周 × 7 天（Dart 给好固定阈值的档位）；旧快照没有 `heatmap` 时退回 35 天。标题行的
        // 总时长 / 活跃天数与网格同一口径。
        if let heatmap = snapshot.heatmap, !heatmap.levels.isEmpty {
          title(entry.label("recentHeatmapDays"), time: heatmap.time, activeDays: heatmap.activeDays)
          FushiHeatGrid(cells: heatmap.levels, firstWeekday: heatmap.firstWeekday, weekStart: heatmap.weekStart)
        } else {
          title(entry.label("thisMonth"), time: month.time, activeDays: month.activeDays)
          FushiHeatGrid(cells: FushiHeatGrid.levels(month.minutes), firstWeekday: month.firstWeekday, weekStart: month.weekStart)
        }
      }
      .widgetURL(FushiLinks.stats.fushiURL)
    } else {
      FushiEmptyState(snapshot: entry.snapshot)
    }
  }

  private func title(_ text: String, time: String, activeDays: Int) -> some View {
    FushiWidgetTitle(
      text: text, symbol: "calendar",
      trailing: [time, "\(entry.label("activeDays")) \(activeDays)"].filter { !$0.isEmpty }
        .joined(separator: " · "))
  }
}

/// 一列一周（用户的周起始日在上），最旧 → 今天；首列按 `firstWeekday` 相对 `weekStart`
/// 留空，对齐星期。最后一格是
/// 今天：还没学时画虚线框（不是「没数据」，是「今天还空着」）。
struct FushiHeatGrid: View {
  /// 每天 0…4 档。
  let cells: [Int]
  /// `cells[0]` 的 ISO 星期（周一 = 1）。
  let firstWeekday: Int
  /// 一周从 ISO 星期几开始（偏好 `stats_week_start`，缺省周一）。
  var weekStart: Int = 1

  /// 分钟数 → 0…4 档：0 = 没学；其余按本窗口最大值四等分（只是颜色深浅，不是统计数字）。
  static func levels(_ minutes: [Int]) -> [Int] {
    let peak = minutes.max() ?? 0
    guard peak > 0 else { return minutes.map { _ in 0 } }
    return minutes.map { m in m <= 0 ? 0 : min(4, Int(ceil(Double(m) * 4 / Double(peak)))) }
  }

  var body: some View {
    let lead = ((firstWeekday - weekStart) % 7 + 7) % 7
    let total = lead + cells.count
    let columns = max((total + 6) / 7, 1)
    GeometryReader { proxy in
      // 网格铺满整张卡，格子宽高各自均分，不强求正方形。
      let gap: CGFloat = 3
      let width = max(0, (proxy.size.width - gap * CGFloat(columns - 1)) / CGFloat(columns))
      let height = max(0, (proxy.size.height - gap * 6) / 7)
      HStack(alignment: .top, spacing: gap) {
        ForEach(0..<columns, id: \.self) { column in
          VStack(spacing: gap) {
            ForEach(0..<7, id: \.self) { row in
              let index = column * 7 + row - lead
              cell(index >= 0 && index < cells.count ? cells[index] : nil, isToday: index == cells.count - 1)
                .frame(width: width, height: height)
            }
          }
        }
      }
    }
  }

  @ViewBuilder
  private func cell(_ level: Int?, isToday: Bool) -> some View {
    if let level {
      if level == 0 && isToday {
        RoundedRectangle(cornerRadius: 2.5)
          .strokeBorder(FushiPalette.accent, style: StrokeStyle(lineWidth: 1, dash: [2, 1.5]))
      } else {
        RoundedRectangle(cornerRadius: 2.5)
          .fill(FushiPalette.heat(level))
          .widgetAccentable(level > 0)
      }
    } else {
      Color.clear
    }
  }
}

// MARK: - 7 接着听（小 / 中，可交互）

struct FushiAudiobookWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "app.fushi.widgets.audiobook", provider: FushiSnapshotProvider()) { entry in
      FushiAudiobookView(entry: entry).fushiWidgetBackground()
    }
    .configurationDisplayName(Text(FushiGallery.audiobookName))
    .description(Text(FushiGallery.audiobookDescription))
    .supportedFamilies([.systemSmall, .systemMedium])
  }
}

/// 快照的 `nowPlaying`：正在 / 最近播放的有声书或音乐。
struct FushiAudiobookView: View {
  @Environment(\.widgetFamily) private var environmentFamily
  let entry: FushiWidgetEntry
  /// 只给离屏渲染校验用（`widgetFamily` 环境值只读）；小组件里恒为 nil。
  var familyOverride: WidgetFamily? = nil

  /// 正在播放时是状态图形，不是按钮（点整块回到播放器）。iOS：App Intent 在后台直接续播（会话
  /// 还在时），否则带到前台打开 `link`；macOS 没有后台续播的意义（app 在 Dock 里常驻），直接走深链。
  @ViewBuilder
  private func resumeButton(_ item: FushiWidgetSnapshot.NowPlaying, width: CGFloat) -> some View {
    if item.playing {
      FushiActionGlyph(symbol: "waveform", width: width, prominent: false)
        .accessibilityLabel(Text(entry.label("nowPlaying")))
    } else {
      let label = FushiActionGlyph(symbol: "play.fill", width: width)
      #if os(iOS)
        Button(intent: FushiResumeAudiobookIntent(kind: item.kind, url: item.link)) { label }
          .accessibilityLabel(Text(entry.label("play")))
      #else
        Link(destination: item.link.fushiURL ?? URL(string: FushiLinks.open)!) { label }
          .accessibilityLabel(Text(entry.label("play")))
      #endif
    }
  }

  var body: some View {
    if let snapshot = entry.snapshot {
      if let item = snapshot.nowPlaying {
        let title = snapshot.privacy.hideTitles ? entry.kindLabel(item.kind) : item.title
        Group {
          if (familyOverride ?? environmentFamily) == .systemMedium {
            medium(item, title: title)
          } else {
            small(item, title: title)
          }
        }
        .widgetURL(item.link.fushiURL)
      } else {
        FushiEmptyHint(symbol: "headphones", text: Text(entry.label("nothingPlaying")))
      }
    } else {
      FushiEmptyState(snapshot: nil)
    }
  }

  private func cover(_ item: FushiWidgetSnapshot.NowPlaying, title: String) -> some View {
    FushiCoverImage(path: item.cover, kind: item.kind, title: title, seed: item.link + item.title, maxPoint: 130)
      .aspectRatio(FushiPlatformImage.aspect(item.cover, kind: item.kind), contentMode: .fit)
  }

  private func small(_ item: FushiWidgetSnapshot.NowPlaying, title: String) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .top, spacing: 8) {
        cover(item, title: title).frame(maxWidth: 60, maxHeight: 60, alignment: .topLeading)
        Spacer(minLength: 0)
        resumeButton(item, width: 40)
      }
      Spacer(minLength: 6)
      Text(title)
        .font(.footnote.weight(.bold))
        .foregroundStyle(FushiPalette.ink)
        .lineLimit(2)
      if item.progress > 0 {
        FushiProgressBar(value: item.progress).padding(.top, 6)
      } else if !item.subtitle.isEmpty {
        Text(item.subtitle).font(.caption).foregroundStyle(FushiPalette.secondary).lineLimit(1)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func medium(_ item: FushiWidgetSnapshot.NowPlaying, title: String) -> some View {
    HStack(spacing: 16) {
      cover(item, title: title)
      VStack(alignment: .leading, spacing: 2) {
        FushiWidgetTitle(text: entry.label(item.playing ? "nowPlaying" : "resume"))
        Text(title)
          .font(.system(size: 16, weight: .bold))
          .foregroundStyle(FushiPalette.ink)
          .lineLimit(1)
        if !item.subtitle.isEmpty {
          Text(item.subtitle).font(.footnote).foregroundStyle(FushiPalette.secondary).lineLimit(1)
        }
        Spacer(minLength: 4)
        HStack(spacing: 12) {
          resumeButton(item, width: 56)
          if item.progress > 0 { FushiProgressBar(value: item.progress) }
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

// MARK: - 8 查词入口（小，三个入口各自一个按钮）

struct FushiLookupWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "app.fushi.widgets.lookup", provider: FushiSnapshotProvider()) { entry in
      FushiLookupView(entry: entry).fushiWidgetBackground()
    }
    .configurationDisplayName(Text(FushiGallery.lookupName))
    .description(Text(FushiGallery.lookupDescription))
    .supportedFamilies([.systemSmall])
  }
}

struct FushiLookupView: View {
  let entry: FushiWidgetEntry

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      FushiWidgetTitle(text: entry.label("lookUp"), symbol: "magnifyingglass")
        .padding(.bottom, 2)
      tile(FushiLinks.lookup, "magnifyingglass", entry.label("lookupHint"), prominent: true)
      HStack(spacing: 8) {
        tile(FushiLinks.cameraLookup, "camera.fill", entry.label("lookupCamera"))
        tile(FushiLinks.clipboardLookup, "doc.on.clipboard.fill", entry.label("lookupClipboard"))
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func tile(_ link: String, _ symbol: String, _ text: String, prominent: Bool = false) -> some View {
    // 小号组件里 `Link` 不生效（整块只认一个 `widgetURL`），三个入口要各自可点只能用
    // `Button(intent:)`。
    Button(intent: FushiOpenLinkIntent(url: link)) {
      FushiActionGlyph(symbol: symbol, width: nil, height: nil, cornerRadius: 16, prominent: prominent)
    }
    .buttonStyle(.plain)
    .accessibilityLabel(Text(text))
  }
}

/// 各组件支持的尺寸：锁屏 accessory 只有 iOS 有。
enum FushiFamilies {
  #if os(iOS)
    static let srs: [WidgetFamily] = [
      .systemSmall, .accessoryCircular, .accessoryRectangular, .accessoryInline,
    ]
    static let study: [WidgetFamily] = [.systemSmall, .accessoryCircular]
    static let continueList: [WidgetFamily] = [.systemMedium, .systemLarge, .accessoryRectangular]
  #else
    static let srs: [WidgetFamily] = [.systemSmall]
    static let study: [WidgetFamily] = [.systemSmall]
    static let continueList: [WidgetFamily] = [.systemMedium, .systemLarge]
  #endif
}
