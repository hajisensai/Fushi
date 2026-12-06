import 'package:fushi_engine/sync/library_generation.dart';
import 'package:fushi_engine/sync/library_media_streams.dart';
import 'package:test/test.dart';

/// 库换代的两种落法（`lib/sync/library_generation.dart`）：派生状态包在 [LibraryBound] 里，按连接身份
/// 建与收；流票表每张票记签发时的连接，读之前摘掉别代的。都不靠换代通知。
void main() {
  group('LibraryBound', () {
    test('同一代复用；连接一换，先收掉旧的再按新连接重建', () {
      Object current = Object();
      final List<String> log = <String>[];
      int seq = 0;
      final LibraryBound<Object, List<Object>> bound =
          LibraryBound<Object, List<Object>>(
            connection: () => current,
            build: (Object c) {
              log.add('build${++seq}');
              return <Object>[c, seq];
            },
            retire: (List<Object> stale) => log.add('retire${stale[1]}'),
          );
      expect(bound.built, isNull);
      final List<Object> first = bound.value;
      expect(identical(bound.value, first), isTrue);
      expect(log, <String>['build1']);

      final Object next = Object();
      current = next;
      final List<Object> second = bound.value;
      expect(identical(second[0], next), isTrue);
      expect(log, <String>['build1', 'retire1', 'build2']);
      expect(identical(bound.built, second), isTrue);
    });

    test('built / take 不读连接（换代空档里读连接会抛）；take 之后再取重建', () {
      bool open = true;
      final Object conn = Object();
      final List<int> retired = <int>[];
      int seq = 0;
      final LibraryBound<Object, List<int>> bound =
          LibraryBound<Object, List<int>>(
            connection: () => open ? conn : throw StateError('库没打开'),
            build: (Object _) => <int>[++seq],
            retire: (List<int> stale) => retired.add(stale.single),
          );
      bound.value;
      open = false;
      expect(bound.built, <int>[1]);
      expect(() => bound.value, throwsStateError, reason: '空档里不能拿上一代顶上');
      expect(bound.take(), <int>[1]);
      expect(bound.built, isNull);
      open = true;
      expect(bound.value, <int>[2]);
      expect(retired, isEmpty, reason: 'take 交给调用方收尾，不再 retire');
    });
  });

  test('流票：签发于别一代库连接的票在下一次 prune 被摘掉（同一个 id 换代后可能是另一部视频）', () {
    Object connection = Object();
    final List<String> dropped = <String>[];
    final LibraryMediaStreams streams = LibraryMediaStreams(
      now: DateTime.now,
      libraryConnection: () => connection,
      onDrop: dropped.add,
    );
    final String old = streams.issue(
      kind: LibraryMediaStreamKind.video,
      id: '1',
      issuer: 'peer',
    );
    streams.prune();
    expect(streams.contains(old), isTrue);

    connection = Object();
    final String fresh = streams.issue(
      kind: LibraryMediaStreamKind.video,
      id: '1',
      issuer: 'peer',
    );
    expect(streams.contains(old), isFalse);
    expect(streams.contains(fresh), isTrue);
    expect(dropped, <String>[old], reason: '摘票要走 drop，好让转码分段一并清掉');
  });
}
