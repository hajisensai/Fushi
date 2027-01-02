import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/mining/galgame_scrape_controller.dart';
import 'package:fushi/src/mining/galgame_scrape_dialog.dart';
import 'package:fushi/src/mining/metadata/adapters/nextmoe_adapter.dart';
import 'package:fushi/src/mining/metadata/galgame_metadata_adapter.dart';
import 'package:fushi/src/mining/metadata/galgame_metadata_draft.dart';
import 'package:fushi/src/mining/metadata/galgame_metadata_merge.dart';
import 'package:fushi/src/mining/metadata/galgame_metadata_rate_limit.dart';
import 'package:fushi/src/mining/metadata/galgame_metadata_service.dart';
import 'package:fushi_cli/fushi_cli.dart' show gameMetadataSourceKeys;
import 'package:fushi_engine/mining/metadata/galgame_metadata_source.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const Map<String, Object?> _work = <String, Object?>{
  'object': 'work',
  'id': '12',
  'medium': 'galgame',
  'display_name': 'ATRI',
  'localized': <String, Object?>{
    'zh-Hans': <String, Object?>{'value': '亚托莉', 'is_machine': false},
  },
  'release_date': '2020-06-18',
  'release_date_precision': 'day',
  'content_rating': 'all_ages',
  'cover': <String, String>{'url': 'https://images.example/12.webp'},
  'companies': <Object?>[
    <String, String>{'attribution_role': 'developer', 'display_name': 'Dev'},
    <String, String>{'attribution_role': 'publisher', 'display_name': 'Pub'},
  ],
  'intros': <Object?>[
    <String, Object?>{'lang': 'ja', 'value': '物語', 'is_machine': false},
    <String, Object?>{
      'lang': 'zh-Hans',
      'value': 'machine',
      'is_machine': true,
    },
  ],
  'tags': <Object?>[
    <String, Object?>{
      'display_name': '科幻',
      'tier': 'core',
      'is_sexual': false,
      'spoiler': 'none',
    },
    <String, Object?>{
      'display_name': '剧透',
      'tier': 'core',
      'is_sexual': false,
      'spoiler': 'major',
    },
  ],
};

NextMoeMetadataAdapter _adapter(http.Response Function(Uri uri) respond) {
  final MockClient client = MockClient(
    (http.Request request) async => respond(request.url),
  );
  addTearDown(client.close);
  return NextMoeMetadataAdapter(
    client: client,
    rateLimiter: GalgameRateLimiter(capacity: 10),
  );
}

http.Response _json(Object obj) =>
    http.Response.bytes(utf8.encode(jsonEncode(obj)), 200);

void main() {
  test('来源注册、命令行和候选 ID 一致，数字 ID 保留给 Bangumi', () {
    final GalgameMetadataService service = GalgameMetadataService();
    addTearDown(service.close);
    expect(
      service.availableSources.map((GalgameMetadataSource s) => s.key),
      gameMetadataSourceKeys,
    );
    final GalgameMetadataAdapter source = service.adapterFor(
      GalgameMetadataSource.nextmoe,
    );
    expect(source.validateId('12'), isFalse);
    expect(source.validateId('nm12'), isTrue);
    expect(normalizeGalgameScrapeQuery(source.externalUrl('nm12')!), 'nm12');
    expect(normalizeGalgameScrapeQuery('https://bgm.tv/subject/12'), '12');
  });
  test('目录按名称搜索、绑定、合并，详情不把发行商、机器译文和剧透带入', () async {
    final NextMoeMetadataAdapter source = _adapter((Uri uri) {
      expect(uri.host, 'api.nextmoe.dev');
      if (uri.path.endsWith('/works')) {
        expect(uri.queryParameters['q'], 'ATRI & アトリ');
        expect(uri.queryParameters['limit'], '10');
        return _json(<String, Object?>{
          'object': 'list',
          'items': <Object?>[
            _work,
            <String, Object?>{..._work, 'medium': 'manga'},
          ],
        });
      }
      expect(uri.path, '/v2/catalog/works/12');
      expect(uri.queryParameters['include'], 'companies,intros,tags');
      return _json(_work);
    });
    final GalgameScrapeController c = GalgameScrapeController(
      adapters: <GalgameMetadataAdapter>[source],
    );
    final SourceCandidate candidate = (await c.search(
      'ATRI & アトリ',
    )).candidates.single;
    expect(candidate.externalId, 'nm12');
    expect(candidate.nameCn, '亚托莉');
    final GalgameMetadataDraft draft = (await c.fetchById(
      candidate.source,
      candidate.externalId,
    ))!;
    expect(draft.summary, '物語');
    expect(draft.tags, <String>['科幻']);
    expect(draft.coverUrl, 'https://images.example/12.webp');
    expect(draft.releaseDate, '2020-06-18');
    expect(draft.nsfw, isFalse);
    expect(
      mergeDrafts(<GalgameMetadataSource, GalgameMetadataDraft>{
        candidate.source: draft,
      }).developer,
      'Dev',
    );
    expect((await c.search('nm12')).candidates.single.externalId, 'nm12');
  });
  test('未命中、损坏与源错误严格区分，错误身份不串到当前游戏', () async {
    final NextMoeMetadataAdapter source = _adapter(
      (Uri uri) => switch (uri.pathSegments.last) {
        '1' => http.Response('', 404),
        '2' => http.Response('', 429),
        '3' => http.Response('bad', 200),
        '4' => _json(_work),
        _ => _json(<String, Object?>{
          ..._work,
          'release_date_precision': 'month',
          'content_rating': 'r18',
          'cover': <String, String>{'url': 'file:///tmp/private'},
        }),
      },
    );
    expect(await source.fetchById('nm1'), isNull);
    await expectLater(
      source.fetchById('nm2'),
      throwsA(
        isA<GalgameMetadataException>()
            .having(
              (GalgameMetadataException e) => e.statusCode,
              'statusCode',
              429,
            )
            .having(
              (GalgameMetadataException e) => e.message,
              'message',
              allOf(contains('NextMoe'), contains('HTTP 429')),
            ),
      ),
    );
    for (final String id in <String>['nm3', 'nm4', 'nm../12']) {
      await expectLater(
        source.fetchById(id),
        throwsA(isA<GalgameMetadataException>()),
      );
    }
    final GalgameMetadataDraft draft = (await source.fetchById('nm12'))!;
    expect(draft.releaseDate, isNull);
    expect(draft.coverUrl, isNull);
    expect(draft.nsfw, isTrue);
  });
}
