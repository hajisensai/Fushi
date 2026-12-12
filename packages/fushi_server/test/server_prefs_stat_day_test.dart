/// 服务端进程的统计日界：没有进程级镜像（拍板 design-widget-profile-stat-window）。
/// `stats show` 切窗口用 [ServerPrefs.statCalendar]（本连接偏好缓存现读），DB 层写入
/// 派生日键用 `resolveActiveStatCalendar`（现读偏好表）——两边读的是同一份设置，
/// 不靠 open 时推一次静态量。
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
    await db.close();
  });

  test('open 后的历法就是偏好里的日界，写的活动行按同一个统计日落键', () async {
    await db.setPref(kStatDayResetHourPrefKey, PrefCodec.encode(16));
    final ServerPrefs prefs = await ServerPrefs.open(db);
    expect(prefs.statCalendar.dayResetHour, 16);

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

  test('没设过日界：历法是午夜 / 周一', () async {
    final ServerPrefs prefs = await ServerPrefs.open(db);
    expect(
      prefs.statCalendar,
      const StatCalendar(dayResetHour: 0, weekStartDay: DateTime.monday),
    );
  });

  test('写日界偏好立即跟上（读侧与写入侧）；写别的键不动日界', () async {
    final ServerPrefs prefs = await ServerPrefs.open(db);
    await prefs.setPref(kStatDayResetHourPrefKey, 5);
    expect(prefs.statCalendar.dayResetHour, 5);
    expect((await db.resolveActiveStatCalendar()).dayResetHour, 5);
    await prefs.setPref('unrelated_key', 7);
    expect(prefs.statCalendar.dayResetHour, 5);
  });
}
