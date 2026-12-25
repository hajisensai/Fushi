part of 'srs_deck_list_page.dart';

// =============================================================================
// 牌组表（用户 2026-12-25 定稿方案 A，取代按牌组取色的色块）
//
// 整棵牌组树是一张与首页组件同色的卡（[_SrsDeckTable]）：卡顶标题 + 宽屏的列名，下面每个牌组一行（[_DeckRow] 的
// 表格分支）。名字与标题左对齐，行首不留徽章 / 箭头列：展开箭头跟在名字后面，子牌组只按层级缩进
// [_kDeckTableIndent]（窄屏 [_kDeckTableIndentCompact]）。计数用正文色，身份由列名（宽）或色点（窄）带，0 弱化。
//
// 本机牌组树、手机详情页的子牌组与「已配对设备」分区共用这一套；墨水屏（[shellRedesignActive] 为 false）与
// Apple 走各自的分段 / 分组行。
// =============================================================================

/// 行宽不小于此值时计数按列对齐（卡顶出列名）；再窄改成行尾色点计数，只列非零的。
const double _kDeckTableColumnsMin = 640;

/// 行面左右让出卡边的距离与行面内边距；两者之和 = 卡内边距，名字因此与卡标题左对齐。
const double _kDeckTableTileInset = 8;
const double _kDeckTableTilePadding =
    _kSrsHomeCardPadding - _kDeckTableTileInset;

const double _kDeckTableIndent = 20;
const double _kDeckTableIndentCompact = 16;

/// 列宽：新词 / 学习中 / 总数、待复习（前面可能有「约」）、行尾按钮。
const double _kDeckTableCountWidth = 68;
const double _kDeckTableReviewWidth = 88;
const double _kDeckTableButtonWidth = 48;

/// 牌组表：一张卡里的标题 / 列名与各牌组行。
class _SrsDeckTable extends StatelessWidget {
  const _SrsDeckTable({super.key, required this.title, required this.rows});

  final String title;
  final List<Widget> rows;

  @override
  Widget build(BuildContext context) => HomeAppleWidgetCard(
    padding: const EdgeInsets.symmetric(vertical: 14),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        LayoutBuilder(
          builder: (BuildContext context, BoxConstraints box) =>
              _header(context, columns: box.maxWidth >= _kDeckTableColumnsMin),
        ),
        ...rows,
      ],
    ),
  );

  Widget _header(BuildContext context, {required bool columns}) {
    Widget name(String label, double width) => SizedBox(
      width: width,
      child: Text(
        label,
        textAlign: TextAlign.end,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: _srsHomeCaption(context),
      ),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        _kSrsHomeCardPadding,
        4,
        _kSrsHomeCardPadding,
        6,
      ),
      child: Row(
        children: <Widget>[
          Expanded(child: Text(title, style: _srsHomeTitle(context))),
          if (columns)
            // 列名只给眼睛看：读屏在每行的计数里报全称。
            ExcludeSemantics(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  name(t.srs_home_column_new, _kDeckTableCountWidth),
                  name(t.srs_count_learn, _kDeckTableCountWidth),
                  name(t.srs_home_column_due, _kDeckTableReviewWidth),
                  name(t.srs_home_column_total, _kDeckTableCountWidth),
                  const SizedBox(width: 8 + 2 * _kDeckTableButtonWidth),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// 表里的一行：平时透明，选中 / 悬停染一层淡底；点按 / 长按 / 右键与焦点目标由 [FushiCard] 挂。
class _DeckTableTile extends StatelessWidget {
  const _DeckTableTile({
    required this.selected,
    required this.onTap,
    required this.onMenu,
    required this.child,
  });

  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onMenu;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final Color ink = Theme.of(context).colorScheme.onSurface;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: _kDeckTableTileInset),
      child: FushiHoverLift(
        // 行几乎占满卡宽，放大会顶出卡边：悬停只染色，按下仍下沉。
        scale: 1,
        builder: (BuildContext context, bool hovering) => FushiCard(
          padding: EdgeInsets.zero,
          color: ink.withValues(
            alpha: (selected ? 0.07 : 0) + (hovering ? 0.05 : 0),
          ),
          stateLayer: false,
          borderRadius: const BorderRadius.all(Radius.circular(16)),
          selected: selected,
          pressScale: false,
          morph: false,
          onTap: onTap,
          onLongPress: onMenu,
          onSecondaryTap: onMenu,
          child: child,
        ),
      ),
    );
  }
}

/// 牌组行的三个计数。[columns]：按列右对齐（列名在卡顶）；否则是色点 + 数字，只列非零的。
///
/// RWKV 准备中时待复习换成沙漏（有 FSRS 到期时数字后面跟沙漏），估计值写「约」，口径同 [SrsCountTriple]。
class SrsDeckCountCells extends StatelessWidget {
  const SrsDeckCountCells({
    super.key,
    required this.newCount,
    required this.learnCount,
    required this.review,
    required this.columns,
  });

  final int newCount;
  final int learnCount;
  final SrsReviewCell review;
  final bool columns;

  @override
  Widget build(BuildContext context) {
    final ({Color fresh, Color learn, Color review}) hues = srsCountColors(
      context,
    );
    final List<Widget> cells = <Widget>[
      if (columns || newCount > 0)
        _cell(
          context,
          text: '$newCount',
          zero: newCount == 0,
          hue: hues.fresh,
          tip: t.srs_count_new,
          width: _kDeckTableCountWidth,
        ),
      if (columns || learnCount > 0)
        _cell(
          context,
          text: '$learnCount',
          zero: learnCount == 0,
          hue: hues.learn,
          tip: t.srs_count_learn,
          width: _kDeckTableCountWidth,
        ),
      if (columns || review.due > 0 || review.pending)
        _cell(
          context,
          text: review.pending && review.due == 0
              ? null
              : review.byMinutes
              ? review.numbers
              : _srsGrouped(review.due),
          zero: review.due == 0 && !review.pending,
          approx: review.showsEstimate && review.due > 0,
          pending: review.pending,
          hue: hues.review,
          tip: review.tooltip,
          width: _kDeckTableReviewWidth,
        ),
    ];
    return Semantics(
      label:
          '${t.srs_count_new} $newCount, ${t.srs_count_learn} $learnCount, '
          '${review.semanticsLabel}',
      child: ExcludeSemantics(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: columns ? 0 : 10,
          children: cells,
        ),
      ),
    );
  }

  Widget _cell(
    BuildContext context, {
    required String? text,
    required bool zero,
    required Color hue,
    required String tip,
    required double width,
    bool approx = false,
    bool pending = false,
  }) {
    final Color ink = Theme.of(context).colorScheme.onSurface;
    final Color muted = FushiRoleColors.of(context).secondaryLabel;
    final TextStyle style = context.fushiType.bodyLarge.copyWith(
      color: zero ? muted.withValues(alpha: 0.55) : ink,
      fontWeight: zero ? FontWeight.w400 : FontWeight.w700,
      fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
    );
    final Widget body = Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.end,
      spacing: 5,
      children: <Widget>[
        if (!columns)
          SizedBox.square(
            dimension: 7,
            child: DecoratedBox(
              decoration: BoxDecoration(color: hue, shape: BoxShape.circle),
            ),
          ),
        if (approx)
          Text(
            t.srs_home_count_approx,
            style: context.fushiType.bodySmall.copyWith(color: muted),
          ),
        if (text != null) Text(text, style: style),
        if (pending)
          FushiIcon(
            FushiIcons.pending,
            key: const ValueKey<String>('srs-count-review-pending'),
            size: 16,
            color: muted,
          ),
      ],
    );
    return FushiTooltip(
      message: tip,
      child: columns
          ? SizedBox(
              width: width,
              child: Align(
                alignment: AlignmentDirectional.centerEnd,
                heightFactor: 1,
                child: FittedBox(fit: BoxFit.scaleDown, child: body),
              ),
            )
          : body,
    );
  }
}

/// 行尾的圆形播放钮：直接复习这个牌组；没活时换成一个对勾（同样占位，各行的计数列对齐）。
class _DeckTablePlay extends StatelessWidget {
  const _DeckTablePlay({required this.deck, required this.onReview});

  final SrsDeckSummary deck;
  final void Function(SrsDeckSummary deck) onReview;

  @override
  Widget build(BuildContext context) {
    final Color accent = Theme.of(context).colorScheme.primary;
    return SizedBox.square(
      dimension: _kDeckTableButtonWidth,
      child: Center(
        child: _srsDeckHasWork(deck)
            ? FushiPressScale(
                child: FushiIconButton(
                  key: ValueKey<String>('srs-deck-review-${deck.deck.id}'),
                  icon: FushiIcons.play,
                  tooltip: t.srs_home_review_deck,
                  backgroundColor: accent.withValues(alpha: 0.14),
                  enabledColor: accent,
                  size: 20,
                  onTap: () => onReview(deck),
                ),
              )
            : FushiIcon(
                FushiIcons.check,
                size: 20,
                color: FushiRoleColors.of(context).secondaryLabel,
              ),
      ),
    );
  }
}
