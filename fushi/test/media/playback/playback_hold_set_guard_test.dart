import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../helpers/source_guard.dart';

/// 「临时按住播放」只在 [PlaybackHoldSet] 里记账（架构重构 H6）。
///
/// 原先每个会暂停播放的功能各记一个「是不是我停的」布尔量，续播时用手写谓词去组合
/// 「别人是否还按着」；新来源漏改一处就是「自己播起来」或「永远停住」（BUG-072、
/// BUG-2544、BUG-4131、BUG-4198、BUG-4907/4908）。这里守住两件事：
///
/// 1. 那类布尔量 / 组合谓词不再写回来；
/// 2. 视频的自动续播口 `resumePlayback()` 只有登记过的调用方（页面里只有交给
///    [PlaybackHoldSet] 的那一个适配）。
void main() {
  final List<File> sources = Directory('lib')
      .listSync(recursive: true)
      .whereType<File>()
      .where(
        (File f) => f.path.endsWith('.dart') && !f.path.endsWith('.g.dart'),
      )
      .toList();

  String rel(File f) => f.path.replaceAll('\\', '/');

  Map<String, String> masked() => <String, String>{
    for (final File f in sources)
      rel(f): maskComments(f.readAsStringSync().replaceAll('\r\n', '\n')),
  };

  test('不再有「是不是我停的」布尔量与组合续播谓词', () {
    final List<RegExp> banned = <RegExp>[
      // 页面 State 上的暂停原因标志位。
      RegExp(r'\b_pausedFor[A-Z]\w*'),
      // 组合谓词与已删的各媒体自备小抽象。
      RegExp(r'\bshouldResumeAfter(LookupDismiss|Background)\b'),
      RegExp(r'\bMusicLookupPause\b'),
      RegExp(r'\bmusicLyricsShouldPauseForLookup\b'),
      // 「记下原来在不在播 → 暂停 → 事后照原样续播」的局部写法。
      RegExp(
        r'bool wasPlaying = [^;]*isPlaying;\s*if \(wasPlaying\)\s*(await\s+)?[\w.?!]*pause\(',
      ),
    ];
    final List<String> hits = <String>[];
    masked().forEach((String path, String code) {
      for (final RegExp pattern in banned) {
        for (final RegExpMatch m in pattern.allMatches(code)) {
          hits.add('$path: ${m.group(0)}');
        }
      }
    });
    expect(
      hits,
      isEmpty,
      reason:
          '新的暂停来源加一个 PlaybackHoldReason，入口 acquire、出口 release'
          '（lib/src/media/playback/playback_hold_set.dart）',
    );
  });

  test('VideoPlayerController.resumePlayback 只有登记过的调用方', () {
    // 自动续播口：替临时暂停续播，播完不重播。页面里只有 PlaybackHoldSet 的适配能调；
    // 系统媒体会话的「播放」键是另一个登记过的入口。
    const Map<String, int> allowed = <String, int>{
      'lib/src/pages/implementations/video_fushi_page.dart': 1,
      'lib/src/media/video/video_background_media_session.dart': 1,
    };
    // 同名但无关的方法（桌面小组件的「继续播放」）。
    const Set<String> unrelated = <String>{
      'lib/src/platform/home_widgets/apple_widgets_host.dart',
      'lib/src/platform/home_widgets/home_widget_live_activities.dart',
    };
    final RegExp call = RegExp(r'[.?!]resumePlayback\(');
    final Map<String, int> found = <String, int>{};
    masked().forEach((String path, String code) {
      if (unrelated.contains(path)) return;
      final int n = call.allMatches(code).length;
      if (n > 0) found[path] = n;
    });
    expect(found, allowed);

    final String page = maskComments(
      File(
        'lib/src/pages/implementations/video_fushi_page.dart',
      ).readAsStringSync().replaceAll('\r\n', '\n'),
    );
    final int adapter = page.indexOf(
      'class _VideoPlaybackHoldTarget implements PlaybackHoldTarget {',
    );
    expect(adapter, isNonNegative);
    expect(
      page.indexOf('resumePlayback('),
      greaterThan(adapter),
      reason: '唯一的调用点在交给 PlaybackHoldSet 的适配里',
    );
  });

  // BUG-4198：桌面歌词点词查词不遵守「查词时暂停」。
  group('桌面歌词点词查词的接线', () {
    String read(String p) =>
        File(p).readAsStringSync().replaceAll('\r\n', '\n');

    test('desktop lyric onLookup pauses on both lookup routes', () {
      final String app = read('lib/src/models/app_model.dart');
      final int start = app.indexOf('desktop: FloatingLyricMusicSurface(');
      expect(start, isNonNegative);
      final String surface = app.substring(
        start,
        app.indexOf('onPlayPause:', start),
      );
      // 全局查词卡成功弹出后暂停；退回应用内查词卡前也暂停。
      expect(
        'lookupStarted();'.allMatches(surface).length,
        2,
        reason: '两条查词路线都要遵守「查词时暂停」',
      );
      expect(app, contains('prefsRepo.musicLyricsLookupPause'));
      expect(
        app,
        contains('GlobalLookupController.instance.addHiddenListener('),
      );
      expect(
        app,
        contains('FloatingLyricLookupNotifier.instance.lookupClosed'),
      );
    });

    test('global card fires hidden listeners on a desktop dismissal', () {
      final String src = read('lib/src/lookup/global_lookup_controller.dart');
      final int start = src.indexOf('void _onOverlayHidden(');
      final String body = src.substring(start, src.indexOf('} finally', start));
      final int desktop = body.indexOf("if (route.source == 'desktop')");
      expect(desktop, isNonNegative);
      expect(body.substring(desktop), contains('_hiddenListeners'));
    });

    test('in-app card announces close when its last layer is popped', () {
      final String src = read(
        'lib/src/media/audiobook/floating_lyric_lookup_host.dart',
      );
      expect(src, contains('onPop: _onPop,'));
      final int start = src.indexOf('void _onPop(int index)');
      final String body = src.substring(start, src.indexOf('}\n', start));
      expect(body, contains('popNestedPopupAt(index, _popup)'));
      expect(body, contains('_notifier.notifyLookupClosed()'));
    });
  });

  test('各媒体的查词暂停都接在 PlaybackHoldSet 上', () {
    final Map<String, String> code = masked();
    for (final String path in <String>[
      'lib/src/pages/implementations/video_fushi_page.dart',
      'lib/src/pages/implementations/web_video_fushi_page.dart',
      'lib/src/pages/implementations/music/music_lyrics_page.dart',
      'lib/src/pages/implementations/reader_fushi_page.dart',
      'lib/src/media/manga/reader/manga_lookup_pause.dart',
      'lib/src/models/app_model.dart',
    ]) {
      expect(code[path], contains('PlaybackHoldSet('), reason: path);
    }
  });
}
