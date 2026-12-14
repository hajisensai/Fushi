/// BUG-5610：host 收 client 上报的有声书调轴（[LocalLibraryHostService.putAudiobookDelay]）
/// 时，「严格较新者胜」的比较与值 + 戳的写入必须一次落地。v182 的值与戳是两条偏好，
/// 靠事务原语捆在一起；v183 `i2/state` 起二者是 `audiobook_playback_settings` 同一行
/// 的 `delay_ms` / `delay_at` 两列，比较与写入是同一条条件 upsert。
library;

import 'dart:io';

import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/local_library_host_service.dart';
import 'package:test/test.dart';
import '../support/host_test_assembly.dart';

void main() {
  late Directory root;
  late FushiDatabase db;
  late LocalLibraryHostService svc;

  const String id = 'Book';

  setUp(() async {
    root = Directory.systemTemp.createTempSync('host_audiobook_delay');
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    svc = partialLibraryHost(
      database: () => db,
      dictionaryResourceRoot: root,
      refreshDictionaryCache: () async {},
      runExclusive: (Future<void> Function() body) => body(),
    );
    await db.ensureAudiobookRow(id);
  });

  tearDown(() async {
    await db.close();
    root.deleteSync(recursive: true);
  });

  test('写入失败时值与戳都不动', () async {
    await svc.audiobooks.putAudiobookDelay(id, 300, 1000);
    await db.customStatement(
      'CREATE TRIGGER fail_delay BEFORE UPDATE ON audiobook_playback_settings '
      "BEGIN SELECT RAISE(ABORT, 'injected'); END",
    );

    await expectLater(
      svc.audiobooks.putAudiobookDelay(id, -900, 2000),
      throwsA(anything),
    );

    await db.customStatement('DROP TRIGGER fail_delay');
    expect(await svc.audiobooks.getAudiobookDelay(id), (
      delayMs: 300,
      updatedAtMs: 1000,
    ));
  });

  test('较新上报落地；旧戳 / 平局上报不覆盖', () async {
    await svc.audiobooks.putAudiobookDelay(id, 300, 1000);

    await svc.audiobooks.putAudiobookDelay(id, 9000, 999);
    await svc.audiobooks.putAudiobookDelay(id, 9000, 1000);
    expect(await svc.audiobooks.getAudiobookDelay(id), (
      delayMs: 300,
      updatedAtMs: 1000,
    ));
    expect(await AudiobookStateStore(db).delay(id), (
      delayMs: 300,
      updatedAtMs: 1000,
    ));
    expect(await db.select(db.audiobookPlaybackSettings).get(), hasLength(1));
  });

  test('越界值 clamp 后落地', () async {
    await svc.audiobooks.putAudiobookDelay(id, 1 << 40, 1000);
    final ({int delayMs, int updatedAtMs}) got = await svc.audiobooks
        .getAudiobookDelay(id);
    expect(got.updatedAtMs, 1000);
    expect(got.delayMs, lessThan(1 << 40));
  });
}
