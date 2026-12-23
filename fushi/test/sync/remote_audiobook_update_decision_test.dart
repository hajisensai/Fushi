// BUG-6374：两端都有的有声书该推、该拉还是不动——唯一判定处
// [decideRemoteAudiobookUpdate] 的真值表，以及对齐记录（带本机版本）的编解码。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/remote_audiobook_revision.dart';

const String _source = 'interconnect|host-a';

RemoteAudiobookRevisionRecord _record({
  String source = _source,
  String? revision = 'r1-host-0',
  String? local = 'r1-local-0',
  String? conflict,
  bool keepLocal = false,
}) => RemoteAudiobookRevisionRecord(
  sourceId: source,
  revision: revision,
  localRevision: local,
  conflictRevision: conflict,
  keepLocal: keepLocal,
);

RemoteAudiobookRevisionRecord _roundTrip(RemoteAudiobookRevisionRecord rec) =>
    RemoteAudiobookRevisionTable.decode(
      (RemoteAudiobookRevisionTable()..put('book:A', rec)).encode(),
    ).of('book:A', rec.sourceId)!;

RemoteAudiobookUpdate _decide(
  RemoteAudiobookRevisionRecord? stored, {
  String local = 'r1-local-0',
  String? remote = 'r1-host-0',
  String? localPrint,
  String? remotePrint,
}) => decideRemoteAudiobookUpdate(
  stored: stored,
  sourceId: _source,
  localRevision: local,
  remoteRevision: remote,
  localFingerprint: localPrint,
  remoteFingerprint: remotePrint,
);

void main() {
  group('decideRemoteAudiobookUpdate', () {
    test('两端都没变 → none', () {
      expect(_decide(_record()), RemoteAudiobookUpdate.none);
    });

    test('只有本机变了（例如制作台补做了章节）→ push', () {
      expect(
        _decide(_record(), local: 'r1-local-1'),
        RemoteAudiobookUpdate.push,
      );
    });

    test('只有 host 变了 → pull', () {
      expect(
        _decide(_record(), remote: 'r1-host-1'),
        RemoteAudiobookUpdate.pull,
      );
    });

    test('两端都变了 → conflict（都不动）', () {
      expect(
        _decide(_record(), local: 'r1-local-1', remote: 'r1-host-1'),
        RemoteAudiobookUpdate.conflict,
      );
    });

    test('旧 host 不报版本 → none（不判，与这项功能之前一样）', () {
      expect(
        _decide(_record(), local: 'r1-local-1', remote: null),
        RemoteAudiobookUpdate.none,
      );
      expect(
        _decide(_record(), local: 'r1-local-1', remote: ''),
        RemoteAudiobookUpdate.none,
      );
    });

    test('没有与这台对端的记录、又无从比较内容 → none：不能当成一样', () {
      expect(_decide(null), RemoteAudiobookUpdate.none);
      expect(
        _decide(_record(source: 'interconnect|host-b'), local: 'r1-local-1'),
        RemoteAudiobookUpdate.none,
      );
    });

    test('旧记录（没有本机版本）、无从比较内容 → none（书架照旧提示）', () {
      expect(_decide(_record(local: null)), RemoteAudiobookUpdate.none);
      expect(
        _decide(_record(local: null), remote: 'r1-host-1'),
        RemoteAudiobookUpdate.none,
      );
    });
  });

  group('decideRemoteAudiobookUpdate：内容指纹（跨设备可比）', () {
    test('没有对齐点：指纹相同 → adopt；不同 → conflict（早已分叉，不静默记成对齐）', () {
      expect(
        _decide(null, localPrint: 'f1-a', remotePrint: 'f1-a'),
        RemoteAudiobookUpdate.adopt,
      );
      expect(
        _decide(null, localPrint: 'f1-a', remotePrint: 'f1-b'),
        RemoteAudiobookUpdate.conflict,
      );
      expect(
        _decide(null, localPrint: 'f1-a', remotePrint: null),
        RemoteAudiobookUpdate.none,
        reason: '旧 host 不报指纹：无从比较，记成对齐会让下一轮覆盖本机',
      );
    });

    test('只记着冲突、从没对齐过的记录：同没有对齐点', () {
      final RemoteAudiobookRevisionRecord only = _record(
        revision: null,
        local: null,
        conflict: 'r1-host-0',
      );
      expect(
        _decide(only, localPrint: 'f1-a', remotePrint: 'f1-b'),
        RemoteAudiobookUpdate.conflict,
      );
      expect(
        _decide(only, localPrint: 'f1-a', remotePrint: 'f1-a'),
        RemoteAudiobookUpdate.adopt,
        reason: '两端改成了同一份：清掉冲突',
      );
    });

    test('旧记录 + 指纹：同 → adopt；不同且 host 没变 → push；不同且 host 变了 → conflict', () {
      final RemoteAudiobookRevisionRecord legacy = _record(local: null);
      expect(
        _decide(legacy, localPrint: 'f1-a', remotePrint: 'f1-a'),
        RemoteAudiobookUpdate.adopt,
      );
      expect(
        _decide(legacy, localPrint: 'f1-a', remotePrint: 'f1-b'),
        RemoteAudiobookUpdate.push,
        reason: 'host 还是下载时那一版，内容却不同：是本机改的',
      );
      expect(
        _decide(
          legacy,
          remote: 'r1-host-1',
          localPrint: 'f1-a',
          remotePrint: 'f1-b',
        ),
        RemoteAudiobookUpdate.conflict,
      );
    });

    test('版本变了、内容没变（搬数据根、文件重新拷贝）→ adopt，不传输；近似指纹仍传', () {
      expect(
        _decide(
          _record(),
          local: 'r1-local-1',
          remote: 'r1-host-1',
          localPrint: 'f1-a',
          remotePrint: 'f1-a',
        ),
        RemoteAudiobookUpdate.adopt,
      );
      expect(
        _decide(
          _record(),
          local: 'r1-local-1',
          localPrint: 'f1-a',
          remotePrint: 'f1-a',
        ),
        RemoteAudiobookUpdate.adopt,
      );
      expect(
        _decide(
          _record(),
          remote: 'r1-host-1',
          localPrint: 'f1-a',
          remotePrint: 'f1-a',
        ),
        RemoteAudiobookUpdate.adopt,
      );
      expect(
        _decide(
          _record(),
          local: 'r1-local-1',
          localPrint: 'f2w-a',
          remotePrint: 'f2w-a',
        ),
        RemoteAudiobookUpdate.push,
        reason: '近似指纹看不出只换了音频的改动',
      );
      expect(
        _decide(
          _record(),
          remote: 'r1-host-1',
          localPrint: 'f1-a',
          remotePrint: 'f1-b',
        ),
        RemoteAudiobookUpdate.pull,
      );
    });

    test('对齐点是另一代版本算法记的：当成没有对齐点，按指纹重新对齐', () {
      for (final RemoteAudiobookRevisionRecord old
          in <RemoteAudiobookRevisionRecord>[_record(), _record(local: null)]) {
        expect(
          _decide(
            old,
            local: 'r2-l',
            remote: 'r2-h',
            localPrint: 'f2-a',
            remotePrint: 'f2-a',
          ),
          RemoteAudiobookUpdate.adopt,
        );
        expect(
          _decide(
            old,
            local: 'r2-l',
            remote: 'r2-h',
            localPrint: 'f2-a',
            remotePrint: 'f2-b',
          ),
          RemoteAudiobookUpdate.conflict,
          reason: '说不清是谁改的：不自动覆盖任何一端',
        );
        expect(
          remoteAudiobookUpdateAvailable(
            stored: old,
            sourceId: _source,
            remoteRevision: 'r2-h',
          ),
          isFalse,
          reason: 'host 升级换了算法不等于内容有更新',
        );
      }
    });

    test('冲突记录 + 用户选了「保留本机这份」：host 还是那一版 → push；host 又变了 → 重新判', () {
      final RemoteAudiobookRevisionRecord chosen = _record(
        conflict: 'r1-host-1',
        keepLocal: true,
      );
      expect(
        _decide(chosen, local: 'r1-local-1', remote: 'r1-host-1'),
        RemoteAudiobookUpdate.push,
      );
      expect(
        _decide(chosen, local: 'r1-local-1', remote: 'r1-host-2'),
        RemoteAudiobookUpdate.conflict,
      );
    });

    test('冲突记录、两端都回到对齐点 → adopt（清掉冲突）', () {
      expect(
        _decide(_record(conflict: 'r1-host-1')),
        RemoteAudiobookUpdate.adopt,
      );
    });
  });

  group('书架冲突判据', () {
    test('只有来源相同、host 仍是判出冲突那一版才算', () {
      final RemoteAudiobookRevisionRecord rec = _record(conflict: 'r1-host-1');
      expect(
        remoteAudiobookInConflict(
          stored: rec,
          sourceId: _source,
          remoteRevision: 'r1-host-1',
        ),
        isTrue,
      );
      expect(
        remoteAudiobookInConflict(
          stored: rec,
          sourceId: _source,
          remoteRevision: 'r1-host-2',
        ),
        isFalse,
      );
      expect(
        remoteAudiobookInConflict(
          stored: rec,
          sourceId: 'interconnect|host-b',
          remoteRevision: 'r1-host-1',
        ),
        isFalse,
      );
      expect(
        remoteAudiobookConflictKeys(
          bookRefetch: const <String, String>{'MyBook': 'MyBook'},
          remoteRevisions: const <String, String>{'MyBook': 'r1-host-1'},
          stored: <String, RemoteAudiobookRevisionRecord>{
            remoteAudiobookRevisionKeyForBook('MyBook'): rec,
          },
          sourceId: _source,
        ),
        <String>{remoteAudiobookRevisionKeyForBook('MyBook')},
      );
    });
  });

  group('对齐记录编解码', () {
    test('冲突与「保留本机这份」随记录往返；换来源保留全部字段', () {
      final RemoteAudiobookRevisionRecord rec = _record(
        conflict: 'r1-host-1',
        keepLocal: true,
      );
      final RemoteAudiobookRevisionRecord back = _roundTrip(rec);
      expect(back.conflictRevision, 'r1-host-1');
      expect(back.keepLocal, isTrue);
      final RemoteAudiobookRevisionRecord moved = back.withSource('x|y');
      expect(moved.sourceId, 'x|y');
      expect(moved.revision, 'r1-host-0');
      expect(moved.localRevision, 'r1-local-0');
      expect(moved.conflictRevision, 'r1-host-1');
      expect(moved.keepLocal, isTrue);
    });

    test('只记着冲突的记录（没有 rev）能读；两者都没有的条目丢弃', () {
      final RemoteAudiobookRevisionTable decoded =
          RemoteAudiobookRevisionTable.decode(
            '{"book:A":{"source":"$_source","conflict":"r1-host-1"},'
            '"book:B":{"source":"$_source"}}',
          );
      expect(decoded.of('book:A', _source)!.revision, isNull);
      expect(decoded.of('book:A', _source)!.conflictRevision, 'r1-host-1');
      expect(decoded.keys, <String>['book:A']);
    });

    test('本机版本随记录往返', () {
      final RemoteAudiobookRevisionRecord back = _roundTrip(_record());
      expect(back.revision, 'r1-host-0');
      expect(back.localRevision, 'r1-local-0');
      expect(back.sourceId, _source);
    });

    test('旧格式（每本书一条记录、没有 local 键）照旧能读，本机版本为 null', () {
      final RemoteAudiobookRevisionTable decoded =
          RemoteAudiobookRevisionTable.decode(
            '{"book:A":{"source":"$_source","rev":"r1-host-0"}}',
          );
      expect(decoded.of('book:A', _source)!.revision, 'r1-host-0');
      expect(decoded.of('book:A', _source)!.localRevision, isNull);
      expect(
        _record(local: null).toJson().containsKey('local'),
        isFalse,
        reason: '没有本机版本时不写键，旧版本读到的形状不变',
      );
    });

    test('每台 host 各记各的：写一台不动另一台，删一台也不动另一台', () {
      const String other = 'interconnect|host-b';
      final RemoteAudiobookRevisionTable table = RemoteAudiobookRevisionTable()
        ..put('book:A', _record())
        ..put('book:A', _record(source: other, revision: 'r1-b'));
      final RemoteAudiobookRevisionTable back =
          RemoteAudiobookRevisionTable.decode(table.encode());
      expect(back.of('book:A', _source)!.revision, 'r1-host-0');
      expect(back.of('book:A', other)!.revision, 'r1-b');
      expect(back.forSource(other).keys, <String>['book:A']);
      back.put('book:A', _record(source: other, revision: 'r1-b2'));
      expect(back.of('book:A', _source)!.revision, 'r1-host-0');
      back.remove('book:A', other);
      expect(back.of('book:A', other), isNull);
      expect(back.of('book:A', _source), isNotNull);
      back.remove('book:A', _source);
      expect(back.encode(), isEmpty);
    });

    test('同一台 host 的旧键并进规范键：留规范键那条；它没对齐过就取有对齐点的', () {
      const String old = 'interconnect|old';
      final RemoteAudiobookRevisionTable both = RemoteAudiobookRevisionTable()
        ..put('book:A', _record(source: old, revision: 'r1-old'))
        ..put('book:A', _record())
        ..put('book:B', _record(source: old, revision: 'r1-old'))
        ..put(
          'book:B',
          _record(revision: null, local: null, conflict: 'r1-host-1'),
        );
      expect(both.mergeSources(<String>{old}, _source), isTrue);
      expect(both.of('book:A', _source)!.revision, 'r1-host-0');
      expect(both.of('book:B', _source)!.revision, 'r1-old');
      expect(both.forSource(old), isEmpty);
      expect(both.mergeSources(<String>{old}, _source), isFalse);
    });

    test('记录键 ↔ 传输身份', () {
      expect(
        remoteAudiobookWireIdentityOfKey(
          remoteAudiobookRevisionKeyForBook('MyBook'),
        ),
        'MyBook',
      );
      expect(
        remoteAudiobookWireIdentityOfKey(
          remoteAudiobookRevisionKeyForSrt('uid-1'),
        ),
        'uid-1',
      );
      expect(remoteAudiobookWireIdentityOfKey('book:'), isNull);
      expect(remoteAudiobookWireIdentityOfKey('video:x'), isNull);
    });
  });
}
