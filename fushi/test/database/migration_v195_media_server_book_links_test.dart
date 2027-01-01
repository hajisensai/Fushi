import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;
import 'package:test/test.dart';

import '../../../packages/fushi_core/test/support/legacy_ladder_fixture.dart';

/// 新表 `media_server_book_links`（设备本地）：升级后存在、列形状正确；重复跑阶梯
/// （表已在）不抛、既有行原样。
void main() {
  test('升级后建表，再跑一遍不动已有行', () async {
    final Directory directory = Directory.systemTemp.createTempSync(
      'media_server_links',
    );
    addTearDown(() => directory.deleteSync(recursive: true));
    final String path = createV182In(directory);

    Future<void> open(Future<void> Function(FushiDatabase db) body) async {
      final FushiDatabase db = FushiDatabase.atFile(path, isMainProcess: false);
      try {
        await body(db);
      } finally {
        await db.close();
      }
    }

    await open(
      (FushiDatabase db) => db.upsertMediaServerBookLink(
        MediaServerBookLinksCompanion.insert(
          hostKind: 'epub',
          hostUid: 'u1',
          provider: 'jellyfin',
          accountId: 'acc',
          itemId: 'item',
          positionUnit: 'page',
          createdAt: 1,
        ),
      ),
    );
    final sqlite.Database raw = sqlite.sqlite3.open(path);
    expect(
      <String>{
        for (final sqlite.Row row in raw.select(
          "PRAGMA table_info('media_server_book_links')",
        ))
          row['name'] as String,
      },
      <String>{
        'host_kind',
        'host_uid',
        'provider',
        'account_id',
        'item_id',
        'position_unit',
        'tracks_json',
        'synced_local_at',
        'synced_server_mark',
        'created_at',
      },
    );
    raw.execute('PRAGMA user_version = ${kFushiDbSchemaVersion - 1}');
    raw.dispose();

    await open((FushiDatabase db) async {
      final MediaServerBookLinkRow row =
          (await db.getAllMediaServerBookLinks()).single;
      expect((row.itemId, row.syncedLocalAt), ('item', null));
    });
  });
}
