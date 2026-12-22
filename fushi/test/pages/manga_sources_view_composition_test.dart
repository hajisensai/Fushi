import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../helpers/source_guard.dart';
import 'package:fushi/src/media/online/host/online_sources_section.dart';

/// 用户口径守卫（PR#594 落地形态）：
///
/// 1. 漫画库顶层**恒为三视图**，Mihon 扩展不占 tab —— 由
///    `manga_library_page_split_test.dart` 守；
/// 2. **扩展管理挂在漫画在线来源面里**（本文件）——2026-09-27 起这张面
///    （`MangaOnlineSourcesView`）只由顶层「浏览」模块挂载，「来源」导入视图只剩
///    本地来源 + 互联；
/// 3. **iOS / Linux 与其它平台导航结构相同**，差异只在各视图内部内容（本文件）。
///
/// 第 2、3 条为什么用源码扫描而不是 widget 测试：`MangaSourcesPage` /
/// `MangaDiscoveryPage` 都从 `appProvider` 拿 `AppModel`（整库 + WebView + 一堆
/// provider），挂起来测的是环境不是接线；而这两条要守的恰恰是**接线本身**。
/// 内嵌节真能在外层 ListView 里渲染这件事，由
/// `test/media/manga/mihon_extensions_page_test.dart` 的 embedded 用例真 pump 守。
/// 读源码并**掩掉注释**（共享 `maskComments`，等长掩码不打乱下标）。
///
/// 本文件全是「必须包含 X」型断言，不掩注释的话，把实现删光、只在注释里留下那串
/// 字面量就能骗绿——这是本仓真实抓到过的假绿形态。
String _read(List<String> parts) => maskComments(
  File(
    p.joinAll(<String>['lib', 'src', 'media', 'manga', ...parts]),
  ).readAsStringSync(),
);

void main() {
  group('漫画「来源」视图与在线来源面组成', () {
    late String sources;
    late String online;

    setUp(() {
      sources = _read(<String>['manga_sources_page.dart']);
      online = _read(<String>['manga_online_sources_view.dart']);
    });

    test('本地扫描根这一节仍是漫画种类的 MediaSourcesView（没接成 book）', () {
      // 按调用结构判：取 `MediaSourcesView(...)` 这次构造的实参，其 `kind:` 必须是
      // 漫画种类（E2 起种类是 `SourceLibraryKind` 登记项，不再是 'manga' 字符串）。
      const String ctor = 'MediaSourcesView(';
      final int at = sources.indexOf(ctor);
      expect(at, greaterThanOrEqualTo(0), reason: '找不到 MediaSourcesView 构造');
      final EnclosingCall view = enclosingCall(sources, at + ctor.length);
      expect(view.name, 'MediaSourcesView');
      expect(namedArgumentValues(view.text, 'kind'), <String>[
        'SourceLibraryKind.manga',
      ]);
    });

    test('Mihon 扩展管理内嵌在漫画在线来源面里，不在导入页', () {
      expect(
        online,
        contains('MihonExtensionsPage('),
        reason: '用户口径：漫画扩展就是来源，必须作为在线来源面的一节内嵌',
      );
      expect(online, contains('embedded: true'));
      // 仓库 / 扩展两节由同一个内嵌 widget 按 sections 渲染，key 按节固定；
      // 浏览页按域保活这张面，切页签不丢筛选 / 批量安装状态。
      expect(
        online,
        contains(r"ValueKey<String>('manga_mihon_extensions_${section.name}')"),
      );
      expect(sources, isNot(contains('MihonExtensionsPage(')));
      expect(sources, isNot(contains('ImportPageSegmentBar(')));
    });

    test('在线来源面按与视频 / 小说同构的三节（来源 / 扩展 / 仓库）渲染', () {
      // 三节共用同一个 OnlineSourcesSection 参数；「扩展」是来源 / 仓库之外的分支。
      expect(online, contains('final OnlineSourcesSection section;'));
      expect(online, contains('if (section == OnlineSourcesSection.sources)'));
      expect(online, contains('if (section == OnlineSourcesSection.stores)'));
      expect(online, contains('MihonExtensionsSection.catalog'));
    });

    test('Aidoku 已整体移除：在线来源面不再有它的仓库 / 安装入口', () {
      expect(online.toLowerCase(), isNot(contains('aidoku')));
      expect(
        online,
        isNot(contains("allowedExtensions: const <String>{'aix'}")),
      );
    });

    test('扩展提供的在线来源设置也在同一张面内（「来源」节）', () {
      expect(online, contains('MihonInstalledSourcesSection('));
      expect(online, contains('if (section == OnlineSourcesSection.sources)'));
      expect(sources, isNot(contains('MihonInstalledSourcesSection(')));
    });

    // BUG-1431，用户口径：「mokuro 不应该单独显示，应该和漫画扩展同一层级」。
    // 它此前是「本地扫描根」一节里的一行（和 Fushi 互联并排），但它是个网站。
    test('mokuro.moe 归「漫画源」一节，不再挂在本地扫描根下', () {
      expect(online, contains('MokuroMoeSourceRow('));
      expect(
        online.indexOf('MokuroMoeSourceRow('),
        greaterThan(
          online.indexOf('if (section == OnlineSourcesSection.sources)'),
        ),
        reason: '它必须落在「来源」节里，与扩展提供的在线源同节',
      );
      expect(sources, isNot(contains('MokuroMoeSourceRow')));
      final String localRoots = maskComments(
        File(
          p.join(
            'lib',
            'src',
            'pages',
            'implementations',
            'media_sources_view.dart',
          ),
        ).readAsStringSync(),
      );
      expect(
        localRoots,
        isNot(contains('Mokuro')),
        reason: '共享的扫描根视图（书/视频/漫画三域共用）里不得再出现在线站点',
      );
    });
  });

  group('iOS / Linux 导航结构与其它平台相同', () {
    test('漫画在线来源面在扩展宿主不可用时降级内容，而不是不存在', () {
      final String sources = _read(<String>['manga_online_sources_view.dart']);
      // OnlineSourcesHost.mihonManager 在没有 Mihon 宿主的平台（iOS）抛 UnsupportedError：读它之前必须有门。
      expect(
        sources,
        contains('if (!OnlineSourceKind.manga.isAvailable) return;'),
        reason: '不设门就会在 iOS 上抛 UnsupportedError，视图直接白屏',
      );
      expect(
        sources,
        contains('t.mihon_runtime_unavailable'),
        reason: '不支持的平台要显示「此平台暂不支持」，而不是空白或崩溃',
      );
    });

    // BUG-1710：原「浏览」tab 已并进「发现」，这些能力现在落在发现页 +
    // 「浏览来源」节两个文件里。断言跟着搬家，一条都没放宽。
    test('「发现」页恒有 mokuro.moe，Mihon 在线源与它并列', () {
      final String discovery = _read(<String>[
        'discovery',
        'manga_discovery_page.dart',
      ]);
      final String section = _read(<String>[
        'discovery',
        'manga_source_catalog_section.dart',
      ]);
      expect(
        discovery,
        contains('if (!OnlineSourceKind.manga.isAvailable) return;'),
        reason: '同上：iOS 上不得触碰 OnlineSourcesHost.mihonManager',
      );
      expect(
        section,
        contains('t.mihon_source_browse_mokuro'),
        reason: 'mokuro.moe 是内置来源，任何平台都必须在「浏览来源」节里',
      );
      expect(
        discovery,
        contains('MihonSourceBrowsePage('),
        reason: '已启用的 Mihon 在线源要能从「发现」直接进内容，不是只在设置里躺着',
      );
      // BUG-1431：mokuro.moe 与扩展源遵守同一条可见性规则——「来源」里关掉的源
      // 不出现在浏览入口里。以前它那个开关只让目录页显示成禁用态，行照旧列着。
      expect(
        discovery,
        contains('isMokuroMoeSourceEnabled('),
        reason: '「发现」必须尊重「来源」里的 mokuro.moe 开关，否则同一节两种开关语义',
      );
      // 合并后新增的能力：来源筛选下拉 + 搜索框（与书/galgame 发现页同形）。
      expect(
        discovery,
        contains('DiscoveryHeaderControls('),
        reason: '用户口径：发现页必须有来源筛选和搜索栏',
      );
      expect(
        discovery,
        contains('MangaGlobalSearchPage('),
        reason: '搜索提交要落到全源聚合搜索，不能只是个摆设输入框',
      );
      expect(
        discovery,
        contains('MangaSourceCatalogSection('),
        reason: '原「浏览」tab 的来源清单必须真的出现在发现页正文里',
      );
    });
  });

  /// 用户口径：「删掉漫画里面的标题，管理来源、浏览这两个」。
  ///
  /// 这两个页面此前用的是 `FushiPageHeader(title: ..., bottom: navigation)`
  /// ——页头先渲染一行页面大标题，再把库页视图导航条挂在它下面。可导航条本身就
  /// 标明了当前在哪个视图，那行标题纯属重复占一行高度。通用媒体来源页
  /// (`MediaSourcesPage._buildHeader`) 早已迁到 `customTitle` 范式（导航条直接占
  /// 页头主位），漫画这两个页是漏迁的，所以比别处多出一行。
  ///
  /// 守的是**形态**不是文案：只要还有 `bottom: widget.navigation`，就说明又退回
  /// 了「标题在上、导航条在下」的两行结构。
  group('漫画来源 / 发现页头不再渲染重复的页面大标题', () {
    for (final (String label, List<String> file) in <(String, List<String>)>[
      ('来源', <String>['manga_sources_page.dart']),
      ('发现', <String>['discovery', 'manga_discovery_page.dart']),
    ]) {
      test('$label 页：有导航条时它占页头主位（customTitle）', () {
        final String source = _read(file);
        expect(
          source,
          contains('FushiPageHeader.customTitle('),
          reason: '导航条必须直接占页头主位，而不是挂在一行大标题下面',
        );
      });

      test('$label 页：不再把导航条挂成页头的 bottom', () {
        final String source = _read(file);
        expect(
          source,
          isNot(contains('bottom: widget.navigation')),
          reason: 'bottom 形态就意味着上方还留着那行被用户要求删掉的大标题',
        );
      });
    }
  });
}
