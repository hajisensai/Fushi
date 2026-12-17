import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/app_font_loader.dart';
import 'package:fushi/src/reader/custom_font_file_serving.dart';
import 'package:fushi/src/reader/dictionary_font_css.dart';
import 'package:fushi/src/reader/font_file_health.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/srs/srs_card_origin.dart';
import 'package:path/path.dart' as p;

import '../helpers/test_sfnt.dart';

/// BUG-6230 守卫：**每个**字体用途（[FontTarget.values]）的每个消费端都要排除
/// 「魔数对、结构坏」的文件与「不在」的文件，并照常用上好文件。
///
/// 消费端表是穷尽 switch：新增一个用途不在这里登记它的消费端就编不过，不能绕开
/// `FontFileHealth` 另写一套判据。
typedef _Probe =
    Future<List<String>> Function(
      List<Map<String, dynamic>> fonts,
      String root,
    );

/// 用途 → 消费它的每一条渲染 / 供给路径（名字只用于失败信息）。
List<(String, _Probe)> _consumersOf(FontTarget target) => switch (target) {
  FontTarget.appUi => <(String, _Probe)>[
    ('AppFontLoader.resolveAndLoadAll', _flutterChain),
    // 查词弹窗里界面文案节点的 @font-face（popup_settings_injection 的 uiCss）。
    ('DictionaryFontCss.build (url)', _dictionaryUrl),
    ('serveCustomFontFile', _served),
  ],
  FontTarget.body => <(String, _Probe)>[
    ('ReaderCustomFontCss.build', _readerCss),
    ('serveCustomFontFile', _served),
  ],
  FontTarget.dictionary => <(String, _Probe)>[
    ('DictionaryFontCss.build (url)', _dictionaryUrl),
    ('DictionaryFontCss.build (inline)', _dictionaryInline),
    ('serveCustomFontFile', _served),
  ],
  FontTarget.videoSubtitle => <(String, _Probe)>[
    ('AppFontLoader.resolveAndLoad', _flutterSingle),
  ],
  FontTarget.gameLookup => <(String, _Probe)>[
    ('AppFontLoader.resolveForNativeOverlay', _nativeOverlay),
    ('AppFontLoader.resolveAndLoadAll', _flutterChain),
  ],
  FontTarget.floatingLyric => <(String, _Probe)>[
    ('AppFontLoader.resolveForNativeOverlay', _nativeOverlay),
  ],
  FontTarget.srsCard => <(String, _Probe)>[
    ('ReaderCustomFontCss.build (card origin)', _srsCardCss),
    ('serveCustomFontFile', _served),
    ('AppFontLoader.resolveAndLoadAll', _flutterChain),
  ],
};

Future<List<String>> _flutterChain(
  List<Map<String, dynamic>> fonts,
  String root,
) => AppFontLoader.resolveAndLoadAll(fonts);

Future<List<String>> _flutterSingle(
  List<Map<String, dynamic>> fonts,
  String root,
) async => <String>[?await AppFontLoader.resolveAndLoad(fonts)];

Future<List<String>> _nativeOverlay(
  List<Map<String, dynamic>> fonts,
  String root,
) async {
  final ({String family, String? path})? hit =
      AppFontLoader.resolveForNativeOverlay(
        fonts,
        allowedDirectories: <String>[root],
      );
  return <String>[if (hit != null) '${hit.family}|${hit.path}'];
}

Future<List<String>> _readerCss(
  List<Map<String, dynamic>> fonts,
  String root,
) async {
  final ReaderFontCss css = ReaderCustomFontCss.build(
    fonts,
    allowedDirectories: <String>[root],
  );
  return <String>[css.fontFamily, css.fontFaces];
}

Future<List<String>> _srsCardCss(
  List<Map<String, dynamic>> fonts,
  String root,
) async {
  final ReaderFontCss css = ReaderCustomFontCss.build(
    fonts,
    allowedDirectories: <String>[root],
    fontUrlBuilder: SrsCardOrigin.interceptHttps.fontUrl,
  );
  return <String>[css.fontFamily, css.fontFaces];
}

Future<List<String>> _dictionaryUrl(
  List<Map<String, dynamic>> fonts,
  String root,
) async {
  final ({
    String fontFamily,
    String fontFaces,
    List<String> families,
    List<DictionaryFontFaceSource> faceSources,
  })
  css = DictionaryFontCss.build(
    fonts,
    allowedDirectories: <String>[root],
    fontUrlBuilder: (String path) => 'https://fushi.local/dictfonts/$path',
  );
  return <String>[css.fontFamily, css.fontFaces];
}

Future<List<String>> _dictionaryInline(
  List<Map<String, dynamic>> fonts,
  String root,
) async {
  final ({
    String fontFamily,
    String fontFaces,
    List<String> families,
    List<DictionaryFontFaceSource> faceSources,
  })
  css = DictionaryFontCss.build(fonts, allowedDirectories: <String>[root]);
  return <String>[css.fontFamily, ...css.families];
}

/// 拦截器：白名单是该用途启用的文件，逐个请求，记下放行的。
Future<List<String>> _served(
  List<Map<String, dynamic>> fonts,
  String root,
) async {
  final Set<String> whitelist = enabledFontFilePaths(fonts);
  final List<String> served = <String>[];
  for (final Map<String, dynamic> font in fonts) {
    final String? path = font['path'] as String?;
    if (path == null) continue;
    final CustomFontFileReply reply = await serveCustomFontFile(
      path,
      allowedRoots: <String>[root],
      whitelist: whitelist,
    );
    if (reply is CustomFontFileServed) served.add(p.basename(path));
  }
  return served;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late List<Map<String, dynamic>> fonts;

  setUp(() {
    FontFileHealth.resetForTesting();
    root = Directory.systemTemp.createTempSync('font_target_guard_');
    final String corrupt = p.join(root.path, 'corrupt.ttf');
    File(corrupt).writeAsBytesSync(corruptTestFontBytes());
    final String good = p.join(root.path, 'good.ttf');
    File(good).writeAsBytesSync(buildTestSfnt(family: 'Goodface'));
    // 坏的、不在的排在前面：单字体消费端（字幕、native 浮窗）必须跳过它们取到好文件。
    fonts = <Map<String, dynamic>>[
      <String, dynamic>{
        'name': 'Corruptface',
        'path': corrupt,
        'enabled': true,
      },
      <String, dynamic>{
        'name': 'Missingface',
        'path': p.join(root.path, 'missing.ttf'),
        'enabled': true,
      },
      <String, dynamic>{'name': 'Goodface', 'path': good, 'enabled': true},
    ];
  });
  tearDown(() => root.deleteSync(recursive: true));

  for (final FontTarget target in FontTarget.values) {
    for (final (String name, _Probe probe) in _consumersOf(target)) {
      test('${target.name} · $name：排除坏文件与不在的文件，用上好文件', () async {
        final String out = (await probe(fonts, root.path)).join('\n');
        expect(out, isNot(contains('Corruptface')), reason: out);
        expect(out, isNot(contains('corrupt.ttf')), reason: out);
        expect(out, isNot(contains('Missingface')), reason: out);
        expect(out, isNot(contains('missing.ttf')), reason: out);
        expect(
          out,
          anyOf(contains('Goodface'), contains('good.ttf')),
          reason: out,
        );
      });
    }
  }

  // 判定在后台变了（WOFF / WOFF2 完整解码、引擎拒收）之后，已经下发进 WebView 的字体
  // CSS 也要跟着换：唯一信号是 FontFileHealth.revision。阅读器正文样式表监听它重下发；
  // 词典弹窗字体 CSS 的 memo 把它并进键。
  test('WebView 字体 CSS 的产出方跟着 FontFileHealth.revision 重建', () {
    final String reader = File(
      'lib/src/pages/implementations/reader_fushi_page.dart',
    ).readAsStringSync();
    expect(
      reader,
      contains('listenTo(FontFileHealth.revision, _onFontFileHealthChanged)'),
    );
    expect(
      reader,
      contains(
        'void _onFontFileHealthChanged() => unawaited(_applyStylesLive());',
      ),
    );
    expect(
      File('lib/src/reader/dictionary_font_css.dart').readAsStringSync(),
      contains('FontFileHealth.revision.value'),
    );
  });
}
