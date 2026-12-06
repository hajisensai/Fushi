import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/seek_tracker.dart';
import 'package:fushi/src/media/video/video_player_controller.dart';
import 'package:fushi/src/media/video/web_video_seek_ledger.dart';
import 'package:fushi_audio/fushi_audio.dart';

// 没有 Player 的控制器（内置网页播放页：位置经 applyExternalPlaybackState 注入）的 seek
// 在途记账。回归：这类控制器曾经照样登记在途记录，而没有任何后端能让它收场——字幕
// 列表点一行之后高亮永远钉在被点的那句。
import '../../helpers/best_known_position.dart';

AudioCue _cue(int i) => AudioCue()
  ..bookKey = 'video/1'
  ..chapterHref = 'video://default'
  ..sentenceIndex = i
  ..textFragmentId = ''
  ..text = 'line$i'
  ..startMs = i * 2000
  ..endMs = i * 2000 + 1500
  ..audioFileIndex = 0;

List<AudioCue> _cues() => <AudioCue>[for (int i = 0; i < 12; i++) _cue(i)];

void _play(VideoPlayerController c, int positionMs) =>
    c.applyExternalPlaybackState(positionMs: positionMs, playing: true);

void main() {
  test('没有后端：skipToCue 不登记在途记录，高亮随播放前进', () async {
    final VideoPlayerController c = VideoPlayerController();
    addTearDown(c.dispose);
    final List<AudioCue> cues = _cues();
    c.setCues(cues);
    _play(c, 500);
    await c.skipToCue(cues[3]);
    expect(c.seekInFlight, isFalse, reason: '没人能让它收场，就不该登记');
    for (int i = 3; i <= 8; i++) {
      _play(c, i * 2000 + 200);
      expect(c.currentCueIndex, i);
    }
  });

  group('接了站点 <video> 的 seek 账本（WebVideoSeekLedger）', () {
    late VideoPlayerController c;
    late WebVideoSeekLedger ledger;
    late List<AudioCue> cues;

    setUp(() {
      c = VideoPlayerController();
      ledger = WebVideoSeekLedger();
      c.bindSeekBackend(ledger);
      cues = _cues();
      c.setCues(cues);
      _play(c, 500);
      addTearDown(() async {
        c.dispose();
        await ledger.dispose();
      });
    });

    test('点字幕行：回执到之前高亮钉在目标句，回执到之后随播放前进', () async {
      // 页面的 _seekMs：先在控制器登记（跳句），再带序号发给站点。
      await c.skipToCue(cues[3]);
      final int id = ledger.begin();
      expect(c.seekRequestInFlight!.kind, SeekKind.cue);
      // 站点还没跳过去，轮询报的仍是旧位置：高亮不回到旧句。
      _play(c, 700);
      _play(c, 950);
      expect(c.currentCueIndex, 3);

      ledger.done(id: id, ok: true);
      expect(c.seekInFlight, isFalse);
      for (int i = 3; i <= 8; i++) {
        _play(c, i * 2000 + 200);
        expect(c.currentCueIndex, i, reason: '落地之后高亮必须跟着播放走');
      }
    });

    test('普通跳转：相对跳转的基准是在途目标，回执到之后是真实位置', () {
      c.notifyExternalSeek(9000);
      final int id = ledger.begin();
      _play(c, 600);
      expect(bestKnownMs(c.resumePositionMs), 9000, reason: '连按 ←/→ 以在途目标为基准');
      ledger.done(id: id, ok: true);
      _play(c, 9050);
      expect(bestKnownMs(c.resumePositionMs), 9050);
    });

    test('回执不会再来的情况都收场：没发出去 / 换视频或文档 / 回执失败', () {
      c.notifyExternalSeek(9000);
      ledger.notSent(ledger.begin());
      expect(c.seekInFlight, isFalse);

      c.notifyExternalSeek(11000);
      ledger.begin();
      ledger.abort();
      expect(c.seekInFlight, isFalse);

      c.notifyExternalSeek(13000);
      ledger.done(id: ledger.begin(), ok: false);
      expect(c.seekInFlight, isFalse);
      _play(c, 700);
      expect(bestKnownMs(c.resumePositionMs), 700, reason: 'seek 没成：回到真实位置');
    });

    test('连发：只认最后一条的回执，旧序号 / 被合并掉的回执不收场新记录', () {
      c.notifyExternalSeek(9000);
      final int first = ledger.begin();
      c.notifyExternalSeek(9000);
      final int second = ledger.begin();
      // 目标毫秒数相同，但第一条的回执不是在途那条请求的。
      ledger.done(id: first, ok: true);
      expect(c.seekInFlight, isTrue);
      ledger.done(id: second, ok: true);
      expect(c.seekInFlight, isFalse);
    });

    test('没有时间寿命：站点一直不回报就一直在途', () {
      c.notifyExternalSeek(9000);
      ledger.begin();
      for (int i = 0; i < 2000; i++) {
        _play(c, 600 + i);
      }
      expect(c.seekInFlight, isTrue);
      expect(bestKnownMs(c.resumePositionMs), 9000);
    });
  });
}
