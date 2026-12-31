import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart'
    show CompilationUnit, MethodInvocation, SimpleIdentifier;
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart' show DartSource, nodesOf;
import '../helpers/source_guard.dart' as guard;
import 'video_fushi_page_source_corpus.dart' show videoFushiPageFiles;

String _body(String source, String name) {
  final String? body = guard.topLevelFunctionBody(source, name);
  expect(body, isNotNull, reason: 'missing production method $name');
  return guard.compactCode(body!).replaceAll(',)', ')');
}

/// Native media/WebView callbacks cannot be exercised in a headless unit
/// test. Guard their shared persistence boundaries as well as the runtime
/// manga database test in manga_fushi_page_test.dart.
void main() {
  final String video = File(
    'lib/src/pages/implementations/video_fushi_page.dart',
  ).readAsStringSync().replaceAll('\r\n', '\n');
  final String manga = File(
    'lib/src/media/manga/reader/manga_fushi_page.dart',
  ).readAsStringSync().replaceAll('\r\n', '\n');
  // 进度写入 / 学习统计归页面拆出的两个对象（第 4 批拆漫画页 State）。
  final String mangaProgress = File(
    'lib/src/media/manga/reader/page/manga_progress_recorder.dart',
  ).readAsStringSync().replaceAll('\r\n', '\n');
  final String mangaStudy = File(
    'lib/src/media/manga/reader/page/manga_study_session.dart',
  ).readAsStringSync().replaceAll('\r\n', '\n');
  final String episode = File(
    'lib/src/pages/implementations/video_fushi/episode.part.dart',
  ).readAsStringSync().replaceAll('\r\n', '\n');
  final DartSource videoAst = DartSource.files(videoFushiPageFiles());

  test('video persistence and study collection reject review before writing', () {
    // 本页一切断点写入（本地 / 网页档 / 远端流）都经 _recordProgress 这一个出口，
    // 回看拦截只在它开头判一次；远端的「记进度 + 上报」以它返回的戳为准，没写就不报。
    expect(
      _body(video, '_recordProgress'),
      startsWith('{if(_sourceReviewActive)return'),
      reason: 'review must return before any persistence side effect',
    );
    for (final String method in <String>[
      '_recordLocalProgress',
      '_recordAndReportRemoteProgress',
    ]) {
      expect(
        _body(video, method),
        contains('_recordProgress('),
        reason: 'every playback write goes through the single gated exit',
      );
    }
    expect(
      _body(video, '_recordAndReportRemoteProgress'),
      contains('if(nowMs==null)return;'),
      reason: 'nothing recorded (review / gated) means nothing reported',
    );
    expect(
      _body(video, '_ensureWatchTracker'),
      startsWith('{if(_sourceReviewActive||_discLearningBlocked)return;'),
      reason:
          'review and unbound disc menus both reject study collection before creating a tracker',
    );
    // BUG-5020：停止上报在回看中由闸门压住（闸门回看分支只摘会话、停转码，行为见
    // source_review_remote_report_gate_test）；页面这里只能经闸门发，不能绕过它。
    final String stop = _body(video, '_reportRemotePlaybackStopped');
    expect(stop, contains('_remoteReportGate.stop(stopClient,'));
    expect(
      stop,
      isNot(contains('_sourceReviewActive')),
      reason: 'review must reach the gate so it can detach the transcode',
    );
    expect(stop, contains('RemoteVideoPlaybackDetach'));
    expect(stop, isNot(contains('stopRemoteVideoPlayback(')));
    expect(stop, isNot(contains('detachRemoteVideoPlayback(')));
  });

  test(
    'BUG-3490 remote review streams directly; every server report is gated',
    () {
      // 回看远端视频不再要求先下载：起播协商前不得有回看拦截。
      final String loadBody = videoAst.bodyCode(
        '_loadRemoteStream',
        owner: '_VideoFushiPageState',
      );
      // 取流自 gap-remote-4（3bad0d66de）起与开播位置并行发：先用
      // `.remoteVideoStreamUrls(info.id, ...)` 拿 Future、后 await，锚点跟着改。
      final int request = loadBody.indexOf('.remoteVideoStreamUrls(info.id');
      expect(request, greaterThan(0));
      final int localRequiredAt = loadBody.indexOf(
        'card_source_review_local_required',
      );
      expect(localRequiredAt < 0 || localRequiredAt > request, isTrue);
      expect(video, contains('autoPlay: !_sourceReviewActive'));
      // 改服务器进度的四类上报只能经回看闸门发出，页面不得直调 client。
      for (final String direct in <String>[
        'client.putRemoteVideoPosition(',
        '.startRemoteVideoPlayback(',
        '.setRemoteVideoPlaybackPaused(',
        '.stopRemoteVideoPlayback(',
      ]) {
        expect(video, isNot(contains(direct)), reason: direct);
      }
      for (final String gated in <String>[
        '_remoteReportGate.position(',
        '_remoteReportGate.start(',
        '.paused(session, playback.info.id, positionMs, paused: !playing)',
        '_remoteReportGate.stop(',
      ]) {
        // 按去空白比：dart format 会把 `_remoteReportGate\n.start(` 折成链式两行。
        expect(
          guard.compactCode(video),
          contains(guard.compactCode(gated)),
          reason: gated,
        );
      }
      expect(
        video,
        contains(
          'SourceReviewRemoteReportGate(isReview: () => _sourceReviewActive)',
        ),
      );
      // 「从这里继续观看」补发起播，且每次起播只发一次 Start。
      expect(
        videoAst.bodyCode(
          '_playAfterSourceReviewIfReady',
          owner: '_VideoFushiPageState',
        ),
        contains('_startRemotePlaybackSession('),
      );
      final String startBody = videoAst.bodyCode(
        '_startRemotePlaybackSession',
        owner: '_VideoFushiPageState',
      );
      final int startSend = startBody.indexOf('_remoteReportGate');
      expect(startSend, greaterThan(0));
      final int earlyGuard = startBody.indexOf(
        'if (playback.lastReportedPlaying != null) return;',
      );
      expect(earlyGuard >= 0 && earlyGuard < startSend, isTrue);
      // 媒体库在线条目（粘贴链接 / YouTube / 在线视频源剧集）同样直接在线回看：
      // 不再提示先下载，回看中也不进网页播放器（站点播放器会记观看记录）。
      final String initVideoBody = videoAst.bodyCode(
        '_initVideo',
        owner: '_VideoFushiPageState',
      );
      final int streamBook = initVideoBody.indexOf(
        'if (isStreamVideoBook(row))',
      );
      // 网页站分流（原生页网页档）收在 web_source.part.dart 的网页档控制器
      // `_WebVideoPlaybackController.open`，主壳里只剩这一处调用。
      final int webpagePlayer = initVideoBody.indexOf(
        'await web.open(row);',
        streamBook,
      );
      expect(streamBook, greaterThan(0));
      expect(webpagePlayer, greaterThan(streamBook));
      final int branchLocalRequired = initVideoBody.indexOf(
        'card_source_review_local_required',
        streamBook,
      );
      expect(
        branchLocalRequired < 0 || branchLocalRequired > webpagePlayer,
        isTrue,
      );
      // 分流判据按条目的本地路径（受管根解析后）判网页站，与格式无关；第 3 批起
      // videoPath 是 StoredPath，判网页站前先换成本机文本。按去空白比，dart format
      // 怎么折行都不影响。
      final String webGate = guard.compactCode(
        'if (!_sourceReviewActive && shouldOpenInWebVideoPlayer('
        'rootRegistry.localPathOrEmpty(row.videoPath),))',
      );
      final String compactInit = guard.compactCode(initVideoBody);
      final int compactStream = compactInit.indexOf(
        guard.compactCode('if (isStreamVideoBook(row))'),
      );
      final int compactWebOpen = compactInit.indexOf(
        guard.compactCode('await web.open(row);'),
        compactStream,
      );
      final int compactGate = compactInit.indexOf(webGate, compactStream);
      expect(
        compactGate >= compactStream && compactGate < compactWebOpen,
        isTrue,
      );
    },
  );

  test(
    'review completion never advances and manual episode changes keep session',
    () {
      // 播放器 EOF 回调只转调 _handlePlaybackEnded（媒体服务器线路故障转移落地后
      // 的分层，见 video_playlist_auto_advance_guard_static_test）：两道早退闸在
      // _handlePlaybackEnded 开头，先于换线路与普通自动连播。
      expect(
        episode,
        contains('void _handlePlaybackCompleted() => _handlePlaybackEnded('),
        reason: 'the EOF callback must go through _handlePlaybackEnded',
      );
      final String completion = _body(episode, '_handlePlaybackEnded');
      expect(
        completion,
        startsWith(
          '{if(_controller?.isBlurayNavigationSession==true)return;'
          'if(_sourceReviewActive)return;',
        ),
        reason:
            'disc VM and review completion must return before ordinary auto-advance',
      );
      expect(episode, contains('sourceReviewSession: _sourceReviewSession'));
    },
  );

  test('video external navigation never pops a covering dialog', () {
    final String closeBody = videoAst.bodyCode(
      '_closeForExternalNavigation',
      owner: '_VideoFushiPageState',
    );
    final int modalGuard = closeBody.indexOf('if (route == null ||');
    final int pause = closeBody.indexOf('await controller?.pause();');
    final int pop = closeBody.indexOf('navigator.pop();');
    expect(modalGuard, greaterThan(0));
    expect(modalGuard, lessThan(pause));
    final int returnFalse = closeBody.indexOf('return false;', modalGuard);
    expect(returnFalse > modalGuard && returnFalse < pause, isTrue);
    final int isCurrent = closeBody.indexOf(
      'if (!route.isCurrent) return false;',
    );
    expect(isCurrent >= 0 && isCurrent < pop, isTrue);
  });

  test('BUG-2502 continue plays once after the controller is ready', () {
    expect(
      video,
      contains('_reviewContinued = session != null && !session.isReview;'),
    );
    final String notification = videoAst.bodyCode(
      '_onSourceReviewChanged',
      owner: '_VideoFushiPageState',
    );
    expect(notification, contains('_reviewContinued) return;'));
    expect(notification, contains('_sourceReviewPlayPending = true;'));
    expect(notification, contains('_playAfterSourceReviewIfReady();'));

    final String resumeBody = videoAst.bodyCode(
      '_playAfterSourceReviewIfReady',
      owner: '_VideoFushiPageState',
    );
    final int consumed = resumeBody.indexOf(
      '_sourceReviewPlayPending = false;',
    );
    expect(consumed, greaterThan(0));
    final int g1 = resumeBody.indexOf('_sourceReviewActive ||');
    final int g2 = resumeBody.indexOf('!_sourceReviewPlayPending ||');
    final int g3 = resumeBody.indexOf('controller == null');
    expect(g1 >= 0 && g1 < consumed, isTrue);
    expect(g2 >= 0 && g2 < consumed, isTrue);
    expect(g3 >= 0 && g3 < consumed, isTrue);
    final int tracker = resumeBody.indexOf(
      '_ensureWatchTracker(controller,',
      consumed,
    );
    final int play = resumeBody.indexOf(
      'unawaited(controller.play());',
      tracker,
    );
    final int flush = resumeBody.indexOf(
      'unawaited(controller.flushPosition());',
      play,
    );
    expect(tracker, greaterThan(consumed));
    expect(play, greaterThan(tracker));
    expect(flush, greaterThan(play));
    expect(
      _body(video, '_applyLoad'),
      contains(
        '_ensureWatchTracker(controller,title);_playAfterSourceReviewIfReady();',
      ),
      reason:
          'load completion starts study before consuming the pending continue action',
    );
  });

  test(
    'manga review gates positions, chapter state and the reading ledger',
    () {
      // 回看判据只经宿主一处给出，两个对象在各自入口拦。
      expect(manga, contains('bool get progressSuspended => _review.active;'));
      expect(manga, contains('suspended: () => _review.active,'));
      for (final String signature in <String>[
        'Future<void> persist(int page, double fraction) async {',
        'Future<void> saveCurrentChapter() async {',
      ]) {
        expect(
          mangaProgress,
          contains('$signature\n    if (_host.progressSuspended'),
        );
      }
      for (final String signature in <String>[
        'bool arrive(int start, int end) {',
        '    required PreferencesRepository prefs,\n  }) {',
      ]) {
        expect(
          mangaStudy,
          contains('$signature\n    if (_suspended()) return'),
        );
      }
      // 换章归 MangaReaderNavigator（L4 第三轮 2/2）：回看态只在内存里换章，不写书架。
      expect(
        File(
          'lib/src/media/manga/reader/page/manga_reader_navigator.dart',
        ).readAsStringSync(),
        contains(
          '_host.navHostSourceReviewActive\n'
          '          ? entry.copyWith(currentChapterIndex: index)',
        ),
      );
      // 卡片来源定位只在装载链里套用一次（MangaChapterLoader，第 5 批拆漫画页 State）。
      expect(
        File(
          'lib/src/media/manga/reader/page/manga_chapter_loader.dart',
        ).readAsStringSync(),
        contains('chapter.key == sourceReview!.chapterId'),
      );
      // 回看转正常阅读归 MangaSourceReviewController（第 6 批）：先清回看账本再起表。
      expect(
        File(
          'lib/src/media/manga/reader/page/manga_source_review_controller.dart',
        ).readAsStringSync(),
        contains('_study.resetLedger();'),
      );
    },
  );

  test(
    'continuing to watch drops the review banner instead of relabelling it',
    () {
      // A second permanent top bar squeezes the video and contradicts the
      // single-top-bar layout (BUG-102). Continuing means ordinary watching, so
      // the banner must unmount rather than switch to a "watching" label.
      expect(video, contains('when session.isReview)'));
      expect(
        video,
        contains(
          'if (_sourceReviewSession case final SourceReviewSession session',
        ),
      );
      // The banner was the only attach point; without the page taking over, the
      // session could no longer surface its failures after it unmounts.
      expect(video, contains('_sourceReviewSession?.attachContext(context);'));
      // No in-page way back to the clip survives: the Anki source link is it.
      expect(video, isNot(contains('returnToSource')));
    },
  );

  test(
    'BUG-3490 review defers audio / subtitle / delay saves until continue',
    () {
      final String audio = File(
        'lib/src/pages/implementations/video_fushi/audio_track.part.dart',
      ).readAsStringSync().replaceAll('\r\n', '\n');
      final String subtitle = File(
        'lib/src/pages/implementations/video_fushi/subtitle.part.dart',
      ).readAsStringSync().replaceAll('\r\n', '\n');
      final String all = '$video\n$audio\n$subtitle';

      // 暂存出口：回看中只记下保存动作，不写；继续观看时补存。
      expect(
        video,
        contains(') => _reviewDeferredChoiceWrites.save(kind, write);'),
      );
      expect(video, contains('isReview: () => _sourceReviewActive,'));
      expect(
        videoAst.bodyCode(
          '_onSourceReviewChanged',
          owner: '_VideoFushiPageState',
        ),
        contains('unawaited(_flushReviewDeferredChoiceWrites());'),
      );

      // 写偏好 / 同步 host 的底层调用只能出现在暂存闭包里：每个写点所在方法都
      // 必须经 _saveReviewableChoice（_forgetDeletedSubtitleSelection 是清理，例外）。
      for (final ({String owner, String method, String kind}) site
          in <({String owner, String method, String kind})>[
            (
              owner: '_VideoAudioTrack',
              method: '_persistAudioTrackChoice',
              kind: 'audioTrack',
            ),
            (
              owner: '_VideoFushiPageState',
              method: '_setDelayMs',
              kind: 'primaryDelay',
            ),
            (
              owner: '_VideoFushiPageState',
              method: '_setSecondaryDelayMs',
              kind: 'secondaryDelay',
            ),
            // 字幕选择的唯一写出口（H7 第二步：落点是后端给的 VideoSubtitleStore）。
            (
              owner: '_VideoFushiPageState',
              method: '_savePrimarySubtitle',
              kind: 'primarySubtitle',
            ),
            (
              owner: '_VideoFushiPageState',
              method: '_saveSecondarySubtitle',
              kind: 'secondarySubtitle',
            ),
          ]) {
        final String body = videoAst.bodyCode(site.method, owner: site.owner);
        expect(body, contains('_saveReviewableChoice('), reason: site.method);
        expect(
          body,
          contains('_ReviewChoiceKind.${site.kind}'),
          reason: site.method,
        );
      }
      // 各字幕例程只经上面两个出口写选择（_remember* 是它们的不等版）。
      for (final (String method, String exit) in <(String, String)>[
        ('_selectSubtitleSource', '_savePrimarySubtitle('),
        ('_selectSubtitleOff', '_savePrimarySubtitle('),
        ('_applyRemoteSubtitle', '_rememberPrimarySubtitle('),
        ('_clearRemoteSubtitle', '_rememberPrimarySubtitle('),
        ('_selectSecondarySubtitleSource', '_saveSecondarySubtitle('),
        ('_selectSecondarySubtitleOff', '_saveSecondarySubtitle('),
        ('_clearRemoteSecondarySubtitle', '_rememberSecondarySubtitle('),
      ]) {
        final String body = videoAst.bodyCode(method, owner: '_VideoSubtitle');
        expect(body, contains(exit), reason: method);
      }
      // 绕过暂存出口直写存取策略的只剩清理（删档后清回无偏好，见下一条用例）。
      // 按语法树数调用（注释里的同名文本不算）。
      final DartSource reviewSources = DartSource.files(<String>[
        'lib/src/pages/implementations/video_fushi_page.dart',
        'lib/src/pages/implementations/video_fushi/audio_track.part.dart',
        'lib/src/pages/implementations/video_fushi/subtitle.part.dart',
      ]);
      expect(
        <MethodInvocation>[
          for (final CompilationUnit unit in reviewSources.units)
            for (final MethodInvocation call in nodesOf<MethodInvocation>(unit))
              if (const <String>{
                    'savePrimary',
                    'saveSecondary',
                  }.contains(call.methodName.name) &&
                  call.realTarget is SimpleIdentifier &&
                  (call.realTarget! as SimpleIdentifier).name ==
                      '_subtitleStore')
                call,
        ].length,
        1,
      );
      expect(all, isNot(contains('setRemoteSubtitleSource(')));
      expect(all, isNot(contains('stampSecondarySubtitle(')));
      expect(
        all,
        isNot(contains('unawaited(() async {\n      final int nowMs')),
      );
    },
  );

  test('BUG-3490 deleted-subtitle cleanup still runs during review', () {
    final String body = videoAst.bodyCode(
      '_forgetDeletedSubtitleSelection',
      owner: '_VideoSubtitle',
    );
    // 清理不经暂存出口、直接落库，并作废回看中暂存的同种选择。
    expect(body, isNot(contains('_saveReviewableChoice(')));
    expect(body, isNot(contains('_sourceReviewActive')));
    expect(
      body,
      contains(
        '_reviewDeferredChoiceWrites.discard(_ReviewChoiceKind.primarySubtitle);',
      ),
    );
    // 换行与尾逗号归 dart format 管，比对时去掉。
    expect(
      guard.compactCode(body).replaceAll(',)', ')'),
      contains(
        guard.compactCode(
          '_subtitleStore.savePrimary(_progressKeyOf(choice.session), null)',
        ),
      ),
    );
    expect(body, contains('await saved;'));
  });

  test('BUG-3490 library online items mint fingerprint-less links', () {
    final String mining = File(
      'lib/src/pages/implementations/video_fushi/lookup_mining.part.dart',
    ).readAsStringSync().replaceAll('\r\n', '\n');
    final String router = File(
      'lib/src/anki/card_source_router.dart',
    ).readAsStringSync().replaceAll('\r\n', '\n');
    // 本页按库行解析出来的远端（不是调用方交进来的）才是媒体库里的在线条目：判定在
    // 后端上（VideoPlaybackBackend.streamsLibraryEntry，见
    // test/media/video/backend/video_playback_backend_test.dart）。
    expect(mining, contains('_backend.streamsLibraryEntry &&'));
    expect(
      mining,
      contains('CardSourceLink.isContentAddressedVideoUid(sourceUid)'),
    );
    // 本地字节核验只在链接带指纹时做（拍板台 IFCPPprIpT 把它挪到远端回退之前）；
    // 无指纹的在线内容链接跳过本地字节核验。核验收进了 checkLocalCardSourceVideo
    // （行为由 card_source_remote_video_test 覆盖），这里只锁接线没被绕开。
    expect(
      router,
      contains(
        'if (linkFingerprint == null) return CardSourceLocalVideoCheck.verified;',
      ),
    );
    expect(router, contains('linkFingerprint: link.fingerprint,'));
    expect(
      video,
      contains('if (source != null && source.fingerprint != null) {'),
    );
    // 在线合集：链接 uid 已定位成员，链接里的 episodeIndex 不得盖掉它。
    expect(video, contains('((remote.launchStartIndex == null'));
  });
}
