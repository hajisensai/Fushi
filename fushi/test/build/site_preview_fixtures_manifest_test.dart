// 官网「App 全貌」截图夹具清单（tool/site_previews/library_sources.json）的守卫：
// 每个下载项都钉了 sha256、写明授权与出处，音乐专辑有曲目且合成音轨参数合法。
//
// 清单是 fetch_library_fixtures.dart 的唯一输入；漏钉 sha256 的条目重拍时会被静默
// 换成上游的新文件，来源不明的图也会混进官网截图。
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/site_previews/fetch_library_fixtures.dart';

void main() {
  final Map<String, dynamic> manifest =
      jsonDecode(
            File('tool/site_previews/library_sources.json').readAsStringSync(),
          )
          as Map<String, dynamic>;
  final List<Map<String, dynamic>> items = (manifest['items'] as List<dynamic>)
      .cast<Map<String, dynamic>>();

  List<Map<String, dynamic>> assetsOf(Map<String, dynamic> item) =>
      <Map<String, dynamic>>[
        for (final String key in <String>['text', 'cover', 'clip'])
          if (item[key] case final Map<String, dynamic> a) a,
        for (final Object? page in (item['pages'] as List<dynamic>? ?? []))
          page! as Map<String, dynamic>,
      ];

  test('每个条目写明授权、出处与署名，id 不重复', () {
    final Set<String> ids = <String>{};
    for (final Map<String, dynamic> item in items) {
      final String id = item['id'] as String;
      expect(ids.add(id), isTrue, reason: '重复 id: $id');
      expect(
        <String>['book', 'video', 'manga', 'game', 'music'],
        contains(item['kind']),
        reason: id,
      );
      final Map<String, dynamic> license =
          item['license'] as Map<String, dynamic>;
      expect(license['name'], isA<String>(), reason: id);
      expect(item['sourcePage'], startsWith('https://'), reason: id);
      expect((item['attribution'] as String).trim(), isNotEmpty, reason: id);
    }
  });

  test('每个下载项都钉了 sha256，并写明自己的授权与出处', () {
    for (final Map<String, dynamic> item in items) {
      for (final Map<String, dynamic> asset in assetsOf(item)) {
        final String where = '${item['id']} ${asset['url']}';
        expect(asset['url'], startsWith('https://'), reason: where);
        expect(
          asset['sha256'],
          matches(RegExp(r'^[0-9a-f]{64}$')),
          reason: '$where 没钉 sha256',
        );
        if (asset.containsKey('crop')) {
          final List<dynamic> crop = asset['crop'] as List<dynamic>;
          expect(crop, hasLength(4), reason: where);
          expect(crop[2] as num, greaterThan(crop[0] as num), reason: where);
          expect(crop[3] as num, greaterThan(crop[1] as num), reason: where);
        }
      }
      final Map<String, dynamic>? cover =
          item['cover'] as Map<String, dynamic>?;
      if (cover != null) {
        expect(cover['license'], isA<String>(), reason: '${item['id']} 封面');
        expect(
          cover['sourcePage'],
          startsWith('https://'),
          reason: '${item['id']} 封面',
        );
      }
    }
  });

  test('音乐专辑有封面、艺人与曲目', () {
    final List<Map<String, dynamic>> albums = items
        .where((Map<String, dynamic> i) => i['kind'] == 'music')
        .toList();
    expect(albums, isNotEmpty, reason: '音乐页需要专辑夹具');
    for (final Map<String, dynamic> album in albums) {
      final String id = album['id'] as String;
      expect(album['cover'], isA<Map<String, dynamic>>(), reason: id);
      expect((album['author'] as String).trim(), isNotEmpty, reason: id);
      final List<dynamic> tracks = album['tracks'] as List<dynamic>;
      expect(tracks, isNotEmpty, reason: id);
      for (final Object? t in tracks) {
        expect((t! as String).trim(), isNotEmpty, reason: id);
      }
    }
  });

  test('合成音轨的滤镜参数带时长，和弦随种子变化', () {
    final String a = musicToneFilter(0, 180);
    final String b = musicToneFilter(3, 200);
    expect(a, startsWith('aevalsrc='));
    expect(a, endsWith(':d=180'));
    expect(b, endsWith(':d=200'));
    expect(a, isNot(equals(b.replaceAll(':d=200', ':d=180'))));
  });
}
