/// OPDS 服务器作为漫画发现页左栏里的来源。
///
/// 这一节是 OPDS 漫画那一半**唯一**的 UI 入口：没有它，cbz 分类与
/// `importMangaArchive` 端口全是够不到的死代码——统一发现页的四个注入点
/// （书库浏览 / 游戏页 / 下载中心书域与游戏域）没有一个传 `manga`。
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:fushi/src/media/discovery/opds_server_config.dart';
import 'package:fushi/src/media/manga/discovery/manga_source_catalog_section.dart';
import 'package:fushi/src/pages/implementations/discovery/discovery_source_rail.dart';
import 'package:fushi/src/utils/components/browse_rail.dart';

OpdsServerConfig _server(String id, {String name = ''}) => OpdsServerConfig(
  id: id,
  name: name,
  catalogUrl: Uri.parse('https://books.example.com/api/v1/opds'),
);

void main() {
  group('MangaSourceCatalog', () {
    test('isEmpty 计入 OPDS：只有 OPDS 服务器时这一节不算空', () {
      // 算空会让「有扩展宿主却一个来源都没启用」的提示压在有内容的列表上面。
      expect(const MangaSourceCatalog().isEmpty, isTrue);
      expect(
        MangaSourceCatalog(
          opdsServers: <OpdsServerConfig>[_server('a')],
        ).isEmpty,
        isFalse,
      );
    });

    test('filterById 收窄到具体来源时，OPDS 卡片一并让位', () {
      final MangaSourceCatalog catalog = MangaSourceCatalog(
        mokuroEnabled: true,
        opdsServers: <OpdsServerConfig>[_server('a')],
      );
      final MangaSourceCatalog narrowed = catalog.filterById(
        MangaSourceCatalog.mokuroSourceId,
      );
      expect(narrowed.mokuroEnabled, isTrue);
      expect(
        narrowed.opdsServers,
        isEmpty,
        reason: '选中了别的来源，OPDS 卡片留在列表里与选择无关',
      );
    });

    test('「全部来源」不过滤，OPDS 原样保留', () {
      final MangaSourceCatalog catalog = MangaSourceCatalog(
        opdsServers: <OpdsServerConfig>[_server('a')],
      );
      expect(
        catalog.filterById(kDiscoveryAllSourcesId).opdsServers,
        hasLength(1),
      );
    });
  });

  test('每台 OPDS 服务器在左栏一行：点一下直接打开它的目录，不进入选中态', () {
    final List<String> opened = <String>[];
    final List<BrowseRailItem> items =
        mangaDiscoveryRailSections(
              catalog: MangaSourceCatalog(
                opdsServers: <OpdsServerConfig>[
                  _server('a', name: 'My Shelf'),
                  _server('b'),
                ],
              ),
              selectedId: kDiscoveryAllSourcesId,
              onSelect: (String id) => fail('OPDS 没有热门行，不该停在空白页：$id'),
              onOpen: (MangaCatalogSourceEntry e) => opened.add(e.opds!.id),
              failedIds: const <String>{},
              onRetry: (_) {},
            )
            .expand((BrowseRailSection s) => s.items)
            .where((BrowseRailItem i) => i.id != kDiscoveryRailAllId)
            .toList();
    // 空名回退主机名，而不是渲染成一行没有标题的条目。
    expect(items.map((BrowseRailItem i) => i.title), <String>[
      'My Shelf',
      'books.example.com',
    ]);
    items.first.onSelect();
    expect(opened, <String>['a']);
  });
}
