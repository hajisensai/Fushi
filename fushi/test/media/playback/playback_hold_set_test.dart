import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/floating_lyric_lookup_host.dart';
import 'package:fushi/src/media/playback/playback_hold_set.dart';
import 'package:fushi/src/mining/after_mining_popup_action.dart';

/// [PlaybackHoldSet]：「谁按着播放、放手后续不续播」的唯一记账处。
///
/// 这里的用例就是原先散在各页的组合判定的行为口径：视频的
/// `shouldResumeAfterLookupDismiss` / `shouldResumeAfterBackground`（BUG-072 /
/// BUG-2544）、音乐桌面歌词的 `MusicLookupPause`（BUG-4198）、制卡后不续播
/// （拍板台 8ldy3d8XFA）。
class _FakePlayback extends ChangeNotifier implements PlaybackHoldTarget {
  bool playing = false;
  bool atEnd = false;
  int resumeCalls = 0;
  int pauseCalls = 0;

  @override
  bool get isPlaying => playing;

  @override
  bool get isAtNaturalEnd => atEnd;

  @override
  void pause() {
    pauseCalls++;
    setPlaying(false);
  }

  @override
  void resume() {
    resumeCalls++;
    setPlaying(true);
  }

  void setPlaying(bool value) {
    if (playing == value) return;
    playing = value;
    notifyListeners();
  }
}

/// 暂停不立刻生效的播放器（media_kit / libmpv：`pause()` 有 IPC 往返）。
class _LaggyPlayback implements PlaybackHoldTarget {
  bool playing = true;
  int pauseCalls = 0;
  int resumeCalls = 0;

  @override
  bool get isPlaying => playing;

  @override
  bool get isAtNaturalEnd => false;

  @override
  void pause() => pauseCalls++;

  @override
  void resume() => resumeCalls++;
}

void main() {
  late _FakePlayback playback;
  late PlaybackHoldSet holds;

  setUp(() {
    playback = _FakePlayback()..playing = true;
    holds = PlaybackHoldSet(playback);
  });

  // 视频制卡试听借着播放头时切后台 / 被音频打断。
  group('借用播放头期间', () {
    late bool borrowed;
    late int stops;

    setUp(() {
      borrowed = false;
      stops = 0;
      holds = PlaybackHoldSet(
        playback,
        stopBorrowed: () {
          if (!borrowed) return false;
          stops++;
          playback.setPlaying(false);
          return true;
        },
      );
    });

    test('借用前本来停着：按住只停下借用的那段，全部放手也不播起来', () {
      playback.setPlaying(false);
      holds.acquire(PlaybackHoldReason.lookup, pause: true);
      holds.acquire(PlaybackHoldReason.dialog, pause: true);
      borrowed = true;
      playback.setPlaying(true);

      expect(
        holds.acquire(PlaybackHoldReason.background, pause: true),
        isFalse,
      );
      expect(stops, 1);
      expect(playback.playing, isFalse);
      expect(holds.resumeOwed, isFalse);

      holds.release(PlaybackHoldReason.background);
      borrowed = false;
      holds.release(PlaybackHoldReason.dialog);
      holds.release(PlaybackHoldReason.lookup);
      expect(playback.resumeCalls, 0);
    });

    test('借用前在播：先前欠的续播不受影响', () {
      holds.acquire(PlaybackHoldReason.dialog, pause: true);
      borrowed = true;
      playback.setPlaying(true);
      holds.acquire(PlaybackHoldReason.background, pause: true);
      holds.release(PlaybackHoldReason.background);
      expect(playback.resumeCalls, 0);
      borrowed = false;
      holds.release(PlaybackHoldReason.dialog);
      expect(playback.resumeCalls, 1);
    });
  });

  group('单个持有者', () {
    test('在播：按住即暂停，放手续播', () {
      expect(holds.acquire(PlaybackHoldReason.lookup, pause: true), isTrue);
      expect(playback.pauseCalls, 1);
      expect(playback.playing, isFalse);
      expect(holds.resumeOwed, isTrue);
      expect(holds.holds(PlaybackHoldReason.lookup), isTrue);

      expect(holds.release(PlaybackHoldReason.lookup), isTrue);
      expect(playback.resumeCalls, 1);
      expect(playback.playing, isTrue);
      expect(holds.resumeOwed, isFalse);
      expect(holds.isHeld, isFalse);
    });

    test('按住之前本来就停着：不暂停，放手也不播（BUG-072）', () {
      playback.setPlaying(false);
      expect(holds.acquire(PlaybackHoldReason.lookup, pause: true), isFalse);
      expect(holds.release(PlaybackHoldReason.lookup), isFalse);
      expect(playback.pauseCalls, 0);
      expect(playback.resumeCalls, 0);
      expect(playback.playing, isFalse);
    });

    test('同一来源重复按住只暂停一次、只续播一次', () {
      holds.acquire(PlaybackHoldReason.lookup, pause: true);
      holds.acquire(PlaybackHoldReason.lookup, pause: true);
      expect(playback.pauseCalls, 1);
      holds.release(PlaybackHoldReason.lookup);
      expect(playback.resumeCalls, 1);
      // 再放一次手（没人按着）什么都不做。
      expect(holds.release(PlaybackHoldReason.lookup), isFalse);
      expect(playback.resumeCalls, 1);
    });

    test('pause: false（「查词时暂停」关着）只登记，不碰播放', () {
      expect(holds.acquire(PlaybackHoldReason.lookup, pause: false), isFalse);
      expect(holds.holds(PlaybackHoldReason.lookup), isTrue);
      holds.release(PlaybackHoldReason.lookup);
      expect(playback.pauseCalls, 0);
      expect(playback.resumeCalls, 0);
      expect(playback.playing, isTrue);
    });

    test('resume: false 只销账、保持暂停（副屏被拔走）', () {
      holds.acquire(PlaybackHoldReason.companionLookup, pause: true);
      expect(
        holds.release(PlaybackHoldReason.companionLookup, resume: false),
        isFalse,
      );
      expect(playback.resumeCalls, 0);
      expect(playback.playing, isFalse);
      expect(holds.resumeOwed, isFalse);
    });

    test('媒体已自然播完：放手不把片子从头重播（BUG-4131）', () {
      holds.acquire(PlaybackHoldReason.lookup, pause: true);
      playback.atEnd = true;
      expect(holds.release(PlaybackHoldReason.lookup), isFalse);
      expect(playback.resumeCalls, 0);
      expect(holds.resumeOwed, isFalse, reason: '账也要销，不能攒到下一次放手');
    });

    test('暂停还没生效时再按一次：仍只欠一次续播', () {
      final _LaggyPlayback laggy = _LaggyPlayback();
      final PlaybackHoldSet set = PlaybackHoldSet(laggy);
      set.acquire(PlaybackHoldReason.companionLookup, pause: true);
      set.acquire(PlaybackHoldReason.companionLookup, pause: true);
      expect(laggy.pauseCalls, 2, reason: '还在播就再发一次暂停，幂等');
      set.release(PlaybackHoldReason.companionLookup);
      expect(laggy.resumeCalls, 1);
    });
  });

  group('多个持有者：最后一个放手才续播', () {
    test('浮层关了、选词光标还在 → 不续播；退出光标才续', () {
      holds.acquire(PlaybackHoldReason.caret, pause: true);
      holds.acquire(PlaybackHoldReason.lookup, pause: true);
      expect(holds.release(PlaybackHoldReason.lookup), isFalse);
      expect(playback.playing, isFalse);
      expect(holds.release(PlaybackHoldReason.caret), isTrue);
      expect(playback.resumeCalls, 1);
    });

    test('页内浮层关了、副屏查词还开着 → 不续播；副屏关了才续', () {
      holds.acquire(PlaybackHoldReason.companionLookup, pause: true);
      holds.acquire(PlaybackHoldReason.lookup, pause: true);
      expect(holds.release(PlaybackHoldReason.lookup), isFalse);
      expect(holds.release(PlaybackHoldReason.companionLookup), isTrue);
    });

    test('副屏带着查词消失（resume: false）而页内浮层还在 → 浮层关时照常续播', () {
      holds.acquire(PlaybackHoldReason.lookup, pause: true);
      holds.acquire(PlaybackHoldReason.companionLookup, pause: true);
      holds.release(PlaybackHoldReason.companionLookup, resume: false);
      expect(holds.resumeOwed, isTrue, reason: '还有持有者时不销账');
      expect(holds.release(PlaybackHoldReason.lookup), isTrue);
    });

    test('查词按着时进后台再回来 → 不续播，关浮层才续（BUG-2544）', () {
      holds.acquire(PlaybackHoldReason.lookup, pause: true);
      // 进后台时已经停着：页面不 acquire(background)；回前台无条件 release。
      expect(holds.release(PlaybackHoldReason.background), isFalse);
      expect(playback.playing, isFalse);
      expect(holds.release(PlaybackHoldReason.lookup), isTrue);
    });

    test('进后台停的、回前台续播；账不攒到下一次', () {
      holds.acquire(PlaybackHoldReason.background, pause: true);
      expect(holds.release(PlaybackHoldReason.background), isTrue);
      playback.setPlaying(false); // 用户自己暂停
      expect(holds.release(PlaybackHoldReason.background), isFalse);
      expect(playback.resumeCalls, 1);
    });

    test('后来的持有者进来时又在播（用户中途播了）→ 再暂停、照样欠续播', () {
      holds.acquire(PlaybackHoldReason.lookup, pause: true);
      playback.setPlaying(true);
      expect(holds.acquire(PlaybackHoldReason.lookup, pause: true), isTrue);
      expect(playback.pauseCalls, 2);
      expect(holds.release(PlaybackHoldReason.lookup), isTrue);
    });
  });

  group('用户接管', () {
    test('surrender：持有者照旧按着，放手不再续播（制卡后不续播 / 外部恢复）', () {
      holds.acquire(PlaybackHoldReason.lookup, pause: true);
      holds.surrender();
      expect(holds.holds(PlaybackHoldReason.lookup), isTrue);
      expect(holds.resumeOwed, isFalse);
      expect(holds.release(PlaybackHoldReason.lookup), isFalse);
      expect(playback.resumeCalls, 0);
      expect(playback.playing, isFalse);
    });

    test('clear：换了媒体，全部持有作废且不续播', () {
      holds.acquire(PlaybackHoldReason.lookup, pause: true);
      holds.acquire(PlaybackHoldReason.caret, pause: true);
      holds.clear();
      expect(holds.isHeld, isFalse);
      expect(holds.release(PlaybackHoldReason.caret), isFalse);
      expect(playback.resumeCalls, 0);
    });

    test('给了 playback：按住期间用户自己播了又停，关卡不替用户续播（BUG-4198）', () {
      final PlaybackHoldSet watched = PlaybackHoldSet(
        playback,
        playback: playback,
      );
      addTearDown(watched.dispose);
      watched.acquire(PlaybackHoldReason.lookup, pause: true);
      playback.setPlaying(true); // 用户在卡开着时自己按了播放
      playback.setPlaying(false); // 又自己按了暂停
      expect(watched.release(PlaybackHoldReason.lookup), isFalse);
      expect(playback.resumeCalls, 0);
      expect(playback.playing, isFalse);
    });

    test('给了 playback：本集合自己的续播不算用户接管，下一轮照常', () {
      final PlaybackHoldSet watched = PlaybackHoldSet(
        playback,
        playback: playback,
      );
      addTearDown(watched.dispose);
      watched.acquire(PlaybackHoldReason.lookup, pause: true);
      expect(watched.release(PlaybackHoldReason.lookup), isTrue);
      watched.acquire(PlaybackHoldReason.lookup, pause: true);
      expect(watched.resumeOwed, isTrue);
      expect(watched.release(PlaybackHoldReason.lookup), isTrue);
      expect(playback.resumeCalls, 2);
    });

    test('dispose 后不再监听', () {
      final PlaybackHoldSet watched = PlaybackHoldSet(
        playback,
        playback: playback,
      );
      watched.acquire(PlaybackHoldReason.lookup, pause: true);
      watched.dispose();
      playback.setPlaying(true);
      expect(watched.resumeOwed, isTrue);
    });
  });

  // 拍板台 8ldy3d8XFA：悬浮歌词查词宿主制卡后按「制卡后行为」关栈——宿主侧经
  // applyAfterMiningPopupAction 发 notifyLookupPauseDropped（不续播时）再关栈发
  // notifyLookupClosed；暂停方按 app_model 的接线订阅这两个信号。
  group('悬浮歌词查词宿主的制卡后关栈信号', () {
    late FloatingLyricLookupNotifier notifier;
    late PlaybackHoldSet watched;

    void closed() => watched.release(PlaybackHoldReason.lookup);

    setUp(() {
      watched = PlaybackHoldSet(playback, playback: playback);
      notifier = FloatingLyricLookupNotifier.instance;
      notifier.lookupClosed.addListener(closed);
      notifier.lookupPauseDropped.addListener(watched.surrender);
    });

    tearDown(() {
      notifier.lookupClosed.removeListener(closed);
      notifier.lookupPauseDropped.removeListener(watched.surrender);
      watched.dispose();
    });

    void mineAccepted(AfterMiningPopupAction action) =>
        applyAfterMiningPopupAction(
          action,
          dropPauseMark: notifier.notifyLookupPauseDropped,
          closeAll: notifier.notifyLookupClosed,
        );

    test('close: card closes, music stays paused', () {
      watched.acquire(PlaybackHoldReason.lookup, pause: true);
      mineAccepted(AfterMiningPopupAction.close);
      expect(playback.resumeCalls, 0);
      expect(playback.playing, isFalse);
    });

    test('close and resume: card closes, music resumes', () {
      watched.acquire(PlaybackHoldReason.lookup, pause: true);
      mineAccepted(AfterMiningPopupAction.closeAndResume);
      expect(playback.resumeCalls, 1);
      expect(playback.playing, isTrue);
    });

    test('keep open: nothing happens, still held for lookup', () {
      watched.acquire(PlaybackHoldReason.lookup, pause: true);
      mineAccepted(AfterMiningPopupAction.keepOpen);
      expect(playback.resumeCalls, 0);
      expect(watched.resumeOwed, isTrue);
    });
  });

  test('CallbackPlaybackHoldTarget 转发到闭包，isAtNaturalEnd 缺省为 false', () {
    bool playing = true;
    int paused = 0;
    int resumed = 0;
    final CallbackPlaybackHoldTarget target = CallbackPlaybackHoldTarget(
      isPlaying: () => playing,
      pause: () {
        paused++;
        playing = false;
      },
      resume: () => resumed++,
    );
    final PlaybackHoldSet set = PlaybackHoldSet(target);
    expect(target.isAtNaturalEnd, isFalse);
    set.acquire(PlaybackHoldReason.dialog, pause: true);
    set.release(PlaybackHoldReason.dialog);
    expect(paused, 1);
    expect(resumed, 1);
  });

  group('只登记、没要求暂停的持有者不挡别人续播', () {
    test('「查词时暂停」关着开着查词，对话框借走播放后关掉：照常续播', () {
      final _FakePlayback p = _FakePlayback()..playing = true;
      final PlaybackHoldSet holds = PlaybackHoldSet(p);
      holds.acquire(PlaybackHoldReason.lookup, pause: false);
      expect(p.playing, isTrue);
      expect(holds.acquire(PlaybackHoldReason.dialog, pause: true), isTrue);
      expect(p.playing, isFalse);
      expect(holds.release(PlaybackHoldReason.dialog), isTrue);
      expect(p.playing, isTrue, reason: '查词没要求过暂停，不该把播放扣住');
      expect(holds.release(PlaybackHoldReason.lookup), isFalse);
      expect(p.resumeCalls, 1);
    });

    test('同一来源后来要求暂停了（设置中途打开）：从此算按着', () {
      final _FakePlayback p = _FakePlayback()..playing = true;
      final PlaybackHoldSet holds = PlaybackHoldSet(p);
      holds.acquire(PlaybackHoldReason.lookup, pause: false);
      holds.acquire(PlaybackHoldReason.lookup, pause: true);
      expect(p.playing, isFalse);
      holds.acquire(PlaybackHoldReason.dialog, pause: true);
      expect(holds.release(PlaybackHoldReason.dialog), isFalse);
      expect(p.playing, isFalse, reason: '查词还按着');
      expect(holds.release(PlaybackHoldReason.lookup), isTrue);
    });

    test('已经按着的来源再以「不暂停」登记一次：仍算按着', () {
      final _FakePlayback p = _FakePlayback()..playing = true;
      final PlaybackHoldSet holds = PlaybackHoldSet(p);
      holds.acquire(PlaybackHoldReason.lookup, pause: true);
      holds.acquire(PlaybackHoldReason.lookup, pause: false);
      holds.acquire(PlaybackHoldReason.background, pause: true);
      expect(holds.release(PlaybackHoldReason.background), isFalse);
      expect(holds.release(PlaybackHoldReason.lookup), isTrue);
    });
  });

  group('按住期间的替用户续播意图（deferResumeWhileHeld）', () {
    test('本来停着时被按住（试听），翻屏要续播：记成欠的续播，放手时续上', () {
      final _FakePlayback p = _FakePlayback();
      final PlaybackHoldSet holds = PlaybackHoldSet(p);
      expect(
        holds.acquire(PlaybackHoldReason.clipPreview, pause: true),
        isFalse,
      );
      expect(holds.resumeOwed, isFalse);
      expect(holds.deferResumeWhileHeld(), isTrue);
      expect(p.playing, isFalse, reason: '试听还按着，不压着它起播');
      expect(holds.release(PlaybackHoldReason.clipPreview), isTrue);
      expect(p.playing, isTrue);
      expect(p.resumeCalls, 1);
    });

    test('没人按着：不记账，返回 false 由调用方自己起播', () {
      final _FakePlayback p = _FakePlayback();
      final PlaybackHoldSet holds = PlaybackHoldSet(p);
      expect(holds.deferResumeWhileHeld(), isFalse);
      expect(holds.resumeOwed, isFalse);
    });

    test('只登记、没要求暂停的持有者不算按着', () {
      final _FakePlayback p = _FakePlayback();
      final PlaybackHoldSet holds = PlaybackHoldSet(p);
      holds.acquire(PlaybackHoldReason.lookup, pause: false);
      expect(holds.deferResumeWhileHeld(), isFalse);
      expect(holds.resumeOwed, isFalse);
    });

    test('记下的续播之后用户接管（surrender）：放手不续', () {
      final _FakePlayback p = _FakePlayback();
      final PlaybackHoldSet holds = PlaybackHoldSet(p);
      holds.acquire(PlaybackHoldReason.clipPreview, pause: true);
      expect(holds.deferResumeWhileHeld(), isTrue);
      holds.surrender();
      expect(holds.release(PlaybackHoldReason.clipPreview), isFalse);
      expect(p.resumeCalls, 0);
    });
  });

  group('手机遥控查词（remoteLookup）与页内来源同一份记账', () {
    test('遥控查词暂停期间桌面又开了页内查词：遥控端关掉不把视频播起来', () {
      final _FakePlayback p = _FakePlayback()..playing = true;
      final PlaybackHoldSet holds = PlaybackHoldSet(p);
      expect(
        holds.acquire(PlaybackHoldReason.remoteLookup, pause: true),
        isTrue,
      );
      // 此时不在播，页内查词不欠账，但它按着。
      expect(holds.acquire(PlaybackHoldReason.lookup, pause: true), isFalse);
      expect(holds.release(PlaybackHoldReason.remoteLookup), isFalse);
      expect(p.playing, isFalse);
      expect(holds.release(PlaybackHoldReason.lookup), isTrue);
      expect(p.resumeCalls, 1);
    });

    test('桌面上有人接管了播放：遥控端只销账（resume: false）', () {
      final _FakePlayback p = _FakePlayback()..playing = true;
      final PlaybackHoldSet holds = PlaybackHoldSet(p);
      holds.acquire(PlaybackHoldReason.remoteLookup, pause: true);
      expect(
        holds.release(PlaybackHoldReason.remoteLookup, resume: false),
        isFalse,
      );
      expect(p.playing, isFalse);
      expect(holds.resumeOwed, isFalse);
    });
  });
}
