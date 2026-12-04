import 'dart:collection';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/field_declaration_scan.dart';
import '../helpers/source_guard.dart';
import 'reader_fushi_page_source_corpus.dart';

/// BUG-270 (TODO-296 B) 守卫：锁定跨章 sanitize-HTML LRU 缓存 + 下一章预取的接线。
///
/// reader_fushi_page.dart 太重（WebView + DB + profile providers）不便整页 mount，
/// 故缓存/预取/失效的接线用源码扫描守住；LRU 的淘汰/命中语义用一份与实现等价的
/// 纯算法行为测试覆盖（证明算法正确，源码守卫证明它被正确接到三个点）。
void main() {
  group('cross-chapter HTML cache wiring (BUG-270)', () {
    late String src;

    setUpAll(() {
      // TODO-589 batch8: _interceptRequest / _cachedChapterHtml /
      // _putChapterHtml / _buildSanitizedChapterHtml /
      // _prefetchAdjacentChapter / _onChapterLoadComplete 已搬到
      // reader_fushi/webview.part.dart，故改读「主壳 + 全部 part」合并语料。
      // TODO-2527: 语料先掩码 + 窗口改花括号配对。旧写法七个窗口全是「本方法名 →
      // **下一个**方法名」的文本切片（其中两个直接切到语料尾部），窗口里夹着别的方法
      // 体和大段注释；`_kChapterHtmlCacheLimit` / `_prefetchingHtmlPath` /
      // `scheduleMicrotask` 这些串本来就写在生产注释里，要求型断言可被注释单独满足、
      // 禁止型断言可被注释误判红。
      src = maskCommentsAndScriptLines(readReaderPageSource());
    });

    test('HTML 缓存是有界 LRU（LinkedHashMap + 容量上限）', () {
      // 按语法树取字段 `_sanitizedHtmlCache` 的声明类型：字段名与类型都是节点，
      // dart format 折行不影响，别处同名的类型串（局部变量、注释）不能顶替。
      expect(
        <String?>[
          for (final String file in readerFushiPageFiles())
            ...declaredFieldTypes(
              File(file).readAsStringSync(),
              '_sanitizedHtmlCache',
            ),
        ],
        <String>['LinkedHashMap<EpubResolvedPath, SanitizedChapterHtml>'],
        reason: '跨章 HTML 缓存必须用 LinkedHashMap 维护 LRU 顺序',
      );
      expect(
        containsCodeLine(src, 'static const int _kChapterHtmlCacheLimit'),
        isTrue,
        reason: '缓存必须有界，防无限增长',
      );
    });

    test('HTML 资源分支经缓存提供，而非每次原地重建', () {
      final String payloadBody = methodBody(
        src,
        'Future<_ReaderResourceResponse> _readerResourcePayload(',
      );
      expect(
        containsCodeLine(
          payloadBody,
          '_buildAndCacheChapterHtml(resolved, data)',
        ),
        isTrue,
        reason:
            'HTML 冷路径必须走 _buildAndCacheChapterHtml（构建后入缓存），'
            '不能在资源分支里内联 sanitize+inject',
      );

      // novel-17d：缓存命中不读盘。两份按路径键控的缓存（章节 HTML LRU、样式表净化
      // 缓存）必须在 `readAsBytes` **之前**查；旧实现先整章读盘再查缓存，命中时字节白读。
      final int htmlLookup = payloadBody.indexOf(
        '_cachedChapterHtml(resolved)',
      );
      final int cssLookup = payloadBody.indexOf('_sanitizedCssCache[resolved]');
      final int read = payloadBody.indexOf('await file.readAsBytes()');
      expect(htmlLookup, greaterThanOrEqualTo(0), reason: 'HTML 缓存查找缺失');
      expect(cssLookup, greaterThanOrEqualTo(0), reason: 'CSS 缓存查找缺失');
      expect(read, greaterThanOrEqualTo(0), reason: '冷路径读盘缺失');
      expect(
        htmlLookup < read && cssLookup < read,
        isTrue,
        reason: '缓存检查必须在读盘之前（novel-17d：先查后读）',
      );
      // 缓存检查必须在在线章取正文与 404 判定之后：在线书取回正文时丢弃该章条目，
      // 先查缓存会把占位页的旧条目发出去。
      final int ensureOnline = payloadBody.indexOf('_ensureOnlineChapter(');
      final int notFound = payloadBody.indexOf("_notFound('resource not found");
      expect(ensureOnline, greaterThanOrEqualTo(0));
      expect(notFound, greaterThanOrEqualTo(0));
      expect(
        ensureOnline < htmlLookup && notFound < htmlLookup,
        isTrue,
        reason: '缓存检查放在 _ensureOnlineChapter 与 404 判定之后',
      );

      final String interceptBody = methodBody(
        src,
        'Future<WebResourceResponse?> _interceptRequest(',
      );
      expect(
        containsCodeLine(interceptBody, '_readerResourcePayload(url)'),
        isTrue,
        reason:
            '_interceptRequest 必须复用共享资源分支，避免 https/custom-scheme '
            '两套路径绕过 HTML 缓存',
      );
    });

    test('_cachedChapterHtml 命中即把条目顶到 MRU', () {
      final String body = methodBody(
        src,
        'SanitizedChapterHtml? _cachedChapterHtml(',
      );
      expect(
        containsCodeLine(body, '_sanitizedHtmlCache.remove(filePath)'),
        isTrue,
      );
      expect(
        containsCodeLine(body, '_sanitizedHtmlCache[filePath] = cached'),
        isTrue,
        reason: '命中时移除再插入 = 顶到最近使用',
      );
    });

    test('_putChapterHtml 超限淘汰最旧条目', () {
      final String body = methodBody(src, 'void _putChapterHtml(');
      expect(containsCodeLine(body, '_kChapterHtmlCacheLimit'), isTrue);
      expect(
        containsCodeLine(
          body,
          '_sanitizedHtmlCache.remove(_sanitizedHtmlCache.keys.first)',
        ),
        isTrue,
        reason: '超限时淘汰 keys.first（最旧/最久未用）',
      );
      // 旧写法拿 `_buildSanitizedChapterHtml` 当右边界，顺带证明了它存在。
      // 换成花括号配对后不再需要它定边界，存在性单独锁住。
      expect(
        containsCodeLine(
          src,
          'SanitizedChapterHtml _buildSanitizedChapterHtml(',
        ),
        isTrue,
        reason: 'sanitize+inject 构建入口必须还在',
      );
    });

    test('样式失效必须清空 HTML 缓存（styleTag 烘进缓存条目）', () {
      final String body = methodBody(src, 'void _invalidateStyleCache()');
      expect(containsCodeLine(body, '_cachedStyleTag = null'), isTrue);
      expect(
        containsCodeLine(body, '_sanitizedHtmlCache.clear()'),
        isTrue,
        reason: '改字号/字体/主题后，缓存里旧 styleTag 的 HTML 必须丢弃',
      );
    });

    test('翻章后预取下一章并去重在途读取', () {
      expect(containsCodeLine(src, 'void _prefetchAdjacentChapter('), isTrue);
      // 预取必须挂在章节加载完成之后。旧写法把窗口切到**语料尾部**（因为
      // _onChapterLoadComplete 恰好是 webview part 最后一个方法），一旦后面再加方法，
      // 窗口就把新方法体也算进来。
      final String loadBody = methodBody(
        src,
        'Future<void> _onChapterLoadComplete(',
      );
      expect(
        containsCodeLine(loadBody, '_htmlPrefetchTarget(chapterSnapshot)'),
        isTrue,
        reason: '加载完一章后预取阅读方向上翻过章界会加载的那一章',
      );
      expect(
        containsCodeLine(loadBody, '_prefetchAdjacentChapter(prefetchTarget)'),
        isTrue,
      );
      // novel-17f：不再写死 `+1`（倒着读时预取刚离开的那章；插图并入正文时 `+1` 可能是
      // 从不单独加载的被吸收单图章）。
      expect(
        loadBody.contains('chapterSnapshot + 1'),
        isFalse,
        reason: 'HTML 预取目标不得写死 +1',
      );
      final String targetBody = methodBody(src, 'int? _htmlPrefetchTarget(');
      expect(
        containsCodeLine(targetBody, '_chapterAdvanceDirection'),
        isTrue,
        reason: '预取方向跟随阅读方向',
      );
      expect(
        containsCodeLine(targetBody, 'pageTurnTargetChapter('),
        isTrue,
        reason: '与翻页走同一张虚拟页表（跳过被吸收的单图章）',
      );
      final String seamlessBody = methodBody(
        src,
        'Future<void> _onSeamlessChapterActivated(',
      );
      expect(
        containsCodeLine(seamlessBody, '_htmlPrefetchTarget(to)'),
        isTrue,
        reason: '无缝换章同样经同一个目标解析',
      );

      final String prefBody = methodBody(src, 'void _prefetchAdjacentChapter(');
      expect(
        containsCodeLine(prefBody, '_prefetchingHtmlPath'),
        isTrue,
        reason: '在途预取要去重，避免与落地导航重复读盘',
      );
      expect(
        containsCodeLine(prefBody, '_sanitizedHtmlCache.containsKey(filePath)'),
        isTrue,
        reason: '已缓存就跳过预取',
      );
      // 渐进重建 phase2：旧断言钉的 scheduleMicrotask 恰是问题本身——microtask
      // 在当前任务展开后立刻同步执行，读盘+净化全落在同一帧内（假「后台」）。
      // 现钉事件队列任务 + 异步 IO + style epoch 过期丢弃三件套。
      expect(
        containsCodeLine(prefBody, 'scheduleMicrotask'),
        isFalse,
        reason: 'microtask 同帧同步执行会阻塞 UI，预取必须走事件队列任务',
      );
      // tall style 下 `unawaited(` 与 `Future<void>(()` 分两行，钉去空白后的文本。
      expect(
        prefBody.replaceAll(RegExp(r'\s+'), ''),
        contains('unawaited(Future<void>(()'),
        reason: '预取走事件队列任务（当前帧先收尾）+ 异步读盘',
      );
      expect(
        containsCodeLine(prefBody, 'await file.readAsBytes()'),
        isTrue,
        reason: 'IO 必须异步，让出主 isolate',
      );
      expect(
        containsCodeLine(prefBody, '_styleEpoch != styleEpochAtStart'),
        isTrue,
        reason:
            '真异步后必须按 style epoch 丢弃跨样式失效的过期结果'
            '（styleTag 烤进缓存条目，旧代际入缓存=脏样式）',
      );
    });
  });

  // ── LRU 算法行为测试（与 _putChapterHtml/_cachedChapterHtml 等价的纯实现） ──
  group('LRU eviction/hit semantics (mirror of impl)', () {
    const int limit = 3;
    late LinkedHashMap<String, Uint8List> cache;

    Uint8List bytes(String s) => Uint8List.fromList(s.codeUnits);

    void put(String key, Uint8List value) {
      cache.remove(key);
      cache[key] = value;
      while (cache.length > limit) {
        cache.remove(cache.keys.first);
      }
    }

    Uint8List? getBump(String key) {
      final Uint8List? hit = cache.remove(key);
      if (hit != null) {
        cache[key] = hit;
      }
      return hit;
    }

    setUp(() {
      cache = LinkedHashMap<String, Uint8List>();
    });

    test('evicts least-recently-used when over limit', () {
      put('a', bytes('a'));
      put('b', bytes('b'));
      put('c', bytes('c'));
      put('d', bytes('d')); // over limit -> evicts 'a'
      expect(cache.keys.toList(), <String>['b', 'c', 'd']);
      expect(cache.containsKey('a'), isFalse);
    });

    test('a hit bumps the key so it survives the next eviction', () {
      put('a', bytes('a'));
      put('b', bytes('b'));
      put('c', bytes('c'));
      // touch 'a' -> now MRU; 'b' becomes LRU.
      expect(getBump('a'), isNotNull);
      put('d', bytes('d')); // evicts 'b', not 'a'
      expect(cache.containsKey('a'), isTrue);
      expect(cache.containsKey('b'), isFalse);
      expect(cache.keys.toList(), <String>['c', 'a', 'd']);
    });

    test('re-put of existing key refreshes value and order', () {
      put('a', bytes('a1'));
      put('b', bytes('b'));
      put('a', bytes('a2')); // overwrite + move to MRU
      expect(String.fromCharCodes(cache['a']!), 'a2');
      expect(cache.keys.toList(), <String>['b', 'a']);
    });
  });
}
