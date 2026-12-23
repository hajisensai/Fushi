// 假时钟（widget 测试的环境）里只有微任务往前走：开库、事务、批量写口都得在微任务里做完，
// 等一个由别的 zone 完成的 future 就会永远停住。
import 'dart:async';

import 'package:drift/native.dart';
import 'package:fake_async/fake_async.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:test/test.dart';

void main() {
  test('事务返回前等表更新送达，不依赖真实时钟；监听者确已收到', () {
    FakeAsync().run((FakeAsync async) {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      int signals = 0;
      int? seenAfterWrite;
      unawaited(() async {
        await db.getAllMediaCollections();
        db.watchCollectionTablesChanged().listen((_) => signals++);
        await db.transaction(() => db.createMediaCollection('x'));
        seenAfterWrite = signals;
        await db.close();
      }());
      async.flushMicrotasks();
      expect(seenAfterWrite, 1);
      async.elapse(const Duration(seconds: 1));
    });
  });
}
