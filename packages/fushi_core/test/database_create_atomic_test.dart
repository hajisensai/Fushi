import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite;
import 'package:test/test.dart';

/// 新建库半路失败（进程被杀、磁盘满、语句出错）时，库文件里什么都不能留下：留下一半表和
/// 视图、版本号仍是 0，下次开库会再建一遍，撞上已有的视图就永远打不开。
void main() {
  test('建库半路失败：一样都不留，原因消失后照常建成', () async {
    final Directory dir = Directory.systemTemp.createTempSync('db_create_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final String file = p.join(dir.path, fushiDatabaseFileName);

    // 占住一个视图的名字：表都建完、轮到这个视图时失败。
    final sqlite.Database raw = sqlite.sqlite3.open(file);
    raw.execute('CREATE TABLE video_book_entries (taken INTEGER)');
    raw.close();

    final FushiDatabase broken = FushiDatabase(dir.path);
    await expectLater(broken.getAllPrefs(), throwsA(anything));
    await broken.close();

    final sqlite.Database after = sqlite.sqlite3.open(file);
    expect(
      after
          .select(
            "SELECT name FROM sqlite_master WHERE name NOT LIKE 'sqlite_%'",
          )
          .map((sqlite.Row r) => r['name']),
      <String>['video_book_entries'],
    );
    expect(after.userVersion, 0);
    after.execute('DROP TABLE video_book_entries');
    after.close();

    final FushiDatabase db = FushiDatabase(dir.path);
    await db.setPref('k', 'v');
    expect(await db.getPref('k'), 'v');
    await db.close();
    final sqlite.Database done = sqlite.sqlite3.open(file);
    expect(done.userVersion, kFushiDbSchemaVersion);
    done.close();
  });
}
