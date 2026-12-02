import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite3;
import 'package:test/test.dart';

import 'support/fixture_db.dart';
import 'support/reentry_harness.dart';

/// `i2/state` 段的崩溃可重入（设计 §7.4）：段内检查点 `rows-written`（新表已写、旧键与
/// `follow_audio` 列未删）、段事务提交前、段提交后各崩一次，重开跑完的整库导出与一次跑完
/// 逐字节相同。段在一个事务里写新表、删旧键、`DROP COLUMN` 并记账本，崩在提交前整段
/// 回滚，崩在提交后账本行已在、不重做。
void main() {
  late Directory work;

  setUp(() {
    work = Directory.systemTemp.createTempSync('fushi_i2_reentry_');
  });
  tearDown(() => work.deleteSync(recursive: true));

  test('i2/state 在检查点 / 提交前 / 提交后崩溃，重跑与一次跑完逐字节相同', () async {
    await expectCrashReentrant<_I2Fault>(
      fixture: ReleaseFixture.v182,
      workDir: work,
      prepare: _seedV182AudiobookState,
      faultPoints: const <_I2Fault>[
        (point: MigrationFaultPoint.segmentCheckpoint, label: 'rows-written'),
        (point: MigrationFaultPoint.beforeSegmentCommit, label: null),
        (point: MigrationFaultPoint.afterSegmentCommit, label: null),
      ],
      upgrade: (Directory dbDir, _I2Fault? crashAt) async {
        final FushiDatabase db = FushiDatabase.forTestingDirectory(
          dbDir.path,
          hostContext: DatabaseHostContext.forTests(
            faults: crashAt == null ? null : _CrashInI2(crashAt),
          ),
        );
        Object? openError;
        try {
          await db.customSelect('SELECT 1').get();
        } on Object catch (e) {
          openError = e;
          rethrow;
        } finally {
          try {
            await db.close();
          } on Object {
            if (openError == null) rethrow;
          }
        }
      },
    );
  });
}

typedef _I2Fault = ({MigrationFaultPoint point, String? label});

/// 只在 `i2/state` 的 [_I2Fault] 处抛 [InjectedMigrationCrash]。
final class _CrashInI2 implements MigrationFaultInjector {
  _CrashInI2(this.at);

  final _I2Fault at;

  @override
  void reached(MigrationFaultPoint point, String stepId, {String? label}) {
    if (stepId == 'i2/state' && point == at.point && label == at.label) {
      throw InjectedMigrationCrash(at);
    }
  }
}

/// fixture 之外补几行 v182 真实写法（与 `i2_state_test.dart` 同），让段在每个故障点都有
/// 新表行、健康度并回、Profile 快照残留要回滚 / 不重做，`follow_audio` 列上的死数据不得被回填。
void _seedV182AudiobookState(Directory dbDir) {
  final sqlite3.Database raw = sqlite3.sqlite3.open(
    p.join(dbDir.path, fushiDatabaseFileName),
  );
  try {
    raw.execute('''
INSERT INTO preferences ("key", value, updated_at) VALUES
  ('audiobook_speed_raw-book', '1.5', 1764000500000),
  ('audiobook_volume_raw-book', '0.6', 1764000510000),
  ('audiobook_follow_raw-book', 'b:false', 1764000505000),
  ('audiobook_health_overlay_m-audio-manga',
   '{"kind":"ok","pct":99,"reason":"rerun","at":1764000400000}', 1764000400000);
UPDATE audiobooks SET follow_audio = 0 WHERE book_key = 'm-audio-manga';
INSERT INTO profile_settings (id, profile_id, category, "key", value) VALUES
  (100, 2, 'pref', 'audiobook_speed_b-audio-epub', 'd:3.0');
''');
  } finally {
    raw.close();
  }
}
