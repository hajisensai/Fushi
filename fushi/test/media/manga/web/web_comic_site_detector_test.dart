import 'dart:convert';
import 'dart:io';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/media/manga/web/web_comic_chapter.dart';
import 'package:fushi/src/media/manga/web/web_comic_scan.dart';
import 'package:fushi/src/media/manga/web/web_comic_site_detector.dart';
import 'package:fushi/src/media/manga/web/web_comic_site_rule.dart';

/// 只实现 `callAsyncJavaScript` 的假 WebView：记下调用次数，按 [respond] 回结果。
class _FakeDetectController implements InAppWebViewController {
  _FakeDetectController(this.respond);

  final CallAsyncJavaScriptResult? Function(String functionBody) respond;
  final List<String> bodies = <String>[];

  @override
  Future<CallAsyncJavaScriptResult?> callAsyncJavaScript({
    required String functionBody,
    Map<String, dynamic> arguments = const <String, dynamic>{},
    ContentWorld? contentWorld,
  }) async {
    bodies.add(functionBody);
    return respond(functionBody);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 一条用全 `detect` / `chapterKeyPattern` / `script` 取图的示例规则：随包规则表目前没有
/// 站点用到这三样，机制靠它测。
const String _kGalleryRules = r'''
{"rules": [
    {
      "id": "gallery",
      "name": "Gallery",
      "hosts": [
        "gallery.test"
      ],
      "chapterUrlPattern": "^/(?:reader|doujinshi|manga|artistcg|gamecg|imageset)/(?:[^/?#]*-)?(?<id>\\d+)\\.html$",
      "seriesKeyPattern": "(\\d+)\\.html(?:[?#]|$)",
      "chapterKeyPattern": "(\\d+)\\.html(?:[?#]|$)",
      "detect": "var g = window.galleryinfo;\nreturn !!(g && Array.isArray(g.files) && g.files.length > 0 && g.type !== 'anime');",
      "images": {
        "mode": "script",
        "code": "for (var i = 0; i < 30 && !(window.galleryinfo && Array.isArray(window.galleryinfo.files)); i++) {\n  await new Promise(function (r) { setTimeout(r, 200); });\n}\nvar g = window.galleryinfo;\nif (!g || !Array.isArray(g.files) || g.type === 'anime' || typeof window.url_from_url_from_hash !== 'function') return [];\nreturn g.files.map(function (f) { return window.url_from_url_from_hash(g.id, f, 'webp'); });"
      },
      "referer": "origin",
      "verified": false
    }
]}''';

WebComicScanResult _galleryScan(String url) => WebComicScanResult(
  pageUrl: Uri.parse(url).removeFragment(),
  title: 'Gallery 42',
  images: const <WebComicScannedImage>[
    WebComicScannedImage(url: 'https://w1.example/42/aa.webp'),
  ],
  ruleId: 'gallery',
);

/// 拍板台 PWWovB_nw2：内置浏览器打开画廊站的画廊页 / 阅读页认不出漫画。照 ComicRead 的
/// 站点适配：页面数据 `galleryinfo.files`（非 anime）判定漫画页，页图用站点自己的
/// `url_from_url_from_hash(id, file, 'webp')` 拼。
void main() {
  final WebComicRuleSet rules = WebComicRuleSet.parse(_kGalleryRules);
  final WebComicSiteRule gallery = rules.byId('gallery')!;

  /// 在 node 里跑一段 JS（[prelude] 布置假页面），脚本最后打印的 JSON 为结果。
  Future<Object?> runNode(String source) async {
    final Directory dir = Directory.systemTemp.createTempSync('comic-detect-');
    try {
      final File script = File('${dir.path}/run.js')..writeAsStringSync(source);
      final ProcessResult result = await Process.run('node', <String>[
        script.path,
      ], runInShell: Platform.isWindows);
      expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
      return jsonDecode((result.stdout as String).trim());
    } finally {
      dir.deleteSync(recursive: true);
    }
  }

  /// 跑 示例规则的 detect（经真实的限时轮询包装）。
  Future<Object?> detect(String prelude) => runNode('''
global.window = global;
$prelude
(async function () {
${webComicDetectFunctionBody(gallery.detect!, budget: const Duration(milliseconds: 800), interval: const Duration(milliseconds: 50))}
})().then(function (v) { console.log(JSON.stringify(v)); });
''');

  group('画廊站点规则', () {
    test('画廊页（含 imageset）与阅读页都命中，动画页 / 列表页 / 首页不命中', () {
      for (final String url in <String>[
        'https://gallery.test/imageset/%E9%80%9A%E5%85%B3-%E4%B8%AD%E6%96%87-4333260.html#1',
        'https://gallery.test/doujinshi/some-title-japanese-4333260.html',
        'https://gallery.test/manga/x-123.html',
        'https://gallery.test/reader/4333260.html#3',
      ]) {
        expect(rules.matchChapter(Uri.parse(url))?.id, 'gallery', reason: url);
      }
      for (final String url in <String>[
        'https://gallery.test/anime/x-4333260.html',
        'https://gallery.test/type/imageset-all.html',
        'https://gallery.test/tag/female%3Aponytail-all.html',
        'https://gallery.test/',
      ]) {
        expect(rules.matchChapter(Uri.parse(url)), isNull, reason: url);
      }
    });

    test('画廊页与阅读页是同一本（作品身份只认画廊 id）', () {
      expect(
        gallery.seriesKeyOf(
          Uri.parse(
            'https://gallery.test/imageset/t-%E4%B8%AD%E6%96%87-42.html#1',
          ),
        ),
        'gallery.test/42',
      );
      expect(
        gallery.seriesKeyOf(Uri.parse('https://gallery.test/reader/42.html#7')),
        'gallery.test/42',
      );
    });

    test('画廊页与阅读页是同一章：先后从两个入口入库只留一个章节', () {
      const String galleryPage =
          'https://gallery.test/doujinshi/some-title-japanese-42.html';
      const String reader = 'https://gallery.test/reader/42.html#3';
      expect(gallery.chapterKeyOf(Uri.parse(galleryPage)), 'gallery.test/42');
      expect(gallery.chapterKeyOf(Uri.parse(reader)), 'gallery.test/42');
      expect(
        webComicChapterKey(Uri.parse(reader), rule: gallery),
        webComicChapterKey(Uri.parse(galleryPage), rule: gallery),
      );

      OnlineMangaLibraryEntry entryOf(String url) => webComicEntryFromScan(
        _galleryScan(url),
        rule: gallery,
        nowMs: 1000,
        nextLabel: 'next',
        prevLabel: 'prev',
      );
      final OnlineMangaLibraryEntry first = entryOf(galleryPage);
      final OnlineMangaLibraryEntry second = entryOf(reader);
      expect(second.series.key, first.series.key);
      final List<OnlineMangaChapter> merged = mergeWebComicChapters(
        first.chapters,
        second.chapters,
        currentKey: webComicChapterKey(
          _galleryScan(reader).pageUrl,
          rule: gallery,
        ),
      );
      expect(merged, hasLength(1));
      // 就地换成最近一次扫到的（地址跟着最近的入口走，扫图仍可用）。
      expect(
        WebComicChapterData.fromRaw(merged.single.raw)!.url.toString(),
        'https://gallery.test/reader/42.html',
      );
    });

    test('没写 chapterKeyPattern 的规则：章节身份仍是去掉 fragment 的地址', () {
      const WebComicSiteRule plain = WebComicSiteRule(
        id: 'p',
        name: 'P',
        hosts: <String>['p.test'],
        chapterUrlPattern: r'^/c/\d+$',
        images: WebComicDomImageSource(
          selector: 'img',
          attributes: <String>['src'],
        ),
      );
      expect(plain.chapterKeyOf(Uri.parse('https://p.test/c/1')), isNull);
      expect(
        webComicChapterKey(Uri.parse('https://p.test/c/1#p3'), rule: plain),
        'https://p.test/c/1',
      );
      expect(
        webComicChapterKey(Uri.parse('https://p.test/c/1#p3')),
        'https://p.test/c/1',
      );
    });

    test('页图取自站点自己的 URL 构造（ComicRead 同款），带站点 Referer', () async {
      expect(gallery.referer, WebComicRefererMode.origin);
      expect(gallery.images, isA<WebComicScriptImageSource>());
      final String code = (gallery.images as WebComicScriptImageSource).code;
      final Object? urls = await runNode('''
global.window = global;
var galleryinfo = {id: 42, type: 'imageset', files: [{hash: 'aa'}, {hash: 'bb'}]};
global.galleryinfo = galleryinfo;
global.url_from_url_from_hash = function (id, f, dir) {
  return 'https://w1.example/' + id + '/' + f.hash + '.' + dir;
};
(async function (ctx) {
$code
})({}).then(function (v) { console.log(JSON.stringify(v)); });
''');
      expect(urls, <String>[
        'https://w1.example/42/aa.webp',
        'https://w1.example/42/bb.webp',
      ]);
    });
  });

  group('页面侧判据（detect）', () {
    test('数据已在页面上：是漫画页', () async {
      expect(
        webComicDetectVerdict(
          await detect(
            "global.galleryinfo = {type: 'imageset', files: [{hash: 'a'}]};",
          ),
        ),
        isTrue,
      );
    });

    test('数据异步到（阅读页 \$.getScript）：等到了就是', () async {
      expect(
        webComicDetectVerdict(
          await detect(
            "setTimeout(function () { global.galleryinfo = {type: 'manga', "
            "files: [{hash: 'a'}]}; }, 200);",
          ),
        ),
        isTrue,
      );
    });

    test('动画画廊 / 没有页 / 到点也没数据：不是', () async {
      expect(
        webComicDetectVerdict(
          await detect(
            "global.galleryinfo = {type: 'anime', files: [{hash: 'a'}]};",
          ),
        ),
        isFalse,
      );
      expect(
        webComicDetectVerdict(
          await detect("global.galleryinfo = {type: 'manga', files: []};"),
        ),
        isFalse,
      );
      expect(webComicDetectVerdict(await detect('')), isFalse);
    });

    test('detect 抛错按「还不是」处理，不冒出去', () async {
      final Object? value = await runNode('''
(async function () {
${webComicDetectFunctionBody('throw new Error("boom");', budget: const Duration(milliseconds: 100), interval: const Duration(milliseconds: 20))}
})().then(function (v) { console.log(JSON.stringify(v)); });
''');
      expect(webComicDetectVerdict(value), isFalse);
    });

    test('回传值解码：1 / "1" / true 为是，其余为否', () {
      expect(webComicDetectVerdict(1), isTrue);
      expect(webComicDetectVerdict('1'), isTrue);
      expect(webComicDetectVerdict(true), isTrue);
      expect(webComicDetectVerdict(0), isFalse);
      expect(webComicDetectVerdict(null), isFalse);
      expect(webComicDetectVerdict('true'), isFalse);
    });

    test('规则解析带上 detect；空串当没有', () {
      final WebComicRuleSet parsed = WebComicRuleSet.parse('''
{"rules": [
  {"id": "a", "name": "A", "hosts": ["a.com"], "chapterUrlPattern": "^/c/",
   "images": {"mode": "dom", "selector": "img"}, "detect": "return true;"},
  {"id": "b", "name": "B", "hosts": ["b.com"], "chapterUrlPattern": "^/c/",
   "images": {"mode": "dom", "selector": "img"}, "detect": "  "}
]}''');
      expect(parsed.byId('a')!.detect, 'return true;');
      expect(parsed.byId('b')!.detect, isNull);
    });

    test('chapterKeyPattern 编译不过：整条规则丢弃', () {
      final WebComicRuleSet parsed = WebComicRuleSet.parse('''
{"rules": [
  {"id": "a", "name": "A", "hosts": ["a.com"], "chapterUrlPattern": "^/c/",
   "images": {"mode": "dom", "selector": "img"}, "chapterKeyPattern": "("}
]}''');
      expect(parsed.byId('a'), isNull);
    });
  });

  group('站点判定接线（WebComicSiteComicDetector.isComicPage）', () {
    final WebComicRuleSet demoRules = WebComicRuleSet.parse(r'''
{"rules": [
  {"id": "plain", "name": "Plain", "hosts": ["plain.test"],
   "chapterUrlPattern": "^/c/\\d+$", "images": {"mode": "dom", "selector": "img"}},
  {"id": "checked", "name": "Checked", "hosts": ["checked.test"],
   "chapterUrlPattern": "^/g/\\d+$", "images": {"mode": "dom", "selector": "img"},
   "detect": "return window.ok;"}
]}''');
    WebComicSiteComicDetector detector() =>
        WebComicSiteComicDetector(rules: () async => demoRules);

    test('地址没被规则覆盖：null，不跑页面脚本', () async {
      final _FakeDetectController controller = _FakeDetectController(
        (_) => fail('不该跑页面脚本'),
      );
      expect(
        await detector().isComicPage(
          controller,
          Uri.parse('https://plain.test/list'),
        ),
        isNull,
      );
      expect(
        await detector().isComicPage(
          controller,
          Uri.parse('https://other.test/c/1'),
        ),
        isNull,
      );
      expect(controller.bodies, isEmpty);
    });

    test('规则没写 detect：命中地址就是漫画页，不跑页面脚本', () async {
      final _FakeDetectController controller = _FakeDetectController(
        (_) => fail('不该跑页面脚本'),
      );
      expect(
        await detector().isComicPage(
          controller,
          Uri.parse('https://plain.test/c/7'),
        ),
        isTrue,
      );
      expect(controller.bodies, isEmpty);
    });

    test('写了 detect：照页面回传判定；脚本报错 / 无结果当不是', () async {
      Future<bool?> run(CallAsyncJavaScriptResult? result) async {
        final _FakeDetectController controller = _FakeDetectController(
          (_) => result,
        );
        final bool? verdict = await detector().isComicPage(
          controller,
          Uri.parse('https://checked.test/g/3'),
        );
        expect(controller.bodies, hasLength(1));
        expect(controller.bodies.single, contains('return window.ok;'));
        return verdict;
      }

      expect(await run(CallAsyncJavaScriptResult(value: 1)), isTrue);
      expect(await run(CallAsyncJavaScriptResult(value: 0)), isFalse);
      expect(
        await run(CallAsyncJavaScriptResult(error: 'ReferenceError')),
        isFalse,
      );
      expect(await run(null), isFalse);
    });
  });
}
