import 'dart:io';

import 'package:test/test.dart';

/// 发现页 / 在线源浏览页的封面卡与库页同款（2026-10-25 定版：书 / 漫画光面书皮、
/// 视频光面海报，封面上不压角标，信息进副行）。
///
/// 用户 2026-10-26 反馈「发现页、在线源、媒体服务器，漫画视频没上新材质」：
/// 这些页的卡片是各自手写的 `AspectRatio + ClipRRect` 封面，读不到
/// `ShelfCoverMaterialScope`。材质靠 `ShelfCoverFrame` 读祖先 Scope 生效，
/// 两头缺一头都是静默失效（编译、单测全绿，画面仍是旧卡），所以按源码钉住：
/// 卡片组件用 `ShelfCoverFrame`、各页给 `ShelfCoverMaterialScope`。
void main() {
  String read(String path) => File(path).readAsStringSync();

  // 2026-12-25 浏览页定稿：封面正放、标题与副行直接落在页面底上，不铺取色块、不
  // 斜放、封面上不压角标（docs/specs/2026-12-25-browse-redesign.md）。
  test('发现页海报卡 / 书封卡用共享封面框，不铺色块、不压角标', () {
    const String dir = 'lib/src/pages/implementations/discovery';
    for (final String path in <String>[
      '$dir/discovery_poster_card.dart',
      '$dir/discovery_cover_tile.dart',
      '$dir/apple/apple_discovery_media.dart',
    ]) {
      final String src = read(path);
      expect(src, contains('ShelfCoverFrame('), reason: path);
      expect(
        src,
        isNot(contains('FushiCoverBlock(')),
        reason: '$path：颜色只来自封面和主题色，不做整块色块',
      );
      expect(src, isNot(contains('badge')), reason: '$path：封面上不压角标');
    }
    final String poster = read('$dir/discovery_poster_card.dart');
    expect(poster, contains('shelfCoverCard('), reason: '卡壳透明、无状态层（库页同款）');
    expect(
      poster,
      contains('ShelfCoverMaterialScope('),
      reason: '「查看全部」是新路由，读不到发现页的 Scope，要自己给',
    );
  });

  test('在线源浏览页卡片用共享封面框，材质由 catalog 决定', () {
    final String src = read(
      'lib/src/media/online/online_source_browse_page.dart',
    );
    expect(src, contains('OnlineWorkCard('));
    expect(
      src,
      contains('ShelfCoverMaterialScope('),
      reason: '浏览页外层按 catalog.coverMaterial 给材质',
    );
    expect(src, contains('ShelfCoverMaterial get coverMaterial;'));
    expect(
      src,
      isNot(contains('childAspectRatio: 0.62')),
      reason: '旧的整张色卡比例；行高按封面比例 + 文字块精确给',
    );
    final String card = read('lib/src/media/online/online_work_card.dart');
    expect(card, contains('ShelfCoverFrame('));
    expect(card, contains('shelfCoverCard('));
    expect(card, isNot(contains('FushiCoverBlock(')));
  });

  test('各发现页 / 在线源 catalog 按域给材质', () {
    final Map<String, List<String>> expected = <String, List<String>>{
      'lib/src/pages/implementations/video_discovery_page.dart': <String>[
        'ShelfCoverMaterialScope(',
        'ShelfCoverMaterial.glossyPoster',
      ],
      'lib/src/pages/implementations/video_discovery_detail_page.dart':
          <String>[
            'ShelfCoverMaterialScope(',
            'ShelfCoverMaterial.glossyPoster',
          ],
      'lib/src/pages/implementations/discovery/airing_today_shelf.dart':
          <String>[
            'ShelfCoverMaterialScope(',
            'ShelfCoverMaterial.glossyPoster',
          ],
      'lib/src/media/manga/discovery/manga_discovery_page.dart': <String>[
        'ShelfCoverMaterialScope(',
        'ShelfCoverMaterial.glossyBook',
      ],
      'lib/src/media/manga/mihon/mihon_source_browse_page.dart': <String>[
        'MihonMediaKind.manga => ShelfCoverMaterial.glossyBook',
        'MihonMediaKind.anime => ShelfCoverMaterial.glossyPoster',
      ],
      'lib/src/media/novel/online/lnreader_source_browse_page.dart': <String>[
        'ShelfCoverMaterial get coverMaterial => ShelfCoverMaterial.glossyBook',
      ],
    };
    for (final MapEntry<String, List<String>> entry in expected.entries) {
      final String src = read(entry.key);
      for (final String needle in entry.value) {
        expect(src, contains(needle), reason: '${entry.key} 缺 $needle');
      }
    }
  });
}
