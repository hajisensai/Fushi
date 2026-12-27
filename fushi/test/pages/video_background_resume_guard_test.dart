// tests-for-changes: fushi/lib/**

import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart' show Statement;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/video_fushi_page.dart';

import '../helpers/dart_decl_ast.dart';
import '../helpers/source_corpus.dart';
import '../helpers/source_guard.dart';
import 'video_lifecycle_source.dart';

/// 窗口模式与全屏路由各自构造 media_kit [Video] 的文件（两处都得显式声明生命周期策略）。
const Map<String, String> kVideoConstructionSites = <String, String>{
  'lib/src/pages/implementations/video_fushi/layout.part.dart': '窗口模式',
  'lib/src/pages/implementations/video_fushi/fullscreen.part.dart': '全屏路由',
  'lib/src/pages/implementations/video_fushi/subtitle.part.dart': '字幕工作台活画面',
  // 歌词页 MV 背景：控制器自己按 App 生命周期停画面、回前台按音频位置重新对齐。
  'lib/src/pages/implementations/music/music_lyrics_mv_backdrop.dart':
      '歌词页 MV 背景',
};

/// 没有页面级生命周期接管、直接用 media_kit 自带那套的 [Video] 构造点：必须显式写成
/// **对称**的 `pause…: true` + `resume…: true`（进后台暂停、回前台续播被它停的），
/// 不能停在「暂停了不恢复」的默认值上（BUG-2544 同一个坑）。
const Map<String, String> kSelfManagedVideoConstructionSites = <String, String>{
  'lib/src/pages/implementations/feedback/feedback_dev_video_page.dart':
      '反馈处理台视频预览',
  'lib/src/pages/implementations/srs/srs_card_video_clip.dart': '复习卡面视频片段',
  'lib/src/pages/implementations/music/music_mv_page.dart': '音乐 MV 页',
};

/// media_kit vendored fork 里 `Video` 的定义（默认值就长在这儿）。
const String kMediaKitVideoPath =
    '../third_party/media_kit_video/lib/src/video/video_texture.dart';

/// BUG-2544：视频切到后台被暂停后，回前台不自动续播（用户：「视频切屏会暂停，切回来没续上」）。
///
/// 根因是一条**不对称**的链：vendored media_kit 的 `Video` 默认
/// `pauseUponEnteringBackgroundMode: true` + `resumeUponEnteringForegroundMode: false`，
/// 于是它在 `paused`/`detached` 把正在播的视频停掉、把「暂停前在播」记进自己的私有字段，
/// 回前台那一支却被默认 false 整个跳过；而本页的 `resumed` 分支按「真后台不暂停播放」
/// 的旧假设写成，只重启计时器 / 刷解码链 / 收焦点，既不 play 也读不到那个私有字段。
/// 两边各自自洽，合起来就是「停了没人管」。
///
/// 修复是把这套策略从第三方收归页面（两处 `Video` 显式关掉自带的那套），故这里测两层：
/// 纯判据真值表 + 接线守卫。media_kit/libmpv 在测试宿主起不来，视频页没法 headless
/// widget 测（与 `video_resume_decode_refresh_guard_test.dart` 同一理由）；行为级证据由
/// `integration_test/video_background_resume_test.dart` 在真 app + 真 libmpv 上出。
void main() {
  group('shouldPauseForBackground', () {
    test('正在播 + 真播放器 → 进后台暂停', () {
      expect(
        VideoFushiPage.shouldPauseForBackground(
          isPlaying: true,
          hasNativePlayer: true,
        ),
        isTrue,
      );
    });

    test('进后台前本就暂停 → 不接管', () {
      // 这一条同时决定「回来要不要续播」：用户自己按了暂停再切走的，回来必须仍是
      // 暂停。不置标记是唯一的实现方式——反过来（无条件置位 + 回来判当前播放态）在
      // 后台期间无从区分「我们停的」和「用户停的」。
      expect(
        VideoFushiPage.shouldPauseForBackground(
          isPlaying: false,
          hasNativePlayer: true,
        ),
        isFalse,
      );
    });

    test('网页播放器（无真 Player）→ 不接管', () {
      // WebView2 里由站点自己播：pause/play 都是 no-op，接管只会记下一个永远兑现
      // 不了的标记。见 [VideoPlayerController.hasNativePlayer]。
      expect(
        VideoFushiPage.shouldPauseForBackground(
          isPlaying: true,
          hasNativePlayer: false,
        ),
        isFalse,
      );
    });

    test('两条都不成立 → 不接管', () {
      expect(
        VideoFushiPage.shouldPauseForBackground(
          isPlaying: false,
          hasNativePlayer: false,
        ),
        isFalse,
      );
    });
  });

  // 续播判据（是我们停的才续、查词 / 选词光标还按着不续、账不攒到下一次）是
  // [PlaybackHoldSet] 的行为，用例在 test/media/playback/playback_hold_set_test.dart。

  group('BUG-2544 接线契约', () {
    final VideoLifecycleSource page = VideoLifecycleSource();

    test('只有 paused 暂停播放，hidden 不暂停', () {
      const String guardedPause =
          'if (state == AppLifecycleState.paused) _pauseForBackground();';
      expect(
        page
            .branch('paused')
            .any((Statement s) => sameCode(s.toSource(), guardedPause)),
        isTrue,
      );
      // 桌面最小化只到 hidden。共用分支时也不允许多一条无条件暂停。
      for (final Statement s in page.branch('hidden')) {
        if (!sameCode(s.toSource(), guardedPause)) {
          expect(callsNamed(s, '_pauseForBackground'), isEmpty);
        }
      }
    });

    test('resumed 分支续播，且排在解码链刷新之后', () {
      final List<Statement> resumed = page.branch('resumed');
      int indexOfCall(String name) => resumed.indexWhere(
        (Statement s) => sameCode(s.toSource(), '$name();'),
      );
      final int refresh = indexOfCall('_refreshDecodeAfterResumeIfNeeded');
      final int resume = indexOfCall('_resumeAfterBackgroundIfNeeded');
      expect(refresh, isNonNegative);
      expect(
        resume,
        greaterThan(refresh),
        reason: '先刷新参考帧再续播，避免灰屏（BUG-1863、BUG-2544）',
      );
    });

    test('后台这一份持有无条件放手，不会攒到下一次 resume', () {
      expect(
        sameCode(
          page.body('_resumeAfterBackgroundIfNeeded').toSource(),
          '{ _playbackHolds.release(PlaybackHoldReason.background); }',
        ),
        isTrue,
      );
    });

    test('判据不在页面里被重新实现一遍', () {
      final String pause = page.body('_pauseForBackground').toSource();
      expect(pause, contains('VideoFushiPage.shouldPauseForBackground('));
      expect(
        pause,
        contains(
          '_playbackHolds.acquire(PlaybackHoldReason.background, pause: true)',
        ),
      );
    });
  });

  group('BUG-2544 media_kit 生命周期参数', () {
    /// 匹配 media_kit `Video(` 构造（排除 `VideoController(` / `VideoState(` 等同前缀名）。
    final RegExp videoCtor = RegExp(r'(?<![A-Za-z0-9_$])Video\(');

    test('每一个 Video 构造点都显式声明了后台暂停策略', () {
      // 正向枚举而非只查已知两处：新增构造点（再开一个全屏/画中画路由之类）不写这个
      // 参数就会悄悄退回「后台暂停、回来不续」的构造器默认值，本条即为此而设。
      final List<String> sites = <String>[];
      final List<String> missing = <String>[];
      // 生成文件不归这类守卫管（Slang 的 strings.g.dart 里恰好有个同名 getter），语料默认不收。
      for (final SourceFile entity in dartSourcesUnder('lib')) {
        final String path = entity.path;
        final String raw = entity.text;
        // 先廉价子串预筛再掩码：lib/ 上千个文件，全量掩码要一分钟。
        if (!raw.contains('Video(')) continue;
        // 只看真正拿得到 media_kit `Video` 的文件：直接 import 的，或视频页的 part
        // （part 自己不写 import，符号来自主壳）。
        final bool importsMediaKit = raw.contains('media_kit_video');
        final bool isVideoPagePart = path.startsWith(
          'lib/src/pages/implementations/video_fushi/',
        );
        if (!importsMediaKit && !isVideoPagePart) continue;
        final String text = maskCommentsAndScriptLines(
          raw.replaceAll('\r\n', '\n'),
        );
        if (!videoCtor.hasMatch(text)) continue;
        sites.add(path);
        if (!text.contains('pauseUponEnteringBackgroundMode:')) {
          missing.add(path);
        }
      }
      expect(sites, isNotEmpty, reason: '一个 Video 构造点都没扫到，扫描逻辑失效了');
      expect(
        missing,
        isEmpty,
        reason:
            '这些 Video 构造点没显式声明 pauseUponEnteringBackgroundMode，'
            '会退回 media_kit「后台暂停、回前台不恢复」的默认值（BUG-2544）：$missing',
      );
      expect(
        sites.toSet(),
        <String>{
          ...kVideoConstructionSites.keys,
          ...kSelfManagedVideoConstructionSites.keys,
        },
        reason:
            'Video 构造点集合变了。新增的那处要先确认生命周期策略：由页面接管的登记进 '
            'kVideoConstructionSites，用 media_kit 对称策略的登记进 '
            'kSelfManagedVideoConstructionSites（BUG-2544）',
      );
    });

    for (final MapEntry<String, String> site
        in kVideoConstructionSites.entries) {
      test('${site.value}的 Video 关掉了 media_kit 自带的后台暂停', () {
        final String text = maskCommentsAndScriptLines(
          File(site.key).readAsStringSync().replaceAll('\r\n', '\n'),
        );
        expect(
          text.contains('pauseUponEnteringBackgroundMode: false'),
          isTrue,
          reason: '生命周期暂停/续播由页面接管，自带的那套要整个关掉（BUG-2544）',
        );
      });
    }

    for (final MapEntry<String, String> site
        in kSelfManagedVideoConstructionSites.entries) {
      test('${site.value}的 Video 用 media_kit 对称的后台暂停 / 回前台续播', () {
        final String text = maskCommentsAndScriptLines(
          File(site.key).readAsStringSync().replaceAll('\r\n', '\n'),
        );
        expect(
          text.contains('pauseUponEnteringBackgroundMode: true'),
          isTrue,
          reason: '没有页面级接管时进后台要由 media_kit 暂停（BUG-2544）',
        );
        expect(
          text.contains('resumeUponEnteringForegroundMode: true'),
          isTrue,
          reason: '暂停了就要在回前台时续上，否则就是「切屏暂停、切回来没续上」（BUG-2544）',
        );
      });
    }

    test('vendored media_kit 的默认值仍是「暂停了不恢复」', () {
      // 这条不是要求上游改，而是钉住「为什么必须显式传」的前提：哪天 vendor 升级把
      // 默认值改成对称的，这里会红，提醒回来复核页面接管是否还有必要。
      final File file = File(kMediaKitVideoPath);
      expect(file.existsSync(), isTrue, reason: 'missing $kMediaKitVideoPath');
      final String text = maskCommentsAndScriptLines(
        file.readAsStringSync().replaceAll('\r\n', '\n'),
      );
      expect(
        text.contains('this.pauseUponEnteringBackgroundMode = true'),
        isTrue,
        reason: '默认仍是「进后台暂停」',
      );
      expect(
        text.contains('this.resumeUponEnteringForegroundMode = false'),
        isTrue,
        reason: '默认仍是「回前台不恢复」——BUG-2544 的不对称就出在这里',
      );
    });
  });
}
