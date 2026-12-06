/// 服务端进程的统计日界：[ServerPrefs.open] 在连接的 `PrefsCore` 上登记镜像
/// `stats.dayBoundary`，装载后与写偏好时推到 [FushiDatabase.statDayResetHour]，所以
/// 服务端任何进程写进的日键（导入的活动行等）与 `stats show` 切的统计日是同一个日界，
/// 不靠各命令自己去镜像。
library;

import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_server/src/server_prefs.dart';
import 'package:test/test.dart';

void main() {
  late FushiDatabase db;

  setUp(() {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    FushiDatabase.statDayResetHour = 0;
    await db.close();
  });

  test('open 把偏好里的日界镜像过去，之后写的活动行按统计日落键', () async {
    await db.setPref(kStatDayResetHourPrefKey, PrefCodec.encode(16));
    FushiDatabase.statDayResetHour = 0;
    await ServerPrefs.open(db);
    expect(FushiDatabase.statDayResetHour, 16);

    // 日界 16 点：10-04 09:00 仍属统计上的 10-03（导入写活动行走的就是这条派生）。
    await db.addActivityEvent(
      eventType: 'import',
      mediaType: kActivityMediaBook,
      title: 't',
      timestampMs: DateTime(2026, 10, 4, 9).millisecondsSinceEpoch,
    );
    final List<ActivityEventRow> rows = await db.getRecentActivityEvents();
    expect(rows.single.dateKey, '2026-10-03');
  });

  test('没设过日界：open 镜像成 0，不沿用进程里残留的旧值', () async {
    FushiDatabase.statDayResetHour = 9;
    await ServerPrefs.open(db);
    expect(FushiDatabase.statDayResetHour, 0);
  });

  test('写日界偏好立即跟上；写别的键不动日界', () async {
    final ServerPrefs prefs = await ServerPrefs.open(db);
    await prefs.setPref(kStatDayResetHourPrefKey, 5);
    expect(FushiDatabase.statDayResetHour, 5);
    await prefs.setPref('unrelated_key', 7);
    expect(FushiDatabase.statDayResetHour, 5);
  });
}
