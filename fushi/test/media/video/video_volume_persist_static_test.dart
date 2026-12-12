import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart'
    show
        AstNode,
        AwaitExpression,
        Block,
        CompilationUnit,
        ExpressionStatement,
        FunctionBody,
        MethodDeclaration,
        MethodInvocation;
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/control_dependence_scan.dart';
import '../../pages/video_fushi_page_source_corpus.dart';
import '../../helpers/source_guard.dart' show compactCode;

/// TODO-451 guard: video volume is remembered per title / per series.
///
/// media_kit Player cannot be constructed in the host unit-test environment, so
/// this locks the persistence wiring at source level. Behavior covered here:
/// - inside a playlist collection the value is the series value (cehHSgF04K: since
///   unified collections Phase 3 every episode is its own bookUid, so a per-title
///   value silently became per-episode); single videos keep a per-title value;
///   reads fall back to the per-title value. Since F5b both live in tables
///   (`video_collection_playback_settings` / `video_playback_settings`) behind
///   `VideoPlaybackSettingsStore`;
/// - local and remote loads read the value before controller.load;
/// - controller.load receives and applies initialVolume before open / autoPlay;
/// - real volume changes persist, but temporary M mute does not;
/// - pending writes debounce and flush on lifecycle / dispose / process exit.
/// 源码扫描的归一化：压掉全部空白，并把 tall-style 拆行补出来的尾随逗号
/// 收回去。钉调用形态本身，不钉它当天被 dart format 排成什么样。
String _flat(String v) => compactCode(v).replaceAll(',)', ')');

void main() {
  final File controllerFile = File(
    'lib/src/media/video/video_player_controller.dart',
  );

  late String page;
  late String controller;

  setUpAll(() {
    expect(controllerFile.existsSync(), isTrue);
    page = readVideoFushiSource();
    controller = controllerFile.readAsStringSync();
  });

  String region(String src, String startSig, String endSig) {
    final int start = src.indexOf(startSig);
    expect(start, greaterThanOrEqualTo(0), reason: 'missing $startSig');
    final int end = src.indexOf(endSig, start + startSig.length);
    expect(end, greaterThan(start), reason: 'missing $endSig after $startSig');
    return src.substring(start, end);
  }

  String methodBody(String src, String startSig) {
    final int start = src.indexOf(startSig);
    expect(start, greaterThanOrEqualTo(0), reason: 'missing $startSig');
    final List<int> ends = <int>[
      src.indexOf('\n  String ', start + startSig.length),
      src.indexOf('\n  double ', start + startSig.length),
      src.indexOf('\n  void ', start + startSig.length),
      src.indexOf('\n  Future', start + startSig.length),
      src.indexOf('\n  Widget ', start + startSig.length),
      src.indexOf('\n  Material', start + startSig.length),
      src.indexOf('\n  @override', start + startSig.length),
    ].where((int i) => i > start).toList();
    final int end = ends.isEmpty
        ? src.length
        : ends.reduce((int a, int b) => a < b ? a : b);
    return src.substring(start, end);
  }

  group('preference key and initial read', () {
    test('uses the series key in a collection, never episode-indexed keys', () {
      expect(
        _flat(page),
        contains(
          _flat(
            '_playbackSettings.setVolume(videoUid: _activeBookUid, '
            'collectionId: widget.playlistCollectionId, value: pending)',
          ),
        ),
        reason:
            'volume belongs to the series (collection) or the current title, '
            'including a disc-selected MPLS',
      );
      // 网页档剧集身份经画面来源驱动（BUG-5839：[_VideoPlaybackDriver.episodeBookUid]）
      // 给出：本机播放器档恒为 null（落回 widget.bookUid），网页档是那一集落成的书。
      expect(
        _flat(page),
        contains(
          _flat(
            'String get _activeBookUid => _discBookUid ?? _driver.episodeBookUid ?? widget.bookUid;',
          ),
        ),
        reason:
            'ordinary local and remote videos retain their existing bookUid key',
      );
      expect(
        _flat(page),
        contains(_flat('String? get episodeBookUid => null;')),
        reason: 'the local-player driver never overrides the title identity',
      );
      expect(
        _flat(page),
        contains(_flat('String? get episodeBookUid => _webEpisodeBookUid;')),
        reason: 'the web driver keys volume by the episode book it landed on',
      );
      expect(
        _flat(page),
        contains('_discBookUid=selected.bookUid;'),
        reason: 'disc volume keys must use the selected library row identity',
      );
      final String keyRegion = methodBody(
        page,
        'Future<double> _readPersistedVolume() async',
      );
      expect(
        keyRegion,
        isNot(contains('_currentEpisode')),
        reason: 'playlist episodes must share one volume value',
      );
      expect(
        keyRegion,
        isNot(contains('positionMs')),
        reason: 'volume key must not use per-episode progress data',
      );
    });

    test('default is 100 and persisted values clamp to the volume limit', () {
      expect(
        page,
        contains('double _playbackVolume = 100.0'),
        reason: 'new videos default to 100 volume',
      );
      final String read = methodBody(
        page,
        'Future<double> _readPersistedVolume() async',
      );
      // dart format 的 tall style 会把这个调用拆成多行并补尾随逗号，逐字
      // contains 会假红（接线没动）。归一化后钉调用形态本身。
      expect(
        _flat(read),
        contains(
          _flat(
            '_playbackSettings.volume(videoUid: _activeBookUid, '
            'collectionId: widget.playlistCollectionId)',
          ),
        ),
        reason: 'series value first, then the per-title value',
      );
      expect(_flat(read), contains(_flat('?? 100.0')));
      // 上限随 mpv 配置的「音量上限」（W-qZRr3lwK：100 / 150 / 200）。
      expect(_flat(read), contains(_flat('.volumeMax.toDouble()')));
      expect(_flat(read), contains(_flat('clamp(0.0, max)')));
    });

    test('every playback start entry restores per-title prefs through the '
        'single read entry before loading media', () {
      // BUG-5755：远端光盘（_initRemoteDisc）起播不读按 bookUid 记的音量 / 倍速。
      // 根因是四个起播入口各抄一段读取、各漏一块；现在只有一个读取入口
      // `_restorePagePlaybackPreferences()`，按 AST 钉两条：
      // ① `_readPersistedVolume` / `_readPersistedSpeed` 只在这个入口里调（不许再抄一份）；
      // ② 起播入口（`_initVideo` 及它分流出去的每个 `_init*`，加网页的 `_initWebSource`）
      //    里每一处起播调用之前，都有一句支配它的读取入口调用（同一个块里、排在前面）。
      const String restoreName = '_restorePagePlaybackPreferences';
      final List<String> files = videoFushiPageFiles();
      final List<CompilationUnit> units = <CompilationUnit>[
        for (final String f in files) parseDartUnit(File(f).readAsStringSync()),
      ];
      for (final String read in <String>[
        '_readPersistedVolume',
        '_readPersistedSpeed',
      ]) {
        final List<String> callers = <String>[
          for (final CompilationUnit u in units)
            for (final MethodInvocation m in invocationsNamed(u, read))
              m.thisOrAncestorOfType<MethodDeclaration>()?.name.lexeme ?? '?',
        ];
        expect(callers, <String>[
          restoreName,
        ], reason: '$read 只许在 $restoreName 里调（起播入口共用这一处）');
      }

      FunctionBody bodyOf(String name) {
        final FunctionBody? body = functionBodyInFiles(files, name);
        expect(body, isNotNull, reason: '找不到 $name');
        return body!;
      }

      final FunctionBody initVideo = bodyOf('_initVideo');
      final List<String> entries = <String>[
        '_initVideo',
        for (final MethodInvocation m in invocationsWhere(
          initVideo,
          (String n) => n.startsWith('_init') && n != '_initVideo',
        ))
          m.methodName.name,
        '_initWebSource',
      ];
      expect(
        entries,
        containsAll(<String>['_initRemoteDisc', '_initRemote']),
        reason: '_initVideo 应分流到远端光盘与远端入口',
      );
      const Set<String> loads = <String>{
        '_applyLoad',
        '_loadSingle',
        '_openRemoteEpisode',
        'loadWeb',
      };
      for (final String entry in entries.toSet()) {
        final FunctionBody body = bodyOf(entry);
        final List<MethodInvocation> restores = invocationsNamed(
          body,
          restoreName,
        );
        final List<MethodInvocation> starts = invocationsWhere(
          body,
          loads.contains,
        );
        expect(starts, isNotEmpty, reason: '$entry 应有起播调用');
        for (final MethodInvocation start in starts) {
          final bool dominated = restores.any((MethodInvocation r) {
            // F5b 起读取入口读状态表、是异步的：必须是 `await _restore…();` 这一句
            // （不 await 就和起播赛跑，正是 BUG-5755 那类「起播没读到」），语句是
            // AwaitExpression 的父节点。
            final AstNode? awaited = r.parent;
            final AstNode? statement = awaited is AwaitExpression
                ? awaited.parent
                : null;
            final AstNode? block = statement?.parent;
            return statement is ExpressionStatement &&
                block is Block &&
                statement.end <= start.offset &&
                start.thisOrAncestorMatching(
                      (AstNode n) => identical(n, block),
                    ) !=
                    null;
          });
          expect(
            dominated,
            isTrue,
            reason:
                '$entry 的 ${start.methodName.name} 起播之前必须先 $restoreName()'
                '（同一块里排在前面的一条语句）',
          );
        }
      }
    });
    test(
      '_applyLoad passes initialVolume and syncs display from controller',
      () {
        final String applyLoad = methodBody(page, 'Future<void> _applyLoad({');
        expect(applyLoad, contains('initialVolume: _playbackVolume'));
        expect(
          applyLoad,
          contains('_syncVolumeDisplay(controller.volume)'),
          reason: 'after load, icon / popover display must match actual volume',
        );
      },
    );
  });

  group('controller initialVolume handoff', () {
    test('load accepts initialVolume with default 100', () {
      final String loadSig = region(
        controller,
        'Future<void> load({',
        '}) async {',
      );
      expect(loadSig, contains('double initialVolume = 100.0'));
    });

    test('initialVolume is applied before open, hence before autoPlay', () {
      final String loadBody = methodBody(controller, 'Future<void> load({');
      // BUG-528：open 现随 Media(httpHeaders:) 多行下发，锚点收敛到唯一的 `await player.open(`。
      final int open = loadBody.indexOf('await player.open(');
      final int lastVolume = loadBody.indexOf('_lastVolume = initialVolume');
      final int setVolume = loadBody.indexOf(
        'await player.setVolume(initialVolume)',
      );
      // BUG-344: autoPlay 守卫升级为 _isCurrentLoad 双判据，锚点同步更新。
      final int play = loadBody.indexOf(
        'if (autoPlay && _isCurrentLoad(player, loadToken))',
      );
      expect(open, greaterThanOrEqualTo(0));
      // #3722 video-19：音量与 mpv 配置一起在 open 之前下发（open 后的属性写要排在
      // 加载文件后面，拖慢首帧）；`volume-max` 先于音量。
      final int config = loadBody.indexOf('await applyMpvConfigToPlayer(');
      expect(
        lastVolume,
        allOf(greaterThan(config), lessThan(open)),
        reason: '_lastVolume must reflect the saved value before UI reads it',
      );
      expect(
        setVolume,
        allOf(greaterThan(config), lessThan(open)),
        reason: 'player must receive saved volume before playback starts',
      );
      expect(
        setVolume,
        lessThan(play),
        reason: 'avoid an audible 100 then jump back to saved volume',
      );
    });
  });

  group('real volume changes persist, mute does not', () {
    test('real volume entrypoints use the shared persistence helper', () {
      final String slider = methodBody(
        page,
        'void _setVolumeFromSlider(double value)',
      );
      expect(slider, contains('_applyUserVideoVolume(next)'));

      final String adjust = methodBody(
        page,
        'Future<void> _adjustVolume(double delta) async',
      );
      expect(
        adjust,
        contains('_applyUserVideoVolume(next)'),
        reason: 'keyboard shortcuts and wheel path persist real volume',
      );

      final String mediaKit = methodBody(
        page,
        'void _onMediaKitVolumeChanged(double value)',
      );
      expect(
        mediaKit,
        contains('_applyUserVideoVolume(pct)'),
        reason: 'right-half vertical drag persists real volume',
      );
    });

    test(
      'shared helper updates display, HUD, playback volume, and persistence',
      () {
        final String helper = methodBody(
          page,
          'Future<void> _applyUserVideoVolume(',
        );
        expect(helper, contains('controller.setVolume(clamped)'));
        expect(helper, contains('_playbackVolume = clamped'));
        expect(helper, contains('_syncVolumeDisplay(clamped)'));
        expect(
          helper,
          contains('_showVolumeOsd(clamped)'),
          reason: 'TODO-450 right-side HUD remains display-only feedback',
        );
        expect(helper, contains('_queuePersistVideoVolume(clamped)'));
      },
    );

    test(
      'M mute updates display and HUD without queuing or applying a saved 0',
      () {
        final String mute = methodBody(
          page,
          'Future<void> _toggleMute() async',
        );
        expect(mute, contains('persist: false'));
        expect(mute, contains('applyToController: false'));
        expect(mute, contains('_applyUserVideoVolume('));
        expect(mute, contains('next,'));
        expect(
          mute,
          isNot(contains('_queuePersistVideoVolume')),
          reason: 'temporary M mute must not overwrite saved volume',
        );
      },
    );

    test('real volume 0 is still persisted', () {
      final String helper = methodBody(
        page,
        'Future<void> _applyUserVideoVolume(',
      );
      expect(helper, contains('persist = true'));
      expect(
        helper,
        isNot(contains('clamped > 0')),
        reason: 'explicitly dragging to 0 is a real saved volume',
      );
      expect(
        helper,
        isNot(contains('clamped == 0')),
        reason: '0 must not be filtered out of persistence',
      );
    });
  });

  group('debounce and flush', () {
    test('volume writes debounce, then set the per-book pref', () {
      expect(page, contains('Timer? _volumePersistDebounce'));
      final String queue = methodBody(
        page,
        'void _queuePersistVideoVolume(double volume)',
      );
      expect(
        queue,
        contains('Duration(milliseconds: 350)'),
        reason:
            'trailing debounce should stay within the planned 250 to 500 ms',
      );
      expect(queue, contains('_flushPersistedVideoVolume()'));

      final String flush = methodBody(
        page,
        'Future<void> _flushPersistedVideoVolume() async',
      );
      expect(flush, contains('_playbackSettings.setVolume('));
      expect(flush, contains('collectionId: widget.playlistCollectionId'));
      expect(flush, contains('_pendingVolumePersist'));
    });

    test('pending volume flushes on lifecycle, process exit, and dispose', () {
      final String lifecycle = region(
        page,
        'void didChangeAppLifecycleState(AppLifecycleState state) {',
        'Future<void> _flushAllForProcessExit() async {',
      );
      expect(lifecycle, contains('_flushPersistedVideoVolume()'));

      final String processExit = methodBody(
        page,
        'Future<void> _flushAllForProcessExit() async',
      );
      expect(processExit, contains('await _flushPersistedVideoVolume()'));

      final String dispose = methodBody(page, 'void dispose()');
      expect(dispose, contains('_volumePersistDebounce?.cancel()'));
      expect(dispose, contains('_flushPersistedVideoVolume()'));
    });
  });
}
