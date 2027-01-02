import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi_layout/device_fonts.dart';
import 'package:fushi_layout/fushi_layout.dart';
import 'package:fushi_layout/preview_transport.dart';
import 'package:fushi_layout/session.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_html_builder.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_resource_source.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart'
    show DictionaryTextSelected, MinePopupResult;
import 'package:fushi/src/reader/font_language_scope.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/reader/fushi_layout_runtime.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/shortcuts/popup_wheel_dispatch.dart'
    show tryDispatchDictionaryPopupWheelSignal;
import 'package:fushi/src/shortcuts/shortcut_surface.dart' show ShortcutSurface;
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart'
    show adaptiveIndicator;
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:material_ui/material_ui.dart';

/// 基于 `fushi-layout` 交互引擎的查词弹窗内容宿主视图（纯词典光栅内容层，
/// 不绘制外层弹窗 chrome，与 MD3 / Apple 设计系统无关）。
///
/// - 完整支持 Yomitan 结构化 JSON、MDX（HTML + `.css` + `<script>` + `.mdd` 媒体）、
///   DSL 与 StarDict 多语种词典的排版与交互（点击展开、词典内链接 `entry://` 嵌套查词、
///   `sound://` 音频触发、多语种自动字高协调与阿拉伯/希伯来/梵文/中日韩混排）；
/// - 经包资源回调直接从 [resourceSource] 或 `FushiDicts.instance.getMediaFile` 读取
///   `.mdd`/散落媒体字节，不落临时文件；
/// - 任何超出协议边界或宿主启动异常均经 [onFallbackToWebView] / [onRenderError] 平滑回退。
class DictionaryPopupLayoutView extends ConsumerStatefulWidget {
  const DictionaryPopupLayoutView({
    super.key,
    required this.result,
    this.resourceSource,
    this.onTextSelected,
    this.onLinkClick,
    this.onMineEntry,
    this.onRendered,
    this.onContentMetrics,
    this.onRenderError,
    this.onFallbackToWebView,
    this.shortcutSurface,
    this.dictionaryDisplayNames = const <String, String>{},
  });

  final DictionarySearchResult result;
  final DictionaryPopupResourceSource? resourceSource;
  final DictionaryTextSelected? onTextSelected;
  final void Function(String query, Rect localRect)? onLinkClick;
  final Future<MinePopupResult> Function(Map<String, String> fields)?
  onMineEntry;
  final VoidCallback? onRendered;
  final void Function(double contentHeight, double viewportHeight)?
  onContentMetrics;
  final VoidCallback? onRenderError;
  final VoidCallback? onFallbackToWebView;
  final ShortcutSurface? shortcutSurface;
  final Map<String, String> dictionaryDisplayNames;

  @override
  ConsumerState<DictionaryPopupLayoutView> createState() =>
      DictionaryPopupLayoutViewState();
}

class DictionaryPopupLayoutViewState
    extends ConsumerState<DictionaryPopupLayoutView>
    with StateResourceScope<DictionaryPopupLayoutView> {
  static DictionaryPopupLayoutViewState? activeInstance;

  FlSession? _session;
  String? _fontSignature;
  FlRaster? _raster;
  FlOverlay? _overlay;
  double _fontSize = 15.0;
  Size _lastSize = Size.zero;
  double _lastDpr = 1.0;
  int _renderGen = 0;
  bool _loading = true;
  bool _scrolling = false;

  @override
  void initState() {
    super.initState();
    activeInstance = this;
    _fontSize = _resolveInitialFontSize();
  }

  double _resolveInitialFontSize() {
    final double saved = ref
        .read(preferencesRepositoryProvider)
        .dictionaryFontSize;
    if (saved.isFinite && saved >= 8 && saved <= 72) return saved;
    return 15.0;
  }

  @override
  void didUpdateWidget(DictionaryPopupLayoutView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.result != widget.result &&
        _lastSize.width >= 64 &&
        _lastSize.height >= 64) {
      _loadAfterFrame(_lastSize, _lastDpr);
    }
  }

  /// 构建期里要重新排版时用：排版可能当场就画不了（词条过大、宿主不在）而回调
  /// [DictionaryPopupLayoutView.onFallbackToWebView]，祖先在构建期里不能 setState。
  void _loadAfterFrame(Size size, double dpr) {
    schedulePostFrame((_) {
      if (mounted) unawaited(_loadDocument(size, dpr));
    });
  }

  @override
  void dispose() {
    if (identical(activeInstance, this)) {
      activeInstance = null;
    }
    _renderGen++;
    final FlRaster? oldRaster = _raster;
    _raster = null;
    oldRaster?.image.dispose();
    final FlSession? oldSession = _session;
    _session = null;
    if (oldSession != null) {
      unawaited(
        oldSession.close().catchError((Object error, StackTrace stack) {
          ErrorLogService.instance.log(
            'DictionaryPopupLayout.close',
            error,
            stack,
          );
        }),
      );
    }
    super.dispose();
  }

  /// 响应顶栏 A− / A+ 字号按钮与 Ctrl+滚轮缩放。
  void zoomFontStep({required bool zoomIn}) {
    final double next = (_fontSize + (zoomIn ? 1.5 : -1.5)).clamp(10.0, 48.0);
    if ((next - _fontSize).abs() < 0.01) return;
    _fontSize = next;
    ref.read(preferencesRepositoryProvider).setDictionaryFontSize(next);
    if (_lastSize.width >= 64 && _lastSize.height >= 64) {
      unawaited(_loadDocument(_lastSize, _lastDpr));
    }
  }

  Future<Uint8List?> _readDictResource(
    String kind,
    String key,
    int limit,
  ) async {
    final ({String dictName, String assetPath})? parsed =
        DictionaryPopupHtmlBuilder.parseDictAssetKey(key);
    if (parsed == null) return null;
    // 与 WebView 的媒体读取一致：资源缺失返回 null，词典引擎加载失败须向上传递。
    final DictionaryPopupResourceSource? remote = widget.resourceSource;
    final Uint8List? bytes = remote != null
        ? (await remote.mediaFile(parsed.dictName, parsed.assetPath))?.bytes
        : await FushiDicts.mediaFile(parsed.dictName, parsed.assetPath);
    if (bytes == null || bytes.length > limit) return null;
    return bytes;
  }

  Future<void> _loadDocument(Size size, double dpr) async {
    final int gen = ++_renderGen;
    _lastSize = size;
    _lastDpr = dpr;

    final String? exe = FushiLayoutRuntime.resolveHostExecutable();
    if (exe == null) {
      widget.onFallbackToWebView?.call();
      return;
    }

    if (mounted) {
      setState(() {
        _loading = _raster == null;
        _overlay = null;
      });
    }

    final ColorScheme cs = Theme.of(context).colorScheme;
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final ReaderSettings settings =
        ReaderFushiSource.resolveEffectiveReaderSettings(ref.read(appProvider));
    final List<Map<String, dynamic>> dictFonts = settings.dictionaryFonts;

    try {
      final String? lang = FushiLayoutRuntime.detectTextDefaultLang(
        widget.result.searchTerm.isNotEmpty
            ? widget.result.searchTerm
            : (widget.result.entries.isNotEmpty
                  ? widget.result.entries.first.word
                  : ''),
      );

      final List<FontChainFace> faces = ReaderCustomFontCss.resolveChain(
        dictFonts,
        language: FontChainLanguage.content(lang),
        allowedDirectories: <String>[
          AppStorageArea.customFonts.pathUnder(
            ref.read(appProvider).appDirectory.path,
          ),
        ],
      );
      final String? customFamily = faces.isEmpty
          ? null
          : faces
                .where((FontChainFace face) => face.firstOfFamily)
                .map(
                  (FontChainFace face) =>
                      ReaderCustomFontCss.cssFontFamilyName(face.family),
                )
                .join(', ');
      final String signature = jsonEncode(<Object?>[lang, dictFonts]);
      if (_fontSignature != signature) {
        final FlSession? previous = _session;
        _session = null;
        _fontSignature = signature;
        await previous?.close();
        if (!mounted || gen != _renderGen) return;
      }
      final Map<String, String> styles =
          widget.resourceSource?.dictionaryStyles ??
          FushiDicts.dictionaryStyles;

      final String html = DictionaryPopupHtmlBuilder.build(
        result: widget.result,
        colorScheme: cs,
        fontSizePx: _fontSize,
        dictionaryStyles: styles,
        dictionaryDisplayNames: widget.dictionaryDisplayNames,
        defaultLang: lang,
        customFontFamily: customFamily,
      );

      if (utf8.encode(html).length > FushiLayoutRuntime.maxChapterHtmlBytes) {
        widget.onFallbackToWebView?.call();
        return;
      }

      FlSession? session = _session;
      if (session == null) {
        final List<FlDeviceFont> deviceFonts =
            await FushiLayoutRuntime.resolveDeviceFonts(
              customFonts: faces,
              japaneseFirst: lang == 'ja' || lang == null,
            );
        if (!mounted || gen != _renderGen) return;
        final PreviewTransport transport = await PreviewTransport.start(
          executable: exe,
          read: _readDictResource,
          interactive: true,
          deviceFonts: deviceFonts,
        );
        session = FlSession(transport);
        if (!mounted || gen != _renderGen) {
          await session.close();
          return;
        }
        _session = session;
      }

      final FlSettings flSettings = FlSettings(
        size: Size(size.width.floorToDouble(), size.height.floorToDouble()),
        dpr: dpr.clamp(1.0, 3.0),
        fontSize: _fontSize,
        mode: 'horizontal-tb',
        theme: isDark ? 'dark' : 'light',
        pointers: const <FlPointer>[FlPointer.fineHover],
        defaultLang: lang,
        hangingPunctuation: true,
        harmonizeFonts: true,
      );

      final ({FlRaster page, FlDiagnostics diagnostics}) loaded = await session
          .loadResilient(html, flSettings, scripts: true);
      if (!mounted || gen != _renderGen) {
        loaded.page.image.dispose();
        return;
      }
      final FlRaster? prev = _raster;
      setState(() {
        _raster = loaded.page;
        _overlay = null;
        _loading = false;
      });
      prev?.image.dispose();

      final double contentHeight =
          loaded.page.size.height + loaded.page.limits.bottom;
      widget.onContentMetrics?.call(contentHeight, loaded.page.size.height);
      widget.onRendered?.call();
    } catch (e, st) {
      ErrorLogService.instance.log('DictionaryPopupLayout.load', e, st);
      if (!mounted || gen != _renderGen) return;
      widget.onRenderError?.call();
      widget.onFallbackToWebView?.call();
    }
  }

  Future<void> _scrollBy(double dy) async {
    final FlSession? session = _session;
    final FlRaster? page = _raster;
    if (session == null || page == null || _scrolling) return;
    final double nextY = (page.offset.dy + dy).clamp(
      page.limits.top,
      page.limits.bottom,
    );
    if ((nextY - page.offset.dy).abs() < 0.5) return;
    _scrolling = true;
    try {
      final FlRaster next = await session.scrollTo(
        page.version,
        Offset(page.offset.dx, nextY),
      );
      if (!mounted) {
        next.image.dispose();
        return;
      }
      final FlRaster? prev = _raster;
      setState(() {
        _raster = next;
        _overlay = null;
      });
      prev?.image.dispose();
    } catch (_) {
    } finally {
      _scrolling = false;
    }
  }

  Future<void> _handleTap(Offset localPoint) async {
    final FlSession? session = _session;
    final FlRaster? page = _raster;
    if (session == null || page == null) return;
    try {
      final ({FlRaster page, FlAction? action}) activated = await session
          .activate(page.version, localPoint);
      if (!mounted) {
        activated.page.image.dispose();
        return;
      }
      final FlRaster? prev = _raster;
      setState(() {
        _raster = activated.page;
      });
      prev?.image.dispose();

      final FlAction? action = activated.action;
      if (action != null) {
        final Rect tapRect = Rect.fromCenter(
          center: localPoint,
          width: 24,
          height: 24,
        );
        if (action.kind == FlActionKind.entry) {
          final String target = action.target.replaceFirst(
            RegExp(r'^entry://', caseSensitive: false),
            '',
          );
          if (target.isNotEmpty) {
            widget.onTextSelected?.call(
              target,
              tapRect,
              const <FushiRubySpan>[],
              '',
            );
          }
          return;
        }
        if (action.kind == FlActionKind.sound) {
          widget.onLinkClick?.call(action.target, tapRect);
          return;
        }
      }

      final FlMark mark = await session.hit(activated.page.version, localPoint);
      if (!mounted) return;
      if (mark.matches > 0) {
        setState(() {
          _overlay = mark.overlay;
        });
      }
    } catch (e, st) {
      ErrorLogService.instance.log('DictionaryPopupLayout.mark', e, st);
    }
  }

  @override
  Widget build(BuildContext context) {
    final bool hasPrimaryEntry = widget.result.entries.isNotEmpty;
    final DictionaryEntry? primary = hasPrimaryEntry
        ? widget.result.entries.first
        : null;

    return Column(
      children: <Widget>[
        if (primary != null && widget.onMineEntry != null)
          _buildQuickMineBar(context, primary),
        Expanded(
          child: LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              final Size size = Size(
                constraints.maxWidth,
                constraints.maxHeight,
              );
              final double dpr = MediaQuery.devicePixelRatioOf(context);
              if (size.width >= 64 &&
                  size.height >= 64 &&
                  ((size.width - _lastSize.width).abs() > 2 ||
                      (size.height - _lastSize.height).abs() > 2 ||
                      (dpr - _lastDpr).abs() > 0.01)) {
                _loadAfterFrame(size, dpr);
              }

              if (_loading && _raster == null) {
                return Center(child: adaptiveIndicator(context: context));
              }
              final FlRaster? page = _raster;
              if (page == null) {
                return const SizedBox.shrink();
              }
              return Listener(
                onPointerSignal: (PointerSignalEvent event) {
                  if (event is! PointerScrollEvent) return;
                  if (tryDispatchDictionaryPopupWheelSignal(
                    context,
                    event,
                    hostSurface: widget.shortcutSurface,
                  )) {
                    return;
                  }
                  GestureBinding.instance.pointerSignalResolver.register(
                    event,
                    (PointerSignalEvent resolved) => unawaited(
                      _scrollBy(
                        (resolved as PointerScrollEvent).scrollDelta.dy,
                      ),
                    ),
                  );
                },
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapUp: (TapUpDetails d) =>
                      unawaited(_handleTap(d.localPosition)),
                  onVerticalDragUpdate: (DragUpdateDetails d) =>
                      unawaited(_scrollBy(-d.delta.dy)),
                  child: FlRasterSurface(raster: page, overlay: _overlay),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildQuickMineBar(BuildContext context, DictionaryEntry entry) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: cs.outlineVariant, width: 0.5),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        child: Row(
          children: <Widget>[
            Expanded(
              child: Text(
                entry.reading.isNotEmpty && entry.reading != entry.word
                    ? '${entry.word}（${entry.reading}）'
                    : entry.word,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelMedium,
              ),
            ),
            FushiIconButton(
              icon: FushiIcons.addCircle,
              tooltip: t.creator_export_card,
              size: 18,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
              onTap: () {
                unawaited(
                  widget.onMineEntry?.call(<String, String>{
                    'expression': entry.word,
                    'reading': entry.reading,
                    'glossary': entry.plainMeaning,
                    'dictionary': entry.dictionaryName,
                  }),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}
