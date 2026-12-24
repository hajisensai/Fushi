import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';
import '../helpers/source_guard.dart';

/// TODO-885 守卫：远端视频「剧集列表」四层接线在 UI 层真正落地（源码守卫）。
///
/// 远端播放列表此前全链路只有「单个平铺视频」概念：`_initRemote` 早退、`_isPlaylist`
/// 恒 false、远端卡无集数角标。本守卫断言修复后：
/// 1. `_initRemote` 把 `info.episodes` 映射进 `_episodes`（不再恒空）；
/// 2. 远端切集走 `_loadRemoteEpisode`（按 episodeIndex 向 host 重新建流），
///    `_switchEpisode` 远端分支接通；
/// 3. 远端卡在 `isPlaylist` 时显示集数（2026-10-25 起在封面下的元信息行，不再是角标）。
/// 撤任一接线即转红。
void main() {
  final File videoPage = File(
    'lib/src/pages/implementations/video_fushi_page.dart',
  );
  final File episodePart = File(
    'lib/src/pages/implementations/video_fushi/episode.part.dart',
  );
  final File homeVideo = File(
    'lib/src/pages/implementations/home_video_page.dart',
  );

  late DartSource videoAst;
  late String homeSrc;

  setUpAll(() {
    expect(videoPage.existsSync(), isTrue);
    expect(episodePart.existsSync(), isTrue);
    expect(homeVideo.existsSync(), isTrue);
    videoAst = DartSource.library(videoPage.path);
    homeSrc = homeVideo.readAsStringSync();
  });

  test(
    '_initRemote maps info.episodes into _episodes (no longer always empty)',
    () {
      final String initRemote = videoAst.bodyCode('_initRemote');
      expect(
        initRemote.contains(
          'for (final RemoteVideoEpisode ep in info.episodes)',
        ),
        isTrue,
        reason: 'remote playlist episodes must be mapped into _episodes',
      );
      expect(
        initRemote.contains('_PlaylistEpisodeRef(title: ep.title'),
        isTrue,
        reason: 'remote episodes drive the existing _episodes/_isPlaylist path',
      );
    },
  );

  test(
    'remote episode switch streams by episodeIndex (DB-only, not host path)',
    () {
      // _loadRemoteStream 向 host 按主机侧集序号 streamEpisodeIndex 换流式 url 与字幕
      // （绝不用本地 path；合集连播下 index 是合集位置、主机侧恒 0，见 BUG-3804）。
      final String loadEp = videoAst.bodyCode('_loadRemoteStream');
      expect(
        loadEp.contains('remoteVideoStreamUrls(') &&
            loadEp.contains('episodeIndex: streamEpisodeIndex'),
        isTrue,
        reason: 'remote episode load must request stream by episodeIndex',
      );
      // 字幕经后端的字幕来源端点按这一程的身份取（host 集序号 = identity.hostEpisodeIndex，
      // 与取流的 streamEpisodeIndex 同一来源；见 video_subtitle_source_provider_test）。
      expect(
        RegExp(r'\.downloadDefaultSubtitle\(\s*identity,').hasMatch(loadEp),
        isTrue,
        reason: 'remote episode subtitle must also be fetched by this episode',
      );
      // _switchEpisode 远端分支接通 _openRemoteEpisode。
      final String switchRemote = videoAst.bodyCode(
        '_switchRemoteEpisodeInPage',
      );
      expect(
        switchRemote.contains(
          '_openRemoteEpisode(remote, index, startIntent: intent, exit: exit)',
        ),
        isTrue,
        reason: 'episode switch must route remote videos to _openRemoteEpisode',
      );
    },
  );

  // 2026-10-25 库页改版：封面不再画角标，集数挪到封面下的元信息行（ShelfCardMeta）。
  test('remote card meta line shows the episode count when isPlaylist', () {
    final String code = compactCode(homeSrc);
    // 实参尾逗号随 dart format 折行与否出现 / 消失，不作为守卫前提。
    expect(
      RegExp(
        r'if\(video\.isPlaylist\)video\.currentEpisode\.isPlaylistEpisode\|\|video\.positionMs>0'
        r'\?t\.video_home_continue_episode_number\(n:video\.currentEpisode\.value\+1,?\)'
        r':t\.video_playlist_episodes\(count:video\.episodes\.length,?\)',
      ).hasMatch(code),
      isTrue,
      reason:
          'remote playlist card must show the episode count in its meta line',
    );
  });
}
