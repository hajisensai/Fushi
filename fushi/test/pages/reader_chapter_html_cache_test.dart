import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/reader_fushi/controllers/reader_chapter_content_cache.dart';
import 'package:fushi/src/reader/reader_resource_sanitizer.dart';
import 'package:fushi_engine/epub/epub_extract_root.dart';

import '../helpers/field_declaration_scan.dart';
import '../helpers/source_guard.dart';
import 'reader_fushi_page_source_corpus.dart';

/// BUG-270 (TODO-296 B) 守卫：跨章 sanitize-HTML LRU 缓存 + 下一章预取。
///
/// G6 起缓存本身是独立对象 [ReaderChapterContentCache]（阅读器页的子域 controller），
/// LRU 淘汰 / 命中 / 样式失效 / 在飞预取去重直接对真实现做行为测试；阅读器页太重
/// （WebView + DB + profile providers）不便整页 mount，接线（资源分支先查缓存再读盘、
/// 加载完一章后按阅读方向预取、预取按样式代际丢弃过期结果）仍用源码扫描守住。
void main() {
  group('cross-chapter HTML cache wiring (BUG-270)', () {
    late String src;

    setUpAll(() {
      // TODO-2527: 语料先掩码 + 窗口改花括号配对，注释里的同名串不能满足 / 误判断言。
      src = maskCommentsAndScriptLines(readReaderPageSource());
    });

    test('HTML 缓存是有界 LRU（LinkedHashMap + 容量上限）', () {
      // 按语法树取字段的声明类型：字段名与类型都是节点，dart format 折行不影响。
      expect(
        declaredFieldTypes(
          File(
            '$kReaderFushiControllerDir/reader_chapter_content_cache.dart',
          ).readAsStringSync(),
          '_html',
        ),
        <String>['LinkedHashMap<EpubResolvedPath, SanitizedChapterHtml>'],
        reason: '跨章 HTML 缓存必须用 LinkedHashMap 维护 LRU 顺序',
      );
      expect(ReaderChapterContentCache.htmlLimit, greaterThan(0));
      expect(ReaderChapterContentCache.cssLimit, greaterThan(0));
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
        '_chapterContent.takeHtml(resolved)',
      );
      final int cssLookup = payloadBody.indexOf(
        '_chapterContent.css(resolved)',
      );
      final int read = payloadBody.indexOf('await file.readAsBytes()');
      expect(htmlLookup, greaterThanOrEqualTo(0), reason: 'HTML 缓存查找缺失');
      expect(cssLookup, greaterThanOrEqualTo(0), reason: 'CSS 缓存查找缺失');
      expect(read, greaterThanOrEqualTo(0), reason: '冷路径读盘缺失');
      expect(
        htmlLookup < read && cssLookup < read,
        isTrue,
        reason: '缓存检查必须在读盘之前（novel-17d：先查后读）',
      );
      expect(
        containsCodeLine(payloadBody, '_chapterContent.putCss(resolved, data)'),
        isTrue,
        reason: '书自带 CSS 净化后入有界缓存',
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
      expect(
        containsCodeLine(
          src,
          'SanitizedChapterHtml _buildSanitizedChapterHtml(',
        ),
        isTrue,
        reason: 'sanitize+inject 构建入口必须还在',
      );
    });

    test('正文 styleTag 只经内容缓存取（失效时随 HTML 缓存一起丢）', () {
      // 调用点在 headEnd 的字符串插值里（掩码语料看不见），按原始语料查。
      expect(
        maskComments(
          readReaderPageSource(),
        ).contains(r'${_chapterContent.styleTag(_computeStyleTag)}'),
        isTrue,
      );
      expect(src.contains('_cachedStyleTag'), isFalse);
      expect(src.contains('_sanitizedHtmlCache'), isFalse);
    });

    test('翻章后预取下一章并去重在途读取', () {
      expect(containsCodeLine(src, 'void _prefetchAdjacentChapter('), isTrue);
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
        containsCodeLine(targetBody, '_pageTurn.advanceDirection'),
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
        containsCodeLine(
          prefBody,
          'if (!content.beginPrefetch(filePath)) return;',
        ),
        isTrue,
        reason: '已缓存 / 在途就跳过预取，避免与落地导航重复读盘',
      );
      expect(
        containsCodeLine(prefBody, 'content.endPrefetch(filePath);'),
        isTrue,
        reason: '在途标记必须在 finally 里归还',
      );
      // 渐进重建 phase2：microtask 在当前任务展开后立刻同步执行，读盘+净化全落在同一
      // 帧内（假「后台」）。现钉事件队列任务 + 异步 IO + style epoch 过期丢弃三件套。
      expect(
        containsCodeLine(prefBody, 'scheduleMicrotask'),
        isFalse,
        reason: 'microtask 同帧同步执行会阻塞 UI，预取必须走事件队列任务',
      );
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
        containsCodeLine(prefBody, 'content.styleEpoch != styleEpochAtStart'),
        isTrue,
        reason:
            '真异步后必须按 style epoch 丢弃跨样式失效的过期结果'
            '（styleTag 烤进缓存条目，旧代际入缓存=脏样式）',
      );
    });
  });

  group('ReaderChapterContentCache 行为', () {
    final EpubExtractRoot root = EpubExtractRoot('/book');
    EpubResolvedPath at(String href) => root.resolve(href)!;
    SanitizedChapterHtml html(String s) =>
        SanitizedChapterHtml(Uint8List.fromList(s.codeUnits), null);
    String text(SanitizedChapterHtml? c) => String.fromCharCodes(c!.bytes);

    late ReaderChapterContentCache cache;

    setUp(() => cache = ReaderChapterContentCache());

    void fill(int n) {
      for (int i = 0; i < n; i++) {
        cache.putHtml(at('Text/$i.xhtml'), html('c$i'));
      }
    }

    test('超上限按最久未用逐出', () {
      fill(ReaderChapterContentCache.htmlLimit + 1);
      expect(cache.hasHtml(at('Text/0.xhtml')), isFalse);
      for (int i = 1; i <= ReaderChapterContentCache.htmlLimit; i++) {
        expect(cache.hasHtml(at('Text/$i.xhtml')), isTrue);
      }
    });

    test('命中把条目顶到最近使用，逃过下一次逐出；servedHtml 只读不挪位', () {
      fill(ReaderChapterContentCache.htmlLimit);
      expect(text(cache.takeHtml(at('Text/0.xhtml'))), 'c0');
      expect(cache.servedHtml(at('Text/1.xhtml')), isNotNull);
      cache.putHtml(at('Text/new.xhtml'), html('n'));
      expect(cache.hasHtml(at('Text/0.xhtml')), isTrue);
      expect(cache.hasHtml(at('Text/1.xhtml')), isFalse);
    });

    test('重写同一章：换值并挪到最近使用', () {
      cache.putHtml(at('a.xhtml'), html('a1'));
      cache.putHtml(at('b.xhtml'), html('b'));
      cache.putHtml(at('a.xhtml'), html('a2'));
      expect(text(cache.servedHtml(at('a.xhtml'))), 'a2');
      fill(ReaderChapterContentCache.htmlLimit - 1);
      expect(cache.hasHtml(at('b.xhtml')), isFalse, reason: 'b 最久未用');
      expect(cache.hasHtml(at('a.xhtml')), isTrue);
    });

    test('样式失效：丢 styleTag、代际自增、整表丢 HTML；CSS 只在整体重载时清', () {
      int computed = 0;
      String compute() => 'tag${++computed}';
      cache.putHtml(at('a.xhtml'), html('a'));
      cache.putCss(at('s.css'), Uint8List.fromList(<int>[1]));
      expect(cache.styleTag(compute), 'tag1');
      expect(cache.styleTag(compute), 'tag1', reason: '同一代际只建一次');
      final int epoch = cache.styleEpoch;
      cache.invalidateStyle();
      expect(cache.styleEpoch, epoch + 1);
      expect(cache.hasHtml(at('a.xhtml')), isFalse);
      expect(cache.css(at('s.css')), isNotNull);
      expect(cache.styleTag(compute), 'tag2');
      cache.invalidateAll();
      expect(cache.css(at('s.css')), isNull);
      expect(cache.styleEpoch, epoch + 2);
    });

    test('CSS 缓存按插入序封顶，重写已有键不逐出别人', () {
      for (int i = 0; i < ReaderChapterContentCache.cssLimit; i++) {
        cache.putCss(at('s$i.css'), Uint8List.fromList(<int>[i]));
      }
      cache.putCss(at('s0.css'), Uint8List.fromList(<int>[99]));
      expect(cache.css(at('s1.css')), isNotNull);
      expect(cache.css(at('s0.css')), <int>[99]);
      cache.putCss(at('extra.css'), Uint8List.fromList(<int>[7]));
      expect(cache.css(at('s0.css')), isNull, reason: '插入序最老的是 s0');
      expect(cache.css(at('extra.css')), isNotNull);
    });

    test('在飞预取去重：已缓存 / 已在飞不再开始，结束后可再开始', () {
      final EpubResolvedPath p = at('Text/9.xhtml');
      expect(cache.beginPrefetch(p), isTrue);
      expect(cache.beginPrefetch(p), isFalse);
      cache.endPrefetch(at('Text/other.xhtml'));
      expect(cache.beginPrefetch(p), isFalse, reason: '只归还自己那条');
      cache.endPrefetch(p);
      expect(cache.beginPrefetch(p), isTrue);
      cache.endPrefetch(p);
      cache.putHtml(p, html('x'));
      expect(cache.beginPrefetch(p), isFalse, reason: '已缓存不再预取');
    });

    test('dropHtml / dropHtmlWhere 只丢指定章', () {
      fill(3);
      cache.dropHtml(at('Text/0.xhtml'));
      cache.dropHtmlWhere(
        (EpubResolvedPath path) => path.path.endsWith('1.xhtml'),
      );
      expect(cache.hasHtml(at('Text/0.xhtml')), isFalse);
      expect(cache.hasHtml(at('Text/1.xhtml')), isFalse);
      expect(cache.hasHtml(at('Text/2.xhtml')), isTrue);
    });

    test('章节路径反查表按章节列表 / 章数 / 解包目录复用或重建', () {
      final List<EpubResolvedPath?> paths = <EpubResolvedPath?>[
        at('Text/0.xhtml'),
        at('Text/1.xhtml'),
      ];
      int builds = 0;
      EpubResolvedPath? pathOf(int i) {
        builds++;
        return paths[i];
      }

      int lookup(List<EpubResolvedPath?> chapters, EpubResolvedPath p) =>
          cache.chapterIndexOf(
            p,
            chapters: chapters,
            count: chapters.length,
            dir: '/book',
            pathOf: (int i) => pathOf(i),
          );

      expect(lookup(paths, at('Text/1.xhtml')), 1);
      final int afterFirst = builds;
      expect(lookup(paths, at('Text/0.xhtml')), 0);
      expect(builds, afterFirst, reason: '同一列表复用表');
      paths.add(at('Text/2.xhtml'));
      expect(lookup(paths, at('Text/2.xhtml')), 2, reason: '章数变了重建');
      expect(lookup(paths, at('Text/x.xhtml')), -1);
    });
  });
}
