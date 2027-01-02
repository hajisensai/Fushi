/// NextMoe 的公开作品目录，只取游戏元数据。协议见
/// https://developer.nextmoe.dev/docs/v2/getCatalogWork 。
library;

import 'dart:async';
import 'dart:convert';

import 'package:fushi/src/mining/metadata/galgame_metadata_adapter.dart';
import 'package:fushi/src/mining/metadata/galgame_metadata_draft.dart';
import 'package:fushi/src/mining/metadata/galgame_metadata_rate_limit.dart';
import 'package:fushi_engine/mining/metadata/galgame_metadata_source.dart';
import 'package:fushi_engine/utils/net/app_http.dart';
import 'package:http/http.dart' as http;

typedef _Record = Map<String, Object?>;

class NextMoeMetadataAdapter implements GalgameMetadataAdapter {
  NextMoeMetadataAdapter({http.Client? client, GalgameRateLimiter? rateLimiter})
    : _client = client ?? createAppHttpIoClient(),
      _ownsClient = client == null,
      _gate = rateLimiter ?? _sharedGate;
  final http.Client _client;
  final bool _ownsClient;
  final GalgameRateLimiter _gate;
  static final GalgameRateLimiter _sharedGate = GalgameRateLimiter();
  static const String _path = '/v2/catalog/works';

  @override
  GalgameMetadataSource get source => GalgameMetadataSource.nextmoe;

  // 纯数字已经属于 Bangumi。搜索结果和保存后的重查共用 nm 前缀。
  @override
  bool validateId(String id) => RegExp(r'^nm[1-9][0-9]*$').hasMatch(id.trim());

  String _workPath(String id) {
    if (!validateId(id)) {
      throw GalgameMetadataException('Invalid NextMoe work ID', source: source);
    }
    return '$_path/${id.trim().substring(2)}';
  }

  @override
  String externalUrl(String id) =>
      Uri.https('api.nextmoe.dev', _workPath(id)).toString();

  @override
  Future<List<SourceCandidate>> searchByName(
    String name, {
    int limit = 10,
  }) async {
    if (name.trim().isEmpty || limit <= 0) {
      return const <SourceCandidate>[];
    }
    final _Record? data = await _get(_path, <String, String>{
      'medium': 'galgame',
      'q': name.trim(),
      'limit': limit.clamp(1, 100).toString(),
    });
    final Object? items = data?['items'];
    if (data?['object'] != 'list' || items is! List<Object?>) {
      throw GalgameMetadataException(
        'Invalid NextMoe work list',
        source: source,
      );
    }
    final List<SourceCandidate> out = <SourceCandidate>[];
    for (final Object? item in items) {
      final GalgameMetadataDraft? work = _parse(item);
      if (work == null) {
        continue;
      }
      out.add(
        SourceCandidate(
          source: source,
          externalId: work.externalId!,
          name: work.name,
          nameCn: work.nameCn,
          coverUrl: work.coverUrl,
          releaseDate: work.releaseDate,
        ),
      );
      if (out.length >= limit) {
        break;
      }
    }
    return out;
  }

  @override
  Future<GalgameMetadataDraft?> fetchById(String id) async {
    final _Record? data = await _get(_workPath(id), const <String, String>{
      'include': 'companies,intros,tags',
    }, allowMissing: true);
    if (data == null) {
      return null;
    }
    final GalgameMetadataDraft? draft = _parse(data);
    if (draft != null && draft.externalId != id.trim()) {
      throw GalgameMetadataException(
        'Unexpected NextMoe work ID',
        source: source,
      );
    }
    return draft;
  }

  GalgameMetadataDraft? _parse(Object? item) {
    if (item is! _Record || item['object'] != 'work') {
      throw GalgameMetadataException('Invalid NextMoe work', source: source);
    }
    if (item['medium'] != 'galgame') {
      return null;
    }
    final String id = 'nm${draftString(item['id']) ?? ''}';
    final String? name = draftString(item['display_name']);
    if (!validateId(id) || name == null) {
      throw GalgameMetadataException(
        'Missing NextMoe work identity',
        source: source,
      );
    }
    final Object? localized = item['localized'];
    final Map<String, String> titles = <String, String>{};
    if (localized is _Record) {
      for (final MapEntry<String, Object?> entry in localized.entries) {
        final Object? title = entry.value;
        if (title is _Record && title['is_machine'] == false) {
          final String? value = draftString(title['value']);
          if (value != null) {
            titles[entry.key] = value;
          }
        }
      }
    }
    Iterable<_Record> rows(String key) {
      final Object? values = item[key];
      return values is List<Object?>
          ? values.whereType<_Record>()
          : const <_Record>[];
    }

    final Map<String, String> summaries = <String, String>{};
    for (final _Record intro in rows('intros')) {
      final String? value = draftString(intro['value']);
      final String? lang = draftString(intro['lang']);
      if (lang != null && value != null && intro['is_machine'] == false) {
        summaries.putIfAbsent(lang, () => value);
      }
    }
    final List<String> developers = draftStringList(<Object?>[
      for (final _Record c in rows('companies'))
        if (c['attribution_role'] == 'developer') c['display_name'],
    ]);
    final Object? cover = item['cover'];
    final Uri? image = cover is _Record
        ? Uri.tryParse(draftString(cover['url']) ?? '')
        : null;
    return GalgameMetadataDraft(
      externalId: id,
      name: name,
      nameCn: titles['zh-Hans'] ?? titles['zh-Hant'] ?? titles['zh'],
      allTitles: draftStringList(<Object?>[
        name,
        item['latin'],
        ...titles.values,
      ]),
      summary:
          summaries['zh-Hans'] ??
          summaries['zh-Hant'] ??
          summaries[item['olang']] ??
          summaries['ja'] ??
          summaries['en'],
      tags: draftStringList(<Object?>[
        for (final _Record t in rows('tags'))
          if (t['tier'] == 'core' &&
              t['spoiler'] == 'none' &&
              t['is_sexual'] == false)
            t['display_name'],
      ]).take(30).toList(growable: false),
      developer: developers.isEmpty ? null : developers.join(', '),
      releaseDate: item['release_date_precision'] == 'day'
          ? draftDate(item['release_date'])
          : null,
      nsfw: switch (item['content_rating']) {
        'r18' => true,
        'all_ages' => false,
        _ => null,
      },
      coverUrl:
          image != null &&
              image.scheme == 'https' &&
              image.host.isNotEmpty &&
              image.userInfo.isEmpty
          ? image.toString()
          : null,
    );
  }

  Future<_Record?> _get(
    String path,
    Map<String, String> query, {
    bool allowMissing = false,
  }) => _gate.run(() async {
    try {
      final http.Response r = await _client
          .get(
            Uri.https('api.nextmoe.dev', path, query),
            headers: const <String, String>{
              'Accept': 'application/json',
              'User-Agent': 'Fushi (https://github.com/hajisensai/Fushi)',
            },
          )
          .timeout(const Duration(seconds: 15));
      _gate.noteResponse(r.statusCode, r.headers);
      if (allowMissing && r.statusCode == 404) {
        return null;
      }
      if (r.statusCode != 200) {
        throw GalgameMetadataException(
          'NextMoe request failed (HTTP ${r.statusCode})',
          source: source,
          statusCode: r.statusCode,
        );
      }
      final Object? decoded = jsonDecode(utf8.decode(r.bodyBytes));
      if (decoded is! _Record) {
        throw const FormatException('Expected object');
      }
      return decoded;
    } on GalgameMetadataException {
      rethrow;
    } on Exception catch (e) {
      throw GalgameMetadataException(
        'NextMoe request failed (${e.runtimeType})',
        source: source,
      );
    }
  });

  @override
  void close() {
    if (_ownsClient) _client.close();
  }
}
