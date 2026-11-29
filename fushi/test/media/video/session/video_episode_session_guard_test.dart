import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 架构重构 H2 的守卫：「现在是哪一程起播」是 [VideoEpisodeSession] 对象，本集状态挂在
/// 会话的 `VideoEpisodeState` 上。再往视频页加一个手工比较的换集计数器、或把本集状态
/// 加回页面 State 再去换集处补一行复位，就红。
void main() {
  final Directory partsDir = Directory(
    'lib/src/pages/implementations/video_fushi',
  );
  final List<File> pageFiles = <File>[
    File('lib/src/pages/implementations/video_fushi_page.dart'),
    for (final FileSystemEntity e in partsDir.listSync())
      if (e is File && e.path.endsWith('.dart')) e,
  ];
  final String all = pageFiles.map((File f) => f.readAsStringSync()).join('\n');

  test('换集计数器 _episodeLoadSeq 已删，lib/ 里不再出现', () {
    final List<String> hits = <String>[];
    for (final FileSystemEntity entity in Directory(
      'lib',
    ).listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      if (entity.readAsStringSync().contains('_episodeLoadSeq')) {
        hits.add(entity.path.replaceAll(r'\', '/'));
      }
    }
    expect(
      hits,
      isEmpty,
      reason: '用 _episodeSlot.current 拿这一程，await 后问 isCurrent',
    );
  });

  test('开新一程只有两处：远端起播（open）与光盘换标题（renew）', () {
    expect('_episodeSlot.open()'.allMatches(all).length, 1);
    expect('_episodeSlot.renew()'.allMatches(all).length, 1);
    expect('_episodeSlot.close()'.allMatches(all).length, 1);
  });

  test('已收进 VideoEpisodeState 的本集状态不再是页面字段，也没有逐字段复位', () {
    final String state = File(
      'lib/src/media/video/session/video_episode_session.dart',
    ).readAsStringSync();
    for (final String field in <String>[
      'remoteSubtitlePath',
      'remoteSidecarSubtitles',
      'remoteSidecarSubtitlePaths',
      'remoteSubtitleUserDismissed',
      'youtubeVariants',
      'selectedYoutubeVariantIndex',
      'youtubeVariantsDefaultIndex',
      'youtubeVariantsAudioUrl',
      'youtubeVariantsLoading',
      'youtubeVariantsResolved',
    ]) {
      expect(
        RegExp('\\b$field\\b').hasMatch(state),
        isTrue,
        reason: '$field 应在 VideoEpisodeState',
      );
      expect(
        RegExp('(?<![\\w.])_$field\\b').hasMatch(all),
        isFalse,
        reason: '$field 不得再作为页面 State 的字段出现',
      );
    }
    // 起播处不手写复位：新一程 = 新状态对象。
    final int at = all.indexOf('Future<void> _loadRemoteEpisode(');
    expect(at, isNonNegative);
    final String body = all.substring(
      at,
      all.indexOf('_separatedAudio.runLoad', at),
    );
    expect(
      RegExp(
        r'_episode\.(remoteSubtitlePath = null|remoteSidecarSubtitlePaths\.clear\(\)|'
        r'remoteSubtitleUserDismissed = false|youtubeVariantsResolved = false|'
        r'selectedYoutubeVariantIndex = -1)',
      ).hasMatch(body),
      isFalse,
    );
  });

  test('视频页的手工代际计数器只减不增（棘轮）', () {
    // 这些是换集计数器之外、还没收进会话的独立代际计数器（各管一类在途任务）。清单
    // 只许变短：收编一个删一行；新增异步任务用 VideoEpisodeSession.guard / isCurrent，
    // 不要再加一个整数。
    const Set<String> allowed = <String>{
      '_adaptiveSeenSeekGeneration',
      '_clipExportGeneration',
      '_danmakuLoadSeq',
      '_discBindingGeneration',
      '_hlsDetectSeq',
      '_liveChatProbeSeq',
      '_primarySubtitleSelectSeq',
      '_remotePlaybackGeneration',
      '_secondarySubtitleSelectSeq',
      '_subtitleAlignmentCheckGeneration',
      '_subtitleTextOverrideSeq',
      '_themeSongLoadSeq',
    };
    final Set<String> found = <String>{
      for (final RegExpMatch m in RegExp(
        r'^\s+(?:static )?int (_\w*(?:Seq|Generation|Epoch))\b',
        multiLine: true,
      ).allMatches(all))
        m.group(1)!,
    };
    expect(
      found.difference(allowed),
      isEmpty,
      reason: '新增了手工代际计数器：改用 VideoEpisodeSession',
    );
    expect(allowed.difference(found), isEmpty, reason: '计数器已删：把它从这张清单里一起删掉');
  });
}
