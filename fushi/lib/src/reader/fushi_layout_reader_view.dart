import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;
import 'package:fushi_engine/epub/epub_book.dart'
    show EpubBook, EpubChapter, normalizeHref;
import 'package:fushi_layout/device_fonts.dart';
import 'package:fushi_layout/flow.dart';
import 'package:fushi_layout/fushi_layout.dart';
import 'package:fushi_layout/preview_transport.dart';
import 'package:fushi_layout/reader.dart' show fushiNativePageCss;
import 'package:fushi_layout/session.dart';
import 'package:fushi_layout/spine.dart';
import 'package:fushi_layout/spread.dart';
import 'package:fushi/src/reader/fushi_layout_runtime.dart';
import 'package:fushi/src/reader/font_language_scope.dart';
import 'package:fushi/src/reader/reader_resource_sanitizer.dart';
import 'package:fushi/src/reader/reader_selection_data.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart'
    show adaptiveIndicator;
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi_engine/epub/epub_extract_root.dart';
import 'package:fushi_engine/storage/path_containment.dart'
    show hasParentSegment;

/// 由 [ReaderFushiPage] 持有的控制器，用于将目录跳转、进度条定位、键盘翻页与清除选区转发至
/// [FushiLayoutReaderView]。
class FushiLayoutReaderController {
  _FushiLayoutReaderViewState? _state;

  void _attach(_FushiLayoutReaderViewState state) {
    _state = state;
  }

  void _detach(_FushiLayoutReaderViewState state) {
    if (_state == state) _state = null;
  }

  bool get isAttached => _state != null;

  Future<void> goToChapter(
    int section, {
    String? fragment,
    int charOffset = -1,
    double progress = 0,
  }) async {
    final _FushiLayoutReaderViewState? state = _state;
    if (state == null) throw StateError('Layout reader detached');
    await state._jumpToSection(
      section,
      fragment: fragment,
      charOffset: charOffset,
      progress: progress,
    );
    if (!identical(state, _state)) throw StateError('Layout reader replaced');
  }

  Future<void> turnPage(bool forward) async {
    await _state?._turnPage(forward);
  }

  Future<void> goBack() async {
    await _state?._goBack();
  }

  void clearSelection() {
    _state?._clearSelection();
  }
}

/// 基于 `fushi-layout` 自研多语种规范引擎的 EPUB 内容宿主视图（纯正文光栅内容层，
/// 不绘制系统控件 chrome，与 MD3 / Apple 设计系统无关）。
///
/// - 分页模式（`paginated`）：使用 `FlSpineReader` + `FlSpreadView`，支持单页 / 对开双页、
///   JLREQ 竖排基本版面（`kihon-hanmen`）、标点悬挂、跨语种字高协调、相邻章节边界预热；
/// - 连续模式（`continuous`）：使用 `FlFlowReader` + `FlFlowView`，跨章无缝拼接滚动；
/// - 资源加载：直接从 `EpubBook.readResource` / 解包目录走包回调零临时文件读取，
///   图片/SVG/CSS/内嵌字体均受路径归一化与沙盒边界约束；
/// - 查词与导航：点击或拖选文本后通过 [onTextSelected] 直接触发 Fushi 原生查词弹窗，
///   点击书内链接经 [FlSpine.resolve] 站内跳转；超 1 MiB 章节或宿主故障时经
///   [onFallbackToWebView] 平滑回退。
class FushiLayoutReaderView extends StatefulWidget {
  const FushiLayoutReaderView({
    super.key,
    required this.book,
    required this.extractDir,
    required this.settings,
    required this.customFontRoot,
    required this.initialChapter,
    required this.initialCharOffset,
    required this.initialProgress,
    required this.controller,
    required this.onTextSelected,
    required this.onTapEmpty,
    required this.onChapterChanged,
    required this.onProgressChanged,
    required this.onContentReady,
    required this.onFallbackToWebView,
    this.initialFragment,
    this.backgroundColor,
    this.textColor,
  });

  final EpubBook book;
  final String extractDir;
  final ReaderSettings settings;
  final String customFontRoot;
  final int initialChapter;
  final int initialCharOffset;
  final double initialProgress;
  final String? initialFragment;
  final FushiLayoutReaderController controller;
  final Future<void> Function(ReaderSelectionData data) onTextSelected;
  final VoidCallback onTapEmpty;
  final void Function(int section) onChapterChanged;
  final void Function(int section, double progress, int? charOffset)
  onProgressChanged;
  final VoidCallback onContentReady;
  final void Function(String reason) onFallbackToWebView;
  final Color? backgroundColor;
  final Color? textColor;

  @override
  State<FushiLayoutReaderView> createState() => _FushiLayoutReaderViewState();
}

class _FushiLayoutReaderViewState extends State<FushiLayoutReaderView> {
  final FocusNode _focusNode = FocusNode(debugLabel: 'fushi_layout_reader');
  FlSpine? _spine;
  FlSpineReader? _spineReader;
  FlFlowReader? _flowReader;
  FlFlowViewport? _flowViewport;
  FlFlowHit? _flowHit;
  FlFlowSelection? _flowSelection;
  List<FlPagePick> _picks = const <FlPagePick>[];
  List<FlDeviceFont> _deviceFonts = const <FlDeviceFont>[];

  Size _lastViewportSize = Size.zero;
  double _lastDpr = 1.0;
  String _lastSettingsSignature = '';
  int _activeSection = 0;
  FlSavedPosition? _position;
  int _lifecycleGen = 0;
  bool _loading = true;
  bool _notifiedReady = false;
  bool _turning = false;
  String? _errorText;
  DateTime _lastWheelTurn = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  void initState() {
    super.initState();
    _activeSection = widget.initialChapter.clamp(
      0,
      widget.book.chapters.isEmpty ? 0 : widget.book.chapters.length - 1,
    );
    widget.controller._attach(this);
  }

  @override
  void didUpdateWidget(FushiLayoutReaderView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller._detach(this);
      widget.controller._attach(this);
    }
    final String sig = _computeSettingsSignature();
    if (oldWidget.book != widget.book || sig != _lastSettingsSignature) {
      if (_lastViewportSize.width >= 64 && _lastViewportSize.height >= 64) {
        unawaited(
          _rebuildSession(
            viewportSize: _lastViewportSize,
            dpr: _lastDpr,
            preserveSection: true,
          ),
        );
      }
    }
  }

  @override
  void dispose() {
    widget.controller._detach(this);
    _lifecycleGen++;
    unawaited(_disposeReaders());
    _focusNode.dispose();
    super.dispose();
  }

  Future<void> _disposeReaders() async {
    final FlSpineReader? sp = _spineReader;
    final FlFlowReader? fl = _flowReader;
    _spineReader = null;
    _flowReader = null;
    _flowViewport = null;
    _flowHit = null;
    _flowSelection = null;
    _picks = const <FlPagePick>[];
    if (sp != null) {
      try {
        await sp.close();
      } catch (e, st) {
        ErrorLogService.instance.log('FushiLayoutReader.closeSpine', e, st);
      }
    }
    if (fl != null) {
      try {
        await fl.close();
      } catch (e, st) {
        ErrorLogService.instance.log('FushiLayoutReader.closeFlow', e, st);
      }
    }
  }

  String _computeSettingsSignature() {
    final ReaderSettings s = widget.settings;
    return <Object>[
      s.viewMode,
      s.writingMode,
      s.fontSize.toStringAsFixed(1),
      s.lineHeight.toStringAsFixed(2),
      s.fontWeight,
      s.theme,
      s.spreadMode,
      s.furiganaMode,
      s.typographyKihonHanmen,
      s.typographyHangingPunctuation,
      s.typographyHarmonizeFonts,
      s.typographyPunctuationStyle,
      s.marginTop.toStringAsFixed(1),
      s.marginBottom.toStringAsFixed(1),
      s.marginLeft.toStringAsFixed(1),
      s.marginRight.toStringAsFixed(1),
      jsonEncode(s.customFonts),
    ].join('|');
  }

  bool _shouldPairSpread(Size viewport) {
    final String spread = widget.settings.spreadMode;
    if (spread == 'off') return false;
    if (spread == 'on') return viewport.width >= 520;
    // auto: 宽屏横置时自动双页对开。
    return viewport.width >= 860 && viewport.width > viewport.height * 1.1;
  }

  FlSettings _buildFlSettings(
    Size viewport,
    double dpr, {
    required bool paired,
  }) {
    final ReaderSettings s = widget.settings;
    final double pageWidth = paired
        ? ((viewport.width - 16.0) / 2.0).clamp(200.0, 2400.0)
        : viewport.width.clamp(200.0, 2400.0);
    final double pageHeight = viewport.height.clamp(200.0, 2400.0);
    final String mode =
        s.writingMode == 'vertical-rl' || s.writingMode == 'vertical-lr'
        ? s.writingMode
        : 'horizontal-tb';
    final String? lang = FushiLayoutRuntime.detectBookDefaultLang(
      widget.book,
      mode,
    );
    final String punct = s.typographyPunctuationStyle;
    return FlSettings(
      size: Size(pageWidth.floorToDouble(), pageHeight.floorToDouble()),
      dpr: dpr.clamp(1.0, 3.0),
      fontSize: s.fontSize.clamp(10.0, 64.0),
      mode: mode,
      theme: FushiLayoutRuntime.mapFushiTheme(s.theme),
      pointers: const <FlPointer>[FlPointer.fineHover],
      defaultLang: lang,
      kihonHanmen: s.typographyKihonHanmen,
      hangingPunctuation: s.typographyHangingPunctuation,
      harmonizeFonts: s.typographyHarmonizeFonts,
      punctuationStyle: punct == 'normal' ? null : punct,
    );
  }

  FlSpine _buildSpine() {
    final List<FlSpineItem> items = <FlSpineItem>[];
    final Set<String> usedKeys = <String>{};
    for (int i = 0; i < widget.book.chapters.length; i++) {
      final EpubChapter ch = widget.book.chapters[i];
      String resource = normalizeHref(ch.href).replaceAll('\\', '/');
      while (resource.startsWith('/')) {
        resource = resource.substring(1);
      }
      if (resource.isEmpty ||
          hasParentSegment(resource) ||
          resource
              .split('/')
              .any(
                (String part) =>
                    part.isEmpty || part == '.' || part.contains(':'),
              )) {
        resource = 'chapter_$i.xhtml';
      }
      String key = 'sec_$i';
      while (!usedKeys.add(key)) {
        key = '${key}_x';
      }
      items.add(FlSpineItem(key, resource, linear: true));
    }
    return FlSpine(items);
  }

  Future<Uint8List?> _readPackageResource(
    String kind,
    String key,
    int limit,
  ) async {
    final String cleanKey = normalizeHref(key);
    Uint8List? bytes = widget.book.readResource(cleanKey);
    if (bytes == null) {
      final EpubResolvedPath? resolved = EpubExtractRoot(
        widget.extractDir,
      ).resolve(cleanKey);
      if (resolved != null) {
        final File f = resolved.file;
        if (await f.exists() && await f.length() <= limit) {
          bytes = await f.readAsBytes();
        }
      }
    }
    if (bytes == null || bytes.length > limit) return null;
    return bytes;
  }

  /// 一章备好的正文与学习字数。读章、净化、注入样式、整章解析计数都在后台 isolate：
  /// 长章合起来是几十毫秒，邻章预取又正好落在翻页动画里。
  Future<({String html, int units})> _prepareChapter(
    int section,
    FlSettings flSettings,
  ) async {
    final EpubChapter chapter = widget.book.chapters[section];
    final String styleBlock = _chapterStyleBlock(flSettings);
    final ({String html, int units})? own = await buildFlChapterOffUi(
      chapter,
      styleBlock,
    );
    if (own != null) return own;
    // 章节文件是空的：退回资源表里的同名资源。
    final Uint8List? disk = widget.book.readResource(chapter.href);
    return buildFlChapter(
      disk == null ? '' : utf8.decode(disk, allowMalformed: true),
      styleBlock,
    );
  }

  String _chapterStyleBlock(FlSettings flSettings) {
    // 注入干净的 Fushi 阅读样式覆盖层（不含 WebView 专用 column-count 布局补丁），
    // 让 fushi-layout 的原生多语种分页与排版规范完整发挥作用。
    final ReaderSettings s = widget.settings;
    final String bgHex = widget.backgroundColor != null
        ? _colorToHex(widget.backgroundColor!)
        : (flSettings.theme == 'dark' ? '#161618' : '#faf9f5');
    final String fgHex = widget.textColor != null
        ? _colorToHex(widget.textColor!)
        : (flSettings.theme == 'dark' ? '#e5e5ea' : '#1c1c1e');
    final String furiganaRule = s.furiganaMode == 'hide'
        ? 'rt, rtc { display: none !important; }'
        : '';
    final String fontWeightRule = s.fontWeight != 400
        ? 'body { font-weight: ${s.fontWeight}; }'
        : '';
    final String padTop = '${(s.marginTop * 0.4).toStringAsFixed(1)}%';
    final String padBottom = '${(s.marginBottom * 0.4).toStringAsFixed(1)}%';
    final String padLeft = '${s.marginLeft.toStringAsFixed(1)}%';
    final String padRight = '${s.marginRight.toStringAsFixed(1)}%';

    return '''
<style id="fushi-layout-theme">
:root, html, body {
  background-color: $bgHex;
  color: $fgHex;
}
body {
  line-height: ${s.lineHeight.toStringAsFixed(2)};
  padding: $padTop $padRight $padBottom $padLeft;
  box-sizing: border-box;
}
img, svg {
  max-width: 100%;
  height: auto;
}
$fontWeightRule
$furiganaRule
${s.isContinuousMode ? '' : fushiNativePageCss}
</style>''';
  }

  static String _colorToHex(Color c) {
    final int r = (c.r * 255.0).round().clamp(0, 255);
    final int g = (c.g * 255.0).round().clamp(0, 255);
    final int b = (c.b * 255.0).round().clamp(0, 255);
    return '#${r.toRadixString(16).padLeft(2, '0')}'
        '${g.toRadixString(16).padLeft(2, '0')}'
        '${b.toRadixString(16).padLeft(2, '0')}';
  }

  Future<void> _rebuildSession({
    required Size viewportSize,
    required double dpr,
    required bool preserveSection,
  }) async {
    final int gen = ++_lifecycleGen;
    _lastViewportSize = viewportSize;
    _lastDpr = dpr;
    _lastSettingsSignature = _computeSettingsSignature();

    final String? exe = FushiLayoutRuntime.resolveHostExecutable();
    if (exe == null) {
      widget.onFallbackToWebView('fl_view_host_missing');
      return;
    }
    if (widget.book.chapters.isEmpty) {
      widget.onFallbackToWebView('empty_book');
      return;
    }

    if (mounted) {
      setState(() {
        _loading = true;
        _errorText = null;
      });
    }

    final FlSavedPosition saved =
        (preserveSection ? _position : null) ??
        FlSavedPosition(widget.initialCharOffset, widget.initialProgress);
    final int targetSection = preserveSection
        ? _activeSection.clamp(0, widget.book.chapters.length - 1)
        : widget.initialChapter.clamp(0, widget.book.chapters.length - 1);

    await _disposeReaders();
    if (!mounted || gen != _lifecycleGen) return;

    final bool isJaFirst =
        widget.settings.writingMode.startsWith('vertical') ||
        (widget.book.language?.toLowerCase().startsWith('ja') ?? false);
    final List<FontChainFace> configuredFonts =
        ReaderCustomFontCss.resolveChain(
          widget.settings.customFonts,
          allowedDirectories: <String>[widget.customFontRoot],
          language: FontChainLanguage.content(widget.book.language),
        );
    final bool continuous = widget.settings.isContinuousMode;
    final bool paired = !continuous && _shouldPairSpread(viewportSize);
    final FlSettings flSettings = _buildFlSettings(
      viewportSize,
      dpr,
      paired: paired,
    );

    try {
      _deviceFonts = await FushiLayoutRuntime.resolveDeviceFonts(
        customFonts: configuredFonts,
        japaneseFirst: isJaFirst,
      );
      if (!mounted || gen != _lifecycleGen) return;

      final FlSpine spine = _buildSpine();
      _spine = spine;

      Future<FlTransport> connect(FlSpineItem item) => PreviewTransport.start(
        executable: exe,
        read: _readPackageResource,
        deviceFonts: _deviceFonts,
      );

      Future<FlChapterSource> load(FlSpineItem item, FlSettings s) async {
        final int sec = spine.section(item.key);
        final ({String html, int units}) chapter = await _prepareChapter(
          sec,
          s,
        );
        return (html: chapter.html, units: chapter.units, entry: item.resource);
      }

      if (continuous) {
        final FlFlowReader flow = FlFlowReader(
          spine: spine,
          connect: connect,
          load: load,
          settings: flSettings,
        );
        final FlFlowViewport view;
        try {
          view = await flow.open(section: targetSection, saved: saved);
        } catch (_) {
          await flow.close();
          rethrow;
        }
        if (!mounted || gen != _lifecycleGen) {
          await flow.close();
          return;
        }
        _flowReader = flow;
        _flowViewport = view;
        _activeSection = view.section;
        unawaited(
          flow.prepareNeighbor(true).catchError((
            Object error,
            StackTrace stack,
          ) {
            ErrorLogService.instance.log(
              'FushiLayoutReader.prefetch',
              error,
              stack,
            );
          }),
        );
        setState(() {
          _loading = false;
        });
        await _notifyProgressFromFlow(view);
        if (!mounted) return;
      } else {
        final FlSpineReader reader = FlSpineReader(
          spine: spine,
          connect: connect,
          load: load,
          settings: flSettings,
          paired: paired,
          reverse: flSettings.mode == 'vertical-rl' ? true : null,
        );
        try {
          await reader.show(section: targetSection, saved: saved);
        } catch (_) {
          await reader.close();
          rethrow;
        }
        if (!mounted || gen != _lifecycleGen) {
          await reader.close();
          return;
        }
        _spineReader = reader;
        _activeSection = reader.current?.section ?? targetSection;
        unawaited(
          reader.prepareBoundary(true).catchError((
            Object error,
            StackTrace stack,
          ) {
            ErrorLogService.instance.log(
              'FushiLayoutReader.prefetch',
              error,
              stack,
            );
          }),
        );
        setState(() {
          _loading = false;
        });
        _notifyProgressFromSpine(reader.current);
      }

      if (!_notifiedReady) {
        _notifiedReady = true;
        widget.onContentReady();
      }
    } catch (e, st) {
      ErrorLogService.instance.log('FushiLayoutReader.init', e, st);
      if (!mounted || gen != _lifecycleGen) return;
      if (e.toString().contains('chapter_exceeds_1mib')) {
        widget.onFallbackToWebView('chapter_exceeds_1mib');
        return;
      }
      setState(() {
        _loading = false;
        _errorText = e.toString();
      });
      widget.onFallbackToWebView(e.toString());
    }
  }

  void _notifyProgressFromSpine(FlSpineScreen? screen) {
    if (screen == null) return;
    final int sec = screen.section;
    final FlNativePage first = screen.spread.first;
    final double progress = first.pages <= 1
        ? 1.0
        : first.index / (first.pages - 1);
    final int? unit = first.first?.anchor.unit;
    if (sec != _activeSection) {
      _activeSection = sec;
      widget.onChapterChanged(sec);
    }
    _position = FlSavedPosition(unit ?? -1, progress);
    widget.onProgressChanged(sec, progress.clamp(0.0, 1.0), unit);
  }

  Future<void> _notifyProgressFromFlow(FlFlowViewport view) async {
    final FlFlowReader? flow = _flowReader;
    if (flow == null || _flowViewport != view) return;
    final FlReadingWindow window;
    try {
      window = await flow.reading(view);
    } catch (error, stack) {
      if (mounted && _flowViewport == view) {
        ErrorLogService.instance.log(
          'FushiLayoutReader.flowReading',
          error,
          stack,
        );
        widget.onFallbackToWebView('flow_position_unavailable');
      }
      return;
    }
    if (!mounted || _flowReader != flow || _flowViewport != view) return;
    final int sec = view.section;
    if (sec != _activeSection) {
      _activeSection = sec;
      widget.onChapterChanged(sec);
    }
    final double? progress = window.progress;
    if (progress == null) return;
    final int? unit = window.point?.anchor.unit;
    _position = FlSavedPosition(unit ?? -1, progress);
    widget.onProgressChanged(sec, progress, unit);
  }

  Future<void> _jumpToSection(
    int section, {
    String? fragment,
    int charOffset = -1,
    double progress = 0,
  }) async {
    final int clamped = section.clamp(0, widget.book.chapters.length - 1);
    // 导航调用方负责完成或中止本次恢复。这里吞掉失败会把没有落地的章节
    // 误作已读；读本被重建时旧实例的结果也不能写进新实例。
    final FlSpineReader? spine = _spineReader;
    final FlFlowReader? flow = _flowReader;
    if (spine != null) {
      if (fragment != null && fragment.isNotEmpty) {
        final String href = '${widget.book.chapters[clamped].href}#$fragment';
        await spine.follow(href);
      } else {
        await spine.show(
          section: clamped,
          saved: FlSavedPosition(charOffset, progress),
        );
      }
      if (!mounted || !identical(_spineReader, spine)) {
        throw StateError('Spine reader replaced during navigation');
      }
      setState(() {
        _picks = const <FlPagePick>[];
      });
      _notifyProgressFromSpine(spine.current);
    } else if (flow != null) {
      final FlFlowViewport view = await flow.open(
        section: clamped,
        saved: FlSavedPosition(charOffset, progress),
      );
      if (!mounted || !identical(_flowReader, flow)) {
        throw StateError('Flow reader replaced during navigation');
      }
      setState(() {
        _flowViewport = view;
        _flowHit = null;
        _flowSelection = null;
      });
      await _notifyProgressFromFlow(view);
    } else {
      throw StateError('Layout reader not ready');
    }
  }

  Future<void> _turnPage(bool forward) async {
    if (_turning) return;
    final FlSpineReader? reader = _spineReader;
    if (reader != null) {
      if (!reader.canTurn(forward)) return;
      _turning = true;
      try {
        await reader.turn(forward);
        if (!mounted) return;
        setState(() {
          _picks = const <FlPagePick>[];
        });
        _notifyProgressFromSpine(reader.current);
        unawaited(
          reader.prepareBoundary(forward).catchError((
            Object error,
            StackTrace stack,
          ) {
            ErrorLogService.instance.log(
              'FushiLayoutReader.prefetch',
              error,
              stack,
            );
          }),
        );
      } catch (e, st) {
        ErrorLogService.instance.log('FushiLayoutReader.turn', e, st);
      } finally {
        _turning = false;
      }
      return;
    }

    final FlFlowReader? flow = _flowReader;
    if (flow != null) {
      final double step = flow.extent * 0.85 * (forward ? 1.0 : -1.0);
      await _scrollFlow(step);
    }
  }

  Future<void> _goBack() async {
    final FlSpineReader? reader = _spineReader;
    if (reader == null || !reader.canGoBack) return;
    try {
      await reader.back();
      if (!mounted) return;
      setState(() {
        _picks = const <FlPagePick>[];
      });
      _notifyProgressFromSpine(reader.current);
    } catch (e, st) {
      ErrorLogService.instance.log('FushiLayoutReader.back', e, st);
    }
  }

  void _clearSelection() {
    if (!mounted) return;
    if (_picks.isNotEmpty || _flowHit != null || _flowSelection != null) {
      setState(() {
        _picks = const <FlPagePick>[];
        _flowHit = null;
        _flowSelection = null;
      });
    }
  }

  Future<void> _onSpreadTurn(int pageIndex) async {
    final FlSpineReader? reader = _spineReader;
    final FlSpineScreen? cur = reader?.current;
    if (reader == null || cur == null || _turning) return;
    _turning = true;
    try {
      await reader.show(section: cur.section, page: pageIndex);
      if (!mounted) return;
      setState(() {
        _picks = const <FlPagePick>[];
      });
      _notifyProgressFromSpine(reader.current);
    } catch (e, st) {
      ErrorLogService.instance.log('FushiLayoutReader.spreadTurn', e, st);
    } finally {
      _turning = false;
    }
  }

  Future<void> _onSpreadPick(
    FlPageLocation origin,
    FlPageLocation? focus,
  ) async {
    final FlSpineReader? reader = _spineReader;
    final FlSpineScreen? cur = reader?.current;
    if (reader == null || cur == null) return;
    try {
      final FlNativePage page = cur.spread.page(origin.page);
      final FlPagePick firstPick = await cur.session.pickPage(
        page,
        origin.point,
      );
      if (!mounted) return;

      // 点击站内链接直接跳转（非拖选）。
      if (focus == null &&
          firstPick.href != null &&
          firstPick.href!.isNotEmpty) {
        try {
          await reader.follow(firstPick.href!);
          if (!mounted) return;
          setState(() => _picks = const <FlPagePick>[]);
          _notifyProgressFromSpine(reader.current);
          return;
        } catch (_) {
          // 非本书内链时退回查词或忽略。
        }
      }

      FlPagePick effective = firstPick;
      if (focus != null) {
        final FlNativePage endPage = cur.spread.page(focus.page);
        final FlPagePick endPick = await cur.session.pickPage(
          endPage,
          focus.point,
        );
        if (firstPick.selection != null &&
            endPick.selection != null &&
            firstPick.selection!.ruby == endPick.selection!.ruby) {
          effective = await cur.session.selectPages(page, firstPick, endPick);
        }
      }

      if (!mounted) return;
      final FlPageSelection? sel = effective.selection;
      if (sel == null || sel.text.trim().isEmpty) {
        setState(() => _picks = const <FlPagePick>[]);
        widget.onTapEmpty();
        return;
      }

      setState(() => _picks = <FlPagePick>[effective]);
      final Rect anchorRect = _globalRectForPageSelection(
        cur.spread,
        page,
        sel.rects.isNotEmpty
            ? sel.rects.first
            : Rect.fromLTWH(origin.point.dx, origin.point.dy, 20, 20),
      );
      await widget.onTextSelected(
        ReaderSelectionData(
          text: sel.text.trim(),
          sentence: sel.text.trim(),
          rect: <String, double>{
            'x': anchorRect.left,
            'y': anchorRect.top,
            'width': anchorRect.width,
            'height': anchorRect.height,
          },
          normalizedOffset: effective.anchor?.unit,
          verticalWriting: cur.settings.mode.startsWith('vertical'),
        ),
      );
    } catch (e, st) {
      ErrorLogService.instance.log('FushiLayoutReader.pick', e, st);
    }
  }

  Rect _globalRectForPageSelection(
    FlSpread spread,
    FlNativePage page,
    Rect pageRect,
  ) {
    final RenderBox? box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return pageRect;
    final double gap = spread.paired ? 16.0 : 0.0;
    final double totalW = spread.width * (spread.paired ? 2 : 1) + gap;
    final double totalH = spread.height;
    final double scaleX = box.size.width / totalW;
    final double scaleY = box.size.height / totalH;
    final double scale = scaleX < scaleY ? scaleX : scaleY;
    final double dx = (box.size.width - totalW * scale) * 0.5;
    final double dy = (box.size.height - totalH * scale) * 0.5;
    final double panelX = identical(page, spread.right)
        ? (spread.width + gap)
        : (spread.width - page.size.width);
    final Offset topLeft = box.localToGlobal(
      Offset(dx + (panelX + pageRect.left) * scale, dy + pageRect.top * scale),
    );
    return Rect.fromLTWH(
      topLeft.dx,
      topLeft.dy,
      (pageRect.width * scale).clamp(12.0, box.size.width),
      (pageRect.height * scale).clamp(12.0, box.size.height),
    );
  }

  Future<void> _scrollFlow(double delta) async {
    final FlFlowReader? flow = _flowReader;
    if (flow == null) return;
    try {
      final FlFlowViewport next = await flow.scrollBy(delta);
      if (!mounted) return;
      setState(() {
        _flowViewport = next;
        _flowSelection = null;
      });
      await _notifyProgressFromFlow(next);
      unawaited(
        flow.prepareNeighbor(delta >= 0).catchError((
          Object error,
          StackTrace stack,
        ) {
          ErrorLogService.instance.log(
            'FushiLayoutReader.prefetch',
            error,
            stack,
          );
        }),
      );
    } catch (e, st) {
      ErrorLogService.instance.log('FushiLayoutReader.scrollFlow', e, st);
    }
  }

  Future<void> _onFlowTap(Offset point) async {
    final FlFlowReader? flow = _flowReader;
    final FlFlowViewport? view = _flowViewport;
    if (flow == null || view == null) return;
    try {
      final FlFlowHit? hit = await flow.tap(view, point);
      if (!mounted) return;
      if (hit == null || hit.mark.matches == 0) {
        setState(() {
          _flowHit = null;
          _flowSelection = null;
        });
        widget.onTapEmpty();
        return;
      }
      final FlFlowSelection sel = await flow.select(
        hit.view,
        point,
        point + const Offset(1.0, 0.0),
      );
      if (!mounted) return;
      setState(() {
        _flowViewport = hit.view;
        _flowHit = hit;
        _flowSelection = sel;
      });
      final String text = sel.text.trim();
      if (text.isEmpty) {
        widget.onTapEmpty();
        return;
      }
      final RenderBox? box = context.findRenderObject() as RenderBox?;
      final Offset global = box != null ? box.localToGlobal(point) : point;
      await widget.onTextSelected(
        ReaderSelectionData(
          text: text,
          sentence: text,
          rect: <String, double>{
            'x': global.dx,
            'y': global.dy,
            'width': 24,
            'height': 24,
          },
          normalizedOffset: hit.mark.anchor?.unit,
          verticalWriting: flow.vertical,
        ),
      );
    } catch (_) {
      widget.onTapEmpty();
    }
  }

  Future<void> _onFlowSelect(Offset origin, Offset focus) async {
    final FlFlowReader? flow = _flowReader;
    final FlFlowViewport? view = _flowViewport;
    if (flow == null || view == null) return;
    try {
      final FlFlowSelection sel = await flow.select(view, origin, focus);
      if (!mounted) return;
      setState(() {
        _flowSelection = sel;
      });
      final String text = sel.text.trim();
      if (text.isEmpty) return;
      final RenderBox? box = context.findRenderObject() as RenderBox?;
      final Offset global = box != null ? box.localToGlobal(origin) : origin;
      await widget.onTextSelected(
        ReaderSelectionData(
          text: text,
          sentence: text,
          rect: <String, double>{
            'x': global.dx,
            'y': global.dy,
            'width': 24,
            'height': 24,
          },
          verticalWriting: flow.vertical,
        ),
      );
    } catch (e, st) {
      ErrorLogService.instance.log('FushiLayoutReader.flowPick', e, st);
    }
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final bool isVerticalRl = widget.settings.writingMode == 'vertical-rl';
    if (event.logicalKey == LogicalKeyboardKey.arrowRight ||
        event.logicalKey == LogicalKeyboardKey.pageDown ||
        event.logicalKey == LogicalKeyboardKey.space) {
      final bool forward = event.logicalKey == LogicalKeyboardKey.arrowRight
          ? !isVerticalRl
          : true;
      unawaited(_turnPage(forward));
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowLeft ||
        event.logicalKey == LogicalKeyboardKey.pageUp) {
      final bool forward = event.logicalKey == LogicalKeyboardKey.arrowLeft
          ? isVerticalRl
          : false;
      unawaited(_turnPage(forward));
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _handleSpreadWheel(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || _spineReader == null) return;
    final DateTime now = DateTime.now();
    if (now.difference(_lastWheelTurn).inMilliseconds < 120) return;
    final double delta =
        event.scrollDelta.dy.abs() >= event.scrollDelta.dx.abs()
        ? event.scrollDelta.dy
        : event.scrollDelta.dx;
    if (delta.abs() < 4) return;
    _lastWheelTurn = now;
    unawaited(_turnPage(delta > 0));
  }

  @override
  Widget build(BuildContext context) {
    final Color bg =
        widget.backgroundColor ??
        (FushiLayoutRuntime.mapFushiTheme(widget.settings.theme) == 'dark'
            ? const Color(0xFF161618)
            : const Color(0xFFFAF9F5));

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final Size size = Size(constraints.maxWidth, constraints.maxHeight);
        final double dpr = MediaQuery.devicePixelRatioOf(context);
        if (size.width >= 64 &&
            size.height >= 64 &&
            ((size.width - _lastViewportSize.width).abs() > 2 ||
                (size.height - _lastViewportSize.height).abs() > 2 ||
                (dpr - _lastDpr).abs() > 0.01)) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              unawaited(
                _rebuildSession(
                  viewportSize: size,
                  dpr: dpr,
                  preserveSection: true,
                ),
              );
            }
          });
        }

        Widget body;
        if (_loading) {
          body = Center(child: adaptiveIndicator(context: context));
        } else if (_errorText != null) {
          body = Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text(_errorText!, textAlign: TextAlign.center),
            ),
          );
        } else if (_spineReader?.current != null) {
          final FlSpineScreen screen = _spineReader!.current!;
          body = Listener(
            onPointerSignal: _handleSpreadWheel,
            child: FlSpreadView(
              spread: screen.spread,
              gap: 16,
              picks: _picks,
              onPick: _onSpreadPick,
              onTurn: _onSpreadTurn,
              onBoundary: (bool forward) => unawaited(_turnPage(forward)),
              onActivateLink: (FlNativePage page, String path) async {
                try {
                  final String href = await screen.session.pageLink(page, path);
                  await _spineReader!.follow(href);
                  if (mounted) {
                    setState(() => _picks = const <FlPagePick>[]);
                    _notifyProgressFromSpine(_spineReader!.current);
                  }
                } catch (e, st) {
                  ErrorLogService.instance.log(
                    'FushiLayoutReader.followLink',
                    e,
                    st,
                  );
                }
              },
            ),
          );
        } else if (_flowReader != null && _flowViewport != null) {
          body = FlFlowView(
            reader: _flowReader!,
            viewport: _flowViewport!,
            onScroll: (double delta) => unawaited(_scrollFlow(delta)),
            onTap: (Offset pt) => unawaited(_onFlowTap(pt)),
            hit: _flowHit,
            selection: _flowSelection,
            onSelect: (Offset a, Offset b) => unawaited(_onFlowSelect(a, b)),
            onActivateLink:
                (int section, FlVersion version, String path) async {
                  try {
                    final String href = await _flowReader!.link(
                      _flowViewport!,
                      section,
                      path,
                    );
                    final FlChapterTarget target = _spine!.resolve(
                      section,
                      href,
                    );
                    await _jumpToSection(
                      target.section,
                      fragment: target.fragment,
                    );
                  } catch (e, st) {
                    ErrorLogService.instance.log(
                      'FushiLayoutReader.followFlowLink',
                      e,
                      st,
                    );
                  }
                },
          );
        } else {
          body = const SizedBox.shrink();
        }

        return Focus(
          focusNode: _focusNode,
          autofocus: true,
          onKeyEvent: _handleKeyEvent,
          child: ColoredBox(
            color: bg,
            child: SizedBox.expand(child: body),
          ),
        );
      },
    );
  }
}

/// [chapter] 的正文备好后交给排版进程；正文是空的返回 null。在后台 isolate 里做。
Future<({String html, int units})?> buildFlChapterOffUi(
  EpubChapter chapter,
  String styleBlock,
) => runIsolateWithRoots<({String html, int units})?>(() {
  final String raw = chapter.transientHtml;
  return raw.isEmpty ? null : buildFlChapter(raw, styleBlock);
}, debugName: 'fl-chapter-html');

/// 净化 [rawHtml]、注入 [styleBlock] 并数学习字数；超过排版进程上限时抛 [StateError]。
({String html, int units}) buildFlChapter(String rawHtml, String styleBlock) {
  String html = ReaderResourceSanitizer.sanitizeXhtml(rawHtml);
  final RegExpMatch? headClose = RegExp(
    r'</head\s*>',
    caseSensitive: false,
  ).firstMatch(html);
  html = headClose == null
      ? '$styleBlock\n$html'
      : html.replaceRange(headClose.start, headClose.start, '\n$styleBlock\n');
  if (utf8.encode(html).length > FushiLayoutRuntime.maxChapterHtmlBytes) {
    throw StateError('chapter_exceeds_1mib');
  }
  return (
    html: html,
    units: FushiLayoutRuntime.countHtmlStudyUnitsPerTextNode(html),
  );
}
