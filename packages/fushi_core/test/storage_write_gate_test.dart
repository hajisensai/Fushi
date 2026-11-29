import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:test/test.dart';

/// 存储写入层的只读门（架构重构 C5）：只读判据绑在库上，所有写语句同一道门。
void main() {
  late FushiDatabase db;
  bool readonly = false;

  setUp(() async {
    readonly = false;
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    db.writeGate.bind(() => readonly);
    // 开库 + 跑迁移（DDL）发生在只读之前。
    await db.setPref('seed', '1');
  });

  tearDown(() => db.close());

  Matcher refused = throwsA(isA<StorageReadonlyException>());

  test('只读时内容表的增 / 删 / 改 / 批量 / 自定义写语句全部被拒，读照常', () async {
    readonly = true;
    await expectLater(db.delete(db.aiAgentActions).go(), refused);
    await expectLater(
      db.customUpdate(
        'UPDATE ai_agent_actions SET result_code = ?',
        variables: <Variable<Object>>[const Variable<String>('x')],
      ),
      refused,
    );
    await expectLater(
      db.customInsert(
        'INSERT OR REPLACE INTO ai_agent_sessions (id) VALUES (1)',
      ),
      refused,
    );
    await expectLater(
      db.batch((Batch b) => b.deleteAll(db.aiAgentActions)),
      refused,
    );
    await expectLater(db.customStatement('CREATE TABLE zz (x)'), refused);
    await expectLater(
      db.customStatement('DROP TABLE ai_agent_actions'),
      refused,
    );
    // 读与不改库的自定义语句不受影响。
    expect(await db.select(db.aiAgentActions).get(), isEmpty);
    await db.customStatement('PRAGMA user_version');
    expect(await db.getPref('seed'), '1');
  });

  test('走查询通道的写语句（… RETURNING / customSelect 里手写的写）同样被拒', () async {
    readonly = true;
    await expectLater(
      db.customSelect('DELETE FROM ai_agent_actions RETURNING id').get(),
      refused,
    );
    await expectLater(
      db
          .customSelect(
            'UPDATE ai_agent_actions SET result_code = ? RETURNING id',
            variables: <Variable<Object>>[const Variable<String>('x')],
          )
          .get(),
      refused,
    );
    await expectLater(db.delete(db.aiAgentActions).goAndReturn(), refused);
    // 本机偏好表照常可写，带 RETURNING 也一样。
    await db
        .customSelect(
          "UPDATE preferences SET value = value WHERE key = 'seed' "
          'RETURNING key',
        )
        .get();
    readonly = false;
    expect(
      await db.customSelect('DELETE FROM ai_agent_actions RETURNING id').get(),
      isEmpty,
    );
  });

  test('事务里第一条被拦下的写让整个事务回滚', () async {
    await db.setPref('k', 'before');
    readonly = true;
    await expectLater(
      db.transaction(() async {
        await db.setPref('k', 'inside');
        await db.delete(db.aiAgentActions).go();
      }),
      refused,
    );
    expect(await db.getPref('k'), 'before');
  });

  test('本机偏好只读时照常可写（只读状态本身、设置、重新导出的进度都记在这里）', () async {
    readonly = true;
    await db.setPref('k', 'v');
    await db.setPrefs(<String, String>{'a': '1', 'b': '2'});
    expect(await db.getPref('k'), 'v');
    expect(await db.getPref('b'), '2');
  });

  test('解除只读后恢复可写；没绑判据的库恒可写；判据只能绑一次', () async {
    readonly = true;
    await expectLater(db.delete(db.aiAgentActions).go(), refused);
    readonly = false;
    expect(await db.delete(db.aiAgentActions).go(), 0);
    expect(() => db.writeGate.bind(() => true), throwsStateError);

    final FushiDatabase other = FushiDatabase.forTesting(
      NativeDatabase.memory(),
    );
    addTearDown(other.close);
    expect(other.writeGate.isReadonly, isFalse);
    expect(await other.delete(other.aiAgentActions).go(), 0);
  });

  test('ensureWritable：不经主库的写入口用同一道门', () {
    final StorageWriteGate gate = StorageWriteGate()..bind(() => readonly);
    gate.ensureWritable('book art');
    readonly = true;
    expect(
      () => gate.ensureWritable('book art'),
      throwsA(
        isA<StorageReadonlyException>().having(
          (StorageReadonlyException e) => e.what,
          'what',
          'book art',
        ),
      ),
    );
    expect(StorageReadonlyException.code, 'readonly');
  });
}
