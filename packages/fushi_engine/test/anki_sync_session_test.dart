import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fushi_engine/anki_sync/anki_sync_journal.dart';
import 'package:fushi_engine/anki_sync/anki_sync_session.dart';
import 'package:fushi_engine/anki_sync/fushi_anki_sync_client.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'support/poll_until.dart';

/// 服务器上的库：note id → 首字段。
class _Server {
  final Map<int, String> notes = <int, String>{1000: '既存'};

  /// 下一次 sync 服务器要求什么。
  /// normal | fullDownload | fullDownloadThenFail | blocked | fail
  String nextSync = 'normal';
  String? movedTo;

  List<String> get words => notes.values.toList();
}

/// 内存里的 helper：本地库 = [local]（note id → 首字段）。整库下载把本地库整个换成
/// 服务器那份（本地没推上去的卡随之消失，与 rslib 行为一致）。
class _FakeHelper implements FushiAnkiSyncClient {
  _FakeHelper(this.server);

  final _Server server;
  final Map<int, String> local = <int, String>{};
  final List<String> calls = <String>[];
  final Set<String> failOn = <String>{};
  int fullDownloadFailures = 0;
  Completer<void>? holdSync;
  static int _nextId = 1;
  List<String> fieldNames = <String>['Front', 'Back'];
  List<String>? nextFieldNames;
  final List<List<String>> written = <List<String>>[];

  @override
  Future<AnkiSyncMeta> listMeta() async => AnkiSyncMeta(
    decks: const <String>['Mining'],
    notetypes: <AnkiSyncNotetype>[
      AnkiSyncNotetype(name: 'Basic', fields: fieldNames),
    ],
  );

  List<String> get words => local.values.toList();

  @override
  bool isDead = false;

  @override
  Future<String> login({
    String? endpoint,
    required String username,
    required String password,
  }) async {
    calls.add('login');
    if (password != 'pw') throw const FushiAnkiSyncException('bad password');
    return 'hkey-$username';
  }

  @override
  Future<bool> open(String path) async {
    calls.add('open');
    return true;
  }

  @override
  Future<void> close() async => calls.add('close');

  @override
  Future<void> fullDownload({required String hkey, String? endpoint}) async {
    calls.add('fullDownload');
    if (fullDownloadFailures > 0) {
      fullDownloadFailures--;
      throw const FushiAnkiSyncException('network down');
    }
    _download();
  }

  void _download() {
    fieldNames = nextFieldNames ?? fieldNames;
    nextFieldNames = null;
    local
      ..clear()
      ..addAll(server.notes);
  }

  @override
  Future<Set<int>> existingNotes(List<(int, String)> notes) async => <int>{
    for (final (int id, String guid) in notes)
      if (local.containsKey(id) && guid == 'g$id') id,
  };

  @override
  Future<List<AnkiSyncNoteHit>> findNotes({
    required String notetype,
    required String firstField,
  }) async => <AnkiSyncNoteHit>[
    for (final MapEntry<int, String> e in local.entries)
      if (e.value == firstField)
        AnkiSyncNoteHit(noteId: e.key, guid: 'g${e.key}', preview: ''),
  ];

  @override
  Future<bool> isDuplicate({
    required String notetype,
    required String firstField,
  }) async => local.containsValue(firstField);

  @override
  Future<(int, String)> addNote({
    required String notetype,
    required String deck,
    required List<String> fields,
    List<String> tags = const <String>[],
    List<(String, String)> media = const <(String, String)>[],
  }) async {
    calls.add('add:${fields.first}');
    if (failOn.contains(fields.first)) {
      throw FushiAnkiSyncException('cannot add ${fields.first}');
    }
    for (final (String _, String path) in media) {
      if (!File(path).existsSync()) {
        throw FushiAnkiSyncException('cannot read media file $path');
      }
    }
    final int id = _nextId++;
    written.add(fields);
    local[id] = fields.first;
    return (id, 'g$id');
  }

  @override
  Future<AnkiSyncResult> sync({required String hkey, String? endpoint}) async {
    calls.add('sync:$endpoint');
    final Completer<void>? hold = holdSync;
    if (hold != null) await hold.future;
    final String mode = server.nextSync;
    server.nextSync = 'normal';
    final String? moved = server.movedTo;
    server.movedTo = null;
    switch (mode) {
      case 'fail':
        throw const FushiAnkiSyncException('network down');
      case 'rateLimited':
        // helper 原样回 rslib 的 Debug 输出（反馈 PT6NCk7Pbo 的原文）。
        throw const FushiAnkiSyncException(
          'NetworkError { source: NetworkError { info: "HTTP status client '
          'error (429 Too Many Requests) for url ()", kind: Other } }',
        );
      case 'blocked':
        return const AnkiSyncResult(status: AnkiSyncStatus.fullSyncBlocked);
      case 'fullDownload':
        _download();
        return const AnkiSyncResult(
          status: AnkiSyncStatus.ok,
          fullDownload: true,
        );
      case 'mediaFail':
        server.notes.addAll(local);
        return const AnkiSyncResult(
          status: AnkiSyncStatus.ok,
          mediaError: 'media sync failed',
        );
      case 'fullDownloadThenFail':
        // helper 已经换掉本地库，之后媒体同步失败：Dart 只看到一个错误。
        _download();
        throw const FushiAnkiSyncException('media sync failed');
    }
    server.notes.addAll(local);
    return AnkiSyncResult(status: AnkiSyncStatus.ok, newEndpoint: moved);
  }

  @override
  Future<void> dispose() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

AnkiSyncNote _note(
  String word, {
  List<(String, String)> media = const [],
  bool allowDuplicate = false,
}) => AnkiSyncNote(
  notetype: 'Basic',
  deck: 'Mining',
  fieldNames: const <String>['Front', 'Back'],
  fields: <String>[word, 'meaning'],
  media: media,
  allowDuplicate: allowDuplicate,
);

void main() {
  late Directory root;
  late _Server server;
  late _FakeHelper helper;
  late AnkiSyncSession session;
  late int started;

  AnkiSyncSession newSession() => AnkiSyncSession(
    root: () async => root,
    startClient: () async {
      started++;
      return helper;
    },
    syncDelay: const Duration(days: 1),
  );

  setUp(() {
    root = Directory.systemTemp.createTempSync('anki_sync_session_');
    server = _Server();
    helper = _FakeHelper(server);
    started = 0;
    session = newSession();
  });

  tearDown(() async {
    await session.close();
    root.deleteSync(recursive: true);
  });

  AnkiSyncJournal journal() =>
      AnkiSyncJournal(Directory(p.join(root.path, 'journal')));
  Future<int> unsynced() => journal().count();
  int onServer(String word) =>
      server.words.where((String w) => w == word).length;

  test('没登录时加卡报 AnkiSyncNotSignedIn，什么都不写', () async {
    await expectLater(
      session.addNote(_note('猫')),
      throwsA(isA<AnkiSyncNotSignedIn>()),
    );
    expect(await unsynced(), 0);
  });

  test('登录：新库先整库下载，再加卡；同步成功才出日志', () async {
    await session.signIn(
      endpoint: 'http://nas/',
      username: 'u',
      password: 'pw',
    );
    expect(helper.calls, <String>['login', 'close', 'open', 'fullDownload']);
    expect(helper.words, <String>['既存']);

    await session.addNote(_note('猫'));
    expect(await unsynced(), 1, reason: '只进了本地库，还没同步');

    final AnkiSyncState s = await session.syncNow();
    expect(s.phase, AnkiSyncPhase.idle);
    expect(onServer('猫'), 1);
    expect(await unsynced(), 0);
  });

  test('同步失败：卡留在日志，状态 failed', () async {
    await session.signIn(username: 'u', password: 'pw');
    await session.addNote(_note('猫'));
    server.nextSync = 'fail';
    await expectLater(
      session.syncNow(),
      throwsA(isA<FushiAnkiSyncException>()),
    );
    expect(session.state.phase, AnkiSyncPhase.failed);
    expect(await unsynced(), 1);
  });

  group('反馈 PT6NCk7Pbo：同步服务器限流（429）', () {
    test('冷却期按次翻倍、封顶', () {
      expect(ankiSyncRateLimitCooldown(1), const Duration(minutes: 10));
      expect(ankiSyncRateLimitCooldown(2), const Duration(minutes: 20));
      expect(ankiSyncRateLimitCooldown(3), const Duration(minutes: 40));
      expect(ankiSyncRateLimitCooldown(30), const Duration(hours: 4));
    });

    test('只认 429 状态行，不把别的网络错当限流', () {
      expect(
        const FushiAnkiSyncException(
          'HTTP status client error (429 Too Many Requests) for url ()',
        ).isRateLimited,
        isTrue,
      );
      expect(
        const FushiAnkiSyncException('network down').isRateLimited,
        isFalse,
      );
      expect(
        const FushiAnkiSyncException('cannot add 429').isRateLimited,
        isFalse,
      );
    });

    /// 等后台自动同步（Timer + 文件 IO）跑到 [done] 成立。
    Future<void> until(bool Function() done) =>
        pollUntil(done, reason: '后台自动同步到位');

    int syncCalls() =>
        helper.calls.where((String c) => c.startsWith('sync')).length;

    test('制卡后的自动同步撞 429：进入冷却，冷却期内自动同步不发请求，到点才发', () async {
      int now = 1000000;
      final AnkiSyncSession s = AnkiSyncSession(
        root: () async => root,
        startClient: () async => helper,
        syncDelay: Duration.zero,
        clock: () => now,
      );
      addTearDown(s.close);
      await s.signIn(username: 'u', password: 'pw');
      server.nextSync = 'rateLimited';
      await s.addNote(_note('猫'));
      await until(() => s.state.phase == AnkiSyncPhase.failed);
      expect(s.state.rateLimitedUntil, now + 10 * 60 * 1000);
      expect(await unsynced(), 1, reason: '卡留在日志里不丢');

      // 冷却期内：再制卡 / 启动时的自动同步一律不发请求。
      helper.calls.clear();
      s.scheduleSync();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(syncCalls(), 0);

      // 冷却过了：自动同步照常，成功后冷却清零。
      now += 10 * 60 * 1000 + 1;
      s.scheduleSync();
      await until(() => s.state.phase == AnkiSyncPhase.idle);
      expect(syncCalls(), 1);
      expect(await unsynced(), 0);
      expect(s.state.rateLimitedUntil, isNull);
      expect(File(p.join(root.path, 'rate_limit.json')).existsSync(), isFalse);
    });

    test('冷却跨重启保留；手动同步不受冷却限制；冷却过后再撞才翻倍', () async {
      int now = 5000000;
      AnkiSyncSession open() => AnkiSyncSession(
        root: () async => root,
        startClient: () async => helper,
        syncDelay: const Duration(days: 1),
        clock: () => now,
      );
      final AnkiSyncSession first = open();
      await first.signIn(username: 'u', password: 'pw');
      await first.addNote(_note('猫'));
      server.nextSync = 'rateLimited';
      await expectLater(
        first.syncNow(),
        throwsA(isA<FushiAnkiSyncException>()),
      );
      expect(first.state.rateLimitedUntil, now + 10 * 60 * 1000);
      await first.close();

      // 「重启」：新会话读回冷却，启动时的自动同步不发请求。
      final AnkiSyncSession second = AnkiSyncSession(
        root: () async => root,
        startClient: () async => helper,
        syncDelay: Duration.zero,
        clock: () => now,
      );
      addTearDown(second.close);
      helper.calls.clear();
      second.scheduleSync();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(syncCalls(), 0);

      // 手动同步照常发；冷却期内再撞不翻倍（窗口还没过，只是试早了）。
      now += 60 * 1000;
      server.nextSync = 'rateLimited';
      await expectLater(
        second.syncNow(),
        throwsA(isA<FushiAnkiSyncException>()),
      );
      expect(syncCalls(), 1);
      expect(second.state.rateLimitedUntil, now + 10 * 60 * 1000);

      // 冷却过了还被限流：窗口比估的长，翻倍。
      now += 11 * 60 * 1000;
      server.nextSync = 'rateLimited';
      await expectLater(
        second.syncNow(),
        throwsA(isA<FushiAnkiSyncException>()),
      );
      expect(second.state.rateLimitedUntil, now + 20 * 60 * 1000);
    });

    test('重启后第一次 refresh 就带出落盘的冷却（阶段 idle），同步成功后清掉', () async {
      int now = 7000000;
      final AnkiSyncSession first = AnkiSyncSession(
        root: () async => root,
        startClient: () async => helper,
        syncDelay: const Duration(days: 1),
        clock: () => now,
      );
      await first.signIn(username: 'u', password: 'pw');
      await first.addNote(_note('猫'));
      server.nextSync = 'rateLimited';
      await expectLater(first.syncNow(), throwsA(anything));
      final int until = now + 10 * 60 * 1000;
      await first.close();

      final AnkiSyncSession second = AnkiSyncSession(
        root: () async => root,
        startClient: () async => helper,
        syncDelay: const Duration(days: 1),
        clock: () => now,
      );
      addTearDown(second.close);
      final AnkiSyncState s = await second.refresh();
      expect(s.phase, AnkiSyncPhase.idle);
      expect(s.rateLimitedUntil, until);

      // 冷却过期了照样带出（界面据此改说「冷却已结束」）；同步成功才清掉。
      now += 11 * 60 * 1000;
      expect((await second.refresh()).rateLimitedUntil, until);
      await second.syncNow();
      expect(second.state.rateLimitedUntil, isNull);
      expect((await second.refresh()).rateLimitedUntil, isNull);
    });

    test('别的失败不显示成限流', () async {
      await session.signIn(username: 'u', password: 'pw');
      await session.addNote(_note('猫'));
      server.nextSync = 'rateLimited';
      await expectLater(session.syncNow(), throwsA(anything));
      expect(session.state.rateLimitedUntil, isNotNull);
      server.nextSync = 'fail';
      await expectLater(session.syncNow(), throwsA(anything));
      expect(session.state.phase, AnkiSyncPhase.failed);
      expect(session.state.rateLimitedUntil, isNull);
      expect(session.state.message, contains('network down'));
    });
  });

  test('服务器要整库上传：绝不上传，停在 blocked，卡留在日志', () async {
    await session.signIn(username: 'u', password: 'pw');
    await session.addNote(_note('猫'));
    server.nextSync = 'blocked';
    final AnkiSyncState s = await session.syncNow();
    expect(s.phase, AnkiSyncPhase.blocked);
    expect(onServer('猫'), 0);
    expect(await unsynced(), 1);
  });

  test('整库下载丢了本地卡：同一次同步里写回去、再推，服务器拿到卡', () async {
    await session.signIn(username: 'u', password: 'pw');
    await session.addNote(_note('猫'));
    server.nextSync = 'fullDownload';
    final AnkiSyncState s = await session.syncNow();
    expect(s.phase, AnkiSyncPhase.idle);
    expect(helper.calls.where((String c) => c == 'add:猫'), hasLength(2));
    expect(onServer('猫'), 1);
    expect(await unsynced(), 0);
  });

  // 复审阻断 B1：helper 已经整库下载、之后媒体同步失败，Dart 只看到错误。
  // 旧实现下一次同步按「记账说在库里」把卡出日志——卡两边都没有。
  test('整库下载后媒体同步失败：下一次同步发现卡不在库里，写回去再推，不丢', () async {
    await session.signIn(username: 'u', password: 'pw');
    await session.addNote(_note('猫'));
    server.nextSync = 'fullDownloadThenFail';
    await expectLater(
      session.syncNow(),
      throwsA(isA<FushiAnkiSyncException>()),
    );
    expect(helper.words, isNot(contains('猫')), reason: '本地库已被换掉');
    expect(await unsynced(), 1);

    await session.syncNow();
    expect(onServer('猫'), 1);
    expect(await unsynced(), 0);
  });

  // 复审 3 重要 2：集合同步好了、媒体失败——卡已在服务器上，必须照常出日志，
  // 否则之后在别的设备删掉 / 改掉这张卡，Fushi 会把它复活。
  test('媒体同步失败但集合已同步：卡照常出日志，失败原因进状态', () async {
    await session.signIn(username: 'u', password: 'pw');
    await session.addNote(_note('猫'));
    server.nextSync = 'mediaFail';
    final AnkiSyncState s = await session.syncNow();
    expect(s.phase, AnkiSyncPhase.idle);
    expect(s.message, contains('media'));
    expect(onServer('猫'), 1);
    expect(await unsynced(), 0);
  });

  test('附件传输失败跨重启保护媒体，补传不复活已确认后在其他设备删除的笔记', () async {
    final File audio = File(p.join(root.path, 'tmp.mp3'))
      ..writeAsBytesSync(<int>[1, 2, 3]);
    await session.signIn(username: 'u', password: 'pw');
    await session.addNote(
      _note('猫', media: <(String, String)>[('a.mp3', audio.path)]),
    );
    audio.deleteSync();
    server.nextSync = 'mediaFail';
    expect((await session.syncNow()).pendingMedia, isTrue);
    expect(onServer('猫'), 1);
    final File saved = File(
      (await journal().entries()).single.note.media.single.$2,
    );
    expect(saved.readAsBytesSync(), <int>[1, 2, 3]);
    await session.close();
    server.notes.removeWhere((int _, String value) => value == '猫');
    Directory(p.join(root.path, 'collection')).deleteSync(recursive: true);
    helper = _FakeHelper(server);
    session = newSession();
    expect((await session.refresh()).pendingMedia, isTrue);
    expect(session.state.unsynced, 1);
    await expectLater(
      session.signOut(),
      throwsA(isA<AnkiSyncHasUnsyncedNotes>()),
    );
    await expectLater(
      session.signIn(username: 'v', password: 'pw'),
      throwsA(isA<AnkiSyncHasUnsyncedNotes>()),
    );
    expect((await session.syncNow()).pendingMedia, isFalse);
    expect(helper.written, isEmpty);
    expect(onServer('猫'), 0);
    expect(
      File(
        p.join(root.path, 'collection', 'collection.media', 'a.mp3'),
      ).readAsBytesSync(),
      <int>[1, 2, 3],
    );
    expect(saved.existsSync(), isFalse);
    expect(await unsynced(), 0);
    await session.signOut();
  });

  test('只等附件的条目源文件丢了：只标这一条，别的卡照常同步，笔记不重写', () async {
    final File audio = File(p.join(root.path, 'tmp.mp3'))
      ..writeAsBytesSync(<int>[1, 2, 3]);
    await session.signIn(username: 'u', password: 'pw');
    await session.addNote(
      _note('猫', media: <(String, String)>[('a.mp3', audio.path)]),
    );
    server.nextSync = 'mediaFail';
    expect((await session.syncNow()).pendingMedia, isTrue);
    final AnkiSyncJournalEntry waiting = (await journal().entries()).single;
    expect(waiting.mediaOnly, isTrue);
    // 日志里那份附件也没了（缓存被清）；本地库重建，附件得从日志补。
    File(waiting.note.media.single.$2).deleteSync();
    await session.close();
    Directory(p.join(root.path, 'collection')).deleteSync(recursive: true);
    helper = _FakeHelper(server);
    session = newSession();
    await journal().append(_note('犬'));

    final AnkiSyncState s = await session.syncNow();
    expect(s.phase, AnkiSyncPhase.idle);
    expect(onServer('犬'), 1, reason: '同一轮里别的卡照常写回并推上去');
    expect(onServer('猫'), 1, reason: '只等附件的条目不会变回「重写笔记」');
    expect(await unsynced(), 0, reason: '媒体同步成功后只等附件的条目照常出日志');
  });

  test('整库下载后按原字段名称重排，新增字段留空', () async {
    await session.signIn(username: 'u', password: 'pw');
    await session.addNote(_note('猫'));
    helper.nextFieldNames = <String>['Back', 'New', 'Front'];
    server.nextSync = 'fullDownload';
    await session.syncNow();
    expect(helper.written.last, <String>['meaning', '', '猫']);
    expect(await unsynced(), 0);
  });

  test('整库下载后无法确认字段身份时保留待处理记录，修复定义再补写', () async {
    await session.signIn(username: 'u', password: 'pw');
    await session.addNote(_note('猫'));
    helper.nextFieldNames = <String>['Front'];
    server.nextSync = 'fullDownload';
    expect((await session.syncNow()).failing, 1);
    helper.fieldNames = <String>['Front', 'Back', 'Back'];
    expect((await session.syncNow()).failing, 1);
    expect(helper.written, hasLength(1));
    expect(onServer('猫'), 0);
    helper.fieldNames = <String>['Front', 'Back'];
    await session.syncNow();
    expect(onServer('猫'), 1);
    expect(await unsynced(), 0);
  });

  test('整库下载后写回失败的卡：留在日志（带原因），之后补进去，不会被误删', () async {
    await session.signIn(username: 'u', password: 'pw');
    await session.addNote(_note('猫'));
    await session.addNote(_note('犬'));
    server.nextSync = 'fullDownload';
    helper.failOn.add('犬');
    await session.syncNow();
    expect(onServer('猫'), 1);
    expect(onServer('犬'), 0);
    expect(await unsynced(), 1);
    expect(session.state.failing, 1);
    expect(session.state.lastError, contains('犬'));

    await session.syncNow();
    expect(await unsynced(), 1, reason: '不在库里的卡不能出日志');

    helper.failOn.clear();
    await session.syncNow();
    expect(onServer('犬'), 1);
    expect(await unsynced(), 0);
  });

  // 复审重要 I1：同步失败后重开，允许重复的卡不能靠首字段查重判断——它本来就在库里。
  test('允许重复的卡：同步失败、重开后不会再写一遍', () async {
    await session.signIn(username: 'u', password: 'pw');
    await session.addNote(_note('既存', allowDuplicate: true));
    server.nextSync = 'fail';
    await expectLater(
      session.syncNow(),
      throwsA(isA<FushiAnkiSyncException>()),
    );
    await session.close();

    session = newSession(); // 同一个 helper = 磁盘上的本地库还在
    await session.syncNow();
    expect(helper.calls.where((String c) => c == 'add:既存'), hasLength(1));
    expect(onServer('既存'), 2, reason: '原有的一张 + 用户要的重复卡一张');
    expect(await unsynced(), 0);
  });

  test('重放查重：卡其实已经在库里就不重复加', () async {
    await session.signIn(username: 'u', password: 'pw');
    await session.addNote(_note('猫'));
    await session.syncNow();
    // 模拟上一次同步推上去了、但响应丢了：日志里多一条同词卡（没有 note id）。
    await journal().append(_note('猫'));
    server.nextSync = 'fullDownload';
    await session.syncNow();
    expect(onServer('猫'), 1);
    expect(await unsynced(), 0);
  });

  test('本地库被删（换机 / 清理）：重开后整库下载并按日志重放（媒体从日志目录读）', () async {
    final File tmpMedia = File(p.join(root.path, 'fushi_audio_abc.mp3'))
      ..writeAsBytesSync(<int>[1, 2, 3]);
    await session.signIn(username: 'u', password: 'pw');
    await session.addNote(
      _note(
        '犬',
        media: <(String, String)>[('fushi_audio_abc.mp3', tmpMedia.path)],
      ),
    );
    tmpMedia.deleteSync();
    await session.close();
    Directory(p.join(root.path, 'collection')).deleteSync(recursive: true);

    helper = _FakeHelper(server);
    session = newSession();
    await session.syncNow();
    expect(helper.calls, containsAllInOrder(<String>['fullDownload', 'add:犬']));
    expect(onServer('犬'), 1);
    expect(await unsynced(), 0);
    expect(
      Directory(p.join(root.path, 'journal', 'media')).listSync(),
      isEmpty,
      reason: '出日志后没人引用的媒体要清掉',
    );
  });

  test('首次整库下载失败：同账号重登时重新下载，不把空库当成已初始化', () async {
    helper.fullDownloadFailures = 1;
    await expectLater(
      session.signIn(username: 'u', password: 'pw'),
      throwsA(isA<FushiAnkiSyncException>()),
    );
    await session.signIn(username: 'u', password: 'pw');
    expect(helper.calls.where((String c) => c == 'fullDownload'), hasLength(2));
    expect(helper.words, <String>['既存']);
  });

  // 复审重要 I2：下载失败时 helper 已经打开了库，退出要先关掉它（Windows 删不掉目录）。
  test('首次整库下载失败后退出：先让 helper 关库再删目录', () async {
    helper.fullDownloadFailures = 1;
    await expectLater(
      session.signIn(username: 'u', password: 'pw'),
      throwsA(isA<FushiAnkiSyncException>()),
    );
    helper.calls.clear();
    await session.signOut();
    expect(helper.calls, contains('close'));
    expect(Directory(p.join(root.path, 'collection')).existsSync(), isFalse);
  });

  test('加卡失败：回滚日志条目；会话照常可用，重启也打得开', () async {
    await session.signIn(username: 'u', password: 'pw');
    helper.failOn.add('坏');
    await expectLater(
      session.addNote(_note('坏')),
      throwsA(isA<FushiAnkiSyncException>()),
    );
    expect(await unsynced(), 0);
    await session.addNote(_note('猫'));
    await session.close();

    session = newSession();
    expect(
      await session.isDuplicate(notetype: 'Basic', firstField: '猫'),
      isTrue,
    );
    await session.syncNow();
    expect(onServer('猫'), 1);
  });

  test('helper 死了：下一次调用自动换一个新进程', () async {
    await session.signIn(username: 'u', password: 'pw');
    expect(started, 1);
    helper.isDead = true;
    final _FakeHelper fresh = _FakeHelper(server)..local.addAll(helper.local);
    helper = fresh;
    await session.addNote(_note('猫'));
    expect(started, 2);
    expect(fresh.calls, containsAllInOrder(<String>['open', 'add:猫']));
  });

  test('换了分片地址后同账号重新登录：不算换账号，保留本地库与分片地址', () async {
    await session.signIn(username: 'u', password: 'pw');
    server.movedTo = 'https://sync7.ankiweb.net/';
    await session.syncNow();
    expect((await session.account())!.endpoint, 'https://sync7.ankiweb.net/');
    await session.addNote(_note('猫'));

    await session.signIn(username: 'u', password: 'pw');
    expect((await session.account())!.endpoint, 'https://sync7.ankiweb.net/');
    expect(helper.words, contains('猫'), reason: '同账号重登不丢本地库');
    await session.syncNow();
    expect(helper.calls.last, 'sync:https://sync7.ankiweb.net/');
  });

  test('还有未同步的卡时拒绝换账号 / 退出；确认放弃后可以退出', () async {
    await session.signIn(username: 'u', password: 'pw');
    await session.addNote(_note('猫'));
    await expectLater(
      session.signIn(username: 'other', password: 'pw'),
      throwsA(isA<AnkiSyncHasUnsyncedNotes>()),
    );
    await expectLater(
      session.signOut(),
      throwsA(isA<AnkiSyncHasUnsyncedNotes>()),
    );
    await session.signOut(discardUnsynced: true);
    expect(await session.account(), isNull);
    expect(await unsynced(), 0);
  });

  test('同步进行中：查重直接放行，加卡只进日志，同步结束补进本地库；状态不卡在 busy', () async {
    await session.signIn(username: 'u', password: 'pw');
    helper.holdSync = Completer<void>();
    final Future<AnkiSyncState> running = session.syncNow();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(
      await session.isDuplicate(notetype: 'Basic', firstField: '既存'),
      isFalse,
    );
    expect(await session.addNote(_note('猫')), isNull);
    expect(helper.words, isNot(contains('猫')));
    expect(await unsynced(), 1);

    helper.holdSync!.complete();
    helper.holdSync = null;
    await running;
    expect(helper.words, contains('猫'), reason: '同步结束时补进本地库');
    expect(session.state.phase, AnkiSyncPhase.idle);
    await session.refresh();
    expect(session.state.phase, AnkiSyncPhase.idle);
    await session.syncNow();
    expect(onServer('猫'), 1);
    expect(await unsynced(), 0);
  });

  test('关闭等待不排队的刷新读盘，状态一次提供账号展示信息', () async {
    await session.signIn(username: 'u', password: 'pw');
    expect(session.state.identity?.username, 'u');
    await session.close();
    final Completer<Directory> directory = Completer<Directory>();
    session = AnkiSyncSession(
      root: () => directory.future,
      startClient: () async => helper,
    );
    final Future<AnkiSyncState> reading = session.refresh();
    final List<String> order = <String>[];
    final Future<void> readDone = reading.then((AnkiSyncState state) {
      expect(state.identity?.username, 'u');
      order.add('read');
    });
    final Future<void> closed = session.close().then((_) {
      order.add('close');
    });
    directory.complete(root);
    await Future.wait<void>(<Future<void>>[readDone, closed]);
    expect(order, <String>['read', 'close']);
    expect((await session.refresh()).identity?.username, 'u');
    session = newSession();
  });

  test('关闭等正在进行的同步收尾：返回之后不再写日志（调用方可以立刻删目录）', () async {
    await session.signIn(username: 'u', password: 'pw');
    await session.addNote(_note('猫'));
    expect(await unsynced(), 1);
    helper.holdSync = Completer<void>();
    final Future<AnkiSyncState> running = session.syncNow();
    unawaited(running.then((_) {}, onError: (Object _) {}));
    await Future<void>.delayed(const Duration(milliseconds: 20));

    bool closed = false;
    final Future<void> closing = session.close().then((_) => closed = true);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(closed, isFalse, reason: '同步还在进行，close 不能先返回');

    helper.holdSync!.complete();
    helper.holdSync = null;
    await closing;
    // close 返回时同步已经收尾（出了日志）；之后日志不再变。
    expect(await unsynced(), 0);
    session = newSession(); // tearDown 关的是这个
  });

  test('关闭后：不再拉起 helper', () async {
    await session.signIn(username: 'u', password: 'pw');
    await session.close();
    await expectLater(session.syncNow(), throwsA(isA<StateError>()));
    expect(started, 1);
    session = newSession(); // tearDown 关的是这个
  });

  test('旧格式条目（有 note id、没有 guid）：先查重，不盲写出重复卡', () async {
    await session.signIn(username: 'u', password: 'pw');
    await session.addNote(_note('猫'));
    // 把条目改写成没有 guid 的旧格式。
    final AnkiSyncJournalEntry e = (await journal().entries()).single;
    File(p.join(root.path, 'journal', '${e.id}.json')).writeAsStringSync(
      '{"id":"${e.id}","createdAt":${e.createdAt},"noteId":${e.noteId},'
      '"note":{"notetype":"Basic","deck":"Mining","fields":["猫","meaning"],'
      '"tags":[],"media":[],"allowDuplicate":false}}',
    );
    await session.close();
    session = newSession();
    await session.syncNow();
    expect(helper.calls.where((String c) => c == 'add:猫'), hasLength(1));
    expect(onServer('猫'), 1);
    expect(await unsynced(), 0);
  });

  // 拍板 pr5155b：升级前离线制的卡（日志里没有字段名、也还没进过本地库）不能
  // 停在「永远重放不了」。
  group('没有字段名的旧日志条目', () {
    /// 往日志里放一条升级前格式的条目，再重开会话（重开才会按日志核对本地库）。
    Future<File> seedLegacy(String word) async {
      final File file = File(p.join(root.path, 'journal', 'legacy-$word.json'))
        ..createSync(recursive: true)
        ..writeAsStringSync(
          jsonEncode(<String, Object?>{
            'id': 'legacy-$word',
            'createdAt': 1,
            'note': <String, Object?>{
              'notetype': 'Basic',
              'deck': 'Mining',
              'fields': <String>[word, 'meaning'],
              'tags': <String>[],
              'media': <Object>[],
              'allowDuplicate': false,
            },
          }),
        );
      await session.close();
      session = newSession();
      return file;
    }

    test('字段个数对得上：按原位置重放一次，推到服务器', () async {
      await session.signIn(username: 'u', password: 'pw');
      await seedLegacy('猫');
      final AnkiSyncState s = await session.syncNow();
      expect(s.failing, 0);
      expect(helper.written.single, <String>['猫', 'meaning']);
      expect(onServer('猫'), 1);
      expect(await unsynced(), 0);
    });

    test('认领的字段名落进日志：之后笔记类型换了字段顺序也按名字写', () async {
      await session.signIn(username: 'u', password: 'pw');
      final File file = await seedLegacy('猫');
      helper.failOn.add('猫');
      expect((await session.syncNow()).failing, 1);
      final Map<String, Object?> note =
          ((jsonDecode(file.readAsStringSync()) as Map)['note'] as Map)
              .cast<String, Object?>();
      expect(note['fieldNames'], <String>['Front', 'Back']);

      helper.failOn.clear();
      helper.fieldNames = <String>['Back', 'Front'];
      await session.syncNow();
      expect(helper.written.single, <String>['meaning', '猫']);
      expect(await unsynced(), 0);
    });

    test('字段个数对不上：不盲写，原因写明差在哪；改回来后补进去', () async {
      await session.signIn(username: 'u', password: 'pw');
      final File file = await seedLegacy('猫');
      helper.fieldNames = <String>['Front', 'Back', 'Extra'];
      final AnkiSyncState s = await session.syncNow();
      expect(s.failing, 1);
      expect(s.lastError, contains('now has 3 fields'));
      expect(s.lastError, contains('2 field values'));
      expect(helper.written, isEmpty);
      expect(
        (jsonDecode(file.readAsStringSync()) as Map)['note'] as Map,
        isNot(contains('fieldNames')),
        reason: '认领不了就不能落一份猜出来的字段名',
      );

      helper.fieldNames = <String>['Front', 'Back'];
      expect((await session.syncNow()).failing, 0);
      expect(onServer('猫'), 1);
      expect(await unsynced(), 0);
    });

    test('认领不了但卡早就在库里：照常查重认回，不留在失败里', () async {
      await session.signIn(username: 'u', password: 'pw');
      await session.addNote(_note('猫'));
      await session.syncNow();
      expect(await unsynced(), 0);
      await seedLegacy('猫');
      helper.fieldNames = <String>['Front', 'Back', 'Extra'];
      final AnkiSyncState s = await session.syncNow();
      expect(s.failing, 0);
      expect(helper.calls.where((String c) => c == 'add:猫'), hasLength(1));
      expect(await unsynced(), 0);
    });
  });

  test('登录已调用、还在排队：这期间制卡一律拒绝', () async {
    await session.signIn(username: 'u', password: 'pw');
    helper.holdSync = Completer<void>();
    final Future<AnkiSyncState> running = session.syncNow();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    // 换到另一个账号：排在同步后面，还没开始。
    final Future<void> switching = session.signIn(
      username: 'u',
      password: 'pw',
    );
    await expectLater(
      session.addNote(_note('猫')),
      throwsA(isA<AnkiSyncNotSignedIn>()),
    );
    helper.holdSync!.complete();
    helper.holdSync = null;
    await running;
    await switching;
    expect(await unsynced(), 0);
  });

  test('密码错：不写账号文件', () async {
    await expectLater(
      session.signIn(username: 'u', password: 'wrong'),
      throwsA(isA<FushiAnkiSyncException>()),
    );
    expect(await session.account(), isNull);
    expect(session.state.phase, AnkiSyncPhase.signedOut);
  });
}
