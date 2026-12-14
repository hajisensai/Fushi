/// 设计 §3.9 L1：书级进度的形态判据 [BookProgressShape]（fushi_core，读不到 app 的
/// 在线条目模型）与书架的 [OnlineMangaLibraryEntry.tryParse] 必须逐条同判——
/// 「是不是在线条目 / 是不是互联单卷 / 单卷那一章的 key」任何一处分叉，同一本书就会
/// 在阅读器（按条目开章）与书级进度（按形态投影）之间落到两行。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/interconnect/interconnect_manga_source.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';

OnlineMangaLibraryEntry _online(
  OnlineMangaRuntimeKind runtime, {
  String key = '/series/1',
}) => OnlineMangaLibraryEntry(
  runtime: runtime,
  extensionPackage: 'pkg',
  sourceId: 'src',
  series: OnlineMangaSeries(
    key: key,
    title: 'T',
    raw: const <String, Object?>{},
  ),
  chapters: const <OnlineMangaChapter>[
    OnlineMangaChapter(key: 'c1', name: '1', raw: <String, Object?>{}),
  ],
);

String _interconnect({required bool chaptered}) =>
    InterconnectMangaCatalog.entryFor(
      RemoteBookInfo(
        title: 'Peer',
        hasContent: false,
        bookKey: 'peer-key',
        format: 'manga',
        hasMangaContent: !chaptered,
        hasMangaChapters: chaptered,
      ),
    ).encode();

String _mutate(String encoded, void Function(Map<String, Object?> json) edit) {
  final Map<String, Object?> json =
      (jsonDecode(encoded) as Map<Object?, Object?>).cast<String, Object?>();
  edit(json);
  return jsonEncode(json);
}

void main() {
  final String mihon = _online(OnlineMangaRuntimeKind.mihon).encode();
  final Map<String, String?> descriptors = <String, String?>{
    'null': null,
    'empty': '',
    'not json': '{oops',
    'json array': '[]',
    'epub series metadata': '{"type":"epub-series","series":{"key":"k"}}',
    for (final OnlineMangaRuntimeKind runtime in OnlineMangaRuntimeKind.values)
      'v3 ${runtime.wireValue}': _online(runtime).encode(),
    'v2': _mutate(mihon, (Map<String, Object?> j) => j['version'] = 2),
    'unknown version': _mutate(
      mihon,
      (Map<String, Object?> j) => j['version'] = 99,
    ),
    'unknown runtime': _mutate(
      mihon,
      (Map<String, Object?> j) => j['runtime'] = 'nope',
    ),
    'series key empty': _online(OnlineMangaRuntimeKind.mihon, key: '').encode(),
    'series not a map': _mutate(
      mihon,
      (Map<String, Object?> j) => j['series'] = 'x',
    ),
    'chapters missing': _mutate(
      mihon,
      (Map<String, Object?> j) => j.remove('chapters'),
    ),
    'interconnect volume': _interconnect(chaptered: false),
    'interconnect chaptered': _interconnect(chaptered: true),
    'legacy mihon': jsonEncode(<String, Object?>{
      'type': 'hibiki-mihon',
      'version': 1,
      'manga': <String, Object?>{'url': '/m/1', 'title': 'T'},
      'chapters': <Object?>[],
    }),
    'legacy mihon without url': jsonEncode(<String, Object?>{
      'type': 'hibiki-mihon',
      'version': 1,
      'manga': <String, Object?>{'title': 'T'},
      'chapters': <Object?>[],
    }),
  };

  for (final MapEntry<String, String?> c in descriptors.entries) {
    test('漫画形态与书架条目同判：${c.key}', () {
      final OnlineMangaLibraryEntry? entry = OnlineMangaLibraryEntry.tryParse(
        c.value,
      );
      final BookProgressShape shape = BookProgressShape.of(
        format: 'manga',
        sourceMetadata: c.value,
      );
      if (entry == null) {
        expect(
          shape,
          const MangaVolumeProgress(kLocalVolumeChapterKey),
          reason: '书架当本地卷 → 书级进度落 fushi:volume',
        );
        return;
      }
      final bool interconnectVolume =
          entry.runtime == OnlineMangaRuntimeKind.interconnect &&
          entry.series.raw['chaptered'] != true;
      if (interconnectVolume) {
        expect(shape, MangaVolumeProgress(entry.series.key));
        expect(
          InterconnectMangaCatalog.peerBookKeyOf(c.value),
          entry.series.key,
        );
        expect(
          InterconnectMangaCatalog.chapterFor(entry.series.key).key,
          entry.series.key,
          reason: '阅读器开的那一章就是书级进度投影的那一行',
        );
      } else {
        expect(shape, isA<MangaChapteredProgress>());
      }
    });
  }

  test('非漫画格式一律是文字书形态', () {
    for (final String format in <String>['epub', 'pdf', 'txt']) {
      expect(
        BookProgressShape.of(
          format: format,
          sourceMetadata: _interconnect(chaptered: false),
        ),
        isA<TextBookProgress>(),
      );
    }
  });
}
