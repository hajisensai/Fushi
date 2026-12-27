/// 卡面外观（「Fushi 卡片」模板的可视化定制）：左 / 上是控件，右 / 下是**实时预览**。
///
/// 预览就是复习页的真实卡面组件（[srsCardFaceBuilderProvider]）渲染同一份模板：样例卡或
/// 用户自己的一张 Fushi 卡片，可切正面 / 背面、浅色 / 深色、手机 / 桌面宽度。改动立即写进
/// 偏好（[SrsCardAppearance]，按 profile），预览与复习页的卡面经 `__fushiSrsSetTheme` 原地换
/// 外观，不重跑卡片脚本——所以拖滑块时预览跟手。
///
/// 宽（≥ 840dp）：控件栏 400dp 在左、预览在右；窄：预览在上（约四成高）、控件在下滚动。
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_anki/fushi_anki_core.dart';
import 'package:fushi_core/fushi_core.dart' show SrsCardCacheRow;
import 'package:fushi_engine/srs/srs_builtin_template_restore.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_fushi_card_native_media.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/custom_fonts_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_builtin_template_restore_action.dart';
import 'package:fushi/src/pages/implementations/srs/srs_card_face.dart';
import 'package:fushi/src/pages/implementations/srs/srs_fushi_card_view.dart';
import 'package:fushi/src/pages/implementations/srs/srs_kanji_stroke_data_row.dart';
import 'package:fushi/src/reader/reader_settings.dart' show FontTarget;
import 'package:fushi/src/srs/srs_card_face_route.dart';
import 'package:fushi/src/srs/kanji_stroke_library.dart';
import 'package:fushi/src/srs/srs_card_appearance.dart';
import 'package:fushi/src/srs/srs_card_sample.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/srs/srs_web_inspector.dart';
import 'package:fushi/src/utils/adaptive/shell_style.dart'
    show shellRedesignActive;
import 'package:fushi/src/utils/components/fushi_followable_color_dialog.dart';
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/srs/srs_navigation.dart';

/// 自定义强调色的候选（色相环上均匀取，外加 Fushi 默认绿）。
const List<int> kSrsCardAccentSwatches = <int>[
  0xFF386A58,
  0xFF3F5F90,
  0xFF6750A4,
  0xFF8E4585,
  0xFFB3261E,
  0xFFB25E02,
  0xFF7D6A00,
  0xFF33691E,
  0xFF00696F,
  0xFF5D5F5F,
];

/// 「释义显示的词典」的选项（0 = 全部；对齐 Lapis 的 `{glossary-first-2}` / `-3}`）。
const List<int> kSrsCardGlossaryDictChoices = <int>[0, 2, 3];

/// 首行缩进的选项（字数，0 = 不缩进）。
const List<int> kSrsCardIndentChoices = <int>[0, 1, 2];

/// 预览里用哪张卡。
enum SrsCardPreviewSource { sample, mine }

/// 预览宽度：手机（390 CSS px，单栏）/ 桌面（1100，双栏）。
enum SrsCardPreviewWidth { phone, desktop }

/// 宽屏两栏布局的断点（逻辑像素）。
const double kSrsCardAppearanceWideBreakpoint = 840;

/// 手机预览的卡面宽度上限（逻辑像素）。
const double kSrsCardPreviewPhoneWidth = 390;

/// 桌面版式需要的最小排版宽度（CSS px）：预览区比它窄时用页面内 zoom 缩到这个宽度排版。
const double kSrsCardPreviewDesktopMinWidth = 760;

/// 桌面版式在窄预览区里模拟的视口宽度（CSS px）。
const double kSrsCardPreviewDesktopViewport = 1100;

/// 预览框：卡面宽度、左边距（已对齐到整设备像素）、强制版式与页面内 zoom。
class SrsCardPreviewFrame {
  const SrsCardPreviewFrame({
    required this.width,
    required this.left,
    required this.layout,
    this.pageZoom,
  });

  final double width;
  final double left;
  final SrsCardLayout layout;
  final double? pageZoom;
}

/// 按预览档位与可用宽度算预览框（纯函数，测试直接调）。
SrsCardPreviewFrame srsCardPreviewFrame(
  SrsCardPreviewWidth w, {
  required double availableWidth,
  required double devicePixelRatio,
}) {
  double snap(double v) =>
      (v * devicePixelRatio).floorToDouble() / devicePixelRatio;
  if (w == SrsCardPreviewWidth.phone) {
    final double width = snap(
      availableWidth < kSrsCardPreviewPhoneWidth
          ? availableWidth
          : kSrsCardPreviewPhoneWidth,
    );
    return SrsCardPreviewFrame(
      width: width,
      left: snap((availableWidth - width) / 2),
      layout: SrsCardLayout.narrow,
    );
  }
  final double width = snap(availableWidth);
  return SrsCardPreviewFrame(
    width: width,
    left: 0,
    layout: SrsCardLayout.wide,
    pageZoom: width < kSrsCardPreviewDesktopMinWidth
        ? width / kSrsCardPreviewDesktopViewport
        : null,
  );
}

/// 打开卡面外观页（复习页 ⋯、笔记类型管理页 Fushi 卡片那一行共用）。
Future<void> openSrsCardAppearancePage(BuildContext context) =>
    srsPushPage<void>(context, (_) => const SrsCardAppearancePage());

class SrsCardAppearancePage extends ConsumerStatefulWidget {
  const SrsCardAppearancePage({super.key});

  @override
  ConsumerState<SrsCardAppearancePage> createState() =>
      _SrsCardAppearancePageState();
}

class _SrsCardAppearancePageState extends ConsumerState<SrsCardAppearancePage> {
  bool _answer = true;
  bool _previewCollapsed = false;
  bool? _dark;
  SrsCardPreviewWidth? _width;
  SrsCardPreviewSource _source = SrsCardPreviewSource.sample;

  AnkiRenderedCard? _sample;
  String _css = FushiCardNoteType.template.css;

  /// 样例卡（用户当前的 Fushi 卡片模板 + 样例字段）能原生画时的混合渲染内容；与复习页同一
  /// 判据（[srsFushiCardNative] + [srsCardFaceRoute]）。null = 还没读到用户模板（按内置模板）
  /// 或走整面 WebView（原因见 [_sampleFallback]）。
  SrsFushiCardNative? _sampleNativeCard;

  /// 样例卡走整面 WebView 的原因；null = 走原生（复习卡同样走原生，外观选项生效）。
  SrsCardNativeFallback? _sampleFallback;

  bool get _sampleNative => _sampleFallback == null;

  /// 读到的库与 Fushi 卡片笔记类型（「恢复内置模板」入口用）。
  SrsCollection? _store;
  SrsNoteTypeView? _fushiType;
  final String _sampleDefinitions =
      _renderSample(
        FushiCardNoteType.template.front,
        kFushiCardDefinitionsTemplate,
      )?.answer ??
      '';
  SrsRenderedCard? _mine;

  @override
  void initState() {
    super.initState();
    _sample = _renderSample(
      FushiCardNoteType.template.front,
      FushiCardNoteType.template.back,
    );
    unawaited(_loadCards());
  }

  static AnkiRenderedCard? _renderSample(String front, String back) {
    try {
      return renderAnkiCard(
        questionTemplate: front,
        answerTemplate: back,
        noteFields: srsSampleCardFields(),
        cardOrd: 0,
        isCloze: false,
      );
    } on AnkiTemplateError {
      return null;
    }
  }

  /// 用户当前的 Fushi 卡片模板（可能改过 CSS / 模板）渲染样例，再找一张用户自己的卡。
  Future<void> _loadCards() async {
    try {
      final SrsCollection? store = await readSrsCollection(ref);
      if (store == null) return;
      final SrsNoteTypeView? type = await store.noteType(
        store.fushiCardNoteTypeId,
      );
      if (type != null && type.templates.isNotEmpty) {
        final Map<String, String> idToName = <String, String>{
          for (final SrsFieldDef f in type.fields) f.id: f.name,
        };
        final SrsTemplateDef tpl = type.templates.first;
        final String front = templateIdsToNames(tpl.front, idToName);
        final String back = templateIdsToNames(tpl.back, idToName);
        final AnkiRenderedCard? sample = _renderSample(front, back);
        if (mounted && sample != null) {
          final ({SrsFushiCardNative? native, SrsCardNativeFallback? fallback})
          route = _sampleRouteOf(type, front, back);
          setState(() {
            _store = store;
            _fushiType = type;
            _sample = sample;
            _css = type.css;
            _sampleNativeCard = route.native;
            _sampleFallback = route.fallback;
          });
        }
      }
      SrsRenderedCard? mine;
      for (final String noteId in await store.noteIdsOfType(
        store.fushiCardNoteTypeId,
      )) {
        for (final SrsCardCacheRow c in await store.cardsOfNote(noteId)) {
          if (c.hidden) continue;
          mine = await store.renderCard(c.id);
          if (mine != null) break;
        }
        if (mine != null) break;
      }
      if (mounted && mine != null) setState(() => _mine = mine);
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('SrsCardAppearance.load', e, stack);
    }
  }

  /// 样例卡按用户当前的模板 [front] / [back]（名字形式）与样式走哪种卡面：与复习页同一判据。
  ({SrsFushiCardNative? native, SrsCardNativeFallback? fallback})
  _sampleRouteOf(SrsNoteTypeView type, String front, String back) {
    final Map<String, String> fields = srsSampleCardFields();
    final SrsFushiCardNativeProbe probe = srsFushiCardNative(
      builtinKey: type.builtinKey,
      front: front,
      back: back,
      css: type.css,
      fieldsByName: fields,
      cardOrd: 0,
    );
    final SrsFushiCardNative? native = probe.native;
    final SrsCardFaceRoute route = srsCardFaceRoute(
      SrsRenderedCard(
        question: '',
        answer: '',
        css: native?.css ?? type.css,
        isEmpty: false,
        fields: fields,
        fushiCardDefinitions: native?.definitions,
        fushiCardFront: native?.front ?? const <FushiCardItem>[],
        fushiCardBack: native?.back ?? const <FushiCardItem>[],
        nativeFallback: probe.fallback,
      ),
      fushiCard: true,
      languageCode: ref.read(appProvider).defaultContentLanguage,
    );
    return route is SrsCardFaceWeb
        ? (native: null, fallback: route.fallback)
        : (native: native, fallback: null);
  }

  SrsCardAppearance get _appearance => ref.watch(srsCardAppearanceProvider);

  void _set(SrsCardAppearance a) {
    final AppModel app = ref.read(appProvider);
    srsRunLogged(
      'SrsCardAppearance.save',
      () => app.prefsRepo.setSrsCardAppearance(a),
    );
  }

  // ---------------------------------------------------------------- 字体

  /// 卡面字体链的摘要（字体库「复习卡片」用途里启用的字体，按顺序）。
  String _fontSummary(List<Map<String, dynamic>> fonts) {
    final List<String> names = <String>[
      for (final Map<String, dynamic> f in fonts)
        if ((f['enabled'] as bool? ?? true) && f['name'] is String)
          f['name'] as String,
    ];
    return names.isEmpty
        ? t.srs_card_appearance_font_default
        : names.join(' · ');
  }

  /// 卡面字体走统一字体库：已有字体、推荐下载、URL / 文件导入、系统字体、用途徽章都在那里。
  Future<void> _openFontLibrary() => srsPushPage<void>(
    context,
    (_) => const CustomFontsPage(target: FontTarget.srsCard),
  );

  // ---------------------------------------------------------------- 页面

  @override
  Widget build(BuildContext context) {
    final bool masthead = shellRedesignActive(context);
    return FushiPageScaffold(
      title: t.srs_card_appearance_title,
      masthead: true,
      header: _buildTopBar(context),
      actions: masthead
          ? <Widget>[
              FushiIconButton(
                key: _resetItem.key,
                icon: _resetItem.icon,
                tooltip: _resetItem.label,
                onTap: _resetItem.onPressed,
              ),
            ]
          : const <Widget>[],
      body: Builder(builder: _buildBody),
    );
  }

  FushiToolbarItem get _resetItem => FushiToolbarItem(
    key: const ValueKey<String>('srs-card-appearance-reset'),
    icon: FushiIcons.refresh,
    label: t.srs_card_appearance_reset,
    onPressed: () => _set(const SrsCardAppearance()),
  );

  Widget _buildTopBar(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        tokens.spacing.page,
        tokens.spacing.gap,
        tokens.spacing.page,
        tokens.spacing.gap,
      ),
      child: FushiFloatingTopBar(
        title: t.srs_card_appearance_title,
        leading: fushiRouteBackLeading(context),
        actions: <List<FushiToolbarItem>>[
          <FushiToolbarItem>[_resetItem],
        ],
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final double top = tokens.spacing.gap + MediaQuery.paddingOf(context).top;
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints c) {
        final bool wide = c.maxWidth >= kSrsCardAppearanceWideBreakpoint;
        final SrsCardPreviewWidth width =
            _width ??
            (wide ? SrsCardPreviewWidth.desktop : SrsCardPreviewWidth.phone);
        if (wide) {
          return Padding(
            padding: EdgeInsets.only(top: top),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                SizedBox(width: 400, child: _keepHeader(_controls(context))),
                Expanded(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      0,
                      0,
                      tokens.spacing.page,
                      tokens.spacing.page,
                    ),
                    child: _preview(context, width),
                  ),
                ),
              ],
            ),
          );
        }
        // 窄屏：预览在上、控件在下。预览高度取可用高度的 36%，夹在 [200, 340]：
        // 矮屏少占、高屏也不超过上限，控件区始终至少留六成以上；预览工具条右端可整块
        // 收起（收起时连 WebView 一起卸掉，只留工具条）。
        final double previewHeight = (c.maxHeight * 0.36).clamp(200.0, 340.0);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Padding(
              padding: EdgeInsets.fromLTRB(
                tokens.spacing.page,
                top,
                tokens.spacing.page,
                tokens.spacing.gap,
              ),
              child: _previewCollapsed
                  ? _previewToolbar(context, width, collapsible: true)
                  : SizedBox(
                      height: previewHeight,
                      child: _preview(context, width, collapsible: true),
                    ),
            ),
            Expanded(child: _keepHeader(_controls(context))),
          ],
        );
      },
    );
  }

  /// 控件列表的滚动不往上冒：页面顶栏不随滚动隐藏（这页的预览钉在顶栏下方，顶栏一藏
  /// 就在预览上方留出一条空白）。
  Widget _keepHeader(Widget child) => NotificationListener<ScrollNotification>(
    onNotification: (ScrollNotification _) => true,
    child: child,
  );

  // ---------------------------------------------------------------- 预览

  Widget _preview(
    BuildContext context,
    SrsCardPreviewWidth width, {
    bool collapsible = false,
  }) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ThemeData base = Theme.of(context);
    final bool dark = _dark ?? base.brightness == Brightness.dark;
    final Brightness want = dark ? Brightness.dark : Brightness.light;
    final ThemeData previewTheme = base.brightness == want
        ? base
        : base.copyWith(
            brightness: want,
            colorScheme: ColorScheme.fromSeed(
              seedColor: base.colorScheme.primary,
              brightness: want,
            ),
          );
    final SrsCardFaceBuilder faceBuilder = ref.watch(
      srsCardFaceBuilderProvider,
    );
    final bool mine = _source == SrsCardPreviewSource.mine && _mine != null;
    final String body = mine
        ? (_answer ? _mine!.answer : _mine!.question)
        : (_answer ? _sample?.answer : _sample?.question) ?? '';
    final String css = mine ? _mine!.css : (_sampleNativeCard?.css ?? _css);
    final String language = ref.read(appProvider).defaultContentLanguage;
    final SrsCardFace face = SrsCardFace(
      cardId: 'appearance-preview-${mine ? 'mine' : 'sample'}',
      showingAnswer: _answer,
      bodyHtml: body,
      css: css,
      languageCode: language.isEmpty ? 'ja' : language,
      onBridgeKey: (String token) {
        if (token == 'Space' || token == 'Enter') {
          setState(() => _answer = !_answer);
        }
      },
      bridgeKeys: kSrsBrowseBridgeKeys,
      fushiCard: true,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: tokens.spacing.gap,
      children: <Widget>[
        _previewToolbar(context, width, collapsible: collapsible),
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(tokens.radii.group),
            child: ColoredBox(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
              child: LayoutBuilder(
                builder: (BuildContext context, BoxConstraints c) {
                  final SrsCardPreviewFrame frame = srsCardPreviewFrame(
                    width,
                    availableWidth: c.maxWidth,
                    devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
                  );
                  // 卡面 WebView 一律 1:1 设备像素渲染：不在 Flutter 侧缩放平台视图（缩放的是
                  // 已栅格化的纹理，文字必糊）；位置对齐到整设备像素（亚像素偏移同样会让纹理
                  // 采样发虚）。「手机 / 桌面」由宿主类名强制版式，桌面版式在窄预览区里用页面内
                  // CSS zoom 按缩小后的尺寸重排重绘。
                  return Padding(
                    padding: EdgeInsets.only(left: frame.left),
                    child: Align(
                      alignment: Alignment.topLeft,
                      child: SizedBox(
                        key: const ValueKey<String>('srs-card-preview-frame'),
                        width: frame.width,
                        height: c.maxHeight,
                        child: Theme(
                          data: previewTheme,
                          child: ColoredBox(
                            color: srsCardColorScheme(
                              _appearance,
                              previewTheme.colorScheme,
                            ).surface,
                            child: _faceView(
                              context,
                              face.withLayout(
                                frame.layout,
                                pageZoom: frame.pageZoom,
                              ),
                              faceBuilder,
                              mine: mine,
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// 预览卡面：区块布局认得出的 Fushi 卡片与复习页同样走原生混合渲染，否则整面 WebView。
  Widget _faceView(
    BuildContext context,
    SrsCardFace face,
    SrsCardFaceBuilder faceBuilder, {
    required bool mine,
  }) {
    // 我的卡与样例卡都与复习页同一判据（[srsCardFaceRoute]：区块布局认得出、媒体与自定义区块
    // 原生画得全）。
    final String? defs = mine
        ? (srsCardFaceRoute(
                    _mine!,
                    fushiCard: true,
                    languageCode: ref.read(appProvider).defaultContentLanguage,
                  )
                  is SrsCardFaceFushiNative
              ? _mine!.fushiCardDefinitions
              : null)
        : (_sampleNative
              ? (_sampleNativeCard?.definitions ?? _sampleDefinitions)
              : null);
    if (defs == null) return faceBuilder(context, face);
    return SrsFushiCardView(
      key: const ValueKey<String>('srs-card-preview-native'),
      face: face,
      front: mine ? _mine!.fushiCardFront : _sampleNativeCard?.front,
      back: mine ? _mine!.fushiCardBack : _sampleNativeCard?.back,
      fields: mine ? _mine!.fields : srsSampleCardFields(),
      definitionsHtml: defs,
      nsfw: mine && _mine!.nsfw,
    );
  }

  /// 预览工具条：正反面、深浅色、手机 / 桌面、样例 / 我的卡；[collapsible] 时末尾带
  /// 收起 / 展开预览的按钮（窄屏）。
  Widget _previewToolbar(
    BuildContext context,
    SrsCardPreviewWidth width, {
    bool collapsible = false,
  }) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final bool dark = _dark ?? Theme.of(context).brightness == Brightness.dark;
    return Wrap(
      spacing: tokens.spacing.gap,
      runSpacing: tokens.spacing.gap / 2,
      alignment: WrapAlignment.center,
      children: <Widget>[
        FushiSegmentedButton<bool>(
          key: const ValueKey<String>('srs-card-preview-side'),
          showSelectedIcon: false,
          segments: <ButtonSegment<bool>>[
            ButtonSegment<bool>(
              value: false,
              label: Text(t.srs_card_appearance_preview_front),
            ),
            ButtonSegment<bool>(
              value: true,
              label: Text(t.srs_card_appearance_preview_back),
            ),
          ],
          selected: <bool>{_answer},
          onSelectionChanged: (Set<bool> s) =>
              setState(() => _answer = s.first),
        ),
        FushiSegmentedButton<bool>(
          key: const ValueKey<String>('srs-card-preview-brightness'),
          showSelectedIcon: false,
          segments: <ButtonSegment<bool>>[
            ButtonSegment<bool>(
              value: false,
              icon: const Icon(FushiIcons.lightMode),
              tooltip: t.srs_card_appearance_preview_light,
            ),
            ButtonSegment<bool>(
              value: true,
              icon: const Icon(FushiIcons.darkMode),
              tooltip: t.srs_card_appearance_preview_dark,
            ),
          ],
          selected: <bool>{dark},
          onSelectionChanged: (Set<bool> s) => setState(() => _dark = s.first),
        ),
        FushiSegmentedButton<SrsCardPreviewWidth>(
          key: const ValueKey<String>('srs-card-preview-width'),
          showSelectedIcon: false,
          segments: <ButtonSegment<SrsCardPreviewWidth>>[
            ButtonSegment<SrsCardPreviewWidth>(
              value: SrsCardPreviewWidth.phone,
              icon: const Icon(FushiIcons.phone),
              tooltip: t.srs_card_appearance_preview_phone,
            ),
            ButtonSegment<SrsCardPreviewWidth>(
              value: SrsCardPreviewWidth.desktop,
              icon: const Icon(FushiIcons.laptop),
              tooltip: t.srs_card_appearance_preview_desktop,
            ),
          ],
          selected: <SrsCardPreviewWidth>{width},
          onSelectionChanged: (Set<SrsCardPreviewWidth> s) =>
              setState(() => _width = s.first),
        ),
        if (_mine != null)
          FushiSegmentedButton<SrsCardPreviewSource>(
            key: const ValueKey<String>('srs-card-preview-source'),
            showSelectedIcon: false,
            segments: <ButtonSegment<SrsCardPreviewSource>>[
              ButtonSegment<SrsCardPreviewSource>(
                value: SrsCardPreviewSource.sample,
                label: Text(t.srs_card_appearance_preview_sample),
              ),
              ButtonSegment<SrsCardPreviewSource>(
                value: SrsCardPreviewSource.mine,
                label: Text(t.srs_card_appearance_preview_mine),
              ),
            ],
            selected: <SrsCardPreviewSource>{_source},
            onSelectionChanged: (Set<SrsCardPreviewSource> s) =>
                setState(() => _source = s.first),
          ),
        if (collapsible)
          FushiIconButton(
            key: const ValueKey<String>('srs-card-preview-collapse'),
            icon: _previewCollapsed
                ? FushiIcons.expandMore
                : FushiIcons.expandLess,
            tooltip: t.srs_note_types_preview,
            onTap: () => setState(() => _previewCollapsed = !_previewCollapsed),
          ),
      ],
    );
  }

  // ---------------------------------------------------------------- 控件

  /// Fushi 卡片的模板 / 样式与内置版本不一致：复习卡退回整面网页渲染，下面的原生外观选项不生效。明说出来，
  /// 能恢复时给出「恢复内置模板」（以前只悄悄切了预览，用户调开关看不到任何变化）。
  Widget _nativeOffNotice(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final SrsCollection? store = _store;
    final SrsNoteTypeView? type = _fushiType;
    final SrsCardNativeFallback? fallback = _sampleFallback;
    // 样式 / 模板类原因才给「恢复内置模板」（媒体、区块的原因恢复模板解决不了）。
    final bool templateCause = switch (fallback?.code) {
      SrsCardNativeFallbackCode.cssModified ||
      SrsCardNativeFallbackCode.frontTemplate ||
      SrsCardNativeFallbackCode.backTemplate => true,
      _ => false,
    };
    final bool restorable =
        templateCause &&
        store != null &&
        type != null &&
        store.builtinTemplatesModified(type);
    return AdaptiveSettingsSection(
      key: const ValueKey<String>('srs-card-native-off'),
      children: <Widget>[
        Padding(
          padding: EdgeInsets.all(tokens.spacing.card),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  FushiIcon(
                    FushiIcons.warning,
                    size: 20,
                    color: Theme.of(context).colorScheme.error,
                  ),
                  SizedBox(width: tokens.spacing.gap),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Text(
                          t.srs_card_appearance_native_off_hint,
                          style: context.fushiType.bodyMedium,
                        ),
                        if (fallback != null) ...<Widget>[
                          SizedBox(height: tokens.spacing.gap / 2),
                          Text(
                            srsCardNativeFallbackText(fallback),
                            key: const ValueKey<String>(
                              'srs-card-native-off-reason',
                            ),
                            style: context.fushiType.bodyMedium,
                          ),
                          if (fallback.detail.isNotEmpty &&
                              fallback.code != SrsCardNativeFallbackCode.block)
                            Text(
                              fallback.detail,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: context.fushiType.bodySmall.copyWith(
                                color: Theme.of(
                                  context,
                                ).colorScheme.onSurfaceVariant,
                              ),
                            ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
              if (restorable) ...<Widget>[
                SizedBox(height: tokens.spacing.gap),
                FushiFilledButton.tonalIcon(
                  key: const ValueKey<String>('srs-card-restore-builtin'),
                  onPressed: () => srsRunLogged(
                    'SrsCardAppearance.restoreBuiltin',
                    () => confirmAndRestoreBuiltinTemplates(
                      context,
                      store: store,
                      noteTypeId: type.id,
                      onChanged: () {
                        if (mounted) unawaited(_loadCards());
                      },
                    ),
                  ),
                  icon: const FushiIcon(FushiIcons.refresh),
                  label: Text(t.srs_note_types_builtin_restore),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _controls(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final SrsCardAppearance a = _appearance;
    String pct(double v) => '${(v * 100).round()}%';
    final List<Widget> sections = <Widget>[
      if (!_sampleNative) _nativeOffNotice(context),
      // 其它卡片类型（Anki 导入牌组、Lapis、自建）的设计系统样式覆盖：下面各节只管 Fushi 卡片，
      // 这一项管其余全部卡片，放最前面。
      AdaptiveSettingsSection(
        title: t.srs_card_appearance_section_other,
        children: <Widget>[
          AdaptiveSettingsSwitchRow(
            key: const ValueKey<String>('srs-card-design-skin'),
            title: t.srs_card_appearance_design_skin,
            subtitle: t.srs_card_appearance_design_skin_hint,
            value: a.designSkin,
            onChanged: (bool v) => _set(a.copyWith(designSkin: v)),
          ),
          if (srsWebInspectorSupported)
            AdaptiveSettingsSwitchRow(
              key: const ValueKey<String>('srs-web-inspector'),
              title: t.srs_web_inspector_title,
              subtitle: t.srs_web_inspector_hint,
              value: ref.watch(srsWebInspectorProvider),
              onChanged: ref.read(srsWebInspectorProvider.notifier).setEnabled,
            ),
        ],
      ),
      AdaptiveSettingsSection(
        title: t.srs_card_appearance_section_fonts,
        children: <Widget>[
          AdaptiveSettingsNavigationRow(
            key: const ValueKey<String>('srs-card-font-library'),
            title: t.srs_card_appearance_font,
            subtitle:
                '${_fontSummary(ref.watch(srsCardFontsProvider))}\n'
                '${t.srs_card_appearance_font_hint}',
            icon: FushiIcons.font,
            onTap: () =>
                srsRunLogged('SrsCardAppearance.fonts', _openFontLibrary),
          ),
        ],
      ),
      AdaptiveSettingsSection(
        title: t.srs_card_appearance_section_text,
        children: <Widget>[
          AdaptiveSettingsSliderRow(
            key: const ValueKey<String>('srs-card-text-scale'),
            title: t.srs_card_appearance_text_size,
            readout: pct(a.textScale),
            value: a.textScale,
            min: SrsCardAppearance.minTextScale,
            max: SrsCardAppearance.maxTextScale,
            divisions: 11,
            onChanged: (double v) => _set(a.copyWith(textScale: v)),
          ),
          AdaptiveSettingsSliderRow(
            key: const ValueKey<String>('srs-card-term-scale'),
            title: t.srs_card_appearance_term_size,
            readout: pct(a.termScale),
            value: a.termScale,
            min: SrsCardAppearance.minTermScale,
            max: SrsCardAppearance.maxTermScale,
            divisions: 12,
            onChanged: (double v) => _set(a.copyWith(termScale: v)),
          ),
          AdaptiveSettingsSliderRow(
            key: const ValueKey<String>('srs-card-line-spacing'),
            title: t.srs_card_appearance_line_spacing,
            readout: pct(a.lineSpacing),
            value: a.lineSpacing,
            min: SrsCardAppearance.minLineSpacing,
            max: SrsCardAppearance.maxLineSpacing,
            divisions: 9,
            onChanged: (double v) => _set(a.copyWith(lineSpacing: v)),
          ),
          // 正反面字号分开：关 = 上面两项正反面共用（旧行为）。
          AdaptiveSettingsSwitchRow(
            key: const ValueKey<String>('srs-card-separate-front-size'),
            title: t.srs_card_appearance_separate_front_size,
            subtitle: t.srs_card_appearance_separate_front_size_hint,
            value: a.separateFrontSize,
            onChanged: (bool v) => _set(
              a.copyWith(
                separateFrontSize: v,
                // 打开时从当前共用值起步，预览不跳变。
                frontTextScale: v ? a.textScale : null,
                frontTermScale: v ? a.termScale : null,
              ),
            ),
          ),
          if (a.separateFrontSize) ...<Widget>[
            AdaptiveSettingsSliderRow(
              key: const ValueKey<String>('srs-card-front-text-scale'),
              title: t.srs_card_appearance_front_text_size,
              readout: pct(a.frontTextScale),
              value: a.frontTextScale,
              min: SrsCardAppearance.minTextScale,
              max: SrsCardAppearance.maxTextScale,
              divisions: 11,
              onChanged: (double v) => _set(a.copyWith(frontTextScale: v)),
            ),
            AdaptiveSettingsSliderRow(
              key: const ValueKey<String>('srs-card-front-term-scale'),
              title: t.srs_card_appearance_front_term_size,
              readout: pct(a.frontTermScale),
              value: a.frontTermScale,
              min: SrsCardAppearance.minTermScale,
              max: SrsCardAppearance.maxTermScale,
              divisions: 12,
              onChanged: (double v) => _set(a.copyWith(frontTermScale: v)),
            ),
          ],
          _alignRow(
            'sentence-align',
            t.srs_card_appearance_sentence_align,
            a.sentenceAlign,
            (SrsCardTextAlign v) => a.copyWith(sentenceAlign: v),
          ),
          _indentRow(
            'sentence-indent',
            t.srs_card_appearance_sentence_indent,
            a.sentenceIndent,
            (int v) => a.copyWith(sentenceIndent: v),
          ),
          _alignRow(
            'glossary-align',
            t.srs_card_appearance_glossary_align,
            a.glossaryAlign,
            (SrsCardTextAlign v) => a.copyWith(glossaryAlign: v),
          ),
          _indentRow(
            'glossary-indent',
            t.srs_card_appearance_glossary_indent,
            a.glossaryIndent,
            (int v) => a.copyWith(glossaryIndent: v),
          ),
        ],
      ),
      AdaptiveSettingsSection(
        title: t.srs_card_appearance_section_color,
        children: <Widget>[
          AdaptiveSettingsSegmentedRow<SrsCardColorSource>(
            key: const ValueKey<String>('srs-card-color-source'),
            title: t.srs_card_appearance_section_color,
            selected: a.colorSource,
            segments: <ButtonSegment<SrsCardColorSource>>[
              ButtonSegment<SrsCardColorSource>(
                value: SrsCardColorSource.app,
                label: Text(t.srs_card_appearance_color_app),
              ),
              ButtonSegment<SrsCardColorSource>(
                value: SrsCardColorSource.custom,
                label: Text(t.srs_card_appearance_color_custom),
              ),
            ],
            onChanged: (SrsCardColorSource v) =>
                _set(a.copyWith(colorSource: v)),
          ),
          if (a.colorSource == SrsCardColorSource.custom)
            Padding(
              padding: EdgeInsets.all(tokens.spacing.card),
              child: Wrap(
                spacing: tokens.spacing.gap,
                runSpacing: tokens.spacing.gap,
                children: <Widget>[
                  for (final int argb in kSrsCardAccentSwatches)
                    _Swatch(
                      key: ValueKey<String>('srs-card-accent-$argb'),
                      color: Color(argb),
                      selected: a.customAccent == argb,
                      onTap: () => _set(a.copyWith(customAccent: argb)),
                    ),
                ],
              ),
            ),
          _rubyColorRow(context, a),
          AdaptiveSettingsSwitchRow(
            key: const ValueKey<String>('srs-card-dict-unified'),
            title: t.srs_card_appearance_dict_unified,
            subtitle: t.srs_card_appearance_dict_unified_hint,
            value: a.dictUnified,
            onChanged: (bool v) => _set(a.copyWith(dictUnified: v)),
          ),
        ],
      ),
      AdaptiveSettingsSection(
        title: t.srs_card_appearance_section_layout,
        children: <Widget>[
          AdaptiveSettingsSegmentedRow<SrsCardDensity>(
            key: const ValueKey<String>('srs-card-density'),
            title: t.srs_card_appearance_density,
            selected: a.density,
            segments: <ButtonSegment<SrsCardDensity>>[
              ButtonSegment<SrsCardDensity>(
                value: SrsCardDensity.compact,
                label: Text(t.srs_card_appearance_density_compact),
              ),
              ButtonSegment<SrsCardDensity>(
                value: SrsCardDensity.standard,
                label: Text(t.srs_card_appearance_density_standard),
              ),
              ButtonSegment<SrsCardDensity>(
                value: SrsCardDensity.comfortable,
                label: Text(t.srs_card_appearance_density_comfortable),
              ),
            ],
            onChanged: (SrsCardDensity v) => _set(a.copyWith(density: v)),
          ),
        ],
      ),
      AdaptiveSettingsSection(
        title: t.srs_card_appearance_section_content,
        children: <Widget>[
          _switch(
            'show-picture',
            t.srs_card_appearance_show_picture,
            a.showPicture,
            (bool v) => a.copyWith(showPicture: v),
          ),
          _switch(
            'show-translation',
            t.srs_card_appearance_show_translation,
            a.showTranslation,
            (bool v) => a.copyWith(showTranslation: v),
          ),
          if (a.showTranslation)
            _switch(
              'blur-translation',
              t.srs_card_appearance_blur_translation,
              a.blurTranslation,
              (bool v) => a.copyWith(blurTranslation: v),
              // 模板卡面只认 Fushi 卡片模板的 `.fc-translation`（srs_card_translation_blur.dart）。
              subtitle: t.srs_card_appearance_blur_translation_desc,
            ),
          _switch(
            'show-frequency',
            t.srs_card_appearance_show_frequency,
            a.showFrequency,
            (bool v) => a.copyWith(showFrequency: v),
          ),
          _switch(
            'show-source',
            t.srs_card_appearance_show_source,
            a.showSource,
            (bool v) => a.copyWith(showSource: v),
          ),
          // 汉字笔顺（拍板台 MrB2IVwbj_）：打开时按需下载一次 KanjiVG 数据，下面一行看进度。
          _switch(
            'kanji-strokes',
            t.srs_card_appearance_kanji_strokes,
            a.kanjiStrokeOrder,
            (bool v) {
              if (v) ref.read(kanjiStrokeLibraryProvider).ensureInBackground();
              return a.copyWith(kanjiStrokeOrder: v);
            },
            subtitle: t.srs_card_appearance_kanji_strokes_hint,
          ),
          if (a.kanjiStrokeOrder) const SrsKanjiStrokeDataRow(),
          // 释义只显示前 N 本词典（对齐 Lapis {glossary-first-N}）：只改显示，旧卡同样生效。
          AdaptiveSettingsSegmentedRow<int>(
            key: const ValueKey<String>('srs-card-glossary-dicts'),
            title: t.srs_card_appearance_glossary_dicts,
            subtitle: t.srs_card_appearance_glossary_dicts_hint,
            selected: kSrsCardGlossaryDictChoices.contains(a.glossaryDictLimit)
                ? a.glossaryDictLimit
                : 0,
            segments: <ButtonSegment<int>>[
              for (final int n in kSrsCardGlossaryDictChoices)
                ButtonSegment<int>(
                  value: n,
                  label: Text(
                    n == 0
                        ? t.srs_card_appearance_glossary_dicts_all
                        : t.srs_card_appearance_glossary_dicts_first(count: n),
                  ),
                ),
            ],
            onChanged: (int v) => _set(a.copyWith(glossaryDictLimit: v)),
          ),
          _switch(
            'glossary-expanded',
            t.srs_card_appearance_glossary_expanded,
            a.glossaryExpanded,
            (bool v) => a.copyWith(glossaryExpanded: v),
          ),
          _switch(
            'compact-phone',
            t.srs_card_appearance_compact_phone,
            a.compactPhone,
            (bool v) => a.copyWith(compactPhone: v),
          ),
          _switch(
            'front-reading',
            t.srs_card_appearance_front_reading,
            a.frontReading,
            (bool v) => a.copyWith(frontReading: v),
          ),
          _switch(
            'front-frequency',
            t.srs_card_appearance_front_frequency,
            a.frontFrequency,
            (bool v) => a.copyWith(frontFrequency: v),
          ),
        ],
      ),
    ];
    return FushiEntranceScope(
      child: ListView.separated(
        key: const ValueKey<String>('srs-card-appearance-controls'),
        padding: withBottomSafeInset(
          context,
          EdgeInsets.fromLTRB(
            tokens.spacing.page,
            0,
            tokens.spacing.page,
            tokens.spacing.section,
          ),
        ),
        itemCount: sections.length,
        separatorBuilder: (BuildContext context, int index) =>
            SizedBox(height: tokens.spacing.gap),
        itemBuilder: fushiStaggeredItemBuilder(
          (BuildContext context, int index) => sections[index],
        ),
      ),
    );
  }

  /// 文字区块对齐：默认（模板原样）/ 左对齐 / 居中。
  Widget _alignRow(
    String key,
    String title,
    SrsCardTextAlign value,
    SrsCardAppearance Function(SrsCardTextAlign v) change,
  ) => AdaptiveSettingsSegmentedRow<SrsCardTextAlign>(
    key: ValueKey<String>('srs-card-$key'),
    title: title,
    selected: value,
    segments: <ButtonSegment<SrsCardTextAlign>>[
      ButtonSegment<SrsCardTextAlign>(
        value: SrsCardTextAlign.auto,
        label: Text(t.srs_card_appearance_align_auto),
      ),
      ButtonSegment<SrsCardTextAlign>(
        value: SrsCardTextAlign.start,
        label: Text(t.srs_card_appearance_align_start),
      ),
      ButtonSegment<SrsCardTextAlign>(
        value: SrsCardTextAlign.center,
        label: Text(t.srs_card_appearance_align_center),
      ),
    ],
    onChanged: (SrsCardTextAlign v) => _set(change(v)),
  );

  /// 首行缩进：无 / 1 字 / 2 字。
  Widget _indentRow(
    String key,
    String title,
    int value,
    SrsCardAppearance Function(int v) change,
  ) => AdaptiveSettingsSegmentedRow<int>(
    key: ValueKey<String>('srs-card-$key'),
    title: title,
    selected: kSrsCardIndentChoices.contains(value) ? value : 0,
    segments: <ButtonSegment<int>>[
      for (final int n in kSrsCardIndentChoices)
        ButtonSegment<int>(
          value: n,
          label: Text(
            n == 0
                ? t.srs_card_appearance_indent_none
                : t.srs_card_appearance_indent_chars(count: n),
          ),
        ),
    ],
    onChanged: (int v) => _set(change(v)),
  );

  /// 注音颜色：默认跟随卡面弱化文字色，点开整块取色器可改成自定义色（对话框里的
  /// 「跟随」按钮改回默认）。色样显示卡面实际用的颜色（[srsCardRubyColor]，与卡面同一函数）。
  Widget _rubyColorRow(BuildContext context, SrsCardAppearance a) {
    final ColorScheme app = Theme.of(context).colorScheme;
    final Color current = srsCardRubyColor(a, srsCardColorScheme(a, app));
    final String title = t.srs_card_appearance_ruby_color;
    return AdaptiveSettingsRow(
      key: const ValueKey<String>('srs-card-ruby-color'),
      title: title,
      subtitle: a.followsRubyColor
          ? t.srs_card_appearance_ruby_color_follow
          : t.srs_card_appearance_ruby_color_custom,
      trailing: FushiColorWell(
        color: current,
        size: 28,
        borderColor: app.outlineVariant,
      ),
      onTap: () => unawaited(() async {
        final FushiFollowableColorChoice? choice =
            await showFushiFollowableColorDialog(
              context,
              title: title,
              initial: current,
              followLabel: a.followsRubyColor
                  ? null
                  : t.srs_card_appearance_ruby_color_follow,
            );
        if (choice == null || !mounted) return;
        if (choice.followTheme) {
          _set(
            ref
                .read(srsCardAppearanceProvider)
                .copyWith(rubyColor: kSrsCardRubyColorFollow),
          );
          return;
        }
        final int picked = choice.color!.toARGB32();
        // 跟随中直接按「完成」= 没改：不把此刻的弱化文字色冻结成自定义值。
        if (a.followsRubyColor && picked == current.toARGB32()) return;
        _set(ref.read(srsCardAppearanceProvider).copyWith(rubyColor: picked));
      }()),
    );
  }

  Widget _switch(
    String key,
    String title,
    bool value,
    SrsCardAppearance Function(bool v) change, {
    String? subtitle,
  }) => AdaptiveSettingsSwitchRow(
    key: ValueKey<String>('srs-card-$key'),
    title: title,
    subtitle: subtitle,
    value: value,
    onChanged: (bool v) => _set(change(v)),
  );
}

/// 自定义强调色的色块（选中时外圈描边 + 对勾）。
class _Swatch extends StatelessWidget {
  const _Swatch({
    super.key,
    required this.color,
    required this.selected,
    required this.onTap,
  });

  final Color color;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => FushiSkinSwitch(
    // Apple：颜色选择器的色点（选中外圈强调色环，不画对勾）。
    apple: (BuildContext context) => Padding(
      padding: const EdgeInsets.all(2),
      child: FushiColorSwatch(
        color: color,
        size: 44,
        shape: FushiColorSwatchShape.dot,
        selected: selected,
        onTap: onTap,
      ),
    ),
    material: _buildMaterial,
  );

  Widget _buildMaterial(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    return FushiPressScale(
      child: Semantics(
        button: true,
        selected: selected,
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: AnimatedContainer(
            duration: fushiMotionDuration(context, FushiMotion.short),
            width: 48,
            height: 48,
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(
                color: selected ? cs.onSurface : Colors.transparent,
                width: 2,
              ),
            ),
            child: DecoratedBox(
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
              child: selected
                  ? Icon(FushiIcons.check, color: Colors.white, size: 20)
                  : null,
            ),
          ),
        ),
      ),
    );
  }
}

/// 卡面没走原生的原因，给用户看的一句话（外观页提示）。
String srsCardNativeFallbackText(SrsCardNativeFallback f) => switch (f.code) {
  SrsCardNativeFallbackCode.block => t.srs_fushi_block_html_unsupported(
    reason: f.detail,
  ),
  SrsCardNativeFallbackCode.cssModified => t.srs_card_native_off_reason(
    reason: t.srs_card_native_reason_css_modified,
  ),
  SrsCardNativeFallbackCode.frontTemplate ||
  SrsCardNativeFallbackCode.backTemplate => t.srs_card_native_off_reason(
    reason: t.srs_card_native_reason_template_modified,
  ),
  SrsCardNativeFallbackCode.media => t.srs_card_native_off_reason(
    reason: t.srs_card_native_reason_media,
  ),
  _ => t.srs_card_native_off_reason(reason: f.toString()),
};
