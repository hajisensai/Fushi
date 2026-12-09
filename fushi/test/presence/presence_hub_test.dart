import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/presence/presence_activity.dart';
import 'package:fushi/src/presence/presence_hub.dart';

/// [PresenceHub]：多个来源时取最近的那个；阅读类过空闲阈值失效、播放类只在播放中
/// 有效；StudyClock 的活动出口按 mediaKind / mediaKey 续命；关槽位即撤下。
void main() {
  PresenceActivity book(String key, {String? studyKey}) => PresenceActivity(
    kind: PresenceKind.book,
    subject: PresenceBookSubject(key),
    title: key,
    studyMediaKind: studyKey == null ? null : 'book',
    studyMediaKey: studyKey,
  );

  PresenceActivity song(String uid, {bool playing = true}) => PresenceActivity(
    kind: PresenceKind.music,
    subject: PresenceMusicSubject(trackUid: uid),
    title: uid,
    playing: playing,
  );

  test('no slots → no current activity', () {
    final PresenceHub hub = PresenceHub();
    expect(hub.current, isNull);
  });

  test('the most recently updated slot wins; closing it falls back', () {
    fakeAsync((FakeAsync async) {
      final PresenceHub hub = PresenceHub(
        now: () => async.getClock(DateTime(2026)).now(),
      );
      final PresenceSlot reader = hub.open()..update(book('b1'));
      async.elapse(const Duration(seconds: 5));
      final PresenceSlot music = hub.open()..update(song('t1'));
      expect(hub.current?.title, 't1');

      async.elapse(const Duration(seconds: 5));
      reader.touch();
      expect(hub.current?.title, 'b1');

      reader.close();
      expect(hub.current?.title, 't1');
      music.close();
      expect(hub.current, isNull);
      expect(hub.debugSlotCount, 0);
    });
  });

  test(
    'reading slot expires after the idle timeout; StudyClock activity keeps it alive',
    () {
      fakeAsync((FakeAsync async) {
        final PresenceHub hub = PresenceHub(
          now: () => async.getClock(DateTime(2026)).now(),
          idleTimeout: const Duration(minutes: 10),
        );
        int notifications = 0;
        hub.addListener(() => notifications++);
        hub.open().update(book('b1', studyKey: 'bk1'));
        expect(hub.current?.title, 'b1');

        async.elapse(const Duration(minutes: 9));
        hub.touchStudy('book', 'bk1');
        async.elapse(const Duration(minutes: 9));
        expect(hub.current?.title, 'b1', reason: 'touched 9 min ago');

        // A touch for another clock does not count.
        hub.touchStudy('book', 'other');
        async.elapse(const Duration(minutes: 2));
        expect(hub.current, isNull, reason: 'idle for 11 min');
        expect(notifications, 2);
      });
    },
  );

  test('playback slot counts only while playing, regardless of idle time', () {
    fakeAsync((FakeAsync async) {
      final PresenceHub hub = PresenceHub(
        now: () => async.getClock(DateTime(2026)).now(),
        idleTimeout: const Duration(minutes: 1),
      );
      final PresenceSlot slot = hub.open()..update(song('t1'));
      async.elapse(const Duration(hours: 1));
      expect(hub.current?.title, 't1');

      slot.update(song('t1', playing: false));
      expect(hub.current, isNull);
    });
  });

  test('identical updates do not notify; changed content does', () {
    final PresenceHub hub = PresenceHub();
    int notifications = 0;
    hub.addListener(() => notifications++);
    final PresenceSlot slot = hub.open()..update(book('b1'));
    slot.update(book('b1'));
    expect(notifications, 1);
    slot.update(
      book('b1').copyWith(
        progress: const PresenceReadingProgress(chapter: 2, chapterCount: 9),
      ),
    );
    expect(notifications, 2);
  });

  test('a closed slot ignores further calls', () {
    final PresenceHub hub = PresenceHub();
    final PresenceSlot slot = hub.open()..close();
    slot.update(book('b1'));
    slot.touch();
    expect(slot.isClosed, isTrue);
    expect(hub.current, isNull);
  });

  test('presenceRemoteCoverUrl keeps only http(s) URLs', () {
    expect(
      presenceRemoteCoverUrl('https://s4.anilist.co/x.jpg'),
      Uri.parse('https://s4.anilist.co/x.jpg'),
    );
    expect(presenceRemoteCoverUrl('http://img.example/c.png'), isNotNull);
    expect(presenceRemoteCoverUrl(r'C:\Users\me\cover.jpg'), isNull);
    expect(presenceRemoteCoverUrl('/home/me/cover.jpg'), isNull);
    expect(presenceRemoteCoverUrl('file:///home/me/cover.jpg'), isNull);
    expect(presenceRemoteCoverUrl('content://media/1'), isNull);
    expect(presenceRemoteCoverUrl(''), isNull);
    expect(presenceRemoteCoverUrl(null), isNull);
  });
}
