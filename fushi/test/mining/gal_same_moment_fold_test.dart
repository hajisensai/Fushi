import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/mining/gal_same_moment_fold.dart';
import 'package:fushi/src/mining/galgame_audio_source.dart';

/// BUG-7043：同一 hook 面、不同调用点、几乎同时的同一句只算一句的判据边界。
void main() {
  GalHookedLine line(
    int seq,
    int atMs, {
    int thread = 1,
    int face = 9,
    String text = '同じ台詞',
  }) => GalHookedLine(
    seq: seq,
    timestampMs: atMs,
    text: text,
    threadId: thread,
    faceId: face,
  );

  /// 与会话侧同样的用法：认得出就并入，认不出就另立一行；返回归属的行 id。
  String feed(GalSameMomentFold fold, GalHookedLine input) {
    final GalSameMomentLine? twin = fold.claimTwin(input);
    if (twin != null) return twin.entryId;
    fold.keep(input, 'e${input.seq}');
    return 'e${input.seq}';
  }

  test('窗口边界内归并，超出一毫秒就是另一句', () {
    final GalSameMomentFold fold = GalSameMomentFold();
    expect(feed(fold, line(1, 1000)), 'e1');
    expect(
      feed(fold, line(2, 1000 + GalSameMomentFold.windowMs, thread: 2)),
      'e1',
    );
    expect(
      feed(fold, line(3, 1001 + GalSameMomentFold.windowMs, thread: 3)),
      'e3',
    );
  });

  test('hook 面不同、面未知、原文不同，都不归并', () {
    final GalSameMomentFold fold = GalSameMomentFold();
    expect(feed(fold, line(1, 1000)), 'e1');
    expect(feed(fold, line(2, 1001, thread: 2, face: 8)), 'e2');
    expect(feed(fold, line(3, 1002, thread: 3, text: '同じ台詞。')), 'e3');
    expect(feed(fold, line(4, 1003, thread: 4, face: 0)), 'e4');
    expect(feed(fold, line(5, 1004, thread: 5, face: 0)), 'e5');
  });

  test('每个调用点对一句只贡献一份：同一调用点再送同文就是新的一句', () {
    final GalSameMomentFold fold = GalSameMomentFold();
    expect(feed(fold, line(1, 1000)), 'e1');
    expect(feed(fold, line(2, 1010)), 'e2');
    // 另一个调用点的两份按先后各归各的，不会挤进同一句。
    expect(feed(fold, line(3, 1020, thread: 2)), 'e1');
    expect(feed(fold, line(4, 1030, thread: 2)), 'e2');
    // 三遍绘制（阴影 / 描边 / 正文）同样只算一句。
    expect(feed(fold, line(5, 1040, thread: 3)), 'e1');
  });

  test('历史回捞把消费过的事件重新送来：认回原来那一句，不当成新的重复', () {
    final GalSameMomentFold fold = GalSameMomentFold();
    feed(fold, line(1, 1000));
    feed(fold, line(2, 1010, thread: 2));
    expect(feed(fold, line(2, 1010, thread: 2)), 'e1');
    expect(feed(fold, line(1, 1000)), 'e1');
    fold.clear();
    expect(feed(fold, line(2, 1010, thread: 2)), 'e2');
  });
}
