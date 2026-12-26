/// 「Fushi 卡片」的混合渲染：词条 / 读音 / 音调 / 图片 / 例句 / 词频 / 来源由 Flutter 原生绘制，
/// 只有释义区（选中文本、释义图、主释义、全部释义——词典 HTML）进 WebView。
///
/// - 只用于内置「Fushi 卡片」且模板 / 样式未改过的卡（引擎在
///   [SrsRenderedCard.fushiCardDefinitions] 给出释义区 HTML 时）；Lapis、用户自建类型、改过
///   模板的 Fushi 卡片仍整面 WebView，与 Anki 一致。导出 .apkg 不受影响。
/// - 区块 → 字段的映射只有一份：`FushiCardBlock`（fushi_anki），原生与导出模板共用。
/// - 正面完全原生（不建 WebView）。背面版式：宽（≥720 逻辑像素，与模板断点相同）= 左栏原生
///   （各自滚动）+ 右栏释义 WebView（自己滚动）；窄 = 一条 Flutter 滚动：原生标题区 → 释义
///   WebView（高度跟内容走，页面上报）→ 原生页脚。内容高于 [kSrsDefsMaxInlineHeight] 时
///   平台视图只是内容里的一段窗口（纹理 / 内存上限），释义区仍占满内容高度、滚动只归外层，
///   窗口跟着外层滚动换位置（[SrsDefsScrollWindow]，BUG-4038）。
/// - 外观设置（字号 / 行距 / 配色 / 密度 / 区块显隐 / 字体库字体）原生同样生效。
library;

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart'
    show ValueListenable, defaultTargetPlatform;
import 'package:flutter/rendering.dart'
    show RenderObjectVisitor, RenderOffstage, RenderProxyBox;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_anki/fushi_anki.dart' show CardSourceLink;
import 'package:fushi_anki/fushi_anki_core.dart'
    show
        CardType,
        FushiCardBlock,
        FushiCardBlockItem,
        FushiCardFieldItem,
        FushiCardFieldStyle,
        FushiCardFrontBlock,
        FushiCardHtmlItem,
        FushiCardItem,
        kFushiOptAudio,
        kFushiOptFreq,
        kFushiOptStrokes,
        kFushiOptLabel,
        kFushiOptPitch,
        kFushiOptTranslation;
import 'package:fushi_dictionary/fushi_dictionary.dart' show FushiRubySpan;
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi/src/anki/card_source_origin.dart'
    show CardSourceLocatorText, cardSourceKindIcon;
import 'package:fushi/src/anki/card_source_router.dart'
    show cardSourceOpenerProvider, openCardSource;
import 'package:fushi/src/models/app_model.dart' show appProvider;
import 'package:fushi/src/models/cjk_font_families.dart'
    show isWindowsJaNotoSansFamily;
import 'package:fushi/src/models/content_font_chain.dart';
import 'package:fushi/src/models/font_face_weight.dart';
import 'package:fushi/src/pages/implementations/srs/srs_kanji_stroke_tiles.dart';
import 'package:fushi/src/pages/implementations/srs/srs_card_face.dart';
import 'package:fushi/src/pages/implementations/srs/srs_card_source_jump.dart';
import 'package:fushi/src/pages/implementations/srs/srs_card_video_clip.dart';
import 'package:fushi/src/pages/implementations/srs/srs_defs_scroll_window.dart';
import 'package:fushi/src/pages/implementations/srs/srs_card_lookup.dart';
import 'package:fushi/src/pages/implementations/srs/srs_html_card_view.dart'
    show SrsHtmlFragmentView;
import 'package:fushi/src/srs/srs_fushi_card_items.dart';
import 'package:fushi/src/srs/srs_html_card.dart' show SrsHtmlCardFace;
import 'package:fushi/src/srs/srs_card_appearance.dart';
import 'package:fushi/src/srs/srs_review_edit.dart';
import 'package:fushi/src/srs/srs_fushi_card_plan.dart';
import 'package:fushi/src/srs/srs_card_video_channel.dart';
import 'package:fushi/src/srs/srs_card_defs_layout.dart';
import 'package:fushi/src/srs/srs_card_tokens.dart';
import 'package:fushi/src/srs/srs_fushi_card_fields.dart';
import 'package:fushi_engine/srs/srs_media_store.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/srs/srs_review_layout.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/cover_image.dart'
    show AvifFileImage, isAvifPath;
import 'package:fushi/src/utils/animated_avif_image.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_tag.dart';
import 'package:fushi/src/utils/components/fushi_text_selection.dart';
import 'package:fushi/src/utils/components/nsfw_cover_blur.dart';
import 'package:fushi/src/pages/implementations/srs/srs_media_actions.dart';

export 'package:fushi/src/srs/srs_fushi_card_plan.dart'
    show srsFushiBlockVisible, srsFushiEffectiveFrontKind, srsFushiFrontKind;

/// 注音字号 / 基字字号（与模板 `rt` 的 0.36em 同一比例）。
const double _kSrsRubyRatio = 0.36;

/// 宽版式断点（与模板 `(min-width: 720px)` 一致）。
const double kSrsFushiCardWideBreakpoint = 720;

/// 窄版式里释义平台视图的最大高度（纹理上限）；内容更高时平台视图是其中一段窗口
/// （[SrsDefsScrollWindow]），释义区仍按内容高度占位、由外层滚动。
const double kSrsDefsMaxInlineHeight = 4800;

/// 音调类型的配色（与 styling.css `--fc-pitch-*` 默认值同一份）。
@visibleForTesting
Color srsPitchColor(String type, {required bool dark}) => switch (type) {
  'heiban' => dark ? const Color(0xFF4FC0EC) : const Color(0xFF1A8FC4),
  'atamadaka' => dark ? const Color(0xFFF0646B) : const Color(0xFFD93A43),
  'nakadaka' => dark ? const Color(0xFFFF9B52) : const Color(0xFFE0650B),
  'odaka' => dark ? const Color(0xFF7FCC58) : const Color(0xFF4F9A2F),
  _ => dark ? const Color(0xFFB592F6) : const Color(0xFF7E53C4),
};

// ---------------------------------------------------------------- 例句目标词（#9）

final RegExp _boldBlock = RegExp(
  r'<(b|strong)\b[^>]*>([\s\S]*?)</\1\s*>',
  caseSensitive: false,
);
final RegExp _cloze = RegExp(r'\{\{c\d+::([\s\S]*?)(?:::[\s\S]*?)?\}\}');

/// Anki 挖空 `{{c1::词::提示}}` → `<b>词</b>`（卡面上显示答案、按目标词强调；Anki 迁移来的
/// 挖空笔记直接把这串写在例句字段里）。
@visibleForTesting
String srsClozeToBold(String html) =>
    html.replaceAllMapped(_cloze, (Match m) => '<b>${m.group(1)}</b>');

/// 字段里显式标出的目标词（`<b>` / `<strong>` / 挖空），纯文本（去振假名与标签）。
@visibleForTesting
List<String> srsMarkedTargets(String html) => <String>[
  for (final Match m in _boldBlock.allMatches(srsClozeToBold(html)))
    if (srsKanaFree(m.group(2)!).trim() case final String t when t.isNotEmpty)
      t,
];

bool _isHiragana(int c) => c >= 0x3041 && c <= 0x309F;

/// 片假名 → 平假名（逐字一一对应，下标不变）：例句把词写成片假名时照样对得上。
String _hiraganaOf(String s) => String.fromCharCodes(<int>[
  for (final int c in s.codeUnits) c >= 0x30A1 && c <= 0x30F6 ? c - 0x60 : c,
]);

/// 在例句纯文本 [text] 里找目标词的位置（UTF-16 区间），找不到返回 null。按序尝试：
///
/// 1. [marked]（字段里 `<b>` / 挖空标出的写法）或 [terms]（词条写法、读音）逐字出现
///    （平 / 片假名视为同一字）；
/// 2. 活用形：去掉词尾送假名的词干（全假名的词去掉最后一拍）出现在句子里，再向后吞掉紧跟的
///    平假名（最多吞「原送假名长度 + 4」个）——`くっつく` 认出 `くっつこう`、`言う` 认出
///    `言った`。这是卡面显示的启发式，不是词形还原；多吞一两个假名只影响强调范围。
@visibleForTesting
(int, int)? srsSentenceTargetRange(
  String text, {
  List<String> marked = const <String>[],
  List<String> terms = const <String>[],
}) {
  final String hay = _hiraganaOf(text);
  for (final String raw in <String>[...marked, ...terms]) {
    final String needle = _hiraganaOf(raw.trim());
    if (needle.isEmpty) continue;
    final int i = hay.indexOf(needle);
    if (i >= 0) return (i, i + needle.length);
  }
  for (final String raw in terms) {
    final String term = _hiraganaOf(raw.trim());
    if (term.isEmpty) continue;
    int cut = term.length;
    while (cut > 0 && _isHiragana(term.codeUnitAt(cut - 1))) {
      cut--;
    }
    // 全假名的词：去掉最后一拍当词干（至少留两个字，单字词干太容易撞上别的词）。
    if (cut == 0) cut = term.length >= 3 ? term.length - 1 : 0;
    if (cut == 0 || cut == term.length) continue;
    final String stem = term.substring(0, cut);
    final int i = hay.indexOf(stem);
    if (i < 0) continue;
    final int maxExtra = term.length - cut + 4;
    int end = i + stem.length;
    while (end < hay.length &&
        end - (i + stem.length) < maxExtra &&
        _isHiragana(hay.codeUnitAt(end))) {
      end++;
    }
    return (i, end);
  }
  return null;
}

/// 例句没有任何加粗段时补上目标词强调（#9）。
///
/// 制卡链路只在「查到的那串」逐字出现在例句里时才写 `<b>`（`anki_models.dart`
/// `_sentenceValue`），以下情形卡面上没有蓝色强调：例句字段里没 `<b>`（Anki 迁移的笔记、
/// 字幕句与上下文句不同的视频卡）、例句里有
/// 白名单外的标签让解析退回纯文本（`<b>` 一起丢了）、挖空 `{{c1::…}}`。这里按
/// [srsSentenceTargetRange] 在显示的段落里重新定位目标词并标成加粗段（注音段整段标）。
@visibleForTesting
List<SrsInline> srsEmphasizeSentenceTarget(
  List<SrsInline> segs, {
  List<String> marked = const <String>[],
  List<String> terms = const <String>[],
}) {
  if (segs.isEmpty || segs.any((SrsInline x) => x.bold)) return segs;
  final String full = segs.map((SrsInline x) => x.text).join();
  final (int, int)? range = srsSentenceTargetRange(
    full,
    marked: marked,
    terms: terms,
  );
  if (range == null) return segs;
  final (int from, int to) = range;
  final List<SrsInline> out = <SrsInline>[];
  int at = 0;
  for (final SrsInline x in segs) {
    final int start = at;
    final int end = at + x.text.length;
    at = end;
    if (end <= from || start >= to || x.isBreak) {
      out.add(x);
      continue;
    }
    if (x.ruby != null) {
      out.add(
        SrsInline(
          x.text,
          ruby: x.ruby,
          bold: true,
          italic: x.italic,
          underline: x.underline,
        ),
      );
      continue;
    }
    final int a = math.max(from, start) - start;
    final int b = math.min(to, end) - start;
    SrsInline piece(String text, {required bool bold}) =>
        SrsInline(text, bold: bold, italic: x.italic, underline: x.underline);
    if (a > 0) out.add(piece(x.text.substring(0, a), bold: false));
    out.add(piece(x.text.substring(a, b), bold: true));
    if (b < x.text.length) {
      out.add(piece(x.text.substring(b), bold: false));
    }
  }
  return out;
}

/// 原生 + 释义 WebView 的 Fushi 卡片卡面。
class SrsFushiCardView extends ConsumerStatefulWidget {
  const SrsFushiCardView({
    super.key,
    required this.face,
    required this.fields,
    required this.definitionsHtml,
    required this.nsfw,
    this.front,
    this.back,
    this.topInset = 0,
    this.bottomInset,
  });

  /// 这面卡（cardId / 正反面 / 版式 / 按键桥）。[SrsCardFace.css] 是模板样式表，给释义 WebView 用。
  final SrsCardFace face;

  /// 笔记字段（按字段名）。
  final Map<String, String> fields;

  /// 只含释义区的背面 HTML（引擎渲染）。
  final String definitionsHtml;

  /// 笔记带 `NSFW` 标签：图片默认遮住，点按看原图、关掉又遮住（与卡片模板同一交互）。
  final bool nsfw;

  /// 正面 / 背面区块布局：自上而下的布局项，删掉的区块不在里面（`SrsRenderedCard.fushiCardFront`
  /// / `fushiCardBack`，由模板认出，见 `fushiCardLayoutOf`；HTML 区块已按字段展开）。null =
  /// 默认布局。
  final List<FushiCardItem>? front;
  final List<FushiCardItem>? back;

  /// 卡面顶端被浮动页头盖住的高度（状态栏 + 页头）。卡面铺到页头底下，这段只作滚动
  /// 内边距：开头的内容从页头下沿开始，往下翻时滚进页头底下，页头收起后不留空带。
  final double topInset;

  /// 卡面底端被浮在上面的底栏（显示答案 / 评分 / 重播）盖住的高度。与 [topInset] 同理：
  /// 卡面铺到底栏背后，这段只作滚动内边距，末尾的内容能滚到底栏上沿以上。
  ///
  /// 用可监听值而不是 double：底栏随翻面 / 换卡变高变矮时只让卡面自己重排，复习页缓存的
  /// 卡面 widget（见复习页 `_cardFace`）不必因此重建。null = 0。
  final ValueListenable<double>? bottomInset;

  @override
  ConsumerState<SrsFushiCardView> createState() => _SrsFushiCardViewState();
}

class _SrsFushiCardViewState extends ConsumerState<SrsFushiCardView>
    with StateResourceScope<SrsFushiCardView> {
  final ScrollController _scroll = ScrollController();
  double? _defsHeight;

  /// 窄版式释义超过纹理上限时的窗口通道（BUG-4038，见 [SrsDefsScrollWindow]）。
  final SrsPageWindowLink _defsWindow = SrsPageWindowLink();

  /// 选区自带的焦点不进 Tab 遍历：焦点驱动（Tab → Enter）照旧落到卡面的可操作控件上。
  final FocusNode _selectionFocus = FocusNode(
    debugLabel: 'srs-fushi-selection',
    skipTraversal: true,
  );

  /// 窄版式页脚（词频 / 来源）那块选区的焦点：与标题区不是同一个 SelectionArea（中间隔着
  /// 释义 WebView），各自一个焦点。
  final FocusNode _footerSelectionFocus = FocusNode(
    debugLabel: 'srs-fushi-selection-footer',
    skipTraversal: true,
  );

  /// 释义 WebView 的子树：正面时在预热位（[SrsWarmOffstage]）里预建 / 保活（GlobalKey 换父不重建平台
  /// 视图），翻面只是换父，不用现起 WebView。
  final GlobalKey _defsKey = GlobalKey(debugLabel: 'srs-fushi-defs');

  /// 原生区取词（词条 / 例句 / 翻译 / 提示）：点按 / 悬停查词，见 srs_card_lookup.dart。
  final GlobalKey<SrsNativeLookupRegionState> _lookupRegion =
      GlobalKey<SrsNativeLookupRegionState>(debugLabel: 'srs-fushi-lookup');

  /// 这一下点按已经被原生取词用掉了（点在例句的字上 = 查词，不再切换注音）。
  bool get _tapTookLookup => _lookupRegion.currentState?.tookTap ?? false;

  /// 卡面可用高度（LayoutBuilder 给出）：矮视口收小图片；窄版式把长释义收起高度换成像素。
  double _viewport = 800;
  bool _clickOpen = false;

  /// 挖空卡上折叠的提示是否已揭示（换卡复位）。
  bool _hintRevealed = false;
  bool _sentenceRuby = false;

  /// 「翻译点按显示」开着时，这张卡的翻译是否已点开（换卡复位）。
  bool _translationRevealed = false;

  /// 复习页的片段通道（声明这张卡的陪播例句音频用，见 [_declareSentenceAudio]）。
  late final SrsCardVideoChannel _channel = ref.read(
    srsCardVideoChannelProvider,
  );

  /// 这一帧的卡面计划：画哪些区块、画出来的发音键 / 片段（与复习页的自动播放、底栏重播
  /// 同一份，#10 / #15 / HrB0STYm3E）。每次 build 开头按当前外观重算。
  late SrsFushiCardPlan _plan;

  /// 只在复习页（卡面发音交给宿主序列时）声明陪播例句音频：外观页预览等别的卡面不碰复习页
  /// 的通道。外观变了（例句区 / 图片区显隐）跟着重新声明。
  void _declareSentenceAudio() {
    if (widget.face.onPlayAudio == null) {
      _channel.clearSentenceAudio(this);
      return;
    }
    _channel.setSentenceAudio(
      this,
      srsFushiCardPlan(
        widget.fields,
        ref.read(srsCardAppearanceProvider),
        front: widget.front,
        back: widget.back,
      ).media.companionSentence,
    );
  }

  /// 底栏让位高度（[SrsFushiCardView.bottomInset]）。
  double get _bottomInset => widget.bottomInset?.value ?? 0;

  void _onBottomInset() {
    if (mounted) setState(() {});
  }

  /// 底部留白通知：槽位化，换通知器时重挂；为 null 时空撤销顶掉旧槽位。
  void _bindBottomInset() {
    final Listenable? inset = widget.bottomInset;
    if (inset == null) {
      onTeardown(() {}, slot: #bottomInset);
      return;
    }
    listenTo(inset, _onBottomInset, slot: #bottomInset);
  }

  @override
  void initState() {
    super.initState();
    _declareSentenceAudio();
    ref.listenManual<SrsCardAppearance>(
      srsCardAppearanceProvider,
      (SrsCardAppearance? _, SrsCardAppearance _) => _declareSentenceAudio(),
    );
    _bindBottomInset();
  }

  @override
  void didUpdateWidget(SrsFushiCardView old) {
    super.didUpdateWidget(old);
    if (old.bottomInset != widget.bottomInset) _bindBottomInset();
    _declareSentenceAudio();
    if (old.face.cardId != widget.face.cardId) {
      // 内容高度保留上一张的：页面只在高度变化时上报，新卡同高时不会再报。
      _clickOpen = false;
      _hintRevealed = false;
      _sentenceRuby = false;
      _translationRevealed = false;
      if (_scroll.hasClients) _scroll.jumpTo(0);
    } else if (old.face.showingAnswer != widget.face.showingAnswer) {
      if (_scroll.hasClients) _scroll.jumpTo(0);
    }
  }

  @override
  void dispose() {
    _channel.clearSentenceAudio(this);
    _scroll.dispose();
    _selectionFocus.dispose();
    _footerSelectionFocus.dispose();
    super.dispose();
  }

  /// 卡面发音键：复习页里交给它的播放序列（与底栏重播 / 自动播放同一路，新的打断旧的，
  /// 片段带声时在画面上播），否则（外观预览）直接播第一段。
  Future<void> _playNames(List<String> names) async {
    final void Function(List<String>)? host = widget.face.onPlayAudio;
    if (host != null) {
      host(names);
      return;
    }
    if (names.isNotEmpty) {
      await srsPlayCardSoundFile(
        ref,
        names.first,
        logTag: 'SrsFushiCardView.mediaStore',
      );
    }
  }

  void _onDefsHeight(double h) {
    if (!mounted || h <= 0) return;
    if (_defsHeight != null && (_defsHeight! - h).abs() < 1) return;
    setState(() => _defsHeight = h);
  }

  void _onDefsWheel(double dy) {
    if (!_scroll.hasClients) return;
    final ScrollPosition pos = _scroll.position;
    _scroll.jumpTo(
      (pos.pixels + dy).clamp(pos.minScrollExtent, pos.maxScrollExtent),
    );
  }

  @override
  Widget build(BuildContext context) {
    final SrsCardAppearance a = ref.watch(srsCardAppearanceProvider);
    _plan = srsFushiCardPlan(
      widget.fields,
      a,
      front: widget.front,
      back: widget.back,
    );
    final List<String> families = ref.watch(srsCardFontFamiliesProvider);
    final bool windowsHasNotoSansJa =
        ref.watch(windowsHasNotoSansJaProvider).valueOrNull ?? false;
    final ThemeData base = Theme.of(context);
    final ColorScheme scheme = srsCardColorScheme(a, base.colorScheme);
    final _SrsCardStyle style = _SrsCardStyle(
      appearance: a,
      scheme: scheme,
      tokens: SrsCardTokens.of(context),
      dark: base.brightness == Brightness.dark,
      fontFamilies: families,
      languageCode: widget.face.languageCode,
      windowsHasNotoSansJa: windowsHasNotoSansJa,
    );
    return Theme(
      data: base.copyWith(colorScheme: scheme),
      // 原生绘制的文字可拖选 / 复制（与 WebView 释义区一致）：选区只包原生文字列
      // （[_selectable]），不包释义 WebView 与留白——见 [_selectable] 的说明。
      // 包在取词区外面：抬起时取词区先处理（[SrsNativeLookupRegionState.tookTap] 已定）。
      child: SrsCardGestureRegion(
        onGesture: widget.face.onCardGesture,
        arming: widget.face.gestureArming,
        tapTookLookup: () => _tapTookLookup,
        scrollController: _scroll,
        child: SrsNativeLookupRegion(
          key: _lookupRegion,
          child: ColoredBox(
            // 跟随 app 主题时不铺底，透出复习页背景（与 WebView 外壳同一判据）。
            color: srsCardPaintsOwnSurface(widget.face, a)
                ? scheme.surface
                : Colors.transparent,
            child: LayoutBuilder(
              builder: (BuildContext context, BoxConstraints c) {
                if (c.maxHeight.isFinite) {
                  _viewport = math.max(
                    0,
                    c.maxHeight - widget.topInset - _bottomInset,
                  );
                }
                final bool wide = switch (widget.face.layout) {
                  SrsCardLayout.wide => true,
                  SrsCardLayout.narrow => false,
                  SrsCardLayout.auto =>
                    c.maxWidth >= kSrsFushiCardWideBreakpoint,
                };
                return FushiEntranceScope(
                  replayKey:
                      '${widget.face.cardId}-${widget.face.showingAnswer}-$wide',
                  child: widget.face.showingAnswer
                      ? (wide
                            ? _buildWideBack(context, style, c)
                            : _buildNarrowBack(context, style, c))
                      : _frontWithWarmDefs(context, style, c, wide: wide),
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  /// 原生文字的选区（eo2pH56Ont / Z9APuG_imH）：谁渲染谁吃手势。
  ///
  /// 以前一个 SelectionArea 包住整个视口——释义 WebView 平台视图、空白、底部留白都在它下面。
  /// SelectableRegion 的长按 / 拖动识别器挂在这些位置的祖先上，一律进手势竞技场：长按释义或
  /// 留白时 Flutter 赢下长按，落点下没有原生 Selectable，就按「夹到最近的 selectable」兜底
  /// 选中了上方的例句；平台视图要等这些识别器放弃（越过触摸阈值）才拿到拖动，释义滚动一顿
  /// 一跳。现在选区只包原生文字列（mainAxisSize.min，不含留白），释义 WebView 是它的兄弟、
  /// 不在它的子树里；WebView 自己声明手势（[srsCardFaceGestureRecognizers]）。
  Widget _selectable(Widget child, {FocusNode? focusNode}) =>
      FushiSelectionArea(
        focusNode: focusNode ?? _selectionFocus,
        // 复习时编辑：原生区选中的文字交给复习页。
        onSelectionChanged: srsCardSelectionReporter(widget.face),
        child: child,
      );

  // ---------------------------------------------------------------- 正面

  Widget _buildFront(BuildContext context, _SrsCardStyle s, BoxConstraints c) {
    final Map<String, String> f = widget.fields;
    // 有效卡型：题面区块固定的卡型优先于笔记卡型（见 [srsFushiEffectiveFrontKind]）。
    final CardType kind = _plan.frontKind;
    // 按正面区块布局自上而下（默认：词频角标 → 题面 → 提示）。
    final List<Widget> blocks = <Widget>[
      for (int i = 0; i < _plan.front.length; i++)
        ...switch (_plan.front[i]) {
          FushiCardBlockItem(block: FushiCardFrontBlock.frequency) => <Widget>[
            _Chip(text: srsPlainText(f['FrequencyRank']!), style: s),
          ],
          FushiCardBlockItem(block: FushiCardFrontBlock.prompt) =>
            switch (kind) {
              CardType.word => <Widget>[_frontTerm(s, c)],
              CardType.sentence => <Widget>[_frontSentence(s, c)],
              CardType.wordAndSentence => <Widget>[
                _frontTerm(s, c),
                _frontSentence(s, c, context: true),
              ],
              CardType.click => <Widget>[_frontClick(s, c)],
              CardType.audio => <Widget>[
                _frontSentence(s, c, masked: true),
                _AudioButton(
                  key: const ValueKey<String>('srs-fushi-front-audio'),
                  name: _plan.media.front.firstOrNull ?? '',
                  large: true,
                  style: s,
                  onPlay: (String name) => _playNames(<String>[name]),
                ),
              ],
              // 静默挖空：只有挖掉目标词的例句，没有发音键（[srsFushiCardPlan] 也不给正面音频）。
              CardType.cloze => <Widget>[_frontSentence(s, c, masked: true)],
            },
          FushiCardBlockItem(block: FushiCardFrontBlock.hint) => <Widget>[
            kind == CardType.cloze ? _frontFoldedHint(s) : _frontHint(s),
          ],
          final FushiCardItem x => <Widget>[
            ?_customBlock(s, x, i, front: true),
          ],
        },
    ];
    return Center(
      child: SingleChildScrollView(
        key: const ValueKey<String>('srs-fushi-front'),
        controller: _scroll,
        padding: EdgeInsets.all(
          s.pad,
        ).copyWith(top: s.pad + widget.topInset, bottom: s.pad + _bottomInset),
        child: _selectable(
          Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              for (int i = 0; i < blocks.length; i++)
                Padding(
                  padding: EdgeInsets.only(top: i == 0 ? 0 : s.gap),
                  child: FushiStaggeredEntrance(index: i, child: blocks[i]),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// 正面大字词条相对 [SrsCardTokens.hero] 的倍率：随卡面宽度在字阶下限与其两倍之间取，
  /// 再乘用户的正面词条倍率（没单独设置时与背面共用）。
  double _heroScale(_SrsCardStyle s, BoxConstraints c) {
    final double min = s.sizeOf(s.tokens.hero);
    return (c.maxWidth * 0.21).clamp(min, min * 2) /
        min *
        s.appearance.effectiveFrontTermScale;
  }

  Widget _frontTerm(_SrsCardStyle s, BoxConstraints c) {
    final Map<String, String> f = widget.fields;
    final bool ruby =
        s.appearance.frontReading && srsFieldFilled(f['TermFurigana']);
    final List<SrsInline> segs = ruby
        ? srsParseInline(f['TermFurigana']!)
        : <SrsInline>[SrsInline(srsPlainText(f['Term'] ?? ''))];
    return Column(
      key: const ValueKey<String>('srs-fushi-front-term'),
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        SrsRubyText(
          segments: segs,
          style: s.term(s.tokens.hero, scale: _heroScale(s, c)),
          rubyStyle: s.text(
            s.tokens.hero,
            scale: _heroScale(s, c) * _kSrsRubyRatio,
            color: s.ruby,
          ),
          textAlign: TextAlign.center,
          lookup: true,
        ),
        if (s.appearance.frontReading &&
            (_plan.itemOf(FushiCardFrontBlock.prompt)?.flag(kFushiOptPitch) ??
                true))
          ..._pitchRow(
            s,
            center: true,
            scale: s.appearance.effectiveFrontTextScale,
          ),
      ],
    );
  }

  Widget _frontSentence(
    _SrsCardStyle s,
    BoxConstraints c, {
    bool context = false,
    bool masked = false,
  }) {
    final double min = s.sizeOf(s.tokens.frontSentenceMin);
    final double scale =
        (c.maxWidth * 0.064).clamp(min, s.sizeOf(s.tokens.frontSentenceMax)) /
        min *
        s.appearance.effectiveFrontTextScale *
        (context ? 0.74 : 1);
    final TextStyle style = s.text(
      s.tokens.frontSentenceMin,
      scale: scale,
      height: (context ? 1.8 : 1.75) * s.appearance.lineSpacing,
      color: context ? s.muted : null,
    );
    // 例句对齐：默认（模板）正面居中。左对齐时占满栏宽，短句也从左边起。
    final bool centered = s.appearance.sentenceAlign != SrsCardTextAlign.start;
    final Widget text = SrsRubyText(
      key: ValueKey<String>(
        masked ? 'srs-fushi-front-masked' : 'srs-fushi-front-sentence',
      ),
      // 正面例句与模板 `{{kanji:Sentence}}` 同义：去掉注音、保留目标词强调（模板
      // `.fc-front-sentence b` / `.fc-front-context b` 加粗 + 目标色）。听音卡挖掉目标词。
      segments: masked
          ? <SrsInline>[SrsInline(srsMaskBold(widget.fields['Sentence'] ?? ''))]
          : <SrsInline>[
              for (final SrsInline x in _sentenceSegments()) x.withoutRuby(),
            ],
      style: style,
      rubyStyle: style,
      emphasis: s.scheme.primary,
      textAlign: centered ? TextAlign.center : TextAlign.start,
      indent: s.indentOf(style, s.appearance.sentenceIndent),
      // 挖空的听力卡 / 挖空卡不取词（挖掉的正是答案）。
      lookup: !masked,
    );
    return centered ? text : SizedBox(width: double.infinity, child: text);
  }

  Widget _frontHint(_SrsCardStyle s) {
    final String hint = srsPlainText(widget.fields['Hint'] ?? '');
    return srsLookupText(
      text: hint,
      child: Text(
        hint,
        key: const ValueKey<String>('srs-fushi-front-hint'),
        textAlign: TextAlign.center,
        style: s.text(s.tokens.bodySecondary, color: s.scheme.onSurfaceVariant),
      ),
    );
  }

  /// 挖空卡的提示：默认折叠成「显示提示」，点一下 / Enter / 手柄 A 揭示（与模板的折叠提示同义；
  /// jp-mining-note 的折叠提示惯例）。揭示后与其它卡型的提示一样。
  Widget _frontFoldedHint(_SrsCardStyle s) {
    final Widget folded = Text(
      t.srs_card_label_show_hint,
      key: const ValueKey<String>('srs-fushi-front-hint-folded'),
      textAlign: TextAlign.center,
      style: s.text(s.tokens.bodySecondary, color: s.scheme.primary),
    );
    final Widget body = AnimatedSwitcher(
      duration: fushiMotionDuration(context, FushiMotion.short),
      switchInCurve: FushiMotion.enter,
      switchOutCurve: FushiMotion.enter,
      child: _hintRevealed ? _frontHint(s) : folded,
    );
    if (_hintRevealed) return body;
    void reveal() => setState(() => _hintRevealed = true);
    // Enter / 手柄 A 走 ActivateIntent（裸空格已被全局中和，不在这里响应）。
    return FocusableActionDetector(
      key: const ValueKey<String>('srs-fushi-front-hint-toggle'),
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            reveal();
            return null;
          },
        ),
      },
      mouseCursor: SystemMouseCursors.click,
      child: Semantics(
        button: true,
        child: FushiPressScale(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: reveal,
            child: body,
          ),
        ),
      ),
    );
  }

  Widget _frontClick(_SrsCardStyle s, BoxConstraints c) {
    final Widget body = AnimatedCrossFade(
      duration: fushiMotionDuration(context, FushiMotion.short),
      firstCurve: FushiMotion.enter,
      secondCurve: FushiMotion.enter,
      crossFadeState: _clickOpen
          ? CrossFadeState.showSecond
          : CrossFadeState.showFirst,
      firstChild: Text(
        srsPlainText(widget.fields['Term'] ?? ''),
        textAlign: TextAlign.center,
        style: s.term(s.tokens.hero, scale: _heroScale(s, c)),
      ),
      secondChild: _frontSentence(s, c),
    );
    // Enter / 手柄 A 走 ActivateIntent（裸空格已被全局中和，不在这里响应）。
    return FocusableActionDetector(
      key: const ValueKey<String>('srs-fushi-front-click'),
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) => setState(() => _clickOpen = !_clickOpen),
        ),
      },
      shortcuts: const <ShortcutActivator, Intent>{
        SingleActivator(LogicalKeyboardKey.keyC): ActivateIntent(),
      },
      mouseCursor: SystemMouseCursors.click,
      child: FushiPressScale(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          // 展开后的例句点在字上 = 查词；点在字外照旧收起。
          onTap: () {
            if (_tapTookLookup) return;
            setState(() => _clickOpen = !_clickOpen);
          },
          child: body,
        ),
      ),
    );
  }

  // ---------------------------------------------------------------- 背面

  static final RegExp _latinTerm = RegExp(
    r'^\p{Script=Latin}[\p{Script=Latin}\p{M}\p{P}\d\s]*$',
    unicode: true,
  );
  static bool _isLatinTerm(String term) => _latinTerm.hasMatch(term);

  /// 读音 + 音调图。[scale] = 正文倍率（正面传正面倍率）；[badge] = 声调核序号画成假名右上角的
  /// 小角标（背面读音行；正面只画图，与原来一致）。只画字段里已有的读音与声调，不推断。
  List<Widget> _pitchRow(
    _SrsCardStyle s, {
    bool center = false,
    double? scale,
    bool badge = false,
    bool graph = true,
  }) {
    final Map<String, String> f = widget.fields;
    final TextStyle style = s.text(
      s.tokens.emphasisLine,
      scale: scale ?? s.appearance.textScale,
      height: 1.3,
    );
    // 拉丁词条经常把原词填回 TermFurigana / TermReading；正反两面都优先
    // 采用现成的 IPA，缺省时只选择与原词不同的读音。保留假名词条的声调。
    final String term = srsPlainText(f['Term'] ?? '').trim();
    final bool latin = _isLatinTerm(term);
    if (latin && srsFieldFilled(f['IPA'])) {
      return <Widget>[
        Text(
          srsPlainText(f['IPA']!),
          key: const ValueKey<String>('srs-fushi-ipa'),
          style: style,
        ),
      ];
    }
    final String reading = srsPlainText(f['TermReading'] ?? '');
    String kana = srsFieldFilled(f['TermFurigana'])
        ? srsKanaOf(srsParseInline(f['TermFurigana']!))
        : reading;
    if (latin && kana.trim().toLowerCase() == term.toLowerCase()) {
      kana = reading.trim().toLowerCase() == term.toLowerCase() ? '' : reading;
    }
    if (kana.isEmpty) return const <Widget>[];
    final List<int> positions = srsPitchPositions(
      f['PitchPosition'] ?? '',
      kana,
    );
    // 一个读音有几种声调就画几张图（没有可解析的声调时只显示读音本身）；key 各不相同，
    // 同一个 Wrap 里重复 key 会直接抛错。每张图放不下一行时整体等比缩小（长假名 /
    // 窄屏不溢出），几张图并排放不下由外层 Wrap 折行。
    // 读音区块关了音调（区块选项）：只显示读音本身，与模板去掉音调标签后脚本不画图同义。
    final List<int?> graphs = positions.isEmpty || !graph
        ? const <int?>[null]
        : positions;
    final List<Widget> out = <Widget>[
      for (int i = 0; i < graphs.length; i++)
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: AlignmentDirectional.centerStart,
          child: SrsPitchGraph(
            key: ValueKey<String>(
              i == 0 ? 'srs-fushi-pitch' : 'srs-fushi-pitch-$i',
            ),
            kana: kana,
            position: graphs[i],
            categories: f['PitchCategories'] ?? '',
            style: style,
            dark: s.dark,
            fallbackColor: s.scheme.onSurface,
            showPosition: badge,
          ),
        ),
    ];
    if (!center || out.length < 2) return out;
    // 正面居中竖排的 Column 里：多张图横向并排、放不下再折行。
    return <Widget>[
      Wrap(
        alignment: WrapAlignment.center,
        spacing: 12,
        runSpacing: 6,
        children: out,
      ),
    ];
  }

  Widget _readingRow(_SrsCardStyle s) {
    final Map<String, String> f = widget.fields;
    final FushiCardBlockItem? opts = _plan.itemOf(FushiCardBlock.reading);
    return Wrap(
      key: const ValueKey<String>('srs-fushi-reading-row'),
      spacing: 8,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: <Widget>[
        // 声调核序号是每张图右上角的小角标（不再与词频同一个大标签，多声调时一一对应）。
        ..._pitchRow(s, badge: true, graph: opts?.flag(kFushiOptPitch) ?? true),
        if (srsFieldFilled(f['IPA']) &&
            !_isLatinTerm(srsPlainText(f['Term'] ?? '').trim()))
          Text(
            srsPlainText(f['IPA']!),
            key: const ValueKey<String>('srs-fushi-ipa'),
            style: s.text(
              s.tokens.emphasisLine,
              scale: s.appearance.textScale,
              height: 1.3,
            ),
          ),
        // 平均词频（聚合）：关了「显示词频」或读音区块的词频角标不出；下方明细区在时不重复。
        if (s.appearance.showFrequency &&
            (opts?.flag(kFushiOptFreq) ?? true) &&
            srsFieldFilled(f['FrequencyRank']) &&
            !_plan.shows(FushiCardBlock.frequency))
          _Chip(
            key: const ValueKey<String>('srs-fushi-frequency-aggregate'),
            text: srsPlainText(f['FrequencyRank']!),
            style: s,
          ),
      ],
    );
  }

  /// 词条区：「发音键｜词条 + 读音行」。左栏统一网格——卡片 / 图片通栏，词条区与底部
  /// 元信息缩进一个卡片内边距，发音键与例句卡里的发音键落在同一条竖线上、后面的文字
  /// 也从同一个 x 起头。词条独占整行宽：手机上不再与右侧缩略图抢宽度（短词被折成两行）。
  ///
  /// 区块布局里词条与读音不相邻时各自成块（[term] / [reading] 只画其一）；发音键属读音区块。
  /// [sourceJump]：「回到出处」入口落在这里（[_SrsSourceJumpSlot.header]），行尾画 ↩。
  Widget _header(
    _SrsCardStyle s,
    BoxConstraints c, {
    bool term = true,
    bool reading = true,
    bool sourceJump = false,
  }) {
    final List<String> audio = reading ? _plan.media.word : const <String>[];
    final Widget main = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (term) _term(s, c),
        if (term && reading) const SizedBox(height: 4),
        if (reading) _readingRow(s),
      ],
    );
    final Widget body = audio.isEmpty
        ? main
        : Row(
            children: <Widget>[
              Column(
                mainAxisSize: MainAxisSize.min,
                spacing: 6,
                children: <Widget>[
                  for (int i = 0; i < audio.length; i++)
                    _AudioButton(
                      // 单词音频可能有好几段（多个发音来源）：key 各不相同，否则同一个
                      // Column 里重复 key 直接抛错、整张卡面渲染失败。
                      key: ValueKey<String>(
                        i == 0
                            ? 'srs-fushi-word-audio'
                            : 'srs-fushi-word-audio-$i',
                      ),
                      name: audio[i],
                      style: s,
                      onPlay: (String name) => _playNames(<String>[name]),
                    ),
                ],
              ),
              SizedBox(width: s.gap),
              Expanded(child: main),
            ],
          );
    final CardSourceLink? jumpLink = sourceJump ? _source?.link : null;
    return Padding(
      key: ValueKey<String>(
        term && reading
            ? 'srs-fushi-header'
            : term
            ? 'srs-fushi-header-term'
            : 'srs-fushi-header-reading',
      ),
      padding: EdgeInsets.symmetric(horizontal: s.pad),
      child: jumpLink == null
          ? body
          // 卡面既没有媒体胶囊也没有例句卡时，「回到出处」的 ↩ 落在词条行尾（unGQ8ykXGJ）。
          : Row(
              children: <Widget>[
                Expanded(child: body),
                Padding(
                  padding: EdgeInsetsDirectional.only(start: s.gap / 2),
                  child: SrsCardSourceJumpButton(
                    color: s.scheme.primary,
                    onPressed: () => _openSource(jumpLink),
                  ),
                ),
              ],
            ),
    );
  }

  Widget _term(_SrsCardStyle s, BoxConstraints c) {
    final Map<String, String> f = widget.fields;
    final List<SrsInline> segs = srsFieldFilled(f['TermFurigana'])
        ? srsParseInline(f['TermFurigana']!)
        : srsParseInline(f['Term'] ?? '', ankiFurigana: false);
    final double min = s.sizeOf(s.tokens.termMin);
    final double scale =
        (c.maxWidth * 0.10).clamp(min, s.sizeOf(s.tokens.termMax)) /
        min *
        s.appearance.termScale;
    final TextStyle termStyle = s.term(s.tokens.termMin, scale: scale);
    final Widget term = SrsRubyText(
      key: const ValueKey<String>('srs-fushi-term'),
      segments: segs,
      style: termStyle,
      rubyStyle: s.text(
        s.tokens.termMin,
        scale: scale * _kSrsRubyRatio,
        color: s.ruby,
      ),
      lookup: true,
    );
    // 汉字笔顺（拍板台 MrB2IVwbj_）：外观开关或词条区块的 strokes 选项（导出到 Anki 也生效的
    // 那一个）任一开着就在词条旁画；放不下时折到下一行。
    final bool strokes =
        s.appearance.kanjiStrokeOrder ||
        (_plan.itemOf(FushiCardBlock.term)?.flag(kFushiOptStrokes) ?? false);
    if (!strokes) return term;
    final double size = (termStyle.fontSize ?? 32) * 1.25;
    return Wrap(
      spacing: s.gap,
      runSpacing: s.gap / 2,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: <Widget>[
        term,
        SrsKanjiStrokeTiles(
          text: segs.map((SrsInline x) => x.text).join(),
          style: SrsKanjiStrokeStyle(
            size: size,
            ink: s.scheme.onSurface,
            activeInk: s.scheme.primary,
            number: s.scheme.primary,
            guide: s.scheme.outlineVariant.withValues(alpha: 0.6),
            tile: s.tokens.surface1(s.scheme),
            radius: s.tokens.radiusSmall,
            credit: s.text(
              s.tokens.termMin,
              scale: 0.34,
              height: 1.2,
              color: s.muted,
              ui: true,
            ),
          ),
        ),
      ],
    );
  }

  /// 图片 / 视频片段：宽版式左栏与窄版式同一套规则——常见比例铺满栏宽（窄版式就是整屏
  /// 宽），怪比例限高完整显示。窄版式以前是标题右侧 126×118 的缩略图，手机上视频片段
  /// 小得看不清、播放 / 放大 / 重播三个角标挤在一起。
  /// [pill]：「回到出处」入口落在媒体上（[_SrsSourceJumpSlot.mediaPill]），左下角压胶囊。
  Widget? _picture(_SrsCardStyle s, {required bool pill}) {
    if (!_drawsPicture) return null;
    final String picture = widget.fields['Media']!;
    final SrsPictureLimits limits = srsPictureLimits(
      ref.watch(srsReviewImageSizeProvider),
      viewport: _viewport,
    );
    final double maxHeight = limits.maxHeight;
    // 视频片段（WebM `<video>` / MP4 `[sound:]`）：在卡面上原生播，复习页的音频序列经
    // 片段通道驱动它（先单词音频、再片段）。
    // 片段与自动播放 / 重播清单同一份（[SrsFushiCardPlan.media]）。
    final String? clip = _plan.media.clip;
    if (clip != null) {
      // 尺寸与图片同一套规则：常见比例铺满栏宽、超过高度上限等比缩小。
      return _withSourcePill(
        pill: pill,
        reserveEnd: true,
        SrsCardVideoClip(
          key: const ValueKey<String>('srs-fushi-picture'),
          name: clip,
          maxHeight: maxHeight,
          fillWidth: limits.fillWidth,
          maxFillHeight: limits.maxFillHeight,
          radius: s.tokens.radiusSmall,
        ),
      );
    }
    final String name = srsImageSources(picture).first;
    return _withSourcePill(
      pill: pill,
      reserveEnd: false,
      _MediaImage(
        key: const ValueKey<String>('srs-fushi-picture'),
        name: name,
        masked: widget.nsfw,
        // 常见比例（视频截图 16:9、4:3 等）铺满栏宽、与例句卡等宽；竖长 / 超宽的怪比例
        // 限高完整显示。铺满的图有高度上限，再高就整张等比缩小（不裁切），不把例句挤出
        // 首屏。各上限随「卡面图片大小」设置，见 [srsPictureLimits]。
        maxHeight: maxHeight,
        fillWidth: limits.fillWidth,
        maxFillHeight: limits.maxFillHeight,
        radius: s.tokens.radiusSmall,
      ),
    );
  }

  /// 背面画不画图片区：区块可见且字段里真有片段或图片（[_picture] 与 [_sourceJumpSlot]
  /// 同一判据——胶囊画没画在这里定，例句卡 ↩ 据此让位）。
  bool get _drawsPicture =>
      _plan.shows(FushiCardBlock.picture) &&
      (_plan.media.clip != null ||
          srsImageSources(widget.fields['Media']!).isNotEmpty);

  /// 背面卡面上的「回到出处」入口画在哪（unGQ8ykXGJ）：每面只画一个，与顶栏图标是同一个
  /// 动作。有媒体素材就是媒体胶囊（写明跳到哪）；没有媒体就是例句卡右侧的 ↩（小说、网页的
  /// 卡）；连例句卡也没有就落在词条行尾。没有出处、或这一面三处都不画时返回 null。
  /// [order] 是背面区块布局（[_backBlocks] 按它画）。
  _SrsSourceJumpSlot? _sourceJumpSlot(List<FushiCardItem> order) {
    if (_source == null) return null;
    bool laidOut(FushiCardBlock b) =>
        order.any((FushiCardItem x) => x is FushiCardBlockItem && x.block == b);
    if (laidOut(FushiCardBlock.picture) && _drawsPicture) {
      return _SrsSourceJumpSlot.mediaPill;
    }
    if (laidOut(FushiCardBlock.sentence) &&
        _plan.shows(FushiCardBlock.sentence)) {
      return _SrsSourceJumpSlot.sentence;
    }
    if (laidOut(FushiCardBlock.term) || laidOut(FushiCardBlock.reading)) {
      return _SrsSourceJumpSlot.header;
    }
    return null;
  }

  /// 这张卡的出处：按字段顺序第一个可解析的 `fushi://source` 链接（与复习页顶栏「回到出处」
  /// 同一判据，[cardSourceLinkOfFields]）+ 它所在字段的纯文字（链接锚文本：书名 / 番名…）。
  ({CardSourceLink link, String title})? get _source {
    for (final String html in widget.fields.values) {
      final CardSourceLink? link = CardSourceLink.fromHtml(html).firstOrNull;
      if (link != null) return (link: link, title: srsPlainText(html));
    }
    return null;
  }

  /// 卡面上所有「回到出处」入口（媒体胶囊、例句卡 ↩、来源行）共用的跳转：交给宿主的
  /// [SrsCardFace.onSourceLink]（复习页 = 顶栏「回到出处」按钮那一个动作）；宿主没接时
  /// （外观预览等）直接 [openCardSource]。
  void _openSource(CardSourceLink link) {
    final void Function(CardSourceLink link)? host = widget.face.onSourceLink;
    if (host != null) {
      host(link);
      return;
    }
    srsRunLogged(
      'SrsFushiCardView.openSource',
      () => ref.read(cardSourceOpenerProvider)(ref: ref, link: link),
    );
  }

  /// 媒体素材左下角压一颗「回到出处」胶囊（设计稿 #15 方案 A）；[pill] 为假或没有出处时
  /// 原样返回。[reserveEnd]：视频片段右下角有重播角标（48dp），胶囊不伸进去（画面太窄时不让）。
  Widget _withSourcePill(
    Widget media, {
    required bool pill,
    required bool reserveEnd,
  }) {
    final ({CardSourceLink link, String title})? source = pill ? _source : null;
    if (source == null) return media;
    return Stack(
      children: <Widget>[
        media,
        PositionedDirectional(
          start: 0,
          end: 0,
          bottom: 0,
          child: LayoutBuilder(
            builder: (BuildContext context, BoxConstraints c) => Padding(
              padding: EdgeInsetsDirectional.only(
                end: reserveEnd && c.maxWidth > 2 * kMinInteractiveDimension
                    ? kMinInteractiveDimension
                    : 0,
              ),
              child: Align(
                alignment: AlignmentDirectional.bottomStart,
                heightFactor: 1,
                child: SrsCardSourceJumpPill(
                  link: source.link,
                  title: source.title,
                  database: () => ref.read(appProvider).database,
                  onPressed: () => _openSource(source.link),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// 例句的显示段（正面 / 背面共用一处）：目标词强调（#9）——显示的那份没带 `<b>` 时按
  /// 字段标记 / 词条写法重新定位。
  List<SrsInline> _sentenceSegments() {
    final Map<String, String> f = widget.fields;
    final String raw = f['Sentence'] ?? '';
    return srsEmphasizeSentenceTarget(
      srsParseInline(srsClozeToBold(raw)),
      marked: srsMarkedTargets(raw),
      terms: <String>[
        srsPlainText(f['Term'] ?? ''),
        if (srsFieldFilled(f['TermFurigana']))
          srsKanaOf(srsParseInline(f['TermFurigana']!)),
        srsPlainText(f['TermReading'] ?? ''),
      ],
    );
  }

  /// [sourceJump]：「回到出处」入口落在例句卡（[_SrsSourceJumpSlot.sentence]），右侧画 ↩。
  Widget? _sentence(_SrsCardStyle s, {required bool sourceJump}) {
    final Map<String, String> f = widget.fields;
    if (!_plan.shows(FushiCardBlock.sentence)) return null;
    final bool showRuby = _sentenceRuby;
    final List<SrsInline> segs = _sentenceSegments();
    final bool hasRuby = segs.any((SrsInline x) => x.ruby != null);
    // 例句发音键：片段自带例句声音时它控制片段（画面上从头播、有声），否则播例句音频
    // （画面上的动图 / 静音片段从头陪播），两者不再各出一路声音（#7 / #10）。
    // 例句区块关了发音键（区块选项）：不画键（片段仍在图片区里，点它照样播）。
    final FushiCardBlockItem? opts = _plan.itemOf(FushiCardBlock.sentence);
    final List<String> audio = opts?.flag(kFushiOptAudio) ?? true
        ? _plan.media.sentenceUnit
        : const <String>[];
    // 注音收起时第一下点按是「显示注音」（原有操作），不取词；注音显示后点在字上 =
    // 查词，点在字外 = 收起注音。
    final bool rubyToggle = hasRuby;
    final TextStyle style = s.text(
      s.tokens.emphasisLine,
      scale: s.appearance.textScale,
      height: 1.9 * s.appearance.lineSpacing,
    );
    final bool centered = s.appearance.sentenceAlign == SrsCardTextAlign.center;
    final Widget ruby = SrsRubyText(
      key: const ValueKey<String>('srs-fushi-sentence'),
      segments: showRuby
          ? segs
          : <SrsInline>[for (final SrsInline x in segs) x.withoutRuby()],
      style: style,
      rubyStyle: s.text(
        s.tokens.ruby,
        scale: s.appearance.textScale,
        color: s.ruby,
      ),
      emphasis: s.scheme.primary,
      textAlign: centered ? TextAlign.center : TextAlign.start,
      indent: s.indentOf(style, s.appearance.sentenceIndent),
      lookup: !rubyToggle || _sentenceRuby,
    );
    // 居中要占满栏宽（否则短句按自身宽度靠左）。
    final Widget text = centered
        ? SizedBox(width: double.infinity, child: ruby)
        : ruby;
    return FushiCard(
      key: const ValueKey<String>('srs-fushi-sentence-block'),
      padding: EdgeInsets.all(s.pad),
      pressScale: false,
      color: s.tokens.surface1(s.scheme),
      // 发音按钮在句首、与整段垂直居中：贴着它播放的那句话，不再孤零零停在卡片右上角。
      child: Row(
        children: <Widget>[
          if (audio.isNotEmpty) ...<Widget>[
            _AudioButton(
              key: const ValueKey<String>('srs-fushi-sentence-audio'),
              name: audio.first,
              style: s,
              onPlay: (String _) => _playNames(audio),
            ),
            SizedBox(width: s.gap),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                if (rubyToggle)
                  // 注音默认收起：点按 / Enter 显示（与模板悬停 / 点按显示同义）。
                  FocusableActionDetector(
                    actions: <Type, Action<Intent>>{
                      ActivateIntent: CallbackAction<ActivateIntent>(
                        onInvoke: (_) =>
                            setState(() => _sentenceRuby = !_sentenceRuby),
                      ),
                    },
                    mouseCursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        if (_tapTookLookup) return;
                        setState(() => _sentenceRuby = !_sentenceRuby);
                      },
                      child: text,
                    ),
                  )
                else
                  text,
                if (s.appearance.showTranslation &&
                    (opts?.flag(kFushiOptTranslation) ?? true) &&
                    srsFieldFilled(f['SentenceTranslation']))
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: _translation(
                      s,
                      srsPlainText(f['SentenceTranslation']!),
                    ),
                  ),
              ],
            ),
          ),
          // 例句卡右侧的小 ↩：只在卡面没有媒体胶囊时画（没有媒体素材的卡：小说、网页），
          // 有胶囊时不再重复一个入口（unGQ8ykXGJ）。
          if (sourceJump && _source != null)
            Padding(
              padding: EdgeInsetsDirectional.only(start: s.gap / 2),
              child: SrsCardSourceJumpButton(
                color: s.scheme.primary,
                onPressed: () => _openSource(_source!.link),
              ),
            ),
        ],
      ),
    );
  }

  /// 例句翻译。「模糊到点按」开着（[SrsCardAppearance.blurTranslation]）时默认模糊且不可取词，
  /// 点一下显示；显示后点在字上 = 查词，点在字外（行内空白）= 再次模糊（与注音同一套规则）。
  Widget _translation(_SrsCardStyle s, String text) {
    // 翻译跟随例句对齐（同一个例句区块）；首行缩进只作用于例句本身。
    final bool centered = s.appearance.sentenceAlign == SrsCardTextAlign.center;
    final Widget line = Text(
      text,
      key: const ValueKey<String>('srs-fushi-translation'),
      textAlign: centered ? TextAlign.center : TextAlign.start,
      style: s.text(
        s.tokens.bodySecondary,
        scale: s.appearance.textScale,
        height: 1.55,
        color: s.muted,
        ui: true,
      ),
    );
    final Widget body = centered
        ? SizedBox(width: double.infinity, child: line)
        : line;
    if (!s.appearance.blurTranslation) {
      return srsLookupText(text: text, child: body);
    }
    final bool blurred = !_translationRevealed;
    return Semantics(
      container: true,
      onTap: blurred ? () => setState(() => _translationRevealed = true) : null,
      child: FocusableActionDetector(
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) =>
                setState(() => _translationRevealed = !_translationRevealed),
          ),
        },
        mouseCursor: SystemMouseCursors.click,
        child: GestureDetector(
          key: const ValueKey<String>('srs-fushi-translation-toggle'),
          behavior: HitTestBehavior.opaque,
          onTap: () {
            if (!blurred && _tapTookLookup) return;
            setState(() => _translationRevealed = !_translationRevealed);
          },
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: TweenAnimationBuilder<double>(
              tween: Tween<double>(end: blurred ? 6 : 0),
              duration: fushiMotionDuration(context, FushiMotion.short),
              builder: (BuildContext _, double sigma, Widget? child) =>
                  sigma < 0.05
                  ? child!
                  : ImageFiltered(
                      imageFilter: ui.ImageFilter.blur(
                        sigmaX: sigma,
                        sigmaY: sigma,
                        tileMode: TileMode.decal,
                      ),
                      child: child,
                    ),
              // 模糊期间不标成可取词：第一下点按只负责显示。
              child: blurred ? body : srsLookupText(text: text, child: body),
            ),
          ),
        ),
      ),
    );
  }

  /// 词频明细 / 来源两种元信息行（区块不可见时 null）。
  Widget? _metaRow(_SrsCardStyle s, FushiCardBlock block) {
    if (!_plan.shows(block)) return null;
    final Map<String, String> f = widget.fields;
    final SrsCardLabels labels = srsCardLabels();
    // 区块布局里改过标签文字的用自己的（导出到 Anki 一样）。
    final String custom = _plan.itemOf(block)?.text(kFushiOptLabel) ?? '';
    return switch (block) {
      FushiCardBlock.frequency => _MetaRow(
        key: const ValueKey<String>('srs-fushi-frequency'),
        label: custom.isEmpty ? labels.frequency : custom,
        style: s,
        // 明细按词典合并（同一词典的多个值合成一项，与查词弹窗分组一致）。
        child: Wrap(
          spacing: 6,
          runSpacing: 6,
          children: <Widget>[
            for (final String item in srsFrequencyGroups(f['Frequency']!))
              _Chip(text: item, style: s),
          ],
        ),
      ),
      FushiCardBlock.source => _MetaRow(
        key: const ValueKey<String>('srs-fushi-source'),
        label: custom.isEmpty ? labels.source : custom,
        style: s,
        child: _sourceText(s, f['Source']!),
      ),
      _ => null,
    };
  }

  /// 背面除释义区以外的布局项，按区块布局顺序分成释义区之前 / 之后两段（释义区不在布局里或
  /// 不可见时全在 before）。词条与读音相邻（词条在上）时合成一个标题区，否则各自成块。
  /// [wrap] 给每块套版式相关的外边距（[first] = 整个背面的第一块）。
  ({List<Widget> before, List<Widget> after}) _backBlocks(
    _SrsCardStyle s,
    BoxConstraints c, {
    required Widget Function(FushiCardItem item, Widget child, bool first) wrap,
  }) {
    final List<FushiCardItem> order = _plan.back;
    final _SrsSourceJumpSlot? jump = _sourceJumpSlot(order);
    final bool headerJump = jump == _SrsSourceJumpSlot.header;
    final bool termLaidOut = order.any(
      (FushiCardItem x) =>
          x is FushiCardBlockItem && x.block == FushiCardBlock.term,
    );
    bool isBlock(int i, FushiCardBlock b) =>
        i >= 0 &&
        i < order.length &&
        order[i] is FushiCardBlockItem &&
        (order[i] as FushiCardBlockItem).block == b;
    final List<Widget> before = <Widget>[];
    final List<Widget> after = <Widget>[];
    bool pastDefs = false;
    bool first = true;
    for (int i = 0; i < order.length; i++) {
      final FushiCardItem x = order[i];
      if (isBlock(i, FushiCardBlock.definitions)) {
        pastDefs = true;
        first = false;
        continue;
      }
      final Widget? w = switch (x) {
        FushiCardBlockItem(block: FushiCardBlock.term) =>
          isBlock(i + 1, FushiCardBlock.reading)
              ? _header(s, c, sourceJump: headerJump)
              : _header(s, c, reading: false, sourceJump: headerJump),
        FushiCardBlockItem(block: FushiCardBlock.reading) =>
          isBlock(i - 1, FushiCardBlock.term)
              ? null
              : _header(
                  s,
                  c,
                  term: false,
                  sourceJump: headerJump && !termLaidOut,
                ),
        FushiCardBlockItem(block: FushiCardBlock.picture) => _picture(
          s,
          pill: jump == _SrsSourceJumpSlot.mediaPill,
        ),
        FushiCardBlockItem(block: FushiCardBlock.sentence) => _sentence(
          s,
          sourceJump: jump == _SrsSourceJumpSlot.sentence,
        ),
        FushiCardBlockItem(block: FushiCardBlock.frequency) => _metaRow(
          s,
          FushiCardBlock.frequency,
        ),
        FushiCardBlockItem(block: FushiCardBlock.source) => _metaRow(
          s,
          FushiCardBlock.source,
        ),
        _ => _customBlock(s, x, i, front: false),
      };
      if (w == null) continue;
      (pastDefs ? after : before).add(wrap(x, w, first));
      first = false;
    }
    return (before: before, after: after);
  }

  /// 卡面上的一段 HTML（字段区块 / HTML 区块）：原生 HTML 渲染器画（能不能画由
  /// [srsFushiCardItemsFallback] 事先判过，画不了的卡整张走 WebView，不会到这里）。
  Widget? _htmlFragment(String html, String key) {
    if (html.trim().isEmpty) return null;
    final SrsHtmlCardFace? face = srsHtmlFragmentProbe(
      html,
      languageCode: widget.face.languageCode,
    ).face;
    if (face == null) return null;
    return SrsHtmlFragmentView(
      key: ValueKey<String>(key),
      source: face,
      cardKey: '${widget.face.cardId}-${widget.face.showingAnswer}-$key',
      onPlay: (String name) => _playNames(<String>[name]),
      onSourceLink: widget.face.onSourceLink,
    );
  }

  /// 自定义区块：字段区块（标题 + 按样式画字段）、HTML 区块。[index] 是它在这一面布局里的
  /// 位置（同一面可以有好几个自定义区块，key 各不相同）。
  Widget? _customBlock(
    _SrsCardStyle s,
    FushiCardItem item,
    int index, {
    required bool front,
  }) {
    final String side = front ? 'front' : 'back';
    final String key = 'srs-fushi-$side-item-$index';
    switch (item) {
      case FushiCardHtmlItem(:final String html):
        final Widget? w = _htmlFragment(html, '$key-html');
        if (w == null) return null;
        return KeyedSubtree(key: ValueKey<String>(key), child: w);
      case FushiCardFieldItem(
        :final String field,
        :final FushiCardFieldStyle style,
        :final String title,
      ):
        final String value = widget.fields[field] ?? '';
        final Widget? body = switch (style) {
          FushiCardFieldStyle.tag => Align(
            alignment: front
                ? Alignment.center
                : AlignmentDirectional.centerStart,
            child: _Chip(text: srsPlainText(value), style: s),
          ),
          // 大号发音键（听力预设正面）：与听力卡题面那颗同一按钮，每段音频一颗。
          FushiCardFieldStyle.audio => switch (srsAudioSources(value)) {
            final List<String> names when names.isNotEmpty => Wrap(
              alignment: front ? WrapAlignment.center : WrapAlignment.start,
              spacing: s.pad,
              runSpacing: s.pad,
              children: <Widget>[
                for (final String name in names)
                  _AudioButton(
                    name: name,
                    large: true,
                    style: s,
                    onPlay: (String n) => _playNames(<String>[n]),
                  ),
              ],
            ),
            _ => null,
          },
          _ => _htmlFragment(
            srsFushiItemHtml(item, widget.fields) ?? '',
            '$key-body',
          ),
        };
        if (body == null) return null;
        final Widget content = Column(
          crossAxisAlignment: front
              ? CrossAxisAlignment.center
              : CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (title.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(
                  title,
                  style: s.text(s.tokens.caption, color: s.muted, ui: true),
                ),
              ),
            body,
          ],
        );
        return KeyedSubtree(
          key: ValueKey<String>(key),
          child: switch (style) {
            FushiCardFieldStyle.quote => FushiCard(
              padding: EdgeInsets.all(s.pad),
              pressScale: false,
              color: s.tokens.surface1(s.scheme),
              child: SizedBox(width: double.infinity, child: content),
            ),
            _ => content,
          },
        );
      case FushiCardBlockItem():
        return null;
    }
  }

  /// 来源：制卡时写进 MiscInfo 的 `fushi://source?...` 链接可点，跳回书 / 漫画 / 视频的
  /// 出处位置（与 Anki 里点 Lapis 的来源同一条 [openCardSource]）；没有链接时纯文本。
  Widget _sourceText(_SrsCardStyle s, String html) {
    final CardSourceLink? link = CardSourceLink.fromHtml(html).firstOrNull;
    final String text = srsPlainText(html);
    if (link == null) {
      return Text(
        text,
        style: s.text(s.tokens.caption, color: s.muted, ui: true),
      );
    }
    return FushiPressScale(
      child: InkWell(
        key: const ValueKey<String>('srs-fushi-source-link'),
        borderRadius: BorderRadius.all(Radius.circular(s.tokens.radiusInner)),
        onTap: () => _openSource(link),
        // 出处 = 种类图标 + 标题（链接锚文本：书名 / 番名 / 歌名 / 游戏名）+ 定位
        // （第几集 · 时间 / 第几页，[CardSourceLocatorText]）。
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            FushiIcon(
              cardSourceKindIcon(link.kind),
              size: 14,
              color: s.scheme.primary,
            ),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                text,
                style: s
                    .text(s.tokens.caption, color: s.scheme.primary, ui: true)
                    .copyWith(decoration: TextDecoration.underline),
              ),
            ),
            const SizedBox(width: 6),
            Flexible(
              child: CardSourceLocatorText(
                database: () => ref.read(appProvider).database,
                link: link,
                style: s.text(s.tokens.caption, color: s.muted, ui: true),
              ),
            ),
            const SizedBox(width: 4),
            FushiIcon(FushiIcons.openInNew, size: 14, color: s.scheme.primary),
          ],
        ),
      ),
    );
  }

  // 键盘桥、页面缩放 / Ctrl+滚轮缩放、来源链接、发音、卡面手势、点图放大由 [SrsCardFace.derived]
  // 沿用整面卡的宿主回调（以前逐字段手抄漏了点图放大，BUG-4734）。
  SrsCardFace _defsFace({required bool wide}) => widget.face.derived(
    cardId: '${widget.face.cardId}#defs',
    showingAnswer: true,
    bodyHtml: widget.definitionsHtml,
    layout: wide ? SrsCardLayout.wide : SrsCardLayout.narrow,
    fushiCard: true,
    onContentHeight: wide ? null : _onDefsHeight,
    pageWindow: wide ? null : _defsWindow,
    // 释义页只有释义区：纵向排、撑满宿主给的栏宽（模板的 flex 横排会让释义块按内容
    // 收缩，宽屏下右栏空一大片）。模板 CSS 不动——原生渲染按「笔记类型 CSS 与内置
    // 模板逐字一致」判定，改模板会让库里已有的 Fushi 卡片退回整面 WebView。
    // 窄版式释义 WebView 跟内容等高，页内 vh 不再是屏高：收起高度按外层视口给像素值。
    // 三个类名：宿主 CSS 排在卡片 CSS 之前，同为两类名的模板规则
    // （`.fc-back.fc-layout-wide{max-width:1160px}`）会后来居上，宽屏右侧又空出来。
    // 宽版式还要 `align-items:stretch`：模板双栏网格的 `align-items:start` 在这里切成 flex
    // 纵向后照样生效，释义块会按内容收缩成窄条（实测栏宽 785px、释义只有 325px）。
    hostCss:
        '.fc.fc-back.fc-defs-only{flex-direction:column;align-items:stretch;'
        'max-width:none;margin:0;}'
        '${wide ? '' : ':root{--fushi-srs-clamp:${(_viewport * 0.52).round()}px;}'}'
        // 宽版式释义栏铺到底栏背后、页内自己滚：末尾留出底栏高度，最后一条能滚到底栏以上。
        '${wide && _bottomInset > 0 ? 'html{padding-bottom:${_bottomInset.round()}px;}' : ''}'
        // 主词典通栏 + 其他词典分列，展开规则跟查词设置（srs_card_defs_layout.dart）。
        '${ref.watch(srsDefsLayoutCssProvider)}'
        // 卡面外观：释义显示前几本词典、释义对齐 / 首行缩进（只改显示，字段不动）。
        '${srsDefsAppearanceCss(ref.watch(srsCardAppearanceProvider))}'
        // 词典插图：对齐查词弹窗的最小宽度，并随「卡面图片大小」放大（外字 / 小图标不动）。
        '${srsDefsIllustrationCss(ref.watch(srsReviewImageSizeProvider), maxHeight: wide ? '${kSrsReviewLargeImageMaxVh}vh' : '${(_viewport * kSrsReviewLargeImageMaxVh / 100).round()}px')}',
    hostScript: kSrsDefsIllustrationScript + kSrsDefsLayoutScript,
    onWheel: wide ? null : _onDefsWheel,
    // 释义区不在自动播放清单里（[SrsFushiCardPlan] 只收原生区画出来的媒体）：词典 HTML 里
    // 收起 / 隐藏的 `<audio autoplay>` 不许自己出声，自动播放只走宿主序列（HrB0STYm3E）。
    // 用户在释义里点按发音照常放行（闸门只拦手势外的播放）。
    autoplayMedia: false,
    // 同理不上报可见发音键：自动播放 / 底栏重播 / R 重播的清单只认原生区（释义里的发音按钮照样
    // 经沿用的 onPlayAudio 交给复习页的序列，同一时刻只出一路声音）。
    onVisibleSounds: null,
    // 释义页整页就是释义字段：选区序号对得上字段里的序号，且只在释义字段里找。
    onEditSelection: widget.face.onEditSelection == null
        ? null
        : (SrsCardSelection sel) => widget.face.onEditSelection!(
            SrsCardSelection(
              sel.text,
              occurrence: sel.occurrence,
              definitionsOnly: true,
              speech: sel.speech,
            ),
          ),
  );

  Widget? _definitions(BuildContext context, {required bool wide}) {
    if (!_plan.shows(FushiCardBlock.definitions)) return null;
    final SrsCardFaceBuilder builder = ref.watch(srsCardFaceBuilderProvider);
    return KeyedSubtree(
      key: _defsKey,
      child: KeyedSubtree(
        key: const ValueKey<String>('srs-fushi-definitions'),
        // 释义 WebView 上的手势归页内脚本判定，原生区的识别跳过这块。
        child: SrsCardGestureRegion.excluded(
          child: builder(context, _defsFace(wide: wide)),
        ),
      ),
    );
  }

  /// 正面：原生卡面；释义 WebView 在预热位（[SrsWarmOffstage]）里预先建好并预载这张卡的释义——
  /// WebView2 起一个控件要几百毫秒，等翻面才建会让背面的释义区明显晚出。
  Widget _frontWithWarmDefs(
    BuildContext context,
    _SrsCardStyle s,
    BoxConstraints c, {
    required bool wide,
  }) {
    final Widget front = _buildFront(context, s, c);
    final Widget? defs = _definitions(context, wide: wide);
    if (defs == null) return front;
    return Stack(
      children: <Widget>[
        Positioned.fill(child: front),
        SrsWarmOffstage(
          // 预热中的释义不在屏上：不登记为取词表面（坐标与正面重叠，会被误查）。
          child: SrsCardLookupScope(
            controller: null,
            child: SizedBox(
              width: c.maxWidth,
              height: c.maxHeight.isFinite ? c.maxHeight : 600,
              child: defs,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildNarrowBack(
    BuildContext context,
    _SrsCardStyle s,
    BoxConstraints c,
  ) {
    final Widget? defs = _definitions(context, wide: false);
    final double viewport = c.maxHeight.isFinite ? _viewport : 800;
    // 释义区在外层滚动里始终占满内容高度；超过纹理上限时平台视图只是其中一段窗口
    // （[SrsDefsScrollWindow]），外层是唯一的滚动所有者（BUG-4038）。
    final double defsHeight = _defsHeight ?? viewport * 0.6;
    // 自上而下按区块布局（默认：词条 → 图片 / 视频（通栏）→ 例句 → 释义 → 元信息），与宽版式
    // 左栏同序。原生文字分成释义区之前 / 之后两块选区，释义 WebView 夹在中间、不在任何选区里
    // （见 [_selectable]）。
    final ({List<Widget> before, List<Widget> after}) parts = _backBlocks(
      s,
      c,
      wrap: (FushiCardItem b, Widget w, bool first) => Padding(
        // 标题区自带水平内边距（与宽版式左栏网格对齐），这里再缩进一个卡片内边距。
        padding: EdgeInsets.fromLTRB(s.pad, first ? s.pad : 0, s.pad, 0),
        child: b is FushiCardBlockItem && b.block == FushiCardBlock.picture
            // 放松外层 stretch 的紧约束：铺满时按栏宽定高，怪比例靠左按原比例显示。
            ? Align(alignment: AlignmentDirectional.centerStart, child: w)
            : w,
      ),
    );
    final List<Widget> head = parts.before;
    final List<Widget> footer = parts.after;
    Widget column(List<Widget> items, int first) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        for (int i = 0; i < items.length; i++)
          Padding(
            padding: EdgeInsets.only(top: i + first == 0 ? 0 : s.gap),
            child: FushiStaggeredEntrance(index: i + first, child: items[i]),
          ),
      ],
    );
    final List<Widget> blocks = <Widget>[
      if (head.isNotEmpty)
        KeyedSubtree(
          key: const ValueKey<String>('srs-fushi-selection-head'),
          child: _selectable(column(head, 0)),
        ),
      if (defs != null)
        Padding(
          padding: EdgeInsets.only(top: head.isEmpty ? 0 : s.gap),
          child: FushiStaggeredEntrance(
            index: head.length,
            // WebView 自带 16px 页边距（外壳 body padding），这里不再加水平边距。
            child: AnimatedContainer(
              duration: fushiMotionDuration(context, FushiMotion.short),
              curve: FushiMotion.enter,
              height: defsHeight,
              child: SrsDefsScrollWindow(
                contentHeight: defsHeight,
                maxFrameHeight: kSrsDefsMaxInlineHeight,
                controller: _scroll,
                link: _defsWindow,
                child: defs,
              ),
            ),
          ),
        ),
      if (footer.isNotEmpty)
        KeyedSubtree(
          key: const ValueKey<String>('srs-fushi-selection-footer'),
          child: _selectable(
            column(footer, head.length + 1),
            focusNode: _footerSelectionFocus,
          ),
        ),
    ];
    return SingleChildScrollView(
      key: const ValueKey<String>('srs-fushi-back-narrow'),
      controller: _scroll,
      padding: EdgeInsets.only(
        top: widget.topInset,
        bottom: s.pad + _bottomInset,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: blocks,
      ),
    );
  }

  Widget _buildWideBack(
    BuildContext context,
    _SrsCardStyle s,
    BoxConstraints c,
  ) {
    final Widget? defs = _definitions(context, wide: true);
    // 左栏：释义以外的区块按区块布局顺序；释义独占右栏。
    final ({List<Widget> before, List<Widget> after}) parts = _backBlocks(
      s,
      c,
      wrap: (FushiCardItem b, Widget w, bool first) => w,
    );
    final List<Widget> left = <Widget>[...parts.before, ...parts.after];
    // 宽窗铺满：左栏按比例跟着窗口长（不再 460 封顶），释义栏吃剩下的——桌面最大化时
    // 两栏都更宽、一屏看到的内容更多，而不是居中留出两侧空白。
    final double leftWidth = (c.maxWidth * 0.4).clamp(300.0, 640.0);
    return _wideRow(leftWidth, left, defs, s);
  }

  Widget _wideRow(
    double leftWidth,
    List<Widget> left,
    Widget? defs,
    _SrsCardStyle s,
  ) {
    return Row(
      key: const ValueKey<String>('srs-fushi-back-wide'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SizedBox(
          width: leftWidth,
          child: SingleChildScrollView(
            controller: _scroll,
            padding: EdgeInsets.all(s.pad).copyWith(
              top: s.pad + widget.topInset,
              bottom: s.pad + _bottomInset,
            ),
            // 选区只包左栏原生文字列（不含内边距与列下方的留白）；右栏释义 WebView 是
            // 兄弟节点，不在选区子树里（见 [_selectable]）。
            child: _selectable(
              Column(
                key: const ValueKey<String>('srs-fushi-selection-left'),
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  for (int i = 0; i < left.length; i++)
                    Padding(
                      padding: EdgeInsets.only(top: i == 0 ? 0 : s.gap),
                      child: FushiStaggeredEntrance(index: i, child: left[i]),
                    ),
                ],
              ),
            ),
          ),
        ),
        if (defs != null)
          Expanded(
            // 释义栏是 WebView，滚不到页头底下：整栏让位。
            child: Padding(
              padding: EdgeInsets.only(top: widget.topInset),
              child: FushiStaggeredEntrance(index: left.length, child: defs),
            ),
          ),
      ],
    );
  }
}

// ---------------------------------------------------------------- 样式

class _SrsCardStyle {
  _SrsCardStyle({
    required this.appearance,
    required this.scheme,
    required this.tokens,
    required this.dark,
    required this.fontFamilies,
    required this.languageCode,
    required this.windowsHasNotoSansJa,
  });

  final SrsCardAppearance appearance;
  final ColorScheme scheme;

  /// 当前设计系统的卡面令牌（与注入卡面 WebView 的变量同一份）。
  final SrsCardTokens tokens;
  final bool dark;
  final List<String> fontFamilies;
  final String? languageCode;
  final bool windowsHasNotoSansJa;

  Color get muted => scheme.onSurfaceVariant;

  /// 卡片自带注音（词条 / 例句的 ruby）的颜色：默认跟随 [muted]，可在外观里单独设。
  Color get ruby => srsCardRubyColor(appearance, scheme);

  double get gap => tokens.gap(appearance.density);

  double get pad => tokens.pad(appearance.density);

  /// 字阶角色的字号。
  double sizeOf(TextStyle role) => fushiContentTypeSize(role).fontSize!;

  Locale? get _locale => languageCode == null || languageCode!.isEmpty
      ? null
      : Locale(languageCode!);

  /// 内容文字的字体链：字体库「复习卡片」链在前，其后按卡片内容语言接受控的 CJK
  /// 链（与释义区 WebView、视频字幕同一张平台字体表）。只设 `locale` 不够——
  /// Windows 上引擎回落不看 locale、按系统字体序落到微软雅黑，日文汉字会变中文
  /// 字形，且与旁边 WebView 释义区的字体对不上。卡片内容几乎总是 CJK，语言缺省时
  /// 用按内容分布排序（日文在前）的兜底链，而不是交给引擎随机挑。
  late final List<String> _contentFamilies = contentFontFamilies(
    languageTag: languageCode,
    platform: defaultTargetPlatform,
    customFamilies: fontFamilies,
    fallbackWhenUnknown: true,
  );

  /// Windows 的游ゴシック Regular 笔画极细：浏览器靠 DirectWrite hinting 把它画实，
  /// Flutter 自绘没有这一步，同一字体在原生区比旁边 WebView 释义区明显发虚。日文
  /// 网页对游ゴシック的通行做法就是正文用 Medium（500）；只在实际落到系统游ゴシック
  /// （用户没从字体库选字体、日语内容链会跳过未安装的 Noto Sans 落到 Yu Gothic）时提，
  /// 本机已安装 Noto Sans 日语族或用户自选字体时保持其原字重。
  late final bool _thinSystemJaFace = _resolvesToThinWindowsYuGothic();

  bool _resolvesToThinWindowsYuGothic() {
    if (defaultTargetPlatform != TargetPlatform.windows ||
        fontFamilies.isNotEmpty ||
        windowsHasNotoSansJa) {
      return false;
    }
    final int yuGothicIndex = _contentFamilies.indexWhere(
      (String f) => f.startsWith('Yu Gothic'),
    );
    if (yuGothicIndex < 0) return false;
    return _contentFamilies
        .take(yuGothicIndex)
        .every(isWindowsJaNotoSansFamily);
  }

  /// 卡面文字：字号取字阶角色 [role]（当前设计系统）× 内容倍率 [scale]，字族走卡面字体链。
  TextStyle text(
    TextStyle role, {
    double scale = 1,
    double? height,
    Color? color,
    bool ui = false,
  }) {
    final List<String> families = ui ? fontFamilies : _contentFamilies;
    return fushiContentTypeSize(role, scale: scale).copyWith(
      height: height ?? 1.6 * appearance.lineSpacing,
      color: color ?? scheme.onSurface,
      fontFamily: families.firstOrNull,
      fontFamilyFallback: families.length > 1 ? families.sublist(1) : null,
      fontWeight: !ui && _thinSystemJaFace ? FontWeight.w500 : null,
      locale: ui ? null : _locale,
    );
  }

  /// 首行缩进 [chars] 个字（按 [style] 的字号，1 字 = 1em）的逻辑像素宽度。
  double indentOf(TextStyle style, int chars) =>
      chars <= 0 ? 0 : chars * (style.fontSize ?? 16);

  /// 词头：w600，但单字重的用户字体不请求（会被合成假粗体糊字，见
  /// [withFaceSafeWeight]），保持其原字重、靠字号区分。
  TextStyle term(TextStyle role, {double scale = 1}) => withFaceSafeWeight(
    text(role, scale: scale, height: 1.25),
    FontWeight.w600,
  );
}

// ---------------------------------------------------------------- 组件

/// 带注音的行内文字：注音段用 WidgetSpan（注音在上、基字在下），其余 TextSpan。
class SrsRubyText extends StatelessWidget {
  const SrsRubyText({
    super.key,
    required this.segments,
    required this.style,
    required this.rubyStyle,
    this.textAlign = TextAlign.start,
    this.emphasis,
    this.lookup = false,
    this.indent = 0,
  });

  final List<SrsInline> segments;
  final TextStyle style;
  final TextStyle rubyStyle;
  final TextAlign textAlign;

  /// 首行缩进（逻辑像素，0 = 不缩进）：段首放一个等宽的空白占位。占位在外层段落里占一个
  /// 占位符，取词偏移换算（[_lookupData]）把它算成不可取词的一段，取词范围不受影响。
  final double indent;

  /// 标成可取词（[SrsNativeLookupRegion]）：整段纯文本 = 各段基字拼起来，注音段里点基字 /
  /// 注音都换算回整段偏移。
  final bool lookup;

  /// 加粗段（例句里的目标词）的强调色；null = 只加粗。
  final Color? emphasis;

  TextStyle _styleOf(SrsInline s) => style.copyWith(
    // 单字重用户字体不请求 w700（会合成假粗体），只靠强调色区分。
    fontWeight: s.bold
        ? faceSafeFontWeight(style.fontFamily, FontWeight.w700)
        : null,
    fontStyle: s.italic ? FontStyle.italic : null,
    decoration: s.underline ? TextDecoration.underline : null,
    color: s.bold && emphasis != null ? emphasis : null,
    // 高亮底色半透明叠在卡面上：深色卡面上也看得清字。
    backgroundColor: s.highlight == null
        ? null
        : Color(s.highlight!).withValues(alpha: 0.45),
  );

  /// 取词标记：各段在外层段落纯文本（注音段只占一个占位符）与整段纯文本里的偏移。
  SrsLookupTextData _lookupData() {
    final StringBuffer full = StringBuffer();
    final List<SrsLookupTextSegment> map = <SrsLookupTextSegment>[];
    final List<FushiRubySpan> rubySpans = <FushiRubySpan>[];
    int outer = 0;
    if (indent > 0) {
      map.add(
        const SrsLookupTextSegment(
          outerStart: 0,
          outerLength: 1,
          fullStart: 0,
          placeholder: true,
        ),
      );
      outer = 1;
    }
    for (final SrsInline s in segments) {
      final bool placeholder = s.ruby != null;
      final String reading = (s.ruby ?? '').trim();
      if (reading.isNotEmpty && s.text.isNotEmpty) {
        rubySpans.add(
          FushiRubySpan(
            start: full.length,
            end: full.length + s.text.length,
            reading: reading,
          ),
        );
      }
      final int outerLength = placeholder ? 1 : s.text.length;
      map.add(
        SrsLookupTextSegment(
          outerStart: outer,
          outerLength: outerLength,
          fullStart: full.length,
          placeholder: placeholder,
        ),
      );
      outer += outerLength;
      full.write(s.text);
    }
    return SrsLookupTextData(
      full.toString(),
      segments: map,
      rubySpans: rubySpans,
    );
  }

  @override
  Widget build(BuildContext context) {
    int fullStart = 0;
    final List<InlineSpan> spans = <InlineSpan>[
      if (indent > 0)
        WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          child: SizedBox(width: indent),
        ),
    ];
    for (final SrsInline s in segments) {
      if (s.ruby == null) {
        spans.add(TextSpan(text: s.text, style: _styleOf(s)));
      } else {
        spans.add(
          srsRubyWidgetSpan(
            reading: s.ruby!,
            base: s.text,
            rubyStyle: rubyStyle,
            baseStyle: _styleOf(s),
            lookupFullStart: lookup ? fullStart : null,
          ),
        );
      }
      fullStart += s.text.length;
    }
    final Widget text = Text.rich(
      TextSpan(children: spans),
      textAlign: textAlign,
      style: style,
    );
    if (!lookup) return text;
    return MetaData(metaData: _lookupData(), child: text);
  }
}

/// 注音段的行内组件（注音在上、基字在下），两套原生卡面（Fushi 卡面的 [SrsRubyText]、
/// 原生 HTML 卡面的行内排版）共用。读音只来自卡片内容自带的 ruby，这里不推断。
///
/// 按基线对齐，基线取基字（不是上面的注音，见 [SrsNoBaseline]）：注音段与旁边的普通字落在
/// 同一条基线上。WidgetSpan 的子组件已由 Text.rich 按 textScaler 整体缩放，里面的 Text
/// 不能再缩一次（否则带注音的字比旁边的大一圈）。
///
/// [lookupFullStart] 非空 = 标成可取词（[SrsLookupRubySegment]）：值是这段基字在整段纯文本
/// 里的起点，点基字 / 注音都换算回它。
WidgetSpan srsRubyWidgetSpan({
  required String reading,
  required String base,
  required TextStyle rubyStyle,
  required TextStyle baseStyle,
  int? lookupFullStart,
}) {
  Widget tag(Widget child, {required bool isRuby}) => lookupFullStart == null
      ? child
      : MetaData(
          metaData: SrsLookupRubySegment(
            fullStart: lookupFullStart,
            isRuby: isRuby,
          ),
          child: child,
        );
  return WidgetSpan(
    alignment: PlaceholderAlignment.baseline,
    baseline: TextBaseline.alphabetic,
    child: FittedBox(
      fit: BoxFit.scaleDown,
      alignment: AlignmentDirectional.bottomCenter,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          SrsNoBaseline(
            child: tag(
              Text(
                reading,
                style: rubyStyle.copyWith(height: 1.25),
                maxLines: 1,
                softWrap: false,
                textScaler: TextScaler.noScaling,
              ),
              isRuby: true,
            ),
          ),
          tag(
            Text(
              base,
              style: baseStyle,
              maxLines: 1,
              softWrap: false,
              textScaler: TextScaler.noScaling,
            ),
            isRuby: false,
          ),
        ],
      ),
    ),
  );
}

/// 不对外报告基线的包装：Column 取「第一个有基线的孩子」作自己的基线，注音行包上它
/// 后，注音段的基线就是下面基字的基线。
/// 不上屏的预热位（释义 WebView 正面预建 / 保活）：与 [Offstage] 一样不画、不接命中，
/// 但语义遍历照常进入子树、语义裁剪为空——子树的语义节点在这一帧被重新挂到本位、再因
/// 不可见被剔除，读屏读不到。
///
/// 为什么不用 [Offstage]：释义子树由 GlobalKey 从背面（语义可见）挪进来时（预览切回正面、
/// 复习换下一张），[RenderOffstage] 不遍历子树语义，挪过来的语义节点仍指着背面那棵已卸下
/// 的父节点；Flutter 3.47 起（3.50.0 仍是）的 flushSemantics 照这条过期父链算几何，触发
/// `computeChildGeometry` 的「父不是祖先」断言（无障碍开启时每次背面 → 正面都炸）。
class SrsWarmOffstage extends SingleChildRenderObjectWidget {
  const SrsWarmOffstage({super.key, required super.child});

  @override
  SingleChildRenderObjectElement createElement() => _WarmOffstageElement(this);

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderWarmOffstage();
}

/// 与 [Offstage] 的 element 一致：调试 / 测试遍历「在屏上的子树」时跳过预热位。
class _WarmOffstageElement extends SingleChildRenderObjectElement {
  _WarmOffstageElement(super.widget);

  @override
  void debugVisitOnstageChildren(ElementVisitor visitor) {}
}

class _RenderWarmOffstage extends RenderOffstage {
  _RenderWarmOffstage() : super(offstage: true);

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    final RenderBox? c = child;
    if (c != null) visitor(c);
  }

  @override
  Rect? describeSemanticsClip(RenderObject? child) => Rect.zero;

  @override
  Rect? describeApproximatePaintClip(RenderObject child) => Rect.zero;
}

class SrsNoBaseline extends SingleChildRenderObjectWidget {
  const SrsNoBaseline({super.key, required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderNoBaseline();
}

class _RenderNoBaseline extends RenderProxyBox {
  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) => null;

  @override
  double? computeDryBaseline(
    BoxConstraints constraints,
    TextBaseline baseline,
  ) => null;
}

/// 音调图：读音逐拍，高拍画上划线、降调处画一小段降调符、低拍不画（与模板脚本同一套规则，
/// 见 [srsPitchMoraMarks]）。
class SrsPitchGraph extends StatelessWidget {
  const SrsPitchGraph({
    super.key,
    required this.kana,
    required this.position,
    required this.categories,
    required this.style,
    required this.dark,
    required this.fallbackColor,
    this.showPosition = false,
  });

  final String kana;
  final int? position;
  final String categories;
  final TextStyle style;
  final bool dark;
  final Color fallbackColor;

  /// 在图的右上角画声调核序号角标（取自字段 PitchPosition，不推断）。
  final bool showPosition;

  @override
  Widget build(BuildContext context) {
    final List<String> morae = srsMorae(kana);
    final int? p = position;
    if (p == null) return Text(kana, style: style);
    final Color color = srsPitchColor(
      srsPitchType(p, morae.length, categories),
      dark: dark,
    );
    final List<SrsPitchMoraMark> marks = srsPitchMoraMarks(p, morae.length);
    Widget mora(String text, SrsPitchMoraMark mark) => CustomPaint(
      foregroundPainter: _SrsPitchMoraPainter(mark: mark, color: color),
      child: Padding(
        padding: const EdgeInsets.only(left: 1, right: 1, top: 4),
        child: Text(text, style: style),
      ),
    );
    final Widget graph = Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        for (int i = 0; i < marks.length; i++)
          mora(i < morae.length ? morae[i] : ' ', marks[i]),
      ],
    );
    return Semantics(
      label: '$kana [$p]',
      child: showPosition
          // 声调核序号：假名右上角的小号带圈数字（顶端对齐），颜色同这张图。
          ? Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                graph,
                const SizedBox(width: 2),
                ExcludeSemantics(child: _pitchBadge(p, color)),
              ],
            )
          : graph,
    );
  }

  Widget _pitchBadge(int p, Color color) {
    final double base = style.fontSize ?? 16;
    final double size = math.max(14, base * 0.62);
    return Container(
      key: const ValueKey<String>('srs-fushi-pitch-position'),
      constraints: BoxConstraints(minWidth: size, minHeight: size),
      padding: const EdgeInsets.symmetric(horizontal: 3),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        border: Border.all(color: color, width: 1),
        borderRadius: BorderRadius.circular(size / 2),
      ),
      child: Text(
        '$p',
        style: withFaceSafeWeight(
          style.copyWith(
            fontSize: math.max(9, base * 0.42),
            height: 1,
            color: color,
          ),
          FontWeight.w600,
        ),
      ),
    );
  }
}

/// 声调图里一拍的画法（与 Fushi 卡片模板脚本 `drawPitch` + styling.css `.fc-mora*`、
/// Yomitan 的文字式声调图同一套记法）：高拍画上划线；降调前最后一个高拍在右侧向下画
/// 一小段降调符；低拍**什么都不画**（反馈 kP5GJ0pahv：原生卡面给低拍画下划线，和导出到
/// Anki 的模板卡面不是一套图，平板型 / 中高型看起来像「上下框」完全读错）。尾高型在
/// 最后多一个 [tail] 拍，画一段虚线表示后接助词变低。
@immutable
class SrsPitchMoraMark {
  const SrsPitchMoraMark({
    required this.high,
    required this.drop,
    this.tail = false,
  });

  final bool high;
  final bool drop;
  final bool tail;

  @override
  bool operator ==(Object other) =>
      other is SrsPitchMoraMark &&
      other.high == high &&
      other.drop == drop &&
      other.tail == tail;

  @override
  int get hashCode => Object.hash(high, drop, tail);

  @override
  String toString() =>
      'SrsPitchMoraMark(high: $high, drop: $drop, tail: $tail)';
}

/// 声调号 [position]（0 = 平板，n = 第 n 拍后降）在 [moraCount] 拍读音上的逐拍画法；
/// 尾高型（position ≥ 拍数）多出一个尾拍。
List<SrsPitchMoraMark> srsPitchMoraMarks(int position, int moraCount) {
  final int p = position;
  return <SrsPitchMoraMark>[
    for (int i = 0; i < moraCount; i++)
      SrsPitchMoraMark(
        high: p == 0
            ? i > 0
            : p == 1
            ? i == 0
            : i > 0 && i < p,
        drop: p > 0 && i == p - 1,
      ),
    if (p > 0 && p >= moraCount)
      const SrsPitchMoraMark(high: false, drop: false, tail: true),
  ];
}

class _SrsPitchMoraPainter extends CustomPainter {
  const _SrsPitchMoraPainter({required this.mark, required this.color});

  final SrsPitchMoraMark mark;
  final Color color;

  static const double _stroke = 2;

  @override
  void paint(Canvas canvas, Size size) {
    final Paint paint = Paint()
      ..color = color
      ..strokeWidth = _stroke
      ..style = PaintingStyle.stroke;
    const double y = _stroke / 2;
    if (mark.high) {
      canvas.drawLine(const Offset(0, y), Offset(size.width, y), paint);
    }
    if (mark.drop) {
      final double x = size.width - _stroke / 2;
      canvas.drawLine(Offset(x, y), Offset(x, size.height * 0.45), paint);
    }
    if (mark.tail) {
      final double ty = size.height * 0.62;
      for (double x = 0; x < size.width; x += 4) {
        canvas.drawLine(
          Offset(x, ty),
          Offset(math.min(x + 2, size.width), ty),
          paint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_SrsPitchMoraPainter old) =>
      old.mark != mark || old.color != color;
}

class _Chip extends StatelessWidget {
  const _Chip({super.key, required this.text, required this.style});

  final String text;
  final _SrsCardStyle style;

  /// 设计系统标签（词频）：MD3 = M3E 小标签（圆角小件、淡底）；Apple = 空心胶囊
  /// （[FushiTag]）。声调核序号不用它，见 [SrsPitchGraph.showPosition]。
  @override
  Widget build(BuildContext context) => FushiTag(
    text: text,
    dense: true,
    backgroundColor: style.scheme.secondaryContainer,
    foregroundColor: style.scheme.onSecondaryContainer,
  );
}

class _MetaRow extends StatelessWidget {
  const _MetaRow({
    super.key,
    required this.label,
    required this.style,
    required this.child,
  });

  final String label;
  final _SrsCardStyle style;
  final Widget child;

  /// 与词条区同缩进（一个卡片内边距）：左栏的文字都落在卡片内容那条竖线上。
  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.symmetric(horizontal: style.pad),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          label,
          style: withFaceSafeWeight(
            style.text(style.tokens.label, color: style.muted, ui: true),
            FontWeight.w600,
          ),
        ),
        const SizedBox(height: 6),
        child,
      ],
    ),
  );
}

class _AudioButton extends StatelessWidget {
  const _AudioButton({
    super.key,
    required this.name,
    required this.style,
    required this.onPlay,
    this.large = false,
  });

  final String name;
  final _SrsCardStyle style;
  final Future<void> Function(String name) onPlay;
  final bool large;

  @override
  Widget build(BuildContext context) {
    if (name.isEmpty) return const SizedBox.shrink();
    return FushiIconButton(
      icon: FushiIcons.volumeUp,
      tooltip: t.play,
      size: large ? 32 : 22,
      backgroundColor: style.scheme.secondaryContainer,
      enabledColor: style.scheme.onSecondaryContainer,
      onTap: () => srsRunLogged('SrsFushiCardView.play', () => onPlay(name)),
    );
  }
}

// 铺满栏宽的比例范围 [kSrsPictureFillMinAspect] / [kSrsPictureFillMaxAspect] 与尺寸规则
// [srsCardMediaBoxSize] 在 srs_card_video_clip.dart（图片与视频片段共用）。

/// 铺满的图片最高占卡面视口高度的比例。
const double kSrsPictureFillMaxViewportFraction = 0.4;

/// 会动的图片格式（例句音频开播时从头重播，见 [SrsCardSentenceCompanion]）。
const Set<String> _kAnimatedImageExtensions = <String>{
  'gif',
  'webp',
  'avif',
  'apng',
};

/// [name] 可能是动图（按扩展名）。
@visibleForTesting
bool srsIsAnimatedImageName(String name) {
  final int dot = name.lastIndexOf('.');
  return dot >= 0 &&
      _kAnimatedImageExtensions.contains(name.substring(dot + 1).toLowerCase());
}

/// 媒体库里的图片：点按全屏查看。动图是例句音频的陪播画面（#7）：例句开播时从第一帧重播，
/// 画面与句子同步（视频制卡的动图封面与例句音频切自同一段字幕时间）。

/// 原生卡面图片的尺寸上限（[srsPictureLimits] 按「卡面图片大小」设置给出）。
typedef SrsPictureLimits = ({
  double maxHeight,
  bool fillWidth,
  double maxFillHeight,
});

/// Fushi 卡片图片（含视频片段）的尺寸上限，与 WebView 卡面的 [srsReviewImageSizeCss]
/// 读同一个设置。宽版式左栏与窄版式（手机）通栏同一套规则，栏宽由父级给。
///
/// - 原样：常见比例铺满栏宽（视口高于 520 时），怪比例 / 视频片段最高 220（矮视口
///   120）；铺满的图最高占视口的 [kSrsPictureFillMaxViewportFraction]。
/// - 适应宽度：任何视口都铺满栏宽，限高放宽到 360（矮视口 180）/ 视口的 55%。
/// - 放大：铺满栏宽，限高到视口的 [kSrsReviewLargeImageMaxVh]%。
@visibleForTesting
SrsPictureLimits srsPictureLimits(
  SrsReviewImageSize size, {
  required double viewport,
}) {
  final bool short = viewport <= 520;
  final double largeCap = viewport * kSrsReviewLargeImageMaxVh / 100;
  return (
    maxHeight: switch (size) {
      SrsReviewImageSize.original => short ? 120 : 220,
      SrsReviewImageSize.fitWidth => short ? 180 : 360,
      SrsReviewImageSize.large => largeCap,
    },
    fillWidth: size != SrsReviewImageSize.original || !short,
    maxFillHeight: switch (size) {
      SrsReviewImageSize.original =>
        viewport * kSrsPictureFillMaxViewportFraction,
      SrsReviewImageSize.fitWidth => viewport * 0.55,
      SrsReviewImageSize.large => largeCap,
    },
  );
}

/// 卡面图片控件：AVIF（制卡默认的动图格式）走 Rust 逐帧解码播放，其余按
/// [srsCardImageProvider]。来源无法显示时 null。
Widget? srsCardImageWidget(String src, SrsMediaStore? store, {BoxFit? fit}) {
  final File? avif = !src.startsWith('data:') && isAvifPath(src)
      ? store?.resolve(src)
      : null;
  if (avif != null) {
    return FushiAnimatedAvifImage(
      file: avif,
      fit: fit,
      errorBuilder: (_, _, _) => const SizedBox.shrink(),
    );
  }
  final ImageProvider<Object>? provider = srsCardImageProvider(src, store);
  if (provider == null) return null;
  return Image(
    image: provider,
    fit: fit,
    errorBuilder: (_, _, _) => const SizedBox.shrink(),
  );
}

/// 媒体库里的图片：点按全屏查看。
class _MediaImage extends ConsumerStatefulWidget {
  const _MediaImage({
    super.key,
    required this.name,
    required this.radius,
    required this.masked,
    this.maxHeight,
    this.fillWidth = false,
    this.maxFillHeight,
  });

  final String name;

  /// 卡面上打模糊；点按打开的全屏图不模糊。
  final bool masked;
  final double radius;
  final double? maxHeight;

  /// 常见比例时铺满父级宽度（按原比例定高）；怪比例退回 [maxHeight] 限高。
  final bool fillWidth;

  /// 铺满时的高度上限；按原比例超过它就封顶并居中裁切。null = 不封顶。
  final double? maxFillHeight;

  @override
  ConsumerState<_MediaImage> createState() => _MediaImageState();
}

class _MediaImageState extends ConsumerState<_MediaImage>
    implements SrsCardSentenceCompanion {
  ImageProvider<Object>? _provider;
  ImageStream? _stream;
  ImageStreamListener? _listener;

  /// 解码出的宽 / 高；未知（还没解码 / 失败）时 null。
  double? _aspect;

  /// 图片加载失败（本机没有这个文件——媒体还没同步过来——或解码失败）：画同尺寸的
  /// 「图片未同步」占位，而不是零尺寸空盒（那样与「卡本来没图」分不出来）。
  bool _failed = false;

  late final SrsCardVideoChannel _channel = ref.read(
    srsCardVideoChannelProvider,
  );

  /// 每次例句开播 +1：动图子树换 key 重建，从第一帧播起。
  int _restart = 0;

  /// 重播期间仍垫在底下的旧动图（key）：新实例解出首帧之前先留着旧画面，否则替换瞬间
  /// 整块变空、动图「闪一下」。新实例出帧后（[_layerReady]）撤掉。
  int? _prevRestart;

  @override
  void initState() {
    super.initState();
    _channel.attachCompanion(this);
  }

  @override
  void dispose() {
    _channel.detachCompanion(this);
    _unlisten();
    super.dispose();
  }

  /// 例句音频开播：动图回到第一帧。普通图片引擎的多帧解码器挂在图片缓存里，换 key 重建
  /// 拿到的仍是同一个（接着当前帧播），先把它逐出缓存；AVIF 由原生解码器按 key 重开。
  @override
  void sentenceStarted(String name) {
    if (!mounted || !srsIsAnimatedImageName(widget.name)) return;
    final ImageProvider<Object>? provider = _provider;
    if (provider != null && !isAvifPath(widget.name)) {
      unawaited(provider.evict());
    }
    setState(() {
      _prevRestart ??= _restart;
      _restart++;
    });
  }

  /// 第 [restart] 层已出首帧：是当前层就撤掉垫底的旧层。
  void _layerReady(int restart) {
    if (restart != _restart || _prevRestart == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && restart == _restart && _prevRestart != null) {
        setState(() => _prevRestart = null);
      }
    });
  }

  void _unlisten() {
    final ImageStreamListener? l = _listener;
    if (l != null) _stream?.removeListener(l);
    _stream = null;
    _listener = null;
  }

  String? _providerName;
  SrsMediaStore? _providerStore;

  /// 同一张图（名字 + 媒体库不变）只建一次 provider：`MemoryImage` 按字节数组身份判等，
  /// 每次 build 新建会让 Image 反复重载、尺寸监听反复重来。
  ImageProvider<Object>? _providerFor(SrsMediaStore? store) {
    if (_providerName != widget.name || !identical(_providerStore, store)) {
      _providerName = widget.name;
      _providerStore = store;
      _unlisten();
      _provider = srsCardImageProvider(widget.name, store);
      _aspect = null;
      _failed = false;
    }
    return _provider;
  }

  /// 解析图片：拿尺寸（铺满模式据此决定铺不铺满）、发现加载失败；同一 provider 只解析
  /// 一次（与 [Image] 共用图片缓存里的同一条流，不额外解码）。
  void _resolve(BuildContext context, ImageProvider<Object> provider) {
    if (_stream != null) return;
    final ImageStream stream = provider.resolve(
      createLocalImageConfiguration(context),
    );
    final ImageStreamListener listener = ImageStreamListener(
      (ImageInfo info, bool _) {
        final double w = info.image.width.toDouble();
        final double h = info.image.height.toDouble();
        info.dispose();
        if (!mounted || h <= 0) return;
        // 动图每帧都会回调：比例没变就不重建。
        final double aspect = w / h;
        if (aspect == _aspect && !_failed) return;
        setState(() {
          _aspect = aspect;
          _failed = false;
        });
      },
      onError: (Object _, StackTrace? _) {
        if (mounted && !_failed) setState(() => _failed = true);
      },
    );
    stream.addListener(listener);
    _stream = stream;
    _listener = listener;
  }

  @override
  Widget build(BuildContext context) {
    final double radius = widget.radius;
    final ImageProvider<Object>? provider = _providerFor(
      ref.watch(srsMediaStoreProvider).valueOrNull,
    );
    if (provider != null) _resolve(context, provider);
    if (provider != null && _failed) {
      return LayoutBuilder(
        builder: (BuildContext context, BoxConstraints c) =>
            SrsCardMediaMissing(
              key: const ValueKey<String>('srs-fushi-picture-missing'),
              kind: SrsCardMediaKind.image,
              size: srsCardMediaBoxSize(
                aspect: kSrsCardMediaFallbackAspect,
                maxWidth: c.maxWidth,
                maxHeight: widget.maxHeight ?? 220,
                fillWidth: widget.fillWidth,
                maxFillHeight: widget.maxFillHeight,
              ),
              radius: radius,
            ),
      );
    }
    final double? aspect = _aspect;
    final bool fill =
        widget.fillWidth &&
        aspect != null &&
        aspect >= kSrsPictureFillMinAspect &&
        aspect <= kSrsPictureFillMaxAspect;
    // AVIF（制卡默认的动图格式）：Rust 逐帧解码播放；静图同一个控件出首帧。尺寸仍由
    // [provider]（AVIF 时是原生首帧解码的 AvifFileImage）解析。
    final File? avif =
        !widget.name.startsWith('data:') && isAvifPath(widget.name)
        ? _providerStore?.resolve(widget.name)
        : null;
    Widget layer(int restart, BoxFit? fit, {required bool signal}) =>
        KeyedSubtree(
          key: ValueKey<int>(restart),
          child: avif != null
              ? FushiAnimatedAvifImage(
                  file: avif,
                  fit: fit,
                  onFirstFrame: signal ? () => _layerReady(restart) : null,
                  errorBuilder: (_, _, _) => const SizedBox.shrink(),
                )
              : Image(
                  image: provider!,
                  fit: fit,
                  gaplessPlayback: true,
                  frameBuilder: signal
                      ? (BuildContext _, Widget child, int? frame, bool _) {
                          if (frame != null) _layerReady(restart);
                          return child;
                        }
                      : null,
                  errorBuilder: (_, _, _) => const SizedBox.shrink(),
                ),
        );
    // 无论有没有垫底层都是同一个 Stack：各层以 key 在兄弟间对位，旧层从「独占」变成
    // 「垫底」、新层从「叠在上面」变成「独占」时元素与已解出的画面原样保留。若单层时直接
    // 返回 KeyedSubtree、双层时才包 Stack，父节点类型一变旧层就被卸载重建，垫底的只是又
    // 一个从零解码的新实例，闪空照旧。
    Widget picture({BoxFit? fit}) {
      final int? prev = _prevRestart;
      return Stack(
        fit: StackFit.passthrough,
        children: <Widget>[
          if (prev != null) layer(prev, fit, signal: false),
          layer(_restart, fit, signal: prev != null),
        ],
      );
    }

    final Widget image = provider == null
        ? const SizedBox.shrink()
        // 框与原图同比例；contain 保证取整误差下也不裁掉边。
        : picture(fit: fill ? BoxFit.contain : null);
    // 铺满与否同一棵树（只换约束）：比例解出来那一刻从「限高」切到「铺满」时不换父节点，
    // 画面层不被卸载重建（否则首帧要重新解码一次，动图从头再播）。
    final Widget box = ClipRRect(
      borderRadius: BorderRadius.all(Radius.circular(radius)),
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints c) => ConstrainedBox(
          constraints: fill
              // 铺满：按原比例定高；超过 [maxFillHeight] 就整张等比缩小到这个高度
              // （不裁切），靠左对齐卡片边缘。
              ? BoxConstraints.tight(
                  srsCardMediaBoxSize(
                    aspect: aspect,
                    maxWidth: c.maxWidth,
                    maxHeight: widget.maxHeight ?? 220,
                    fillWidth: true,
                    maxFillHeight: widget.maxFillHeight,
                  ),
                )
              : BoxConstraints(maxHeight: widget.maxHeight ?? 220),
          child: image,
        ),
      ),
    );
    if (provider == null) return box;
    return FushiPressScale(
      child: SrsImageActions(
        provider: provider,
        picture: () => picture(fit: BoxFit.contain),
        // 不遮时不套模糊层：恒套再切 blur 会从 0 过渡到 1，换到 NSFW 卡那一刻先露原图。
        child: widget.masked ? NsfwCoverBlur(blur: true, child: box) : box,
      ),
    );
  }
}

/// 卡面图片来源：媒体库文件名 → 文件；`data:image/<光栅格式>;base64` → 内存（样例卡用）。
/// SVG、远程 URL 与解析失败一律 null（原生侧不渲染，不报错）。
ImageProvider<Object>? srsCardImageProvider(String src, SrsMediaStore? store) {
  if (src.startsWith('data:')) {
    if (!src.startsWith('data:image/') || src.startsWith('data:image/svg')) {
      return null;
    }
    try {
      return MemoryImage(UriData.parse(src).contentAsBytes());
    } on FormatException {
      return null;
    }
  }
  if (src.contains('://')) return null;
  final File? file = store?.resolve(src);
  if (file == null) return null;
  // AVIF 统一走原生内核（同 resizedFileImage / BUG-3643）：不依赖各平台引擎 codec 是否带
  // AVIF；动图在这里只取首帧（全屏查看用），卡面上的动图播放见 FushiAnimatedAvifImage。
  return isAvifPath(file.path) ? AvifFileImage(file) : FileImage(file);
}

/// 背面卡面上「回到出处」入口的位置（每面只画一个，见 `_sourceJumpSlot`，unGQ8ykXGJ）。
enum _SrsSourceJumpSlot {
  /// 媒体素材左下角的胶囊（[SrsCardSourceJumpPill]）。
  mediaPill,

  /// 例句卡右侧的 ↩（[SrsCardSourceJumpButton]）。
  sentence,

  /// 词条行尾的 ↩（既没有媒体也没有例句卡的卡）。
  header,
}
