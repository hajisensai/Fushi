/// BUG-6168 / BUG-6169 真 app 复测：英文 EPUB 取词起点（缩合形后半截）与源码换行桥接，
/// 在阅读器 paginated / continuous / vn 三种模式各验一遍原始失败路径；再在漫画 OCR
/// 逐字节点上验 `DON’T` 点 T。
///
/// 驱动方式全是焦点驱动：阅读器用键盘正文光标（Enter 进入、Tab 逐字前移、Enter 查词、
/// Esc 关弹窗），漫画用生产的控制器光标脚本（[MangaControllerCursorScripts.place]）。
/// 不用 tester.tap / 坐标点击。
///
/// 词典是本测试生成的小英语词典：除了期望命中的 don't / it's / they're / homme /
/// look forward to，还刻意放了 bug 会命中的字母词条 t / s / re / l 与单词 look——
/// 修复前点 `don’t` 的 t 查到的是 T，这里能直接看出区别。
///
/// Windows：tool/run_windows_itest.ps1 integration_test/en_lookup_normalize_verify_itest.dart
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:archive/archive.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart' show FlutterExceptionHandler;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/manga_controller_cursor_scripts.dart';
import 'package:fushi/src/media/manga/reader/manga_fushi_page.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart' show AppModel;
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart';
import 'package:fushi/src/pages/implementations/reader_fushi_page.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/app_ui_scale.dart';
import 'package:fushi_audio/fushi_audio.dart' show EpubBuilder;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_importer.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'helpers/focus_driver.dart' show enableFocusNavigation;
import 'helpers/library_fixture.dart'
    show openBookViaProductionPath, readyAppModel, showBooksTab;
import 'helpers/observe_capture.dart';
import 'support/itest_startup_guard.dart';
import 'support/test_app_launcher.dart';
import 'test_helpers.dart';

typedef _RunJs = Future<dynamic> Function(String source);

const String _dictTitle = 'FushiEnNormalizeVerifyDict';

/// 一个探针：第 [para] 段里 [marker] 出现处再偏 [delta] 个字符是光标要落的字。
class _Probe {
  const _Probe({
    required this.label,
    required this.para,
    required this.marker,
    required this.delta,
    required this.expectHeadword,
    required this.rejectHeadwords,
    required this.scanPrefix,
    this.expectFirst = false,
    this.scanExcludes,
  });

  final String label;
  final int para;
  final String marker;
  final int delta;
  final String expectHeadword;
  final List<String> rejectHeadwords;

  /// 送进引擎的扫描串必须以它开头（起点证据）。
  final String scanPrefix;

  /// 词头必须排第一（短语 / 终点类）；否则只要求出现（缩合形后面紧跟动词时
  /// en.json 的 imperative negative 会把 `don't know` 还原成 know 并排在前面，
  /// 与 Yomitan 同一排序，不是本条要验的东西）。
  final bool expectFirst;

  /// 扫描串里不得出现的片段（white-space: pre 的换行终点）。
  final String? scanExcludes;
}

const List<String> _paragraphs = <String>[
  'I don’t know.',
  'So it’s fine.',
  'Now they’re here.',
  'Voici l’homme.',
  // 源码换行：white-space: normal 下屏幕上是一个空格（BUG-6168）。
  'We look\nforward to it.',
  // white-space: pre：换行保留，仍是扫描终点。
  'We look\nforward to it.',
];

const List<_Probe> _probes = <_Probe>[
  _Probe(
    label: 'dont-t',
    scanPrefix: 'don\u2019t',
    para: 0,
    marker: 'don’t',
    delta: 4,
    expectHeadword: "don't",
    rejectHeadwords: <String>['t'],
  ),
  _Probe(
    label: 'its-s',
    scanPrefix: 'it\u2019s',
    para: 1,
    marker: 'it’s',
    delta: 3,
    expectHeadword: "it's",
    rejectHeadwords: <String>['s'],
  ),
  _Probe(
    label: 'theyre-re',
    scanPrefix: 'they\u2019re',
    para: 2,
    marker: 'they’re',
    delta: 5,
    expectHeadword: "they're",
    rejectHeadwords: <String>['re'],
  ),
  _Probe(
    label: 'lhomme-homme',
    scanPrefix: 'homme',
    para: 3,
    marker: 'l’homme',
    delta: 2,
    expectHeadword: 'homme',
    rejectHeadwords: <String>['l'],
  ),
  _Probe(
    label: 'look-forward-collapsed',
    scanPrefix: 'look\nforward to',
    expectFirst: true,
    para: 4,
    marker: 'look',
    delta: 0,
    expectHeadword: 'look forward to',
    rejectHeadwords: <String>[],
  ),
  _Probe(
    label: 'look-pre',
    scanPrefix: 'look',
    expectFirst: true,
    scanExcludes: 'forward',
    para: 5,
    marker: 'look',
    delta: 0,
    expectHeadword: 'look',
    rejectHeadwords: <String>['look forward to'],
  ),
];

Future<File> _writeEnglishDictionary(Directory dir) async {
  List<dynamic> term(String expression, String gloss, int seq) => <dynamic>[
    expression,
    '',
    '',
    '',
    0,
    <String>[gloss],
    seq,
    '',
  ];
  final List<List<dynamic>> bank = <List<dynamic>>[
    term("don't", 'contraction of do not', 1),
    term("it's", 'contraction of it is', 2),
    term("they're", 'contraction of they are', 3),
    term('homme', 'man (French)', 4),
    term('look forward to', 'to be pleased about something to come', 5),
    term('look', 'to turn your eyes', 6),
    // bug 会命中的错词条：字母 / 词尾片段。
    term('t', 'LETTER T', 7),
    term('s', 'LETTER S', 8),
    term('re', 'about, concerning', 9),
    term('l', 'LETTER L', 10),
    term('know', 'to have information', 11),
  ];
  final Archive archive = Archive();
  void add(String name, Object json) {
    final List<int> bytes = utf8.encode(jsonEncode(json));
    archive.addFile(ArchiveFile(name, bytes.length, bytes));
  }

  add('index.json', <String, Object>{
    'title': _dictTitle,
    'format': 3,
    'revision': 'en-normalize-1',
    'sequenced': true,
    'sourceLanguage': 'en',
    'targetLanguage': 'en',
  });
  add('term_bank_1.json', bank);
  final File file = File(p.join(dir.path, 'en_normalize_dict.zip'));
  await file.writeAsBytes(ZipEncoder().encode(archive)!, flush: true);
  return file;
}

Future<void> _importDictionary(AppModel appModel, Directory dir) async {
  if (appModel.dictRepo.dictionaries.any((d) => d.name == _dictTitle)) return;
  final File zip = await _writeEnglishDictionary(dir);
  final ValueNotifier<String> progress = ValueNotifier<String>('');
  bool ok = false;
  try {
    await appModel.dictionaryMaintenance.importDictionary(
      file: zip,
      progressNotifier: progress,
      onImportSuccess: () => ok = true,
    );
  } finally {
    progress.dispose();
  }
  expect(
    ok || appModel.dictRepo.dictionaries.any((d) => d.name == _dictTitle),
    isTrue,
    reason: '英语测试词典必须导入成功',
  );
}

/// EpubBuilder 的 OPF 写死 `dc:language ja`；查词语言跟书走，英语书必须声明 en。
Uint8List _withOpfLanguage(Uint8List epub, String lang) {
  final Archive src = ZipDecoder().decodeBytes(epub);
  final Archive out = Archive();
  for (final ArchiveFile f in src.files) {
    List<int> bytes = f.content as List<int>;
    if (f.name.endsWith('.opf')) {
      bytes = utf8.encode(
        utf8
            .decode(bytes)
            .replaceAll(
              '<dc:language>ja</dc:language>',
              '<dc:language>$lang</dc:language>',
            ),
      );
    }
    final ArchiveFile copy = ArchiveFile(f.name, bytes.length, bytes);
    if (f.name == 'mimetype') copy.compress = false;
    out.addFile(copy);
  }
  return Uint8List.fromList(ZipEncoder().encode(out)!);
}

Future<void> _waitFor(
  WidgetTester tester,
  bool Function() ready,
  String reason, {
  int polls = 120,
}) async {
  for (int i = 0; i < polls; i++) {
    await tester.pump(const Duration(milliseconds: 250));
    if (ready()) return;
  }
  fail(reason);
}

Future<Map<String, dynamic>> _readJs(_RunJs eval, String source) async {
  final Object? raw = await eval(source);
  if (raw == null) return <String, dynamic>{};
  return raw is Map
      ? Map<String, dynamic>.from(raw)
      : jsonDecode(raw.toString()) as Map<String, dynamic>;
}

/// 光标所在字：所在段 id 与段内绝对偏移（VN 模式会把段落拆成多个节点，用 Range 量）。
const String _caretJs = r'''
JSON.stringify((function () {
  var c = window.fushiCaret;
  var node = c && c.node ? c.node : null;
  var el = node ? (node.nodeType === 1 ? node : node.parentElement) : null;
  var para = el && el.closest ? el.closest('p[id^="en-"]') : null;
  var abs = -1;
  if (para && node && node.nodeType === 3) {
    var r = document.createRange();
    r.setStart(para, 0);
    r.setEnd(node, c.offset);
    abs = r.toString().length;
  }
  return { active: !!(c && c.isActive && c.isActive()),
    ch: node ? node.textContent.substr(c.offset, 1) : '',
    para: para ? Number(para.id.replace('en-', '')) : -1,
    abs: abs,
    ws: para ? getComputedStyle(para).whiteSpace : '' };
})())
''';

const String _selectionJs = r'''
JSON.stringify((function () {
  var s = window.fushiSelection && window.fushiSelection.selection;
  return { text: s ? s.text : null };
})())
''';

const String _popupHeadwordsJs = r'''
JSON.stringify((function () {
  var hs = Array.from(document.querySelectorAll('.entry-header:not([data-verify-stale]) .expression'))
    .map(function (e) { return (e.textContent || '').trim(); });
  return { headwords: hs, fresh: hs.length > 0, body: (document.body && document.body.innerText || '').slice(0, 400) };
})())
''';

Future<void> _markPopupStale() async {
  final _RunJs? top = ReaderFushiPage.debugEvaluateTopPopup;
  if (top == null) return;
  try {
    await top(
      "document.querySelectorAll('.entry-header').forEach(function (e) "
      "{ e.setAttribute('data-verify-stale', '1'); }); true",
    );
  } catch (_) {
    // 还没有弹窗文档：没有旧词条可标。
  }
}

void _focusReader() {
  final Finder webView = find.byKey(const ValueKey<String>('fushi_webview'));
  expect(webView, findsOneWidget);
  bool focused = false;
  webView.evaluate().single.visitAncestorElements((Element ancestor) {
    final Widget widget = ancestor.widget;
    if (widget is Focus &&
        widget.onKeyEvent != null &&
        widget.focusNode != null) {
      widget.focusNode!.requestFocus();
      focused = true;
      return false;
    }
    return true;
  });
  expect(focused, isTrue, reason: '正文必须有可接收合成按键的焦点节点');
}

Future<void> _closeReader(WidgetTester tester) async {
  if (find.byType(ReaderFushiPage).evaluate().isEmpty) return;
  Navigator.of(tester.element(find.byType(ReaderFushiPage))).pop();
  await _waitFor(
    tester,
    () => find.byType(ReaderFushiPage).evaluate().isEmpty,
    '阅读器必须能正常关闭',
  );
}

String _chapterXhtml() {
  final StringBuffer body = StringBuffer();
  for (int i = 0; i < _paragraphs.length; i++) {
    final String style = i == 5 ? ' style="white-space: pre"' : '';
    body.write('<p id="en-$i"$style>${_paragraphs[i]}</p>\n');
  }
  return '<?xml version="1.0" encoding="utf-8"?>\n'
      '<html xmlns="http://www.w3.org/1999/xhtml" xml:lang="en" lang="en">\n'
      '<head><title>English lookup</title></head>\n<body>\n$body</body></html>';
}

Future<List<Map<String, Object?>>> _runMode(
  WidgetTester tester,
  AppModel appModel,
  String mode,
) async {
  final ReaderFushiSource source = ReaderFushiSource.instance;
  await source.setReaderViewMode(ReaderViewMode.fromStored(mode));
  await showBooksTab(tester);
  final Uint8List epub = _withOpfLanguage(
    EpubBuilder.assemble(
      title: 'English lookup $mode',
      uidPrefix: 'en-lookup-$mode-',
      chapterXhtmls: <String>[_chapterXhtml()],
    ),
    'en',
  );
  final String bookKey = await EpubImporter.import(
    db: appModel.database,
    bytes: epub,
    fileName: 'en_lookup_$mode.epub',
  );
  await openBookViaProductionPath(tester, bookKey);
  await _waitFor(
    tester,
    () => find
        .byKey(const ValueKey<String>('fushi_content_ready'))
        .evaluate()
        .isNotEmpty,
    '[$mode] 正文必须加载完成',
    polls: 240,
  );
  await tester.pump(const Duration(seconds: 1));
  expect(
    appModel.effectiveLookupLanguage(),
    'en',
    reason: '[$mode] 英语书的查词语言必须是 en',
  );
  final _RunJs eval = ReaderFushiPage.debugEvaluateJavascript!;
  final List<Map<String, Object?>> results = <Map<String, Object?>>[];

  _focusReader();
  await tester.sendKeyEvent(LogicalKeyboardKey.enter);
  await _waitFor(
    tester,
    () => ReaderFushiPage.debugCaretSurface?.call() == 'reader',
    '[$mode] 进入正文光标',
  );
  await captureReaderWebView('en-lookup-$mode-page');

  for (final _Probe probe in _probes) {
    final String label = '$mode/${probe.label}';
    final int targetAbs =
        _paragraphs[probe.para].indexOf(probe.marker) + probe.delta;
    final String targetCh = _paragraphs[probe.para][targetAbs];
    Map<String, dynamic> caret = await _readJs(eval, _caretJs);
    for (int i = 0; i < 160; i++) {
      if (caret['para'] == probe.para && caret['abs'] == targetAbs) break;
      final String before = '${caret['para']}:${caret['abs']}';
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump(const Duration(milliseconds: 60));
      caret = await _readJs(eval, _caretJs);
      if (mode == 'vn' && '${caret['para']}:${caret['abs']}' == before) {
        // VN 一屏一段：光标走到本屏末尾 Tab 不翻屏。退出光标 → PageDown 前进一屏 →
        // Enter 重新进入光标（与 reader_vn_lookup_jump_itest 同一套键）。
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await _waitFor(
          tester,
          () => ReaderFushiPage.debugCaretSurface?.call() != 'reader',
          '[$label] Esc 退出正文光标',
          polls: 40,
        );
        _focusReader();
        await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
        await tester.pump(const Duration(milliseconds: 800));
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await _waitFor(
          tester,
          () => ReaderFushiPage.debugCaretSurface?.call() == 'reader',
          '[$label] 翻屏后重新进入正文光标',
          polls: 40,
        );
        caret = await _readJs(eval, _caretJs);
      }
    }
    expect(
      caret['para'] == probe.para && caret['abs'] == targetAbs,
      isTrue,
      reason:
          '[$label] 键盘光标必须落到第 ${probe.para} 段第 $targetAbs 字（$targetCh），实际 $caret',
    );
    expect(caret['ch'], targetCh, reason: '[$label] 光标字');

    // 弹窗 WebView 关闭后可能保温复用：先把旧词条标成 stale，只认新渲染出来的词条。
    await _markPopupStale();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await _waitFor(
      tester,
      () =>
          find.byType(DictionaryPopupWebView).evaluate().isNotEmpty &&
          ReaderFushiPage.debugCaretSurface?.call() == 'popup',
      '[$label] 光标查词必须打开真实词典弹窗',
    );
    final Map<String, dynamic> selection = await _readJs(eval, _selectionJs);
    Map<String, dynamic> popup = <String, dynamic>{};
    for (int i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 250));
      final _RunJs? top = ReaderFushiPage.debugEvaluateTopPopup;
      if (top == null) continue;
      try {
        popup = await _readJs(top, _popupHeadwordsJs);
      } catch (_) {
        continue;
      }
      if (((popup['headwords'] as List?)?.isNotEmpty ?? false) &&
          popup['fresh'] == true) {
        break;
      }
    }
    expect(popup['fresh'], isTrue, reason: '[$label] 弹窗必须渲染出本次查词的词条 $popup');
    final List<String> headwords =
        ((popup['headwords'] as List?) ?? const <Object?>[])
            .map((Object? e) => '$e')
            .toList();
    final ObserveShot shot = await captureReaderWebView(
      'en-lookup-$mode-${probe.label}',
    );
    final Map<String, Object?> record = <String, Object?>{
      'mode': mode,
      'probe': probe.label,
      'lookupLanguage': appModel.effectiveLookupLanguage(),
      'caretChar': caret['ch'],
      'whiteSpace': caret['ws'],
      'scanText': selection['text'],
      'headwords': headwords,
      'shot': shot.path,
    };
    results.add(record);
    debugPrint('[en-normalize] ${jsonEncode(record)}');
    expect(
      headwords,
      isNotEmpty,
      reason: '[$label] 弹窗必须有词条（scan=${selection['text']}）',
    );
    final String scan = '${selection['text']}';
    expect(
      scan.startsWith(probe.scanPrefix),
      isTrue,
      reason:
          '[$label] 扫描串必须以 ${jsonEncode(probe.scanPrefix)} 开头，实际 ${jsonEncode(scan)}',
    );
    if (probe.scanExcludes != null) {
      expect(
        scan.contains(probe.scanExcludes!),
        isFalse,
        reason: '[$label] 扫描串不得越过换行终点：${jsonEncode(scan)}',
      );
    }
    if (probe.expectFirst) {
      expect(
        headwords.first,
        probe.expectHeadword,
        reason: '[$label] 首条词头（scan=$scan all=$headwords）',
      );
    } else {
      expect(
        headwords,
        contains(probe.expectHeadword),
        reason: '[$label] 词头（scan=$scan all=$headwords）',
      );
    }
    for (final String bad in probe.rejectHeadwords) {
      expect(
        headwords.contains(bad),
        isFalse,
        reason: '[$label] 不应命中 $bad（all=$headwords）',
      );
    }

    await _waitFor(
      tester,
      () => ReaderFushiPage.debugCaretSurface?.call() == 'popup',
      '[$label] 弹窗渲染后光标交给弹窗',
    );
    // 只按一次 Esc：弹窗关闭有动画，连按会把第二下送给阅读器、直接退出整本书。
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _waitFor(
      tester,
      () => ReaderFushiPage.debugCaretSurface?.call() != 'popup',
      '[$label] Esc 必须关掉弹窗',
      polls: 40,
    );
    await tester.pump(const Duration(milliseconds: 300));
    // Esc 关弹窗时正文光标可能一并退出；Enter 重新进入会回到记住的位置继续前移。
    if (ReaderFushiPage.debugCaretSurface?.call() != 'reader') {
      _focusReader();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _waitFor(
        tester,
        () => ReaderFushiPage.debugCaretSurface?.call() == 'reader',
        '[$label] 关弹窗后重新进入正文光标',
        polls: 40,
      );
    }
  }
  await tester.sendKeyEvent(LogicalKeyboardKey.escape);
  await tester.pump(const Duration(milliseconds: 300));
  await _closeReader(tester);
  return results;
}

/// 漫画 OCR：一个字格一个节点，`DON’T` 点 T 必须从 D 起查；`L’HOMME` 点 H 仍从 H 起查。
const List<List<String>> _mangaLines = <List<String>>[
  <String>['DON’T GO'],
  <String>['L’HOMME'],
];

Future<void> _writeMangaFixture(Directory book) async {
  final ui.PictureRecorder recorder = ui.PictureRecorder();
  final Canvas canvas = Canvas(recorder);
  canvas.drawColor(const Color(0xFFFFFFFF), BlendMode.src);
  final List<Map<String, Object?>> blocks = <Map<String, Object?>>[];
  for (int b = 0; b < _mangaLines.length; b++) {
    final String line = _mangaLines[b].single;
    final ui.Paragraph paragraph =
        (ui.ParagraphBuilder(ui.ParagraphStyle(fontSize: 36))
              ..pushStyle(ui.TextStyle(color: const Color(0xFF000000)))
              ..addText(line))
            .build()
          ..layout(const ui.ParagraphConstraints(width: 560));
    final double top = 100.0 + b * 250;
    final double width = paragraph.longestLine;
    canvas.drawParagraph(paragraph, Offset(100, top));
    final List<Object?> regions = <Object?>[];
    for (int i = 0; i < line.length; i++) {
      if (line[i].trim().isEmpty) continue;
      final ui.TextBox glyph = paragraph.getBoxesForRange(i, i + 1).single;
      regions.add(<String, Object?>{
        'box': <double>[
          100 + glyph.left,
          top + glyph.top,
          100 + glyph.right,
          top + glyph.bottom,
        ],
        'utf16_start': i,
        'utf16_end': i + 1,
      });
    }
    blocks.add(<String, Object?>{
      'box': <num>[100, top, 100 + width, top + paragraph.height],
      'vertical': false,
      'font_size': 36,
      'lines': <String>[line],
      'lines_coords': <Object?>[
        <List<double>>[
          <double>[100, top],
          <double>[100 + width, top],
          <double>[100 + width, top + paragraph.height],
          <double>[100, top + paragraph.height],
        ],
      ],
      'regions': regions,
    });
    paragraph.dispose();
  }
  final ui.Image image = await recorder.endRecording().toImage(800, 1200);
  final ByteData? png = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  final Directory images = Directory(p.join(book.path, 'images'))..createSync();
  File(
    p.join(images.path, 'page.png'),
  ).writeAsBytesSync(png!.buffer.asUint8List());
  File(p.join(book.path, 'manga.json')).writeAsStringSync(
    jsonEncode(<String, Object?>{
      'pages': <Object?>[
        <String, Object?>{
          'url': 'page.png',
          'width': 800,
          'height': 1200,
          'blocks': blocks,
        },
      ],
    }),
  );
}

Future<List<Map<String, Object?>>> _runManga(
  WidgetTester tester,
  AppModel appModel,
) async {
  final Directory book = Directory.systemTemp.createTempSync('en_manga_');
  await _writeMangaFixture(book);
  const String key = 'en-normalize-manga-fixture';
  await appModel.database.insertEpubBook(
    EpubBooksCompanion.insert(
      bookKey: key,
      title: 'OCR contraction',
      epubPath: 'manga.json',
      extractDir: rootRegistry.toStored(book.path),
      chapterCount: 1,
      chaptersJson: '[]',
      importedAt: DateTime.now().millisecondsSinceEpoch,
      format: const Value<String>('manga'),
    ),
  );
  final EpubBookRow row = await (appModel.database.select(
    appModel.database.epubBooks,
  )..where((table) => table.bookKey.equals(key))).getSingle();
  await appModel.database.setMangaReaderOverride(row.uid, <String, Object?>{
    'mode': 'spread',
    'autoMode': false,
    'direction': 'ltr',
    'ocrTrigger': 'manual',
  });
  final NavigatorState nav = appModel.navigatorKey.currentState!;
  final List<Map<String, Object?>> results = <Map<String, Object?>>[];
  try {
    unawaited(
      nav.push(
        adaptivePageRoute<void>(
          context: nav.context,
          builder: (BuildContext context) => const FushiAppUiScaleNeutralizer(
            child: MangaFushiPage(item: null, bookKey: key),
          ),
        ),
      ),
    );
    await _waitFor(
      tester,
      () => find.byType(MangaFushiPage).evaluate().isNotEmpty,
      '漫画阅读器必须打开',
    );
    final dynamic reader = tester.state(find.byType(MangaFushiPage));
    Object? ready;
    for (int i = 0; i < 120; i++) {
      await tester.pump(const Duration(milliseconds: 250));
      ready = await reader.debugEvaluateJavascript(
        "!!(window.fushiSelection && document.querySelector('.ocr-char'))",
      );
      if (ready == true) break;
    }
    expect(ready, isTrue, reason: '漫画 OCR DOM 必须加载');
    for (final ({int block, int offset, String char, String expectPrefix}) probe
        in <({int block, int offset, String char, String expectPrefix})>[
          (block: 0, offset: 4, char: 'T', expectPrefix: 'DON’T'),
          (block: 1, offset: 2, char: 'H', expectPrefix: 'HOMME'),
        ]) {
      final String place = MangaControllerCursorScripts.place(
        page: 0,
        block: probe.block,
        utf16: probe.offset,
        color: 'red',
        lookup: true,
      );
      final Object? raw = await reader.debugEvaluateJavascript('''
JSON.stringify((function(){
 const status = $place;
 const cursor = document.querySelector('[data-fushi-ctl-cursor]');
 return {status: status,
  char: cursor ? cursor.textContent : null,
  text: window.fushiSelection.selection && window.fushiSelection.selection.text,
  charNodes: document.querySelectorAll('.ocr-char').length};})())''');
      final Map<String, Object?> result = (jsonDecode(raw! as String) as Map)
          .cast<String, Object?>();
      await tester.pump(const Duration(milliseconds: 800));
      List<String> headwords = <String>[];
      final _RunJs? top = ReaderFushiPage.debugEvaluateTopPopup;
      if (top != null) {
        try {
          final Map<String, dynamic> popup = await _readJs(
            top,
            _popupHeadwordsJs,
          );
          headwords = ((popup['headwords'] as List?) ?? const <Object?>[])
              .map((Object? e) => '$e')
              .toList();
        } catch (_) {}
      }
      final Map<String, Object?> record = <String, Object?>{
        'mode': 'manga-ocr',
        'probe': '${probe.block}:${probe.offset}',
        ...result,
        'popupHeadwords': headwords,
      };
      results.add(record);
      debugPrint('[en-normalize] ${jsonEncode(record)}');
      expect(result['status'], 'lookup');
      expect(result['char'], probe.char);
      expect(
        '${result['text']}'.startsWith(probe.expectPrefix),
        isTrue,
        reason:
            '漫画 OCR 点 ${probe.char} 必须从 ${probe.expectPrefix} 起查，实际 $result',
      );
    }
    final List<int>? screenshot = await reader.debugCaptureWebView();
    if (screenshot != null) {
      File(
        p.join(observeScreenshotDir().path, 'observe-en-manga-ocr.png'),
      ).writeAsBytesSync(screenshot);
    }
  } finally {
    nav.popUntil((Route<Object?> route) => route.isFirst);
    await tester.pump(const Duration(milliseconds: 500));
    book.deleteSync(recursive: true);
  }
  return results;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'English lookup: contraction tail and collapsed source newline '
    '(paginated / continuous / vn + manga OCR)',
    timeout: const Timeout(Duration(minutes: 15)),
    (WidgetTester tester) async {
      await runFushiItest(
        label: 'en-normalize',
        body: () async {
          final FlutterExceptionHandler? testErrorHandler =
              FlutterError.onError;
          await launchFushiTestApp();
          expect(await waitForHome(tester), isTrue);
          FlutterError.onError = testErrorHandler;
          final AppModel appModel = await readyAppModel(tester);
          final bool oldFocusNavigation =
              appModel.prefsRepo.experimentalFocusNavigationEnabled;
          final String oldContentLanguage =
              appModel.prefsRepo.defaultContentLanguage;
          final bool oldScanNonJapanese =
              appModel.prefsRepo.scanNonJapaneseText;
          final ReaderFushiSource source = ReaderFushiSource.instance;
          final ReaderViewMode oldViewMode = source.readerViewMode;
          final int oldRevealSpeed = source.readerVisualNovelRevealSpeed;
          final bool oldLyricsMode = source.lyricsMode;
          final Directory work = Directory.systemTemp.createTempSync(
            'en_normalize_',
          );
          final List<Map<String, Object?>> all = <Map<String, Object?>>[];
          try {
            await enableFocusNavigation(tester);
            await appModel.prefsRepo.setDefaultContentLanguage('en');
            await appModel.prefsRepo.setScanNonJapaneseText(true);
            await _importDictionary(appModel, work);
            await source.setReaderVisualNovelRevealSpeed(0);
            await source.setLyricsMode(false);
            for (final String mode in <String>[
              'paginated',
              'continuous',
              'vn',
            ]) {
              all.addAll(await _runMode(tester, appModel, mode));
            }
            all.addAll(await _runManga(tester, appModel));
          } finally {
            File(
              p.join(observeScreenshotDir().parent.path, 'en-normalize.json'),
            ).writeAsStringSync(
              const JsonEncoder.withIndent('  ').convert(all),
            );
            await _closeReader(tester);
            await source.setReaderViewMode(oldViewMode);
            await source.setReaderVisualNovelRevealSpeed(oldRevealSpeed);
            await source.setLyricsMode(oldLyricsMode);
            await appModel.prefsRepo.setDefaultContentLanguage(
              oldContentLanguage,
            );
            await appModel.prefsRepo.setScanNonJapaneseText(oldScanNonJapanese);
            await appModel.prefsRepo.setExperimentalFocusNavigationEnabled(
              oldFocusNavigation,
            );
            work.deleteSync(recursive: true);
          }
        },
      );
    },
  );
}
