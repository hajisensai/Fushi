import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/backup_service.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite;

import 'temp_dir_cleanup.dart';

/// 释义还在 `mined_sentences.glossary` 里的旧版（v189 / v190）备份：覆盖恢复与合并导入都要
/// 先把释义拆进新表，拼回来逐字节相同；覆盖恢复时 v190 备份里手改过的字幕起点跟着回来。
void main() {
  for (final int version in <int>[189, 190]) {
    group('v$version 备份', () => _tests(version));
  }
}

void _tests(int version) {
  late Directory tmp;
  late String dbDirectory;
  late String zipPath;
  final String css = '.旧𝄞>b{color:red}' * 40;
  final String glossary = '<style>$css</style>雪𠮟<style>$css</style>';

  Uint8List oldDbBytes() {
    final String path = p.join(tmp.path, 'old.db');
    final Map<String, Object?> snapshot =
        jsonDecode(
              File(
                '../packages/fushi_core/drift_schemas/drift_schema_v$version.json',
              ).readAsStringSync(),
            )
            as Map<String, Object?>;
    final sqlite.Database raw = sqlite.sqlite3.open(path);
    try {
      // 整份建表语句一个事务：逐条自动提交要落盘几百次。
      raw.execute('BEGIN');
      for (final Object? entry in snapshot['fixed_sql']! as List<Object?>) {
        for (final Object? sql
            in (entry! as Map<String, Object?>)['sql']! as List<Object?>) {
          final Map<String, Object?> one = sql! as Map<String, Object?>;
          if (one['dialect'] == 'sqlite') raw.execute(one['sql']! as String);
        }
      }
      raw
        ..execute(
          'INSERT INTO mined_sentences (expression, glossary, source, '
          "date_key, created_at) VALUES ('旧', ?, 'book', '2026-12-01', 1)",
          <Object?>[glossary],
        )
        ..execute('PRAGMA user_version = $version');
      if (version >= 190) {
        raw.execute(
          'INSERT INTO video_subtitle_text_overrides (video_key, source_key, '
          'start_ms, original_text, edited_text, edited_start_ms, updated_at) '
          "VALUES ('v', 'file:a.srt', 5000, '原文', '改后', 4800, 1)",
        );
      }
      raw.execute('COMMIT');
    } finally {
      raw.close();
    }
    return File(path).readAsBytesSync();
  }

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('fushi_backup_v${version}_');
    dbDirectory = p.join(tmp.path, 'support');
    Directory(dbDirectory).createSync();
    final FushiDatabase live = FushiDatabase(dbDirectory);
    await live.addMinedSentence(
      source: 'book',
      dateKey: '2026-12-02',
      expression: '今',
      glossary: '<style>$css</style>今',
    );
    await live.close();

    final Uint8List db = oldDbBytes();
    final List<int> meta = utf8.encode(
      jsonEncode(
        BackupMeta(
          appVersion: '2.0.0',
          schemaVersion: version,
          createdAt: DateTime(2026, 12, 1),
          bookCount: 0,
          statsCount: 1,
        ).toJson(),
      ),
    );
    zipPath = p.join(tmp.path, 'old.zip');
    File(zipPath).writeAsBytesSync(
      ZipEncoder().encode(
        Archive()
          ..addFile(ArchiveFile(fushiDatabaseFileName, db.length, db))
          ..addFile(ArchiveFile('backup_meta.json', meta.length, meta)),
      )!,
    );
  });

  tearDown(() => cleanupTempDir(tmp));

  Future<(Map<String, String?>, int styles, List<int?> editedStarts)>
  restored() async {
    final FushiDatabase db = FushiDatabase(dbDirectory);
    try {
      final List<MinedSentenceRow> rows = await db.getAllMinedSentences();
      final Map<int, String> glossaries = await db.minedGlossariesOf(
        rows.map((MinedSentenceRow r) => r.id),
      );
      return (
        <String, String?>{
          for (final MinedSentenceRow r in rows) r.expression: glossaries[r.id],
        },
        (await db.select(db.minedGlossaryStyles).get()).length,
        <int?>[
          for (final VideoSubtitleTextOverrideRow r
              in await db.getVideoSubtitleTextOverrides(
                videoKey: 'v',
                sourceKey: 'file:a.srt',
              ))
            r.editedStartMs,
        ],
      );
    } finally {
      await db.close();
    }
  }

  test('覆盖恢复', () async {
    await BackupRestoreService.restoreBackup(
      dbDirectory: dbDirectory,
      zipPath: zipPath,
    );
    final (Map<String, String?> words, int styles, List<int?> starts) =
        await restored();
    expect(words, <String, String?>{'旧': glossary});
    expect(starts, version >= 190 ? <int>[4800] : isEmpty);
    expect(styles, 1);
  });

  test('合并导入：两边同一份样式只存一份', () async {
    await BackupRestoreService.mergeRestoreBackup(
      dbDirectory: dbDirectory,
      zipPath: zipPath,
    );
    final (Map<String, String?> words, int styles, List<int?> starts) =
        await restored();
    // 手改字幕的键是本机视频 uid，不进合并导入（`table_rules.part.dart`）。
    expect(starts, isEmpty);
    expect(words, <String, String?>{
      '今': '<style>$css</style>今',
      '旧': glossary,
    });
    expect(styles, 1);
  });
}
