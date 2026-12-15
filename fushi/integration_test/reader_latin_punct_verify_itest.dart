/// 真 app 复测：英文书里的弯撇号 / 弯引号 / 破折号必须用拉丁字形（不是 CJK 字体的
/// 全角字形，「don’ t」那种），日文书里的同一批标点保持全角——在阅读器 paginated /
/// continuous / vn 三种模式各验一遍。
///
/// 量法：在真实渲染出来的正文里用 Range 量每个标点的行内尺寸（横排量宽、竖排量高），
/// 除以字号得到 em 宽。拉丁字形的 ’ 约 0.2–0.35em，CJK 全角字形是 1em。同时打印
/// `<html lang>`、正文段落继承到的 lang 与 body 的计算 `font-family`，失败时能直接看出
/// 是哪一环错了。
///
/// 只读正文、不查词，不需要键盘驱动；截图走 [captureReaderWebView]（离屏可用）。
///
/// 日文书的「全角」只在 Windows 上按宽度断言：那里的 CJK 字体（Yu Mincho 等）弯引号
/// 默认就是全角字形。Apple 的 Hiragino / 宋体弯引号本身是比例字形（竖排里旋转后约
/// 0.3–0.55em，Safari 同样），宽度不说明问题；各平台共同的判据是日文书不被本修复
/// 波及——计算样式 `font-variant-east-asian` 仍为 normal。
///
/// Windows：tool/run_windows_itest.ps1 integration_test/reader_latin_punct_verify_itest.dart
/// macOS：`flutter test integration_test/reader_latin_punct_verify_itest.dart -d macos`
/// （WebKit；BUG-6213 Apple 侧复测）
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart' show FlutterExceptionHandler;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart' show AppModel;
import 'package:fushi/src/pages/implementations/reader_fushi_page.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';
import 'package:fushi_audio/fushi_audio.dart' show EpubBuilder;
import 'package:fushi_engine/epub/epub_importer.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'helpers/library_fixture.dart'
    show openBookViaProductionPath, readyAppModel, showBooksTab;
import 'helpers/observe_capture.dart';
import 'support/itest_startup_guard.dart';
import 'support/test_app_launcher.dart';
import 'test_helpers.dart';

typedef _RunJs = Future<dynamic> Function(String source);

/// 一本测试书：语言、正文段落、要量的标点与期望。
class _Book {
  const _Book({
    required this.lang,
    required this.paragraph,
    required this.marks,
    required this.latin,
    this.customFont,
  });

  final String lang;

  /// 非 null = 把正文字体设成这个系统字体再量（用户自己选了 CJK 字体读英文书）。
  final String? customFont;

  String get label => customFont == null
      ? lang
      : '$lang-${customFont!.replaceAll(' ', '').toLowerCase()}';
  final String paragraph;
  final List<String> marks;

  /// true = 这些标点必须是拉丁窄字形；false = 必须保持 CJK 全角字形。
  final bool latin;
}

const _Book _enBook = _Book(
  lang: 'en',
  paragraph: 'I don’t know. She said “yes” — then ‘no’ again.',
  marks: <String>['’', '“', '”', '‘'],
  latin: true,
);

/// 只在 paginated 下多量的「用户选了 CJK 正文字体」场景（CSS 三模式同源）。
/// 字体取本平台真实存在的 CJK 字体（不存在的字名会静默落回 `serif`，量不出东西）。
final List<_Book> _customFontBooks = <_Book>[
  for (final String font in _platformCjkFonts())
    _Book(
      lang: 'en',
      paragraph: 'I don’t know. She said “yes” — then ‘no’ again.',
      marks: const <String>['’', '“', '”', '‘'],
      latin: true,
      customFont: font,
    ),
];

List<String> _platformCjkFonts() {
  if (Platform.isMacOS || Platform.isIOS) {
    return const <String>[
      'Hiragino Mincho ProN',
      'Hiragino Sans',
      'Songti SC',
      'PingFang SC',
    ];
  }
  return const <String>['Noto Serif JP', 'Yu Mincho'];
}

/// 日文书的标点宽度只在 Windows 上断言全角（见 library 注释）。
bool get _assertCjkFullWidth => Platform.isWindows;

const List<_Book> _books = <_Book>[
  _enBook,
  _Book(
    lang: 'ja',
    paragraph: '彼は“はい”と言った。‘それ’でいい。',
    marks: <String>['“', '”', '‘', '’'],
    latin: false,
  ),
];

/// 量 `#p0` 里每个标点第一次出现处的行内尺寸（em）。
String _measureJs(List<String> marks) =>
    '''
JSON.stringify((function () {
  var marks = ${jsonEncode(marks)};
  var para = document.getElementById('p0');
  var out = { found: !!para, widths: {}, htmlLang: document.documentElement.getAttribute('lang') || '',
    xmlLang: document.documentElement.getAttribute('xml:lang') || '',
    bodyLang: document.body ? (document.body.getAttribute('lang') || '') : '',
    paraLang: '', bodyFont: document.body ? getComputedStyle(document.body).fontFamily : '',
    paraFont: '', writingMode: '', fontSize: 0, featureSettings: '', eastAsian: '' };
  if (!para) return out;
  var langEl = para.closest('[lang]');
  out.paraLang = langEl ? langEl.getAttribute('lang') : '';
  var cs = getComputedStyle(para);
  out.paraFont = cs.fontFamily;
  out.writingMode = cs.writingMode;
  out.featureSettings = cs.fontFeatureSettings;
  out.eastAsian = cs.fontVariantEastAsian;
  var fs = parseFloat(cs.fontSize);
  out.fontSize = fs;
  var vertical = cs.writingMode.indexOf('vertical') === 0;
  var walker = document.createTreeWalker(para, NodeFilter.SHOW_TEXT);
  var nodes = [];
  var n;
  while ((n = walker.nextNode())) nodes.push(n);
  marks.forEach(function (m) {
    for (var i = 0; i < nodes.length; i++) {
      var at = nodes[i].data.indexOf(m);
      if (at < 0) continue;
      var r = document.createRange();
      r.setStart(nodes[i], at);
      r.setEnd(nodes[i], at + 1);
      var b = r.getBoundingClientRect();
      out.widths[m] = Math.round(((vertical ? b.height : b.width) / fs) * 1000) / 1000;
      return;
    }
    out.widths[m] = -1;
  });
  return out;
})())
''';

Uint8List _bookEpub(_Book book, String mode) {
  final String xhtml =
      '<?xml version="1.0" encoding="utf-8"?>\n'
      '<html xmlns="http://www.w3.org/1999/xhtml" xml:lang="${book.lang}" '
      'lang="${book.lang}">\n'
      '<head><title>Punct ${book.lang}</title></head>\n'
      '<body>\n<p id="p0">${book.paragraph}</p>\n</body></html>';
  final Uint8List epub = EpubBuilder.assemble(
    title: 'Latin punct ${book.label} $mode',
    uidPrefix: 'latin-punct-${book.label}-$mode-',
    chapterXhtmls: <String>[xhtml],
  );
  if (book.lang == 'ja') return epub;
  // EpubBuilder 的 OPF 写死 `dc:language ja`。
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
              '<dc:language>${book.lang}</dc:language>',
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

Future<void> _closeReader(WidgetTester tester) async {
  if (find.byType(ReaderFushiPage).evaluate().isEmpty) return;
  Navigator.of(tester.element(find.byType(ReaderFushiPage))).pop();
  await _waitFor(
    tester,
    () => find.byType(ReaderFushiPage).evaluate().isEmpty,
    '阅读器必须能正常关闭',
  );
}

Future<Map<String, Object?>> _runBook(
  WidgetTester tester,
  AppModel appModel,
  String mode,
  _Book book,
) async {
  await ReaderFushiSource.instance.setCustomFonts(<Map<String, dynamic>>[
    if (book.customFont != null) <String, dynamic>{'name': book.customFont},
  ]);
  await showBooksTab(tester);
  final String bookKey = await EpubImporter.import(
    db: appModel.database,
    bytes: _bookEpub(book, mode),
    fileName: 'latin_punct_${book.label}_$mode.epub',
  );
  await openBookViaProductionPath(tester, bookKey);
  await _waitFor(
    tester,
    () => find
        .byKey(const ValueKey<String>('fushi_content_ready'))
        .evaluate()
        .isNotEmpty,
    '[$mode/${book.label}] 正文必须加载完成',
    polls: 240,
  );
  await tester.pump(const Duration(seconds: 2));
  final _RunJs eval = ReaderFushiPage.debugEvaluateJavascript!;
  final Object? raw = await eval(_measureJs(book.marks));
  final Map<String, dynamic> m = raw is Map
      ? Map<String, dynamic>.from(raw)
      : jsonDecode(raw.toString()) as Map<String, dynamic>;
  final ObserveShot shot = await captureReaderWebView(
    'latin-punct-$mode-${book.label}',
  );
  final Map<String, Object?> record = <String, Object?>{
    'mode': mode,
    'lang': book.lang,
    'label': book.label,
    'shot': shot.saved,
    ...m,
  };
  debugPrint('[latin-punct] ${jsonEncode(record)}');
  await _closeReader(tester);
  return record;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'Reader punctuation glyphs follow the book language '
    '(paginated / continuous / vn x en / ja)',
    timeout: const Timeout(Duration(minutes: 12)),
    (WidgetTester tester) async {
      await runFushiItest(
        label: 'latin-punct',
        body: () async {
          final FlutterExceptionHandler? testErrorHandler =
              FlutterError.onError;
          await launchFushiTestApp();
          expect(await waitForHome(tester), isTrue);
          FlutterError.onError = testErrorHandler;
          final AppModel appModel = await readyAppModel(tester);
          final ReaderFushiSource source = ReaderFushiSource.instance;
          final ReaderViewMode oldViewMode = source.readerViewMode;
          final int oldRevealSpeed = source.readerVisualNovelRevealSpeed;
          final bool oldLyricsMode = source.lyricsMode;
          final List<Map<String, dynamic>> oldFonts =
              List<Map<String, dynamic>>.of(
                appModel.readerSettings?.customFonts ??
                    const <Map<String, dynamic>>[],
              );
          final List<Map<String, Object?>> all = <Map<String, Object?>>[];
          try {
            await source.setReaderVisualNovelRevealSpeed(0);
            await source.setLyricsMode(false);
            for (final String mode in <String>[
              'paginated',
              'continuous',
              'vn',
            ]) {
              await source.setReaderViewMode(ReaderViewMode.fromStored(mode));
              for (final _Book book in <_Book>[
                ..._books,
                if (mode == 'paginated') ..._customFontBooks,
              ]) {
                all.add(await _runBook(tester, appModel, mode, book));
              }
            }
          } finally {
            File(
              p.join(observeScreenshotDir().parent.path, 'latin-punct.json'),
            ).writeAsStringSync(
              const JsonEncoder.withIndent('  ').convert(all),
            );
            await _closeReader(tester);
            await source.setCustomFonts(oldFonts);
            await source.setReaderViewMode(oldViewMode);
            await source.setReaderVisualNovelRevealSpeed(oldRevealSpeed);
            await source.setLyricsMode(oldLyricsMode);
          }
          // 全部量完再断言：一次运行就能看到三模式 × 两语言的完整数据。
          expect(all, hasLength(6 + _customFontBooks.length));
          for (final Map<String, Object?> r in all) {
            final _Book book = <_Book>[
              ..._books,
              ..._customFontBooks,
            ].firstWhere((_Book b) => b.label == r['label']);
            expect(r['found'], isTrue, reason: '正文段落必须渲染出来：$r');
            final Map<String, dynamic> widths = Map<String, dynamic>.from(
              r['widths']! as Map,
            );
            // 英文书注入了 `pwid`，日文书不被波及（各平台同一判据）。
            expect(
              r['eastAsian'],
              book.latin ? contains('proportional-width') : 'normal',
              reason: '[${r['mode']}/${r['label']}] font-variant-east-asian：$r',
            );
            for (final String mark in book.marks) {
              final double w = (widths[mark] as num).toDouble();
              if (book.latin) {
                expect(
                  w > 0 && w < 0.6,
                  isTrue,
                  reason:
                      '[${r['mode']}/${r['label']}] $mark 必须是拉丁窄字形'
                      '（< 0.6em），实际 ${w}em：$r',
                );
              } else if (_assertCjkFullWidth) {
                expect(
                  w >= 0.85,
                  isTrue,
                  reason:
                      '[${r['mode']}/${r['label']}] $mark 必须保持全角字形'
                      '（>= 0.85em），实际 ${w}em：$r',
                );
              }
            }
          }
        },
      );
    },
  );
}
