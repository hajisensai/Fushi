import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../pages/video_fushi_page_source_corpus.dart';
import '../../helpers/source_guard.dart' show compactCode;
import '../../helpers/source_guard.dart' as sg;

/// TODO-451 guard: video volume is remembered per title / per series.
///
/// media_kit Player cannot be constructed in the host unit-test environment, so
/// this locks the persistence wiring at source level. Behavior covered here:
/// - inside a playlist collection the key is the series key (cehHSgF04K: since
///   unified collections Phase 3 every episode is its own bookUid, so the old
///   video_volume_<bookUid> key silently became per-episode); single videos keep
///   video_volume_<bookUid>; reads fall back to the per-title key;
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
            'String get _volumePrefKey => videoVolumeWriteKey('
            'bookUid: _activeBookUid, '
            'collectionId: widget.playlistCollectionId)',
          ),
        ),
        reason:
            'volume belongs to the series (collection) or the current title, '
            'including a disc-selected MPLS',
      );
      expect(
        _flat(page),
        contains(
          _flat(
            'String get _activeBookUid => _discBookUid ?? _webEpisodeBookUid ?? widget.bookUid;',
          ),
        ),
        reason:
            'ordinary local and remote videos retain their existing bookUid key',
      );
      expect(
        _flat(page),
        contains('_discBookUid=selected.bookUid;'),
        reason: 'disc volume keys must use the selected library row identity',
      );
      final String keyRegion = region(
        page,
        'String get _volumePrefKey',
        'double _readPersistedVolume',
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
      final String read = methodBody(page, 'double _readPersistedVolume()');
      // dart format 的 tall style 会把这个调用拆成多行并补尾随逗号，逐字
      // contains 会假红（接线没动）。归一化后钉调用形态本身。
      expect(
        _flat(read),
        contains(
          _flat(
            'videoVolumeReadKeys(bookUid: _activeBookUid, '
            'collectionId: widget.playlistCollectionId)',
          ),
        ),
        reason: 'series key first, then the per-title key (pre-fix values)',
      );
      expect(_flat(read), contains(_flat('?? 100.0')));
      // 上限随 mpv 配置的「音量上限」（W-qZRr3lwK：100 / 150 / 200）。
      expect(_flat(read), contains(_flat('.volumeMax.toDouble()')));
      expect(_flat(read), contains(_flat('clamp(0.0, max)')));
    });

    test('local and remote init read volume before loading media', () {
      // 窗口按花括号配对取（[sg.methodBody]）：H2 起 _init 只开一程再交给
      // _initVideo(session)，固定的「_init 到 _initRemote」字符窗口里已经没有加载调用了。
      int firstCall(String body, String name) =>
          sg
              .identifierCall(name, allowNamedConstructor: false)
              .firstMatch(sg.maskCommentsAndStrings(body))
              ?.start ??
          -1;
      const String volumeRead = '_playbackVolume = _readPersistedVolume()';

      // 统一合集 Phase 3：单视频与播放列表某一集都照 _loadSingle 加载（每集是独立
      // VideoBooks 行）；蓝光菜单档直接 _applyLoad。两条都必须先读到持久化音量。
      final String localInit = sg.maskComments(
        sg.methodBody(page, 'Future<void> _initVideo('),
      );
      final int localRead = localInit.indexOf(volumeRead);
      expect(localRead, isNonNegative);
      for (final String load in <String>['_loadSingle', '_applyLoad']) {
        final int at = firstCall(localInit, load);
        expect(at, isNonNegative, reason: '_initVideo 应经 $load 起播');
        expect(
          localRead,
          lessThan(at),
          reason: 'single-video / playlist-episode load must see volume first',
        );
      }

      final String remoteInit = sg.maskComments(
        sg.methodBody(page, 'Future<void> _initRemote()'),
      );
      final int remoteRead = remoteInit.indexOf(volumeRead);
      final int remoteLoad = firstCall(remoteInit, '_openRemoteEpisode');
      expect(remoteRead, isNonNegative);
      expect(
        remoteLoad,
        isNonNegative,
        reason: '_initRemote 应经 _openRemoteEpisode 起播',
      );
      expect(
        remoteRead,
        lessThan(remoteLoad),
        reason: 'remote load must also apply the saved bookUid volume',
      );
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
      expect(flush, contains('appModel.prefsRepo.setPref('));
      expect(flush, contains('_volumePrefKey'));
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
