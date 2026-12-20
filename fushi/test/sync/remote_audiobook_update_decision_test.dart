// BUG-6282：两端都有的有声书该推、该拉还是不动——唯一判定处
// [decideRemoteAudiobookUpdate] 的真值表，以及对齐记录（带本机版本）的编解码。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/remote_audiobook_revision.dart';
import 'package:fushi_engine/sync/audiobook_content_fingerprint.dart'
    show audiobookExtends;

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

RemoteAudiobookUpdate _decide(
  RemoteAudiobookRevisionRecord? stored, {
  String local = 'r1-local-0',
  String? remote = 'r1-host-0',
  String? localPrint,
  String? remotePrint,
  List<String>? localSigs,
  List<String>? remoteSigs,
}) => decideRemoteAudiobookUpdate(
  stored: stored,
  sourceId: _source,
  localRevision: local,
  remoteRevision: remote,
  localFingerprint: localPrint,
  remoteFingerprint: remotePrint,
  localAudioSignatures: localSigs,
  remoteAudioSignatures: remoteSigs,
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

    test('没有记录 / 记录来自别的对端 → adopt（只记对齐点，不传输）', () {
      expect(_decide(null), RemoteAudiobookUpdate.adopt);
      expect(
        _decide(_record(source: 'interconnect|host-b'), local: 'r1-local-1'),
        RemoteAudiobookUpdate.adopt,
      );
    });

    test('旧记录（没有本机版本）：host 没变 → adopt；host 变了 → none（书架照旧提示）', () {
      expect(_decide(_record(local: null)), RemoteAudiobookUpdate.adopt);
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
        RemoteAudiobookUpdate.adopt,
        reason: '旧 host 不报指纹：无从比较，照旧 adopt',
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

    test('两端都变了但内容相同 → adopt；只有一端变时不看指纹（同大小的改动也要传）', () {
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
        RemoteAudiobookUpdate.push,
      );
      expect(
        _decide(
          _record(),
          remote: 'r1-host-1',
          localPrint: 'f1-a',
          remotePrint: 'f1-a',
        ),
        RemoteAudiobookUpdate.pull,
      );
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

  group('decideRemoteAudiobookUpdate：一端是另一端加了章节的扩充 → 自动取大的那份', () {
    const List<String> one = <String>['a1-ch1'];
    const List<String> two = <String>['a1-ch1', 'a1-ch2'];
    const List<String> otherTwo = <String>['a1-ch1', 'a1-chX'];

    test('没有对齐点、内容不同：本机多章 → push；host 多章 → pull', () {
      expect(
        _decide(
          null,
          localPrint: 'f1-a',
          remotePrint: 'f1-b',
          localSigs: two,
          remoteSigs: one,
        ),
        RemoteAudiobookUpdate.push,
        reason: '你那本旧版 + 新章节：不再报冲突、要用户手动选',
      );
      expect(
        _decide(
          null,
          localPrint: 'f1-a',
          remotePrint: 'f1-b',
          localSigs: one,
          remoteSigs: two,
        ),
        RemoteAudiobookUpdate.pull,
      );
    });

    test('谁也不包含谁、章节数相同、或缺签名 → 照旧 conflict', () {
      for (final (List<String>?, List<String>?) sigs
          in <(List<String>?, List<String>?)>[
            (otherTwo, two),
            (<String>['a1-chX'], one),
            (two, null),
            (null, one),
          ]) {
        expect(
          _decide(
            null,
            localPrint: 'f1-a',
            remotePrint: 'f1-b',
            localSigs: sigs.$1,
            remoteSigs: sigs.$2,
          ),
          RemoteAudiobookUpdate.conflict,
          reason: '$sigs',
        );
      }
    });

    test('两端都变了：扩充 → 取大的；旧记录且 host 变了：同样', () {
      expect(
        _decide(
          _record(),
          local: 'r1-local-1',
          remote: 'r1-host-1',
          localPrint: 'f1-a',
          remotePrint: 'f1-b',
          localSigs: one,
          remoteSigs: two,
        ),
        RemoteAudiobookUpdate.pull,
      );
      expect(
        _decide(
          _record(local: null),
          remote: 'r1-host-1',
          localPrint: 'f1-a',
          remotePrint: 'f1-b',
          localSigs: two,
          remoteSigs: one,
        ),
        RemoteAudiobookUpdate.push,
      );
    });

    test('只有一端变了：不看签名，照旧推 / 拉（即使另一端章节更多）', () {
      expect(
        _decide(
          _record(),
          local: 'r1-local-1',
          localPrint: 'f1-a',
          remotePrint: 'f1-b',
          localSigs: one,
          remoteSigs: two,
        ),
        RemoteAudiobookUpdate.push,
        reason: '本机删了一章是本机的改动，要传过去',
      );
    });

    test('audiobookExtends：多重集包含、严格多、不论顺序', () {
      expect(audiobookExtends(two, one), isTrue);
      expect(audiobookExtends(<String>['a1-ch2', 'a1-ch1'], one), isTrue);
      expect(audiobookExtends(one, two), isFalse);
      expect(audiobookExtends(two, two), isFalse, reason: '一样多不是扩充');
      expect(audiobookExtends(otherTwo, two), isFalse);
      expect(
        audiobookExtends(
          <String>['a1-ch1', 'a1-ch2'],
          <String>['a1-ch1', 'a1-ch1'],
        ),
        isFalse,
        reason: '同一签名出现两次，大的那份也得有两次',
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
      final RemoteAudiobookRevisionRecord back = decodeRemoteAudiobookRevisions(
        encodeRemoteAudiobookRevisions(<String, RemoteAudiobookRevisionRecord>{
          'book:A': rec,
        }),
      )['book:A']!;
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
      final Map<String, RemoteAudiobookRevisionRecord> decoded =
          decodeRemoteAudiobookRevisions(
            '{"book:A":{"source":"$_source","conflict":"r1-host-1"},'
            '"book:B":{"source":"$_source"}}',
          );
      expect(decoded['book:A']!.revision, isNull);
      expect(decoded['book:A']!.conflictRevision, 'r1-host-1');
      expect(decoded.containsKey('book:B'), isFalse);
    });

    test('本机版本随记录往返', () {
      final Map<String, RemoteAudiobookRevisionRecord> decoded =
          decodeRemoteAudiobookRevisions(
            encodeRemoteAudiobookRevisions(
              <String, RemoteAudiobookRevisionRecord>{'book:A': _record()},
            ),
          );
      expect(decoded['book:A']!.revision, 'r1-host-0');
      expect(decoded['book:A']!.localRevision, 'r1-local-0');
      expect(decoded['book:A']!.sourceId, _source);
    });

    test('旧格式（没有 local 键）照旧能读，本机版本为 null', () {
      final Map<String, RemoteAudiobookRevisionRecord> decoded =
          decodeRemoteAudiobookRevisions(
            '{"book:A":{"source":"$_source","rev":"r1-host-0"}}',
          );
      expect(decoded['book:A']!.revision, 'r1-host-0');
      expect(decoded['book:A']!.localRevision, isNull);
      expect(
        _record(local: null).toJson().containsKey('local'),
        isFalse,
        reason: '没有本机版本时不写键，旧版本读到的形状不变',
      );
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
