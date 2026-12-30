/// 复习（Fushi 内置 SRS）各页共用的小件：三色计数、牌组选择、值格式化。
library;

import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:fushi_anki/fushi_anki_core.dart' show FushiFieldRole;
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_srs/fushi_srs.dart';

import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_color_roles.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_floating_page_chrome.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi_engine/utils/misc/fushi_time_format.dart';

/// 新卡 / 学习 / 到期三种计数的颜色。
///
/// MD3 取主题色（primary / error / tertiary，跟随用户主题与动态取色）；Apple 取系统
/// 语义色（强调蓝 / 系统红 / 系统绿），与 Anki 的蓝 / 红 / 绿同一组认知。
({Color fresh, Color learn, Color review}) srsCountColors(
  BuildContext context,
) {
  final FushiRoleColors roles = FushiRoleColors.of(context);
  return (fresh: roles.accent, learn: roles.destructive, review: roles.success);
}

/// 元信息行（「12 条笔记 · 4 个字段 · 1 种卡片」）：每一段是不可拆的整体，只在
/// 段与段之间折行。整串交给一个 [Text] 时，窄屏会在「1」和「种卡片」之间断开
/// （段内的空格是普通断行点），数字与单位分居两行。
///
/// 每段单行、放不下时自身省略号收尾（不会溢出）；样式继承上层 [DefaultTextStyle]
/// （列表行副标题的字号 / 颜色）。
class SrsMetaLine extends StatelessWidget {
  const SrsMetaLine(this.segments, {super.key});

  /// 段间分隔符，与各页 `join(' · ')` 同形。
  static const String separator = ' · ';

  /// 把已用 [separator] 拼好的本地化串（如 i18n 摘要）拆回各段。
  static List<String> split(String joined) => joined.split(separator);

  /// 全角收尾标点（「（Fushi 3.3）」的「）」等）字形自带右侧留白，后面再接 [separator] 的前导空格
  /// 会显得中点左边空了两格：这种段后只接「· 」。
  static const String _fullWidthClosers = '）】」』〉》〕';

  /// [segment] 后面接的分隔符。
  static String separatorAfter(String segment) =>
      segment.isNotEmpty &&
          _fullWidthClosers.contains(segment[segment.length - 1])
      ? '· '
      : separator;

  /// 跳过空段、按 [separatorAfter] 拼成一行文本（不需要按段折行的地方用）。
  static String join(Iterable<String> segments) {
    final StringBuffer out = StringBuffer();
    String last = '';
    for (final String s in segments) {
      if (s.isEmpty) continue;
      if (out.isNotEmpty) out.write(separatorAfter(last));
      out.write(s);
      last = s;
    }
    return out.toString();
  }

  final List<String> segments;

  @override
  Widget build(BuildContext context) {
    final List<String> parts = <String>[
      for (final String s in segments)
        if (s.isNotEmpty) s,
    ];
    return Wrap(
      children: <Widget>[
        for (int i = 0; i < parts.length; i++)
          Text(
            i == parts.length - 1
                ? parts[i]
                : '${parts[i]}${separatorAfter(parts[i])}',
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
          ),
      ],
    );
  }
}

/// 到期一格（第三格）显示什么：牌组行 / 首页复习条 / 导航速览 / 复习页顶栏共用这一份口径与格式。
///
/// - [due] 就是到期数：FSRS 牌组按存下的到期日；RWKV 牌组 = 今天结束前回忆率会降到目标保留率以下的卡（内核计数，
///   随作答实时重算，出卡同一口径）。以前 RWKV 那部分显示过近 30 天日均，用户 2026-11-03 拍板删掉；
/// - [pending]：RWKV 准备中（RWKV 牌组的卡这时本就没算进计数），文字后面跟「准备中」；
/// - [minutesLeft]：这一层的到期数由分钟上限决定（[SrsDeckSummary.reviewMinutesLeft]，内核判定；另有更紧的次数 /
///   卡片数上限时为 null）。这时 [due] 是没用满就不截的全部到期 / 合格卡（可能成千），格子改显示今天还剩的复习
///   分钟；[due] 为 0（没有可复习的卡或已用满）照旧显示 0；
/// - [estimated]：数字里有 RWKV 牌组的卡（[SrsDeckSummary.rwkvScheduled]），是按估计回忆率数出来的：数字前加「≈」，
///   提示与读屏写明是估计（应用内反馈 rfno6mZvve：在别的牌组里答题，这里的数会大幅升降）；
/// - [eligible]：每日上限截断之前的合格数（[SrsDeckSummary.reviewEligible]，内核同一次命令给出）。大于 [due] 时
///   [note] 写明符合多少张、今天最多再出多少张。
@immutable
class SrsReviewCell {
  const SrsReviewCell({
    required this.due,
    this.pending = false,
    this.minutesLeft,
    this.estimated = false,
    this.eligible,
  });

  /// 牌组行的那一格。
  factory SrsReviewCell.ofDeck(SrsDeckSummary d) => SrsReviewCell(
    due: d.reviewCount,
    pending: d.rwkvPending,
    minutesLeft: d.reviewMinutesLeft,
    // 没有卡的牌组：0 就是 0，不谈估计。
    estimated: d.rwkvScheduled && d.totalCards > 0,
    eligible: d.reviewEligible,
  );

  /// 一份牌组列表的合计：顶层行之和（顶层行已含整棵子树）。合计不写剩余分钟——各牌组的分钟加不成一个数。
  factory SrsReviewCell.ofRoots(Iterable<SrsDeckSummary> decks) {
    int due = 0, eligible = 0;
    bool pending = false, estimated = false;
    for (final SrsDeckSummary d in decks) {
      if (d.depth != 0) continue;
      due += d.reviewCount;
      eligible += d.reviewEligible ?? d.reviewCount;
      pending = pending || d.rwkvPending;
      estimated = estimated || (d.rwkvScheduled && d.totalCards > 0);
    }
    return SrsReviewCell(
      due: due,
      pending: pending,
      estimated: estimated,
      eligible: eligible,
    );
  }

  final int due;
  final bool pending;
  final int? minutesLeft;
  final bool estimated;
  final int? eligible;

  /// 按剩余分钟显示（分钟单位且还有可复习的卡）。
  bool get byMinutes => minutesLeft != null && due > 0;

  /// 显示的张数是估计。准备中时 RWKV 的卡一张没算进来、按分钟显示时写的是剩余时长，都不是估计。
  bool get showsEstimate => estimated && !pending && !byMinutes;

  /// 每日上限截掉了一部分。准备中时合格数不全、按分钟显示时没截，都不报。
  bool get _capped => !pending && !byMinutes && (eligible ?? due) > due;

  /// 到期为 0 的原因；null = 还有到期、在等 RWKV，或 FSRS 牌组照常做完了。
  SrsReviewEmptyReason? get emptyReason {
    if (due > 0 || pending) return null;
    if (_capped) return SrsReviewEmptyReason.limitReached;
    return estimated ? SrsReviewEmptyReason.aboveTarget : null;
  }

  /// 格子里的字。
  String get numbers =>
      byMinutes ? t.srs_count_review_minutes_short(n: minutesLeft!) : mark(due);

  /// 含到期数的合计（大数字）也用同一个记号。
  String mark(int n) => showsEstimate ? '$kSrsEstimateMark$n' : '$n';

  /// 已写成句的张数（「12 待复习」「12 张」）：是估计时后面写明「（估计）」。
  String describe(String counted) =>
      showsEstimate ? t.srs_count_review_estimated_value(n: counted) : counted;

  /// 一张都没有时的大字 / 副标题：说明是上限用完还是都高于目标，两者都不是就用 [done]（「今天已完成」）。
  String emptyTitle(String done) => switch (emptyReason) {
    SrsReviewEmptyReason.limitReached => t.srs_review_limit_reached_title,
    SrsReviewEmptyReason.aboveTarget => t.srs_review_above_target_title,
    null => done,
  };

  /// 一行说明：被上限截断时符合多少张，归零时为什么；没什么要说的为 null。
  String? get note => switch (emptyReason) {
    SrsReviewEmptyReason.limitReached => t.srs_review_limit_reached_note(
      n: eligible!,
    ),
    SrsReviewEmptyReason.aboveTarget => t.srs_review_above_target_note,
    null when _capped => t.srs_review_capped_note(total: eligible!, n: due),
    null => null,
  };

  /// 格子的提示气泡。
  String get tooltip => pending
      ? t.srs_review_rwkv_pending
      : <String>[
          if (byMinutes)
            t.srs_count_review_minutes_left(n: minutesLeft!)
          else
            describe(t.srs_count_review),
          if (showsEstimate) t.srs_count_review_estimated_tip,
          ?note,
        ].join('\n');

  /// 格子的读屏文字：[label] 加上 [note]。
  String get semanticsLabel => <String>[?label(), ?note].join(', ');

  /// 带名字的文字（速览副行 / 复习页顶栏 / 读屏）：「到期 12」，准备中再跟「(准备中)」
  /// （准备中时到期 0 不写成「到期 0」——那不代表今天没有到期）。
  /// [omitZero]：到期 0 且不在准备中时返回 null（速览只列非零项）。
  String? label({bool omitZero = false}) {
    final List<String> parts = <String>[
      if (byMinutes)
        '${t.srs_count_review} ${t.srs_count_review_minutes_left(n: minutesLeft!)}'
      else if (!((omitZero || pending) && due == 0))
        describe('${t.srs_count_review} $due'),
    ];
    if (pending) {
      if (parts.isEmpty) parts.add(t.srs_count_review);
      return '${parts.join(' · ')} (${t.srs_settings_rwkv_preparing_start})';
    }
    return parts.isEmpty ? null : parts.join(' · ');
  }
}

/// 估计的张数前面的记号（不靠颜色区分）。
const String kSrsEstimateMark = '≈';

/// 到期为 0 的两种要分开说的原因（[SrsReviewCell.emptyReason]）。
enum SrsReviewEmptyReason {
  /// 还有合格的卡，但每日复习上限用完了。
  limitReached,

  /// RWKV 牌组：学过的卡里，今天还没复习的估计回忆率都高于目标（今天答过的那些可能在等同日间隔，不算在这句里）。
  aboveTarget,
}

/// 三个计数并排（等宽数字，0 显示成弱化色）。
class SrsCountTriple extends StatelessWidget {
  const SrsCountTriple({
    super.key,
    required this.newCount,
    required this.learnCount,
    required this.reviewCount,
    this.reviewPending = false,
    this.reviewMinutesLeft,
    this.reviewEstimated = false,
    this.reviewEligible,
    this.dense = false,
    this.tight = false,
  });

  final int newCount;
  final int learnCount;
  final int reviewCount;

  /// 牌组按分钟计复习上限时今天还剩的复习分钟（[SrsDeckSummary.reviewMinutesLeft]）：到期一格显示它而不是张数
  /// （[SrsReviewCell]）。
  final int? reviewMinutesLeft;

  /// 见 [SrsReviewCell.estimated] / [SrsReviewCell.eligible]。
  final bool reviewEstimated;
  final int? reviewEligible;

  /// RWKV 还没准备好，RWKV 牌组的复习卡没算进 [reviewCount]（[SrsDeckSummary.rwkvPending]）：到期一格显示
  /// 「准备中」（沙漏），不把 0 显示成「今天没有到期」；有别的（FSRS）牌组的到期时数字照旧、后面跟沙漏。
  final bool reviewPending;
  final bool dense;

  /// 手机竖屏牌组列表：数字列收窄（最小 20）、列间距减半，三个数合成一小块，
  /// 把宽度让给牌组名。
  final bool tight;

  @override
  Widget build(BuildContext context) {
    final ({Color fresh, Color learn, Color review}) colors = srsCountColors(
      context,
    );
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final TextStyle base =
        (dense ? context.fushiType.labelLarge : context.fushiType.titleMedium)
            .copyWith(
              fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
            );
    final Color muted = Theme.of(context).disabledColor;
    final SrsReviewCell review = SrsReviewCell(
      due: reviewCount,
      pending: reviewPending,
      minutesLeft: reviewMinutesLeft,
      estimated: reviewEstimated,
      eligible: reviewEligible,
    );
    Widget cell(int value, Color color, String label, {String? text}) =>
        FushiTooltip(
          message: label,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minWidth: tight
                  ? 20
                  : dense
                  ? 24
                  : 32,
            ),
            child: Text(
              text ?? '$value',
              textAlign: TextAlign.end,
              style: base.copyWith(
                color: value == 0 ? muted : color,
                fontWeight: value == 0 ? FontWeight.w400 : FontWeight.w600,
              ),
            ),
          ),
        );
    Widget pendingReviewCell() => FushiTooltip(
      message: t.srs_review_rwkv_pending,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          minWidth: tight
              ? 20
              : dense
              ? 24
              : 32,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.end,
          children: <Widget>[
            if (review.due > 0)
              Text(
                review.numbers,
                style: base.copyWith(
                  color: colors.review,
                  fontWeight: FontWeight.w600,
                ),
              ),
            FushiIcon(
              FushiIcons.pending,
              key: const ValueKey<String>('srs-count-review-pending'),
              size: (base.fontSize ?? 14) * 1.05,
              color: colors.review,
            ),
          ],
        ),
      ),
    );
    return Semantics(
      label:
          '${t.srs_count_new} $newCount, ${t.srs_count_learn} $learnCount, '
          '${review.semanticsLabel}',
      child: ExcludeSemantics(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: tight ? tokens.spacing.gap / 2 : tokens.spacing.gap,
          children: <Widget>[
            cell(newCount, colors.fresh, t.srs_count_new),
            cell(learnCount, colors.learn, t.srs_count_learn),
            if (reviewPending)
              pendingReviewCell()
            else
              cell(
                reviewCount,
                colors.review,
                review.tooltip,
                text: review.numbers,
              ),
          ],
        ),
      ),
    );
  }
}

/// 页面分区在宽窗下落在哪一栏。
enum SrsPane { primary, secondary }

/// [SrsAdaptiveSections] 的一块分区：窄窗按 [SrsAdaptiveSections.sections] 的
/// 顺序单列排；宽窗按 [pane] 分进左（primary）/ 右（secondary）两栏。
class SrsSection {
  const SrsSection(
    this.child, {
    this.pane = SrsPane.primary,
    this.ownEntrance = false,
  });

  final Widget child;
  final SrsPane pane;

  /// 这块自己给里面的几张卡排错峰进场：外层不再包一遍（两层淡入上移会叠加）。
  final bool ownEntrance;
}

/// SRS 表单类页面是否分成两栏：走全仓唯一的 MD3 window size class 断点
/// （[windowSizeClassOf]，expanded ≥ 840），与浏览页的列表 + 预览分栏同一阈值。
/// 手机横屏（~840–930 宽）与桌面窗口都落在这里。
bool srsUsesTwoPane(BoxConstraints constraints) =>
    windowSizeClassOf(constraints) == WindowSizeClass.expanded;

/// MD3 window height class 的 compact 上限（矮于此为 compact height）。
const double kSrsCompactHeight = 480;

/// 又宽又矮的区域（手机横屏、横屏下的分栏预览）：卡面下方再压一排按钮会把
/// 卡面挤成一条，按钮应改到卡面右侧竖排。
bool srsIsShortLandscape(BoxConstraints constraints) =>
    constraints.maxHeight < kSrsCompactHeight &&
    constraints.maxWidth > constraints.maxHeight;

/// SRS 列表页（牌组 / 浏览 / 笔记类型）的行密度：整窗又宽又矮（手机横屏）时用
/// 紧凑行，一屏多放一两行；其余照旧。
FushiListDensity srsListDensityOf(BuildContext context) =>
    srsIsShortLandscape(BoxConstraints.tight(MediaQuery.sizeOf(context)))
    ? FushiListDensity.compact
    : FushiListDensity.standard;

/// SRS 各表单页（牌组选项、笔记编辑、更改笔记类型、笔记类型编辑……）共用的正文：
/// 窄窗一列卡片纵向滚动；宽窗左右两栏各自滚动——手机横屏只有 ~400 高，两栏并排
/// 把滚动距离减半，桌面宽窗也不再是一条两侧大片留白的长卡片。
///
/// 两栏各是一个焦点遍历组（Tab 先走完左栏再进右栏），都接错峰进场。某一栏没有
/// 分区时退回单列。
class SrsAdaptiveSections extends StatelessWidget {
  const SrsAdaptiveSections({
    super.key,
    required this.sections,
    this.primaryFlex = 1,
    this.secondaryFlex = 1,
  });

  final List<SrsSection> sections;
  final int primaryFlex;
  final int secondaryFlex;

  /// 宽窗两栏的 key（测试按它量两栏位置）。
  static const ValueKey<String> primaryPaneKey = ValueKey<String>(
    'srs-pane-primary',
  );
  static const ValueKey<String> secondaryPaneKey = ValueKey<String>(
    'srs-pane-secondary',
  );

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final double top = tokens.spacing.gap + MediaQuery.paddingOf(context).top;
    EdgeInsets padding(double left, double right) => withBottomSafeInset(
      context,
      EdgeInsets.fromLTRB(left, top, right, tokens.spacing.section),
    );
    Widget column(List<SrsSection> items, EdgeInsets insets, {Key? key}) =>
        ListView.separated(
          key: key,
          padding: insets,
          itemCount: items.length,
          separatorBuilder: (BuildContext context, int index) =>
              SizedBox(height: tokens.spacing.gap * 1.5),
          itemBuilder: (BuildContext context, int index) =>
              items[index].ownEntrance
              ? items[index].child
              : FushiStaggeredEntrance(index: index, child: items[index].child),
        );
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final List<SrsSection> primary = <SrsSection>[
          for (final SrsSection s in sections)
            if (s.pane == SrsPane.primary) s,
        ];
        final List<SrsSection> secondary = <SrsSection>[
          for (final SrsSection s in sections)
            if (s.pane == SrsPane.secondary) s,
        ];
        if (!srsUsesTwoPane(constraints) ||
            primary.isEmpty ||
            secondary.isEmpty) {
          return FushiEntranceScope(
            child: column(
              sections,
              padding(tokens.spacing.page, tokens.spacing.page),
            ),
          );
        }
        final double half = tokens.spacing.gap * 0.75;
        // 两栏各自滚动：页头（返回键）不跟任何一栏收起，见 [FushiPinnedPageChromeScope]。
        return FushiEntranceScope(
          child: FushiPinnedPageChromeScope(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Expanded(
                  flex: primaryFlex,
                  child: FocusTraversalGroup(
                    child: column(
                      primary,
                      padding(tokens.spacing.page, half),
                      key: primaryPaneKey,
                    ),
                  ),
                ),
                Expanded(
                  flex: secondaryFlex,
                  child: FocusTraversalGroup(
                    child: column(
                      secondary,
                      padding(half, tokens.spacing.page),
                      key: secondaryPaneKey,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// 新卡被自动调整时的一行说明；没调整返回 null。
String? srsNewBudgetNote(SrsNewCardBudget budget) => switch (budget.reason) {
  SrsNewCardBudgetReason.reduced => t.srs_deck_new_reduced(n: budget.allowed),
  SrsNewCardBudgetReason.paused => t.srs_deck_new_paused,
  SrsNewCardBudgetReason.increased => t.srs_deck_new_increased(
    n: budget.allowed,
  ),
  null => null,
};

/// 修改记录的写入者 ID 去掉化身号（`设备ID#3` → `设备ID`）。
String srsWriterDevice(String writerId) {
  final int hash = writerId.lastIndexOf('#');
  return hash < 0 ? writerId : writerId.substring(0, hash);
}

/// 设备 ID 一般是长随机串，界面只给前 8 位。
String srsShortDevice(String writerId) {
  final String device = srsWriterDevice(writerId);
  return device.length <= 8 ? device : device.substring(0, 8);
}

/// 同步通道位置的人读名（位置 ID 的格式见 `fushi/lib/src/srs/srs_directory_key.dart`）：
/// `后端名 · 账户 / 地址`。互联位置的 ID 是 host 的设备 ID（一长串 base64），不能直接显示：
/// 是本机（本机就是互联 host）就写「本机」，否则用配对时记下的 host 名（[hostNames]，按 hostId），
/// 都没有才退到前 8 位。认不出的种类原样显示去掉种类前缀的部分。
String srsChannelLocationTitle(
  String locationId, {
  String? ownDeviceId,
  Map<String, String> hostNames = const <String, String>{},
}) {
  const String obfuscated = 'obfuscated:';
  final String id = locationId.startsWith(obfuscated)
      ? locationId.substring(obfuscated.length)
      : locationId;
  final int colon = id.indexOf(':');
  if (colon < 0) return id;
  final String kind = id.substring(0, colon);
  final String rest = id.substring(colon + 1);
  String server() {
    final int bar = rest.lastIndexOf('|');
    if (bar < 0) return rest;
    final String user = rest.substring(bar + 1);
    final String host = rest.substring(0, bar);
    return user.isEmpty ? host : '$user@$host';
  }

  final (String, String)? named = switch (kind) {
    'interconnect' => (
      t.sync_backend_fushi_server,
      rest == ownDeviceId
          ? t.srs_timeline_this_device
          : (hostNames[rest]?.trim().isNotEmpty ?? false)
          ? hostNames[rest]!.trim()
          : srsShortDevice(rest),
    ),
    'googleDrive' => (t.sync_backend_google_drive, rest),
    'oneDrive' => (t.sync_backend_onedrive, rest),
    'dropbox' => (t.sync_backend_dropbox, rest),
    'webDav' => (t.sync_backend_webdav, server()),
    'ftp' => (t.sync_backend_ftp, server()),
    'sftp' => (t.sync_backend_sftp, server()),
    _ => null,
  };
  if (named == null) return rest;
  return '${named.$1} · ${named.$2}';
}

/// 冲突值的人读形式（布尔 / 空 / 结构化值）。
String srsFormatValue(Object? value) => switch (value) {
  null => '—',
  true => t.srs_value_yes,
  false => t.srs_value_no,
  final String s when s.isEmpty => '—',
  final String s => s,
  final num n => '$n',
  _ => jsonEncode(value),
};

/// 本地化的「日期 时刻」（跟随系统 24 小时制设置）。
String srsTimeLabel(BuildContext context, DateTime t) {
  final MaterialLocalizations l = MaterialLocalizations.of(context);
  final bool h24 = MediaQuery.maybeAlwaysUse24HourFormatOf(context) ?? false;
  return '${l.formatMediumDate(t)} '
      '${l.formatTimeOfDay(TimeOfDay.fromDateTime(t), alwaysUse24HourFormat: h24)}';
}

/// 毫秒时刻 → 本地「日期 时:分」。
String srsFormatMoment(int ms) =>
    FushiTimeFormat.dateHourMinute(DateTime.fromMillisecondsSinceEpoch(ms));

/// 从牌组里选一个（移动卡片 / 新建笔记用）。返回 null = 取消。
Future<String?> pickSrsDeck(
  BuildContext context, {
  required List<SrsDeckSummary> decks,
  String? selected,
  required String title,
}) {
  return showFushiChoiceDialog<String>(
    context: context,
    title: title,
    icon: FushiIcons.folder,
    selected: selected,
    options: <FushiChoiceOption<String>>[
      for (final SrsDeckSummary d in decks)
        FushiChoiceOption<String>(value: d.deck.id, label: d.fullName),
    ],
  );
}

/// 牌组选择器的一项（只要 id 与全名，不带计数）。
typedef SrsDeckChoice = ({String id, String fullName});

/// 牌组选择器用的牌组清单：先序（父在前、子紧跟父），同级按手动位置再按名字——与
/// [SrsDbStore.deckSummaries] 的顺序同一口径，但**只读牌组树**。
///
/// 编辑页 / 移动卡片只要名字：`deckSummaries()` 会给每个牌组数新卡 / 学习 / 到期，
/// RWKV 牌组还要对全部复习卡跑一遍即时可提取度推理（`_instantReviews`，缓存最多 30 秒）——
/// 查词弹窗跳到卡片打开编辑页时那一下就慢在这里。
Future<List<SrsDeckChoice>> srsDeckChoices(SrsCollection store) async {
  final SrsDeckTree tree = await store.deckTree();
  final Map<String?, List<SrsDeckView>> children =
      <String?, List<SrsDeckView>>{};
  for (final SrsDeckView d in tree.decks) {
    (children[tree.parentOf(d.id)] ??= <SrsDeckView>[]).add(d);
  }
  final List<SrsDeckChoice> out = <SrsDeckChoice>[];
  void visit(String? parent) {
    final List<SrsDeckView> level = (children[parent] ?? <SrsDeckView>[])
      ..sort(SrsDeckView.compareSiblings);
    for (final SrsDeckView d in level) {
      out.add((id: d.id, fullName: tree.fullName(d.id)));
      visit(d.id);
    }
  }

  visit(null);
  return out;
}

/// [pickSrsDeck] 的轻量版：吃 [srsDeckChoices] 的结果（不需要计数的地方用它）。
Future<String?> pickSrsDeckChoice(
  BuildContext context, {
  required List<SrsDeckChoice> decks,
  String? selected,
  required String title,
}) {
  return showFushiChoiceDialog<String>(
    context: context,
    title: title,
    icon: FushiIcons.folder,
    selected: selected,
    options: <FushiChoiceOption<String>>[
      for (final SrsDeckChoice d in decks)
        FushiChoiceOption<String>(value: d.id, label: d.fullName),
    ],
  );
}

/// 删除一条笔记（连同全部卡片）前的确认框；确认返回 true。文案与浏览页批量删除同一套。
/// 编辑页顶栏「删除笔记」用：确认后调 `SrsDbStore.deleteNote`（墓碑，可在浏览 / 冲突页恢复）。
Future<bool> confirmSrsNoteDelete(BuildContext context) =>
    showFushiConfirmDialog(
      context: context,
      title: t.srs_note_delete,
      message: t.srs_browse_delete_confirm(n: 1),
      confirmLabel: t.srs_note_delete,
      cancelLabel: t.cancel,
      icon: FushiIcons.delete,
      destructive: true,
      nearTrigger: true,
    );

/// Lapis 里最常用、放在编辑页最前面的字段（其余折进「更多字段」）。由
/// [FushiFieldRole.lapisEditorPrimary] 派生。
final List<String> kSrsLapisPrimaryFields = List<String>.unmodifiable(<String>[
  for (final FushiFieldRole r in FushiFieldRole.values)
    if (r.lapisEditorPrimary && r.lapisName != null) r.lapisName!,
]);

/// Fushi 卡片编辑页默认展开的字段（按卡面区块分组显示，其余折进「更多字段」）：
/// 词条、读音与单词音频、图片、例句（含翻译 / 音频）、主释义。由
/// [FushiFieldRole.fushiCardEditorPrimary] 派生。
final Set<String> kSrsFushiCardPrimaryFields =
    Set<String>.unmodifiable(<String>{
      for (final FushiFieldRole r in FushiFieldRole.values)
        if (r.fushiCardEditorPrimary) r.fushiCardName,
    });

/// 旗标值 → 标签（0 = 无旗标；1–7 与 Anki 同序）。
String srsFlagLabel(int flag) => switch (flag) {
  1 => t.srs_flag_red,
  2 => t.srs_flag_orange,
  3 => t.srs_flag_green,
  4 => t.srs_flag_blue,
  5 => t.srs_flag_pink,
  6 => t.srs_flag_turquoise,
  7 => t.srs_flag_purple,
  _ => t.srs_flag_none,
};

/// 牌组设置键 → 人读名（冲突页 / 设置页标记用）。
String srsFieldKeyLabel(SrsEntityKind kind, String key) => switch (key) {
  SrsFieldKeys.name => t.srs_key_name,
  SrsFieldKeys.deckLimits => t.srs_key_limits,
  SrsFieldKeys.deckLimitUnit => t.srs_settings_limit_unit,
  SrsFieldKeys.deckAdditionalReviewLimits => t.srs_settings_reviews_per_day,
  SrsFieldKeys.deckMinimumReviewUnit => t.srs_settings_minimum_unit,
  SrsFieldKeys.deckSteps => t.srs_key_steps,
  SrsFieldKeys.deckRetention => t.srs_settings_retention,
  SrsFieldKeys.deckAlgorithm => t.srs_settings_algorithm,
  SrsFieldKeys.deckRwkvQueue => t.srs_settings_rwkv_queue,
  SrsFieldKeys.deckNewPlan => t.srs_settings_new_plan,
  SrsFieldKeys.deckExtendLimits => t.srs_custom_study_title,
  SrsFieldKeys.deckFsrs6Params ||
  SrsFieldKeys.deckFsrs7Params => t.srs_key_params,
  SrsFieldKeys.deckAutoOptimize => t.srs_settings_auto_optimize,
  SrsFieldKeys.deckMaxInterval => t.srs_settings_max_interval,
  SrsFieldKeys.deckParamsMode => t.srs_settings_params_mode,
  SrsFieldKeys.deckParent => t.srs_key_parent,
  SrsFieldKeys.suspended => t.srs_card_suspend,
  SrsFieldKeys.buriedUntilDay => t.srs_card_bury,
  SrsFieldKeys.flag => t.srs_card_flag,
  // 卡片与笔记的牌组键同名（'deck'）。
  SrsFieldKeys.cardDeck => t.srs_key_deck,
  SrsFieldKeys.dayRolloverHour => t.srs_key_rollover,
  SrsFieldKeys.deleted => t.srs_key_deleted,
  SrsFieldKeys.noteType => t.srs_note_type,
  SrsFieldKeys.css => t.srs_note_types_styling,
  SrsFieldKeys.termField => t.srs_note_types_term_field,
  SrsFieldKeys.freqField => t.srs_note_types_freq_field,
  SrsFieldKeys.sortField => t.srs_note_types_sort_field,
  SrsFieldKeys.browseFields => t.srs_note_types_browse_fields,
  _ => key,
};

/// 评分按钮的语义色调。
enum SrsRatingTone { again, hard, good, easy }

/// 评分配色的唯一定义：复习页评分按钮、「已评」回执与首次评分说明的色块共用，
/// 保证说明里的色块与底下的按钮一眼对上。
///
/// 良好 = 主色实心（两套设计系统同）；其余 = 语义色调的着色底 + 前景
/// （[fushiTintedColors]：MD3 色调容器、Apple `.bordered` 着色）——重来 error、
/// 困难 neutral、简单 tertiary。
({Color background, Color foreground}) srsRatingColors(
  BuildContext context,
  SrsRatingTone tone,
) {
  final ColorScheme cs = Theme.of(context).colorScheme;
  return switch (tone) {
    SrsRatingTone.again => fushiTintedColors(context, FushiTone.error),
    SrsRatingTone.hard => fushiTintedColors(context, FushiTone.neutral),
    SrsRatingTone.good => (background: cs.primary, foreground: cs.onPrimary),
    SrsRatingTone.easy => fushiTintedColors(context, FushiTone.tertiary),
  };
}
