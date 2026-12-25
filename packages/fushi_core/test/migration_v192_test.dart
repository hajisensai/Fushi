// v192：`music_playlists` 加 `sort_order` / `sort_order_at`（歌单列表的手动次序）。
//
// 从已在 v191 的库（`drift_schemas/drift_schema_v191.json` 的建表语句）升上来核对：列补上、存量
// 歌单原样且算没排过；重跑幂等、不清排好的次序。
import 'dart:convert';
import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as raw;
import 'package:test/test.dart';

/// 按发布快照建一个空的 v191 库。
void _createV191(String path) {
  final Map<String, Object?> snapshot =
      jsonDecode(
            File('drift_schemas/drift_schema_v191.json').readAsStringSync(),
          )
          as Map<String, Object?>;
  final raw.Database db = raw.sqlite3.open(path);
  try {
    for (final Object? entry in snapshot['fixed_sql']! as List<Object?>) {
      for (final Object? sql
          in (entry! as Map<String, Object?>)['sql']! as List<Object?>) {
        final Map<String, Object?> one = sql! as Map<String, Object?>;
        if (one['dialect'] == 'sqlite') db.execute(one['sql']! as String);
      }
    }
    db.execute('PRAGMA user_version = 191');
  } finally {
    db.close();
  }
}

void main() {
  late Directory dir;
  late String path;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('fushi_v192_');
    path = p.join(dir.path, 'fushi.db');
    _createV191(path);
  });
  tearDown(() => dir.deleteSync(recursive: true));

  FushiDatabase open() =>
      FushiDatabase(dir.path, hostContext: DatabaseHostContext.forTests());

  Iterable<Object?> columns(raw.Database db) => db
      .select("PRAGMA table_info('music_playlists')")
      .map((raw.Row r) => r['name']);

  test('已在 v191 的库升到 v192：次序列补上，存量歌单原样；重跑不清排好的次序', () async {
    final raw.Database old = raw.sqlite3.open(path);
    expect(columns(old), isNot(contains('sort_order')));
    old.execute(
      'INSERT INTO music_playlists (playlist_uid, name, created_at, updated_at) '
      "VALUES ('p1', 'A', 1, 5), ('p2', 'B', 2, 6)",
    );
    old.close();

    final FushiDatabase first = open();
    final List<MusicPlaylistRow> rows = await first.listMusicPlaylists();
    expect(rows.map((MusicPlaylistRow p) => (p.name, p.updatedAt)), <Object>[
      ('A', 5),
      ('B', 6),
    ]);
    expect(rows.every((MusicPlaylistRow p) => p.sortOrder == null), isTrue);
    await first.reorderMusicPlaylists(<String>['p2', 'p1'], at: 9);
    await first.customStatement('PRAGMA user_version = 191');
    await first.close();

    final FushiDatabase again = open();
    expect(
      <String, int?>{
        for (final MusicPlaylistRow p in await again.listMusicPlaylists())
          p.playlistUid: p.sortOrder,
      },
      <String, int?>{'p2': 0, 'p1': 1},
    );
    await again.close();

    final raw.Database now = raw.sqlite3.open(path);
    expect(
      now.select('PRAGMA user_version').single.values.single,
      kFushiDbSchemaVersion,
    );
    expect(columns(now), containsAll(<String>['sort_order', 'sort_order_at']));
    now.close();
  });
}
