import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../helpers/source_guard.dart';

/// 「临时按住播放」只在 [PlaybackHoldSet] 里记账（架构重构 H6）。
///
/// 原先每个会暂停播放的功能各记一个「是不是我停的」布尔量，续播时用手写谓词去组合
/// 「别人是否还按着」；新来源漏改一处就是「自己播起来」或「永远停住」（BUG-072、
/// BUG-2544、BUG-4131、BUG-4198、BUG-4907/4908）。
///
/// 守的是结构，不靠旧名字：
///
/// 1. **每种媒体的续播口是登记清单**。在持有 [PlaybackHoldSet] 的页面 / 宿主文件里，
///    能让媒体出声的调用点（音乐 `_engine.play(`、有声书 `ctrl.play()`、网页页
///    `_play()`、视频 `resumePlayback(`）逐个登记了数量。新写一处「事后替用户播起来」
///    ——不管记账的变量叫什么——都要多一个调用点，于是红；
/// 2. **「记住原来在不在播 / 是谁停的」这类名字是登记清单**，新增一个就红；
/// 3. 每种媒体持有一个 [PlaybackHoldSet]，手机遥控查词经播放页自己的那一个。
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

  test('已删的标志位、组合谓词与各媒体自备的小抽象不再写回来', () {
    final List<RegExp> banned = <RegExp>[
      RegExp(r'\b_pausedFor[A-Z]\w*'),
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
    expect(hits, isEmpty);
  });

  test('各媒体能让播放出声的调用点是登记清单：新增一个续播口就红', () {
    // 路径 → (调用写法 → 个数)。每个数字后面写明这几处各是什么；只有「交给
    // PlaybackHoldSet 的适配」那一处是替临时暂停续播，其余都是用户 / 遥控的显式播放
    // 或机器驱动的制卡重放。
    final Map<String, Map<RegExp, int>> allowed = <String, Map<RegExp, int>>{
      // 音乐歌词页：只有 hold set 适配的 resume。
      'lib/src/pages/implementations/music/music_lyrics_page.dart':
          <RegExp, int>{RegExp(r'_engine\.play\('): 1},
      // 内置网页播放页：_play 的定义 1 + hold set 适配 1 + 快捷键「播放」1 +
      // 「重播本句 / 上一句并播放」2 + 手机试听 1 + 遥控 play / seekCue 2 + 制卡重放 1。
      'lib/src/pages/implementations/web_video_fushi_page.dart': <RegExp, int>{
        RegExp(r'(?<![\w.])_play\(\)'): 9,
        // _play 自己 + 制卡返回后按快照恢复播放态。
        RegExp(r'__fushiWebVideo\.play\(\)'): 2,
      },
      // 阅读器有声书：都在 hold set 适配的续播路径里（从本句开头重播 / 直接续播）。
      'lib/src/pages/implementations/reader_fushi/lookup.part.dart':
          <RegExp, int>{RegExp(r'\bctrl\.play\(\)'): 2},
      // 视频：自动续播口 resumePlayback 只有 hold set 的适配能调。
      'lib/src/pages/implementations/video_fushi_page.dart': <RegExp, int>{
        RegExp(r'[.?!]resumePlayback\('): 1,
      },
      // 系统媒体会话的「播放」键（视频后台播放）。
      'lib/src/media/video/video_background_media_session.dart': <RegExp, int>{
        RegExp(r'[.?!]resumePlayback\('): 1,
      },
      // 手机遥控宿主：查词的暂停 / 续播全部经播放页的 hold set，自己不发 play / pause。
      'lib/src/sync/video_remote_host.dart': <RegExp, int>{
        // 没有 hold set 的播放器（扩展宿主的浏览器标签页）用的独立记账适配各 1。
        RegExp(r"command\('play'"): 1,
        // 同上的 pause 1 + 手机「停止试听」与关查词时收掉试听的回退各 1（没有 stopAudio）。
        RegExp(r"command\('pause'"): 3,
      },
    };
    final Map<String, String> code = masked();
    final List<String> wrong = <String>[];
    allowed.forEach((String path, Map<RegExp, int> calls) {
      final String? source = code[path];
      expect(source, isNotNull, reason: path);
      calls.forEach((RegExp call, int expected) {
        final int actual = call.allMatches(source!).length;
        if (actual != expected) {
          wrong.add('$path: ${call.pattern} 期望 $expected 处，实际 $actual 处');
        }
      });
    });
    expect(
      wrong,
      isEmpty,
      reason:
          '续播口的数量变了。替临时暂停续播的（查词、对话框、进后台、遥控查词……）不要自己'
          '调 play：加一个 PlaybackHoldReason，入口 acquire、出口 release'
          '（lib/src/media/playback/playback_hold_set.dart）。确实是用户显式播放的，'
          '在本清单里改数并写明是哪一处。',
    );

    final String page =
        code['lib/src/pages/implementations/video_fushi_page.dart']!;
    final int adapter = page.indexOf(
      'class _VideoPlaybackHoldTarget implements PlaybackHoldTarget {',
    );
    expect(adapter, isNonNegative);
    expect(
      page.indexOf('resumePlayback('),
      greaterThan(adapter),
      reason: '唯一的调用点在交给 PlaybackHoldSet 的适配里',
    );
    // 同名但无关的方法（桌面小组件的「继续播放」）之外，别处不调 resumePlayback。
    const Set<String> unrelated = <String>{
      'lib/src/platform/home_widgets/apple_widgets_host.dart',
      'lib/src/platform/home_widgets/home_widget_live_activities.dart',
    };
    final RegExp resume = RegExp(r'[.?!]resumePlayback\(');
    final Set<String> callers = <String>{
      for (final MapEntry<String, String> e in code.entries)
        if (!unrelated.contains(e.key) && resume.hasMatch(e.value)) e.key,
    };
    expect(callers, <String>{
      'lib/src/pages/implementations/video_fushi_page.dart',
      'lib/src/media/video/video_background_media_session.dart',
    });
  });

  test('「记住原来在不在播 / 是谁停的」的名字是登记清单：新增一个就红', () {
    final RegExp remembered = RegExp(
      r'\b_?\w*(?:[wW]asPlaying|[wW]erePlaying|[wW]asPaused|[sS]houldResume|'
      r'[rR]esumeAfter|[rR]esumeMain|[rR]esumeOn[A-Z]|[rR]esumeWhen|'
      r'[sS]toppedBy|[sS]toppedFor|[pP]ausedBy|[pP]ausedFor|[pP]layAfter|'
      r'[aA]utoPaused)\w*',
    );
    bool inScope(String path) =>
        path.startsWith('lib/src/media/audiobook/') ||
        path.startsWith('lib/src/media/music/') ||
        path.startsWith('lib/src/media/video/') ||
        path.startsWith('lib/src/media/manga/') ||
        path.startsWith('lib/src/media/playback/') ||
        path.startsWith('lib/src/pages/implementations/') ||
        path == 'lib/src/models/app_model.dart' ||
        path == 'lib/src/sync/video_remote_host.dart';
    // 路径 → 名字 → 它为什么不是「临时按住播放后替用户续播」的私账。
    const Map<String, Map<String, String>> allowed =
        <String, Map<String, String>>{
          'lib/src/media/playback/playback_hold_set.dart': <String, String>{
            '_wasPlaying': '内核自己观察「停 → 播」跳变',
          },
          'lib/src/media/audiobook/audiobook_controller.dart': <String, String>{
            '_resumeMainAfterClip': '控制器内两条音轨（主音频 / 片段试听）的交接',
            'resumeMain': '同上',
            'shouldResumeMain': '同上',
          },
          'lib/src/pages/implementations/reader_fushi_page.dart':
              <String, String>{'resumeMain': '同上（调用参数）'},
          'lib/src/media/audiobook/remote/audiobookshelf_progress_sync.dart':
              <String, String>{'_wasPlaying': '上报进度用的播放态边沿，不碰播放'},
          'lib/src/media/audiobook/tts/tts_read_along.dart': <String, String>{
            '_wasPlaying': '朗读跟读的播放态边沿',
            'wasPlaying': '换音源后按原播放态重开（不是暂停后续播）',
            '_resumeAfterFailure': 'TTS 合成失败后的重试',
          },
          'lib/src/pages/implementations/reader_fushi/tts.part.dart':
              <String, String>{'wasPlaying': '换音源后按原播放态重开'},
          'lib/src/media/music/mpv_music_output_backend.dart': <String, String>{
            'wasPlaying': '换输出设备后按原播放态重开',
          },
          'lib/src/media/music/apple_music/apple_music_web_bridge.dart':
              <String, String>{'wasPlaying': 'MusicKit 状态机的边沿'},
          'lib/src/media/music/music_session.dart': <String, String>{
            '_resumeAfterInterruption':
                '系统音频打断（来电）后的恢复：会话级，早于任何页面；未并入 hold set，'
                '已登记拍板台 review-pk-h6-interrupt',
          },
          'lib/src/media/video/video_background_media_session.dart':
              <String, String>{'_resumeAfterInterruption': '同上（视频后台播放）'},
          'lib/src/pages/implementations/video_fushi_page.dart':
              <String, String>{
                '_playAfterSourceReviewIfReady': '片源确认后的首次起播',
                '_resumeAfterBackgroundIfNeeded': '回前台时放开 background 持有的入口',
                'resumeOnLookupLeave': '「鼠标移开查词后续播」设置项',
                'shouldAutoResumeOnHoverLeave': '同上的判定',
              },
        };
    final List<String> unexpected = <String>[];
    final Map<String, Set<String>> seen = <String, Set<String>>{};
    masked().forEach((String path, String code) {
      if (!inScope(path)) return;
      for (final RegExpMatch m in remembered.allMatches(code)) {
        final String name = m.group(0)!;
        seen.putIfAbsent(path, () => <String>{}).add(name);
        if (!(allowed[path]?.containsKey(name) ?? false)) {
          unexpected.add('$path: $name');
        }
      }
    });
    expect(
      unexpected.toSet(),
      isEmpty,
      reason:
          '新的暂停来源加一个 PlaybackHoldReason，入口 acquire、出口 release；'
          '「要不要替用户续播」只在 PlaybackHoldSet 里判。确实不是这一类的，在清单里'
          '登记并写明理由。',
    );
    final List<String> stale = <String>[
      for (final MapEntry<String, Map<String, String>> e in allowed.entries)
        for (final String name in e.value.keys)
          if (!(seen[e.key]?.contains(name) ?? false)) '${e.key}: $name',
    ];
    expect(stale, isEmpty, reason: '清单里登记的名字已不存在，从清单删掉');
  });

  test('手机遥控查词经播放页自己的 PlaybackHoldSet', () {
    final Map<String, String> code = masked();
    final String host = code['lib/src/sync/video_remote_host.dart']!;
    expect(
      host.contains(
        'binding.lookupHolds.acquire(PlaybackHoldReason.remoteLookup)',
      ),
      isTrue,
    );
    expect(
      host.contains('PlaybackHoldReason.remoteLookup,\n      resume: resume,'),
      isTrue,
    );
    expect(
      RegExp(r'final bool resume;').hasMatch(host),
      isFalse,
      reason: '查词记录里不再自记「关的时候要不要播」',
    );
    for (final String path in <String>[
      'lib/src/pages/implementations/video_fushi/remote_control.part.dart',
      'lib/src/pages/implementations/web_video_fushi_page.dart',
    ]) {
      expect(
        code[path]!.contains('playbackHolds: _playbackHolds,'),
        isTrue,
        reason: '$path 的遥控绑定必须交出本页的 PlaybackHoldSet',
      );
    }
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
    // 没有别的暂停来源的播放器（扩展宿主的浏览器标签页）：遥控查词自带一份。
    expect(
      code['lib/src/sync/video_remote_host.dart'],
      contains('PlaybackHoldSet('),
    );
  });
}
