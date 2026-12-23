import 'dart:async';
import 'dart:isolate';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:test/test.dart';

/// 存储写入层的只读门（架构重构 C5）：只读判据绑在库上，所有写语句同一道门。
void main() {
  late FushiDatabase db;
  late StorageReadonlyAuthority authority;
  bool readonly = false;

  setUp(() async {
    readonly = false;
    authority = StorageReadonlyAuthority(() => readonly);
    db = FushiDatabase.forTesting(
      NativeDatabase.memory(),
      access: StorageWriteAccess.gated(authority),
    );
    // 开库 + 跑迁移（DDL）发生在只读之前。
    await db.setPref('seed', '1');
  });

  tearDown(() async {
    await db.close();
    await authority.close();
  });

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

  test('只读时读缓存照常能装上连接内的变更跟踪（TEMP 对象不算写库）', () async {
    final List<StorageReadonlyException> rejected =
        <StorageReadonlyException>[];
    final StreamSubscription<StorageReadonlyException> sub = authority
        .rejections
        .listen(rejected.add);
    readonly = true;
    final TableRevisions before = await db.readTableRevisions(<String>{
      'study_segments',
    });
    final VideoScrapeJournalCursor cursor = await db
        .videoScrapePresentationJournalCursor();
    expect((await db.readVideoBookRowChanges(cursor))!.bookUids, isEmpty);
    expect(
      (await db.readTableRevisions(<String>{
        'study_segments',
      })).unchangedSince(before, <String>{'study_segments'}),
      isTrue,
    );
    await pumpEventQueue();
    expect(rejected, isEmpty, reason: '拒绝会弹「已迁移只读」给用户');
    // 名字里带 temp 的内容表照样归门管。
    await expectLater(
      db.customStatement('UPDATE template_x SET a = 1'),
      refused,
    );
    await sub.cancel();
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

  test('只读时读缓存照样装得上逐行变更日志（只动 TEMP 对象），库表仍不可写', () async {
    readonly = true;
    final RowJournalCursor music = await db.musicLibraryJournalCursor();
    final VideoScrapeJournalCursor video = await db
        .videoScrapePresentationJournalCursor();
    expect((await db.readMusicLibraryDelta(music))?.isEmpty, isTrue);
    expect((await db.readVideoBookRowChanges(video))?.bookUids, isEmpty);
    await expectLater(db.delete(db.musicTracks).go(), refused);
    await expectLater(
      db.customStatement('CREATE TABLE temporary_copy (id INTEGER)'),
      refused,
    );
  });

  test('解除只读后恢复可写；豁免的库恒可写', () async {
    readonly = true;
    await expectLater(db.delete(db.aiAgentActions).go(), refused);
    readonly = false;
    expect(await db.delete(db.aiAgentActions).go(), 0);
    expect(db.writeGate.isGated, isTrue);

    final FushiDatabase other = FushiDatabase.forTesting(
      NativeDatabase.memory(),
      access: const StorageWriteAccess.exempt('用例：豁免的库'),
    );
    addTearDown(other.close);
    readonly = true;
    expect(other.writeGate.isGated, isFalse);
    expect(other.writeGate.isReadonly, isFalse);
    expect(await other.delete(other.aiAgentActions).go(), 0);
  });

  test('ensureWritable：受管文件写入口用同一道门；每次拒绝都报回判据', () async {
    final List<String> rejected = <String>[];
    final StreamSubscription<StorageReadonlyException> sub = authority
        .rejections
        .listen((StorageReadonlyException e) => rejected.add(e.what));
    addTearDown(sub.cancel);
    db.writeGate.ensureWritable('book art');
    readonly = true;
    expect(
      () => db.writeGate.ensureWritable('book art'),
      throwsA(
        isA<StorageReadonlyException>().having(
          (StorageReadonlyException e) => e.what,
          'what',
          'book art',
        ),
      ),
    );
    await expectLater(db.delete(db.aiAgentActions).go(), refused);
    await pumpEventQueue();
    expect(rejected, <Object>['book art', startsWith('DELETE FROM')]);
    expect(StorageReadonlyException.code, 'readonly');
  });

  test('别的 isolate 上接同一个库：继承归属，先拿判据当前值，此后变化广播过去', () async {
    final List<String> rejected = <String>[];
    final StreamSubscription<StorageReadonlyException> sub = authority
        .rejections
        .listen((StorageReadonlyException e) => rejected.add(e.what));
    addTearDown(sub.cancel);
    readonly = true;
    authority.refresh();
    final FushiSharedConnection connection = await db.backgroundConnection();
    final ReceivePort events = ReceivePort();
    addTearDown(events.close);
    final StreamIterator<Object?> replies = StreamIterator<Object?>(events);
    final Isolate isolate =
        await spawnJobScopedIsolate<(SendPort, FushiSharedConnection)>(
          _remoteWriter,
          (events.sendPort, connection),
        );
    addTearDown(isolate.kill);

    expect(await replies.moveNext(), isTrue);
    final SendPort control = replies.current! as SendPort;
    // 开连接时判据已是只读：第一条写语句在对端本地被拒（不是发到库那边才失败）。
    expect(await replies.moveNext(), isTrue);
    expect(replies.current, 'refused');

    // 判据变了：广播先于「再写一次」的指令到达对端。
    readonly = false;
    authority.refresh();
    control.send('write');
    expect(await replies.moveNext(), isTrue);
    expect(replies.current, 'ok');

    readonly = true;
    authority.refresh();
    control.send('write');
    expect(await replies.moveNext(), isTrue);
    expect(replies.current, 'refused');

    control.send('close');
    expect(await replies.moveNext(), isTrue);
    expect(replies.current, 'closed');
    // 对端的拒绝经端口报回判据。
    expect(rejected, hasLength(2));
    expect(rejected, everyElement(startsWith('DELETE FROM')));
  });

  test('豁免的库交出的连接在别的 isolate 上同样不归只读门', () async {
    final FushiDatabase exempt = FushiDatabase.forTesting(
      NativeDatabase.memory(),
      access: const StorageWriteAccess.exempt('用例：豁免的库'),
    );
    addTearDown(exempt.close);
    readonly = true;
    final FushiSharedConnection connection = await exempt
        .backgroundConnection();
    final ReceivePort out = ReceivePort();
    addTearDown(out.close);
    await spawnJobScopedIsolate<(SendPort, FushiSharedConnection)>(
      _exemptRemote,
      (out.sendPort, connection),
    );
    final Object? outcome = await out.first;
    expect(outcome, 'ok');
  });
}

/// 对端：开连接后先写一次，此后按指令写 / 关。
Future<void> _remoteWriter((SendPort, FushiSharedConnection) args) async {
  final (SendPort out, FushiSharedConnection connection) = args;
  final ReceivePort control = ReceivePort();
  out.send(control.sendPort);
  final FushiDatabase db = await connection.open();
  Future<void> write() async {
    try {
      await db.delete(db.aiAgentActions).go();
      out.send('ok');
    } on StorageReadonlyException {
      out.send('refused');
    } on Object catch (e) {
      out.send('other: $e');
    }
  }

  await write();
  await for (final Object? message in control) {
    if (message == 'write') {
      await write();
    } else if (message == 'close') {
      await db.close();
      control.close();
      out.send('closed');
    }
  }
}

/// 对端：豁免的连接只读时照写，门也不归只读门。
Future<void> _exemptRemote((SendPort, FushiSharedConnection) args) async {
  final (SendPort out, FushiSharedConnection connection) = args;
  final FushiDatabase remote = await connection.open();
  try {
    await remote.delete(remote.aiAgentActions).go();
    out.send(remote.writeGate.isGated ? 'gated' : 'ok');
  } on Object catch (e) {
    out.send('failed: $e');
  } finally {
    await remote.close();
  }
}
