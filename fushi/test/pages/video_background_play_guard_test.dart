import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart' show Expression, StringLiteral;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/video_player_controller.dart';
import 'package:fushi/src/pages/implementations/video_fushi_page.dart';

import '../helpers/dart_decl_ast.dart'
    show DartSource, callsNamed, namedArgumentOf, stringValue;
import '../helpers/pref_defaults.dart';
import '../helpers/source_guard.dart';
import 'video_fushi_page_source_corpus.dart';

/// vendored media_kit_video 的三份 `VideoOutput.swift`（iOS 实际编译的是
/// `ios/Classes/plugin/common`，另两份保持逐字节一致）。
const List<String> kVideoOutputSwiftCopies = <String>[
  '../third_party/media_kit_video/ios/Classes/plugin/common/VideoOutput.swift',
  '../third_party/media_kit_video/common/darwin/Classes/plugin/VideoOutput.swift',
  '../third_party/media_kit_video/macos/Classes/plugin/common/VideoOutput.swift',
];

const String kControllerPath =
    'lib/src/media/video/video_player_controller.dart';

/// 拍板台 42UUu_kcwD：视频设置「后台继续播放声音」（默认关）。
///
/// 开着时手机 / 平板进真后台（`paused`）不暂停，只把视频轨挂起（`vid=no`），回前台
/// 还原；关着时维持 BUG-2544 的「进后台暂停、回前台续播」。iOS 不许 app 进后台后再
/// 提交 OpenGL ES 命令，vendored `VideoOutput.swift` 另有一道原生闸。
///
/// media_kit/libmpv 在测试宿主起不来（与 `video_background_resume_guard_test.dart`
/// 同一理由），这里测纯判据真值表 + 接线 / 原生补丁的源码守卫。
void main() {
  group('shouldKeepAudioInBackground', () {
    test('开关开 + 移动端 → 后台继续放声音', () {
      expect(
        VideoFushiPage.shouldKeepAudioInBackground(
          backgroundPlayEnabled: true,
          isMobile: true,
        ),
        isTrue,
      );
    });

    test('开关关（默认）→ 照 BUG-2544 暂停', () {
      expect(
        VideoFushiPage.shouldKeepAudioInBackground(
          backgroundPlayEnabled: false,
          isMobile: true,
        ),
        isFalse,
      );
    });

    test('桌面 → 不受开关影响', () {
      expect(
        VideoFushiPage.shouldKeepAudioInBackground(
          backgroundPlayEnabled: true,
          isMobile: false,
        ),
        isFalse,
      );
      expect(
        VideoFushiPage.shouldKeepAudioInBackground(
          backgroundPlayEnabled: false,
          isMobile: false,
        ),
        isFalse,
      );
    });
  });

  group('backgroundVideoRestoreTarget', () {
    test('同一部 → 还原挂起前的轨号', () {
      expect(
        VideoPlayerController.backgroundVideoRestoreTarget(
          suspendedVid: '2',
          sameLoad: true,
        ),
        '2',
      );
      expect(
        VideoPlayerController.backgroundVideoRestoreTarget(
          suspendedVid: 'auto',
          sameLoad: true,
        ),
        'auto',
      );
    });

    test('挂起前本就没有视频轨 → 不动', () {
      expect(
        VideoPlayerController.backgroundVideoRestoreTarget(
          suspendedVid: 'no',
          sameLoad: true,
        ),
        isNull,
      );
    });

    test('后台期间换了片 → auto（旧轨号对新片无意义）', () {
      expect(
        VideoPlayerController.backgroundVideoRestoreTarget(
          suspendedVid: '2',
          sameLoad: false,
        ),
        'auto',
      );
      expect(
        VideoPlayerController.backgroundVideoRestoreTarget(
          suspendedVid: 'no',
          sameLoad: false,
        ),
        'auto',
      );
    });
  });

  group('页面接线', () {
    final String src = readVideoFushiSource();
    final String code = maskCommentsAndScriptLines(src);
    final DartSource ast = DartSource.files(videoFushiPageFiles());
    final String lifecycleCode = ast.bodyCode(
      'didChangeAppLifecycleState',
      owner: '_VideoFushiPageState',
    );

    test('开着开关时挂起视频轨而不是暂停，且不置续播标记', () {
      final String body = ast.bodyCode(
        '_pauseForBackground',
        owner: '_VideoFushiPageState',
      );
      final int takeover = body.indexOf(
        'VideoFushiPage.shouldPauseForBackground(',
      );
      final int keep = body.indexOf(
        'VideoFushiPage.shouldKeepAudioInBackground(',
      );
      final int suspend = body.indexOf('suspendVideoForBackground()');
      final int mark = body.indexOf(
        '_playbackHolds.acquire(PlaybackHoldReason.background, pause: true)',
      );
      expect(takeover, greaterThanOrEqualTo(0));
      // 只有「正在播」才谈得上后台继续放；用户自己暂停后切走的仍是暂停。
      expect(keep, greaterThan(takeover), reason: '先判是否接管，再判后台放声音');
      expect(suspend, greaterThan(keep));
      expect(body.contains('appModel.prefsRepo.videoBackgroundPlay'), isTrue);
      // 挂起分支必须在按住播放之前 return，否则回前台会被当成「我们停的」再 play。
      expect(mark, greaterThan(suspend));
      final int returnAfterSuspend = body.indexOf('return;', suspend);
      expect(returnAfterSuspend > suspend && returnAfterSuspend < mark, isTrue);
    });

    test('制卡试听借着播放头时切后台：不带进后台，停下试听且不欠续播', () {
      final String body = ast.bodyCode(
        '_pauseForBackground',
        owner: '_VideoFushiPageState',
      );
      expect(body.contains('!controller.isRangePreviewing &&'), isTrue);
      expect(
        code.contains('stopBorrowed: _playbackHoldTarget.stopPreview'),
        isTrue,
      );
    });

    test('回前台先还原视频轨，再刷解码链', () {
      final String body = switchCaseBody(
        lifecycleCode,
        'case AppLifecycleState.resumed:',
        nextLabels: const <String>['case AppLifecycleState.detached:'],
      );
      final int restore = body.indexOf('resumeVideoAfterBackground()');
      final int refresh = body.indexOf('_refreshDecodeAfterResumeIfNeeded()');
      expect(restore, greaterThanOrEqualTo(0), reason: '挂起的视频轨必须在回前台还原');
      expect(refresh, greaterThan(restore), reason: '轨还关着时原地 seek 重建不了画面');
    });

    test('挂起只在 paused 触发（hidden 不碰）', () {
      final String body = switchCaseBody(
        lifecycleCode,
        'case AppLifecycleState.paused:',
        nextLabels: const <String>['case AppLifecycleState.resumed:'],
      );
      expect(body.contains('suspendVideoForBackground'), isFalse);
      expect(
        body.contains(
          'if (state == AppLifecycleState.paused) _pauseForBackground();',
        ),
        isTrue,
      );
    });

    test('后台放声音时挂进系统媒体会话，回前台让出（拍板台 42UUu_kcwD-media）', () {
      final String pauseBody = ast.bodyCode(
        '_pauseForBackground',
        owner: '_VideoFushiPageState',
      );
      final int suspend = pauseBody.indexOf('suspendVideoForBackground()');
      final int enter = pauseBody.indexOf('_enterBackgroundAudio(controller)');
      final int mark = pauseBody.indexOf(
        '_playbackHolds.acquire(PlaybackHoldReason.background, pause: true)',
      );
      expect(enter, greaterThan(suspend));
      expect(mark, greaterThan(enter), reason: '只在后台放声音分支里认领会话');
      final String resumed = switchCaseBody(
        lifecycleCode,
        'case AppLifecycleState.resumed:',
        nextLabels: const <String>['case AppLifecycleState.detached:'],
      );
      final int leave = resumed.indexOf('_leaveBackgroundAudio()');
      final int restart = resumed.indexOf('_watchTracker?.start()');
      expect(leave, greaterThanOrEqualTo(0));
      expect(restart, greaterThan(leave), reason: '先恢复前台口径再续表');
      final String enterBody = ast.bodyCode(
        '_enterBackgroundAudio',
        owner: '_VideoFushiPageState',
      );
      expect(enterBody.contains('MediaSessionOwner.video'), isTrue);
      expect(enterBody.contains('countSubtitleChars = false'), isTrue);
      expect(enterBody.contains('setLifecycleStopped(false)'), isTrue);
      expect(code.contains('_backgroundMediaSession?.dispose()'), isTrue);
    });

    test('判据不在页面里另写一份', () {
      expect(
        code.contains('VideoFushiPage.shouldKeepAudioInBackground('),
        isTrue,
      );
    });
  });

  group('控制器', () {
    final DartSource controllerAst = DartSource.file(kControllerPath);

    test('还原时挂起标记在第一个 return 之前无条件清掉', () {
      final String body = controllerAst.bodyCode(
        'resumeVideoAfterBackground',
        owner: 'VideoPlayerController',
      );
      final int clear = body.indexOf('_backgroundVideoSuspend = null');
      expect(clear, greaterThanOrEqualTo(0));
      expect(body.indexOf('return'), greaterThan(clear));
      expect(body.contains('backgroundVideoRestoreTarget('), isTrue);
    });

    test('挂起把 vid 设成 no', () {
      final String body = controllerAst.bodyCode(
        'suspendVideoForBackground',
        owner: 'VideoPlayerController',
      );
      expect(body.contains("setProperty('vid', 'no')"), isTrue);
    });
  });

  group('设置项', () {
    test('视频设置里有开关，默认关、只在移动端显示', () {
      final DartSource schemaAst = DartSource.file(
        'lib/src/settings/settings_schema_video.dart',
      );
      final List<Expression> matches =
          callsNamed(schemaAst.unit, 'SettingsSwitchItem').where((
            Expression call,
          ) {
            final Expression? id = namedArgumentOf(call, 'id');
            // 声明模板（`_videoMpvSwitchItem` 一类）里的 id 是形参，不是这里要找的。
            return id is StringLiteral &&
                stringValue(id) == 'video.playback.background_play';
          }).toList();
      expect(matches, hasLength(1));
      final String item = schemaAst.code(matches.single);
      expect(item.contains('visible: (_) => isMobilePlatform'), isTrue);
      expect(item.contains('defaultValue: false'), isTrue);
      expect(item.contains('setVideoBackgroundPlay('), isTrue);
      expect(emptyPrefsView().videoBackgroundPlay, isFalse);
    });
  });

  group('vendored VideoOutput.swift：iOS 后台不碰 GPU', () {
    test('三份拷贝逐字节一致', () {
      final List<String> texts = kVideoOutputSwiftCopies
          .map((String p) => File(p).readAsStringSync())
          .toList();
      for (final String t in texts.skip(1)) {
        expect(t, texts.first);
      }
    });

    final String swift = File(
      kVideoOutputSwiftCopies.first,
    ).readAsStringSync().replaceAll('\r\n', '\n');

    test('进后台的通知把 GL 工作挂起，回前台恢复并补画', () {
      final int enter = anchorIndex(
        swift,
        'UIApplication.didEnterBackgroundNotification',
      );
      final int fore = anchorIndex(
        swift,
        'UIApplication.willEnterForegroundNotification',
      );
      expect(fore, greaterThan(enter));
      final String enterBody = balancedBlockFrom(swift, enter, what: 'enter');
      final String foreBody = balancedBlockFrom(swift, fore, what: 'fore');
      expect(enterBody.contains('that.gpuSuspended = true'), isTrue);
      expect(foreBody.contains('that.gpuSuspended = false'), isTrue);
      expect(foreBody.contains('that.updateCallback()'), isTrue);
    });

    test('resize / render 都包在 beginGpuWork…endGpuWork 里，且锁内不跳主线程', () {
      final String body = methodBody(swift, 'private func _updateCallback() {');
      for (final String call in <String>[
        'texture.resize(size)',
        'texture.render(size)',
      ]) {
        final int at = body.indexOf(call);
        expect(at, greaterThanOrEqualTo(0), reason: call);
        final int begin = body.lastIndexOf('beginGpuWork()', at);
        final int finish = body.indexOf('endGpuWork()', at);
        expect(begin, greaterThanOrEqualTo(0), reason: '$call 前要 beginGpuWork');
        expect(finish, greaterThan(at), reason: '$call 后要 endGpuWork');
        // 锁跨过 DispatchQueue.main.sync 会与主线程通知里的拿锁互等。
        final int mainSync = body.indexOf('DispatchQueue.main.sync', begin);
        expect(
          mainSync < 0 || mainSync > finish,
          isTrue,
          reason: '$call 的 GPU 锁区间内不能跳主线程',
        );
      }
    });
  });
}
