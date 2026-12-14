import 'package:drift/drift.dart' show QueryRow;
import 'package:drift/native.dart';
import 'package:test/test.dart';
import 'package:sqlite3/common.dart' show CommonDatabase;
import 'package:fushi_core/fushi_core.dart';

import '../../../packages/fushi_core/test/support/legacy_ladder_fixture.dart';

/// v86（TODO-2837 主副字幕分开调轴）：`video_books` 加 `secondary_delay_ms`、
/// `media_collections` 加 `secondary_subtitle_delay_ms`，给副字幕一套独立于主
/// 字幕的两层调轴（镜像 v52 的 delay_ms / subtitle_delay_ms 结构）。
///
/// 本文件守两件事：
///  1. **加列无损**：存量视频行 / 合集行一条不丢、既有调轴值逐列不变。
///  2. **跟随语义**：升级后两列全 NULL = 副字幕继续跟随主字幕调轴——v86 前
///     「主副共用一个 offset」的行为逐字节保留（Never break userspace），任何
///     非 NULL 回填都是在替用户做没做过的决定。
///
/// 阶梯只跑到 v86（[DatabaseHostContext.migrateToVersion]），逐条调轴并进 `video_playback_settings`
/// 由 F5b 的段测试守。
void _seedV85(CommonDatabase rawDb) {
  seedV182Schema(rawDb);
  rawDb.execute('ALTER TABLE video_books DROP COLUMN secondary_delay_ms');
  rawDb.execute(
    'ALTER TABLE media_collections DROP COLUMN secondary_subtitle_delay_ms',
  );
  // ep0 调过主轨（+800）、ep1 没调过：升级后两行的主轨值必须原样保留。
  rawDb.execute(
    'INSERT INTO video_books (book_uid, title, video_path, delay_ms) '
    "VALUES ('video/ep0', '第 1 集', '/abs/ep0.mkv', 800), "
    "('video/ep1', '第 2 集', '/abs/ep1.mkv', 0)",
  );
  // 合集级调过主轨（-450）：升级后系列级主轨值必须原样保留。
  rawDb.execute(
    'INSERT INTO media_collections (name, created_at, subtitle_delay_ms) '
    "VALUES ('某番剧', 1700000000, -450)",
  );
  rawDb.execute('PRAGMA user_version = 85');
}

Future<int?> _colInt(FushiDatabase db, String sql) async {
  final QueryRow row = await db.customSelect(sql).getSingle();
  return row.readNullable<int>(row.data.keys.single);
}

void main() {
  FushiDatabase openUpgraded() {
    final FushiDatabase db = FushiDatabase.forTesting(
      hostContext: DatabaseHostContext.forTests(migrateToVersion: 86),
      NativeDatabase.memory(setup: _seedV85),
    );
    addTearDown(db.close);
    return db;
  }

  test('v85 完整阶梯跨过 v183，保留主轨值与副轨跟随语义', () async {
    final FushiDatabase db = FushiDatabase.forTesting(
      NativeDatabase.memory(setup: _seedV85),
    );
    addTearDown(db.close);
    final QueryRow row = await db
        .customSelect(
          'SELECT delay_ms, secondary_delay_ms FROM video_playback_settings '
          "WHERE video_uid = 'video/ep0'",
        )
        .getSingle();
    expect(row.read<int>('delay_ms'), 800);
    expect(row.readNullable<int>('secondary_delay_ms'), isNull);
    expect(
      (await db.customSelect('PRAGMA user_version').getSingle()).read<int>(
        'user_version',
      ),
      kFushiDbSchemaVersion,
    );
  });

  test('v85 -> v86：加列无损，存量行与既有主轨调轴逐列不变', () async {
    final FushiDatabase db = openUpgraded();

    final QueryRow version = await db
        .customSelect('PRAGMA user_version')
        .getSingle();
    expect(version.read<int>('user_version'), 86, reason: '阶梯只跑到被测这一步');

    final List<QueryRow> rows = await db
        .customSelect('SELECT book_uid, delay_ms FROM video_books')
        .get();
    expect(rows, hasLength(2), reason: '迁移丢一行就是丢一部视频的记录');
    final QueryRow ep0 = rows.firstWhere(
      (QueryRow r) => r.read<String>('book_uid') == 'video/ep0',
    );
    expect(ep0.read<int>('delay_ms'), 800, reason: '主轨调轴值不许被迁移动到');

    final List<QueryRow> cols = await db
        .customSelect('SELECT subtitle_delay_ms FROM media_collections')
        .get();
    expect(cols, hasLength(1));
    expect(
      cols.single.read<int>('subtitle_delay_ms'),
      -450,
      reason: '系列级主轨调轴值不许被迁移动到',
    );
  });

  test('跟随语义：升级后两层副轨列全 NULL = 副字幕继续跟随主字幕（行为不变）', () async {
    final FushiDatabase db = openUpgraded();
    expect(
      await _colInt(
        db,
        "SELECT secondary_delay_ms FROM video_books WHERE book_uid = 'video/ep0'",
      ),
      isNull,
      reason: '主轨调过（+800）的行也不回填副轨——NULL=跟随，本就等价旧「主副共用」行为',
    );
    expect(
      await _colInt(
        db,
        "SELECT secondary_delay_ms FROM video_books WHERE book_uid = 'video/ep1'",
      ),
      isNull,
    );
    expect(
      await _colInt(
        db,
        'SELECT secondary_subtitle_delay_ms FROM media_collections',
      ),
      isNull,
    );
  });

  test('升级后合集级副轨写入口照常', () async {
    final FushiDatabase db = openUpgraded();
    final int collectionId =
        (await db.customSelect('SELECT id FROM media_collections').getSingle())
            .read<int>('id');
    await db.updateMediaCollectionSecondarySubtitleDelayMs(collectionId, 1200);
    expect(
      await _colInt(
        db,
        'SELECT secondary_subtitle_delay_ms FROM media_collections',
      ),
      1200,
    );
  });
}
