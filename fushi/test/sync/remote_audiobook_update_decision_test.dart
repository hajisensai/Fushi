// BUG-6282：两端都有的有声书该推、该拉还是不动——唯一判定处
// [decideRemoteAudiobookUpdate] 的真值表，以及对齐记录（带本机版本）的编解码。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/remote_audiobook_revision.dart';

const String _source = 'interconnect|host-a';

RemoteAudiobookRevisionRecord _record({
  String source = _source,
  String revision = 'r1-host-0',
  String? local = 'r1-local-0',
}) => RemoteAudiobookRevisionRecord(
  sourceId: source,
  revision: revision,
  localRevision: local,
);

RemoteAudiobookUpdate _decide(
  RemoteAudiobookRevisionRecord? stored, {
  String local = 'r1-local-0',
  String? remote = 'r1-host-0',
}) => decideRemoteAudiobookUpdate(
  stored: stored,
  sourceId: _source,
  localRevision: local,
  remoteRevision: remote,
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

  group('对齐记录编解码', () {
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
