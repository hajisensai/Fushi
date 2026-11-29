// BUG-5635 真 app 取证：书内外链只有带用户激活的点击才交系统打开。
//
// 真 Fushi、真 WebView2、真阅读器（合成 EPUB，生产导入路径），外链交给
// [ReaderFushiPage.debugLaunchExternalUrl] 记账、不真拉起浏览器。先由页面脚本试四种
// 不经用户操作的打开方式（`a.click()`、`dispatchEvent(click)`、`window.open`、
// `location.href =`），一次都不许交系统；再经 DevTools 协议投一次真实鼠标点击
// （`Input.dispatchMouseEvent`，带用户激活），必须恰好交系统一次、地址不变；紧接着的
// 合成 `a.click()` 不许借这次激活再开一次。
//
// 跑：在 fushi/ 下
// `dart tool/heavy.dart -- powershell -ExecutionPolicy Bypass -File tool/run_windows_itest.ps1 integration_test/reader_external_link_gesture_itest.dart`
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/models/app_model.dart' show AppModel;
import 'package:fushi/src/pages/implementations/reader_fushi_page.dart'
    show ReaderFushiPage;
import 'package:fushi_engine/epub/epub_importer.dart' show EpubImporter;

import 'helpers/library_fixture.dart'
    show openBookViaProductionPath, readyAppModel, showBooksTab;
import 'helpers/observe_capture.dart'
    show observeScreenshotDir, readerWebViewReady;
import 'support/itest_startup_guard.dart';
import 'support/test_app_launcher.dart';
import 'test_helpers.dart';

const String _kExternal = 'https://example.invalid/fushi-ext';

bool _webViewShown() =>
    find.byKey(const ValueKey<String>('fushi_webview')).evaluate().isNotEmpty;

bool _contentReady() => find
    .byKey(const ValueKey<String>('fushi_content_ready'))
    .evaluate()
    .isNotEmpty;

bool _readerPageGone() => find.byType(ReaderFushiPage).evaluate().isEmpty;

Future<void> _waitFor(
  WidgetTester tester,
  bool Function() ready,
  String label, {
  int maxPolls = 120,
}) async {
  for (int i = 0; i < maxPolls; i++) {
    await tester.pump(const Duration(milliseconds: 500));
    if (ready()) return;
  }
  fail('$label did not become ready');
}

Future<void> _settle(WidgetTester tester, {int ms = 1500}) async {
  for (int waited = 0; waited < ms; waited += 250) {
    await tester.pump(const Duration(milliseconds: 250));
  }
}

String _chapter() {
  final StringBuffer b = StringBuffer();
  for (int i = 1; i <= 20; i++) {
    b.writeln('<p>$i 吾輩は猫である。名前はまだ無い。</p>');
  }
  return '<?xml version="1.0" encoding="utf-8"?>\n'
      '<html xmlns="http://www.w3.org/1999/xhtml"><head><title>一</title></head>'
      '<body>\n<p><a id="ext" href="$_kExternal" '
      'style="display:inline-block;padding:12px;font-size:28px">外部リンク</a></p>\n'
      '$b</body></html>';
}

Uint8List _buildEpub() {
  const String opf =
      '<?xml version="1.0" encoding="utf-8"?>\n<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">'
      '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="uid">external-link-gesture</dc:identifier>'
      '<dc:title>External link gesture</dc:title><dc:language>ja</dc:language></metadata>'
      '<manifest><item id="c1" href="ch1.xhtml" media-type="application/xhtml+xml"/>'
      '<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/></manifest>'
      '<spine><itemref idref="c1"/></spine></package>';
  const String nav =
      '<?xml version="1.0" encoding="utf-8"?>\n<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">'
      '<head><title>nav</title></head><body><nav epub:type="toc"><ol><li><a href="ch1.xhtml">一</a></li></ol></nav></body></html>';
  const String container =
      '<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
      '<rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>';
  final Archive a = Archive();
  void add(String name, String content, {bool store = false}) {
    final List<int> bytes = utf8.encode(content);
    final ArchiveFile f = ArchiveFile(name, bytes.length, bytes);
    if (store) f.compress = false;
    a.addFile(f);
  }

  add('mimetype', 'application/epub+zip', store: true);
  add('META-INF/container.xml', container);
  add('OEBPS/content.opf', opf);
  add('OEBPS/nav.xhtml', nav);
  add('OEBPS/ch1.xhtml', _chapter());
  return Uint8List.fromList(ZipEncoder().encode(a)!);
}

/// 每次跨 WebView 的调用都有上限：卡住就让测试红、写明卡在哪一步，而不是整条 itest
/// 挂到人工掐掉。
const Duration _kCallBound = Duration(seconds: 20);

/// 进度另写 `<evidence>/extlink-progress.log`（runner 只在进程结束时才把 stdout 落盘）。
void _progress(String line) {
  final String text = '[extlink] $line';
  debugPrint(text);
  try {
    File(
      '${observeScreenshotDir().parent.path}/extlink-progress.log',
    ).writeAsStringSync(
      '${DateTime.now().toIso8601String()} $text\n',
      mode: FileMode.append,
      flush: true,
    );
  } on Object {
    // 取证日志写不进去不影响测试本身。
  }
}

Future<Object?> _eval(String js) =>
    ReaderFushiPage.debugEvaluateJavascript!(js).timeout(_kCallBound);

Future<void> _cdp(String method, Map<String, dynamic> params) async {
  await ReaderFushiPage.debugCallDevToolsProtocol!(method, params).timeout(
    _kCallBound,
  );
}

/// 链接中心点（CSS px，视口坐标）；不在视口里返回 null。
Future<({double x, double y})?> _linkCenter() async {
  final Object? raw = await _eval('''
(function(){
  var a = document.getElementById('ext');
  if (!a) return '';
  a.scrollIntoView({block: 'center', inline: 'center'});
  var r = a.getBoundingClientRect();
  return JSON.stringify({x: r.left + r.width / 2, y: r.top + r.height / 2,
      w: window.innerWidth, h: window.innerHeight});
})()
''');
  if (raw is! String || raw.isEmpty) return null;
  final Map<String, dynamic> m = jsonDecode(raw) as Map<String, dynamic>;
  final double x = (m['x'] as num).toDouble();
  final double y = (m['y'] as num).toDouble();
  if (x < 0 || y < 0 || x > (m['w'] as num) || y > (m['h'] as num)) {
    return null;
  }
  return (x: x, y: y);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('reader external link opens only on a real user activation', (
    WidgetTester tester,
  ) async {
    await runFushiItest(
      label: 'extlink',
      body: () async {
        await launchFushiTestApp();
        expect(await waitForHome(tester), isTrue);
        await tester.pump(const Duration(seconds: 2));
        final AppModel appModel = await readyAppModel(tester);
        await showBooksTab(tester);
        final String bookKey = await EpubImporter.import(
          db: appModel.database,
          bytes: _buildEpub(),
          fileName: 'external_link_gesture.epub',
        );

        final List<Uri> launched = <Uri>[];
        ReaderFushiPage.debugLaunchExternalUrl = (Uri uri) async {
          launched.add(uri);
        };
        final Map<String, String> results = <String, String>{};
        try {
          await openBookViaProductionPath(tester, bookKey);
          await _waitFor(tester, _webViewShown, 'reader WebView');
          await _waitFor(tester, _contentReady, 'content', maxPolls: 240);
          await _waitFor(tester, readerWebViewReady, 'debug hooks');
          await _settle(tester, ms: 3000);
          _progress('reader ready');
          expect(
            await _eval("!!document.getElementById('ext')"),
            isTrue,
            reason: 'chapter with the external link is not on screen',
          );

          // 1. 页面脚本不经用户操作的四种打开方式：一次都不许交系统。
          for (final MapEntry<String, String> attempt in <String, String>{
            'a.click()': "document.getElementById('ext').click(); true",
            'dispatchEvent(click)':
                "document.getElementById('ext').dispatchEvent("
                "new MouseEvent('click', {bubbles: true, cancelable: true})); true",
            'window.open': "window.open('$_kExternal?via=open'); true",
            'location.href=':
                "setTimeout(function(){ location.href = '$_kExternal?via=location'; }, 0); true",
          }.entries) {
            _progress('scripted ${attempt.key}');
            await _eval(attempt.value);
            await _settle(tester);
            results['scripted ${attempt.key}'] = 'launched=${launched.length}';
            expect(
              launched,
              isEmpty,
              reason: '${attempt.key} opened an external app without a gesture',
            );
          }
          // location= 被取消：阅读器文档还在（没被换成外站 / 空白页）。
          expect(
            await _eval("!!document.getElementById('ext')"),
            isTrue,
            reason: 'gesture-less location= replaced the reader document',
          );

          // 2. 真实鼠标点击（DevTools 协议投的输入带用户激活）：恰好交系统一次。
          final ({double x, double y})? at = await _linkCenter();
          expect(at, isNotNull, reason: 'external link is not in the viewport');
          for (final String type in <String>['mousePressed', 'mouseReleased']) {
            _progress('trusted $type at $at');
            await _cdp('Input.dispatchMouseEvent', <String, dynamic>{
              'type': type,
              'x': at!.x,
              'y': at.y,
              'button': 'left',
              'buttons': type == 'mousePressed' ? 1 : 0,
              'clickCount': 1,
            });
          }
          for (int i = 0; i < 20 && launched.isEmpty; i++) {
            await tester.pump(const Duration(milliseconds: 250));
          }
          results['trusted click'] = 'launched=$launched';
          _progress('after trusted click: launched=$launched');
          expect(launched, <Uri>[Uri.parse(_kExternal)]);

          // 3. 这次激活用过了：紧接着的合成点击不许再开一次。
          await _eval("document.getElementById('ext').click(); true");
          await _settle(tester);
          results['scripted after trusted'] = 'launched=${launched.length}';
          expect(launched, hasLength(1));

          Navigator.of(tester.element(find.byType(ReaderFushiPage))).pop();
          await _waitFor(tester, _readerPageGone, 'reader closed');
          await tester.pump(const Duration(seconds: 1));
        } finally {
          ReaderFushiPage.debugLaunchExternalUrl = null;
          _progress('RESULTS ${jsonEncode(results)} launched=$launched');
        }
      },
    );
  });
}
