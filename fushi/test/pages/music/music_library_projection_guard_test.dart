// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/fushi_engine/lib/**
// tests-for-changes: packages/fushi_server/lib/**

import 'package:test/test.dart';

import '../../helpers/source_corpus.dart';
import '../../helpers/table_update_calls.dart';

/// 类守卫：音乐库的表只有 `MusicLibraryProjection` 一家挂表级监听。
///
/// 从前曲库页 / 专辑页 / 歌单页 / 上锁 / NSFW / 在线状态隐私 / 语料库各自监听七八张表，
/// 测一首响度、放一首歌都让它们整库重读一遍。现在页面订阅 `watch()`（看不见时
/// `pause`），只要信号的订阅 `deltas()` 并按碰到的键判要不要重算。
void main() {
  const List<String> roots = <String>[
    'lib',
    '../packages/fushi_engine/lib',
    '../packages/fushi_server/lib',
  ];
  final RegExp libraryTable = RegExp(
    r'\bmusic(?:Tracks|Albums|Artists|TrackCredits|Playlists|PlaylistEntries|'
    r'DiscSources|RemoteTracks|PlayEvents)\b',
  );

  /// 只看一首曲目的署名（播放页的艺人段），一次重读一条带索引的查询。
  const Set<String> allowed = <String>{
    'lib/src/media/people/person_entry_sections.dart',
  };

  bool listens(String source) =>
      tableUpdateCallArguments(source).any(libraryTable.hasMatch);

  test('音乐库的表不再各自挂表级监听', () {
    final List<String> offenders = <String>[
      for (final String root in roots)
        for (final SourceFile file in dartSourcesUnder(root))
          if (listens(file.masked)) file.path.replaceAll(r'\', '/'),
    ];
    expect(offenders.toSet().difference(allowed), isEmpty);
    expect(offenders.toSet(), containsAll(allowed), reason: '豁免只减不增');
  });

  test('识别器认得出监听、不误伤发通知', () {
    expect(
      listens('db.tableUpdates(TableUpdateQuery.onTable(db.musicTracks))'),
      isTrue,
    );
    expect(
      listens(
        'tableUpdates(TableUpdateQuery.onAllTables([db.x, db.musicPlayEvents]))',
      ),
      isTrue,
    );
    expect(listens('db.markTablesUpdated([db.musicTracks])'), isFalse);
    expect(listens('db.tableUpdates(q.onTable(db.musicLyrics))'), isFalse);
  });
}
