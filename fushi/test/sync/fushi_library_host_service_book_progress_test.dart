import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:test/test.dart';
import 'package:fushi_engine/sync/local_library_host_service.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi_core/fushi_core.dart';
import '../support/app_host_test_assembly.dart';

/// host-apply 测试（TODO-767 / BUG-417）：互联书籍进度 live 端点必须真读写 host
/// 自己的 `reader_positions` DB（修复根因：旧路径只把进度写进 host 永不回灌 DB 的
/// WebDAV 文件箱 progress_*.json）。
LocalLibraryHostService _svc(FushiDatabase db) => partialLibraryHost(
  database: () => db,
  dictionaryResourceRoot: Directory.systemTemp,
  refreshDictionaryCache: () async {},
  runExclusive: (Future<void> Function() body) => body(),
);

Future<void> _seedLocalPosition(
  FushiDatabase db, {
  required String bookKey,
  required int sectionIndex,
  required int normCharOffset,
  required int charOffset,
  required int updatedAt,
}) async {
  // v82：reader_positions 键 = epub_books.uid；wire 仍是 bookKey，造数前书行
  // 必须已存在（_seedHostBook），经 resolveEpubBookUid 换算。
  final String bookUid = (await db.resolveEpubBookUid(bookKey))!;
  await db.upsertReaderPosition(
    ReaderPositionsCompanion(
      bookUid: Value(bookUid),
      sectionIndex: Value(sectionIndex),
      normCharOffset: Value(normCharOffset),
      charOffset: Value(charOffset),
      updatedAt: Value(updatedAt),
    ),
  );
}

/// bookKey → uid 换算后的直查 DB 口（v82 后 getReaderPosition 只认 uid）。
Future<ReaderPositionRow?> _positionOf(FushiDatabase db, String bookKey) async {
  final String? uid = await db.resolveEpubBookUid(bookKey);
  if (uid == null) return null;
  return db.getReaderPosition(uid);
}

/// 把书 [bookKey] 插进 host 自己的 epub_books 表（真实场景：host 有这本书才允许
/// 接受其进度 PUT；putBookProgress 的存在性闸门要求 host 书库先有该书）。
Future<void> _seedHostBook(FushiDatabase db, String bookKey) =>
    db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: bookKey,
        title: bookKey,
        epubPath: '/tmp/$bookKey.epub',
        extractDir: rootRegistry.toStored('/tmp/$bookKey'),
        chapterCount: 3,
        chaptersJson: '["ch1","ch2","ch3"]',
        importedAt: 1700000000000,
      ),
    );

void main() {
  late FushiDatabase db;

  setUp(() {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
  });

  // 取较新 / 留较新已由下方 putBookProgress 组的「上报新 / 旧时间戳」钉住；这里钉同戳与
  // 都无戳时的内容次序（读得更远者胜），走生产入口（host 写入判定 + 书级进度仓落库）。
  group('putBookProgress 同戳 / 无戳时的次序', () {
    test('同戳、上报读得更远 → 覆盖（先比 section 再比 normCharOffset）', () async {
      await _seedHostBook(db, 'BookTieFar');
      await _seedLocalPosition(
        db,
        bookKey: 'BookTieFar',
        sectionIndex: 2,
        normCharOffset: 100,
        charOffset: 1,
        updatedAt: 7000,
      );
      await _svc(db).putBookProgress(
        'BookTieFar',
        const RemoteBookProgress(
          sectionIndex: 2,
          normCharOffset: 300,
          charOffset: 1,
          updatedAtMs: 7000,
        ),
      );
      final ReaderPositionRow row = (await _positionOf(db, 'BookTieFar'))!;
      expect(row.sectionIndex, 2);
      expect(row.normCharOffset, 300);
    });

    test('同戳、上报读得更近 → 保留 host', () async {
      await _seedHostBook(db, 'BookTieNear');
      await _seedLocalPosition(
        db,
        bookKey: 'BookTieNear',
        sectionIndex: 3,
        normCharOffset: 0,
        charOffset: 1,
        updatedAt: 7000,
      );
      await _svc(db).putBookProgress(
        'BookTieNear',
        const RemoteBookProgress(
          sectionIndex: 2,
          normCharOffset: 900,
          charOffset: 1,
          updatedAtMs: 7000,
        ),
      );
      final ReaderPositionRow row = (await _positionOf(db, 'BookTieNear'))!;
      expect(row.sectionIndex, 3);
      expect(row.normCharOffset, 0);
      expect(row.updatedAt, 7000);
    });

    test('host 无记录、上报也无戳 → 取位置更靠后者（上报）', () async {
      await _seedHostBook(db, 'BookNoStamp');
      await _svc(db).putBookProgress(
        'BookNoStamp',
        const RemoteBookProgress(
          sectionIndex: 1,
          normCharOffset: 0,
          charOffset: -1,
          updatedAtMs: 0,
        ),
      );
      final ReaderPositionRow row = (await _positionOf(db, 'BookNoStamp'))!;
      expect(row.sectionIndex, 1);
    });
  });

  group('getBookProgress', () {
    test('host 无记录 → empty', () async {
      final LocalLibraryHostService svc = _svc(db);
      final RemoteBookProgress p = await svc.getBookProgress('BookX');
      expect(p.updatedAtMs, 0);
      expect(p.sectionIndex, 0);
      expect(p.charOffset, -1);
    });

    test('host 有 reader_positions 行 → 返回真实字段', () async {
      // v82：进度行必须挂在 host 书行的 uid 上，无书行的进度不可见。
      await _seedHostBook(db, 'BookA');
      await _seedLocalPosition(
        db,
        bookKey: 'BookA',
        sectionIndex: 4,
        normCharOffset: 4500,
        charOffset: 1234,
        updatedAt: 1700000000000,
      );
      final LocalLibraryHostService svc = _svc(db);
      final RemoteBookProgress p = await svc.getBookProgress('BookA');
      expect(p.sectionIndex, 4);
      expect(p.normCharOffset, 4500);
      expect(p.charOffset, 1234);
      expect(p.updatedAtMs, 1700000000000);
    });
  });

  group('putBookProgress（host-apply：真写 reader_positions）', () {
    test('PUT 新进度 → host reader_positions 真更新（GET 拉回一致）', () async {
      await _seedHostBook(db, 'BookB');
      final LocalLibraryHostService svc = _svc(db);
      await svc.putBookProgress(
        'BookB',
        const RemoteBookProgress(
          sectionIndex: 2,
          normCharOffset: 3000,
          charOffset: 777,
          updatedAtMs: 1700000000000,
        ),
      );

      // 直查 DB：真行落地（这正是旧路径缺失的——host 从不回灌 DB）。
      final ReaderPositionRow? row = await _positionOf(db, 'BookB');
      expect(row, isNotNull);
      expect(row!.sectionIndex, 2);
      expect(row.normCharOffset, 3000);
      expect(row.charOffset, 777);
      expect(row.updatedAt, 1700000000000);

      // GET 端点拉回同值。
      final RemoteBookProgress got = await svc.getBookProgress('BookB');
      expect(got.sectionIndex, 2);
      expect(got.normCharOffset, 3000);
      expect(got.updatedAtMs, 1700000000000);
    });

    test('对端 PUT 落库 → watchBookPositionsChanged 发信号（host 书架据此刷新）', () async {
      // 用户报告：手机读到 2%（推给作 host 的电脑并已落库），电脑书架仍显示
      // 17%——书架只听本机同步收尾的 refreshTab，对端 PUT 不经那里。书架现在
      // 订阅这条表信号，这里钉住「对端 PUT 一定发出它」。
      await _seedHostBook(db, 'BookW');
      final LocalLibraryHostService svc = _svc(db);
      int signals = 0;
      final StreamSubscription<void> sub = db
          .watchBookPositionsChanged()
          .listen((_) => signals++);
      await pumpEventQueue();
      await svc.putBookProgress(
        'BookW',
        const RemoteBookProgress(
          sectionIndex: 1,
          normCharOffset: 100,
          charOffset: 10,
          updatedAtMs: 1700000000000,
        ),
      );
      await pumpEventQueue();
      await sub.cancel();
      expect(signals, greaterThan(0));
    });

    test('上报旧时间戳 → 不覆盖 host 已存新进度（取较新）', () async {
      await _seedHostBook(db, 'BookC');
      await _seedLocalPosition(
        db,
        bookKey: 'BookC',
        sectionIndex: 9,
        normCharOffset: 9000,
        charOffset: 90,
        updatedAt: 2000,
      );
      final LocalLibraryHostService svc = _svc(db);

      await svc.putBookProgress(
        'BookC',
        const RemoteBookProgress(
          sectionIndex: 1,
          normCharOffset: 10,
          charOffset: 1,
          updatedAtMs: 1000,
        ), // 更旧
      );

      final ReaderPositionRow? row = await _positionOf(db, 'BookC');
      expect(row!.sectionIndex, 9); // host 新进度保留
      expect(row.updatedAt, 2000);
    });

    test('上报新时间戳 → 覆盖 host 旧进度', () async {
      await _seedHostBook(db, 'BookD');
      await _seedLocalPosition(
        db,
        bookKey: 'BookD',
        sectionIndex: 1,
        normCharOffset: 100,
        charOffset: 1,
        updatedAt: 1000,
      );
      final LocalLibraryHostService svc = _svc(db);

      await svc.putBookProgress(
        'BookD',
        const RemoteBookProgress(
          sectionIndex: 6,
          normCharOffset: 6000,
          charOffset: 66,
          updatedAtMs: 5000,
        ), // 更新
      );

      final ReaderPositionRow? row = await _positionOf(db, 'BookD');
      expect(row!.sectionIndex, 6);
      expect(row.updatedAt, 5000);
    });

    test('负 normCharOffset clamp 到 0', () async {
      await _seedHostBook(db, 'BookE');
      final LocalLibraryHostService svc = _svc(db);
      await svc.putBookProgress(
        'BookE',
        const RemoteBookProgress(
          sectionIndex: 0,
          normCharOffset: -50,
          charOffset: -1,
          updatedAtMs: 1234,
        ),
      );
      final ReaderPositionRow? row = await _positionOf(db, 'BookE');
      expect(row!.normCharOffset, 0);
    });

    test('host 书库无该书 → PUT 进度被闸门挡掉（不写孤儿 reader_positions 行）', () async {
      // host 没有 BookOrphan（任意 client 上报任意 bookKey）：闸门 no-op，
      // 不产生孤儿行，避免 host 日后导入同 sanitize bookKey 的书时取到陈旧污染位置。
      final LocalLibraryHostService svc = _svc(db);
      await svc.putBookProgress(
        'BookOrphan',
        const RemoteBookProgress(
          sectionIndex: 7,
          normCharOffset: 7000,
          charOffset: 77,
          updatedAtMs: 1700000000000,
        ),
      );

      final ReaderPositionRow? row = await _positionOf(db, 'BookOrphan');
      expect(row, isNull); // 孤儿写被挡，DB 无该 bookKey 行。

      // GET 端点也对不存在的书返回 empty。
      final RemoteBookProgress got = await svc.getBookProgress('BookOrphan');
      expect(got.updatedAtMs, 0);
    });
  });

  group('putBookProgress 未来时间戳防护（与视频 / 有声书同口径）', () {
    test('host 已存毒戳（now + 1 天）→ 正常上报仍能覆盖，落库戳不超限', () async {
      final int now = DateTime.now().millisecondsSinceEpoch;
      await _seedHostBook(db, 'BookPoison');
      await _seedLocalPosition(
        db,
        bookKey: 'BookPoison',
        sectionIndex: 1,
        normCharOffset: 100,
        charOffset: 10,
        updatedAt: now + const Duration(days: 1).inMilliseconds,
      );
      final LocalLibraryHostService svc = _svc(db);
      await svc.putBookProgress(
        'BookPoison',
        RemoteBookProgress(
          sectionIndex: 2,
          normCharOffset: 200,
          charOffset: 20,
          updatedAtMs: now,
        ),
      );

      final ReaderPositionRow row = (await _positionOf(db, 'BookPoison'))!;
      expect(row.sectionIndex, 2);
      expect(row.normCharOffset, 200);
      expect(
        row.updatedAt,
        lessThanOrEqualTo(
          DateTime.now().millisecondsSinceEpoch + kSyncFutureStampToleranceMs,
        ),
      );
    });

    test('上报戳 now + 1 天 → 落库戳截到 now + 余量', () async {
      final int now = DateTime.now().millisecondsSinceEpoch;
      await _seedHostBook(db, 'BookFuture');
      final LocalLibraryHostService svc = _svc(db);
      await svc.putBookProgress(
        'BookFuture',
        RemoteBookProgress(
          sectionIndex: 1,
          normCharOffset: 50,
          charOffset: 5,
          updatedAtMs: now + const Duration(days: 1).inMilliseconds,
        ),
      );

      final ReaderPositionRow row = (await _positionOf(db, 'BookFuture'))!;
      expect(row.sectionIndex, 1);
      expect(
        row.updatedAt,
        lessThanOrEqualTo(
          DateTime.now().millisecondsSinceEpoch + kSyncFutureStampToleranceMs,
        ),
      );
    });

    test('host 已存毒戳、上报 0 戳同位置 → no-op，不把毒戳视图的 0 戳写回库', () async {
      final int now = DateTime.now().millisecondsSinceEpoch;
      final int poison = now + const Duration(days: 1).inMilliseconds;
      await _seedHostBook(db, 'BookZero');
      await _seedLocalPosition(
        db,
        bookKey: 'BookZero',
        sectionIndex: 1,
        normCharOffset: 100,
        charOffset: 10,
        updatedAt: poison,
      );
      final LocalLibraryHostService svc = _svc(db);
      await svc.putBookProgress(
        'BookZero',
        const RemoteBookProgress(
          sectionIndex: 1,
          normCharOffset: 100,
          charOffset: 10,
          updatedAtMs: 0,
        ),
      );

      final ReaderPositionRow row = (await _positionOf(db, 'BookZero'))!;
      expect(row.updatedAt, poison);
    });
  });
}
