import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 架构重构 H4 的守卫：「seek 落地了没有」只有 [SeekTracker] 一处记账，落地与否只听
/// 播放后端的事件，事件按请求身份对账。
///
/// 守的是**结构**，不是旧名字：再写一套「记一个 seek 目标 / 在途标志，然后按拍数、
/// 时间寿命或位置与目标的距离去猜它落地了没有」——不管叫什么——都会撞上下面某一条：
///
/// 1. 视频播放路径上的文件里，凡名字带 seek / restore / landing 的状态字段与时长 /
///    阈值常量是一张登记清单，新增一个就红（新功能读 `SeekTracker.inFlight` /
///    订阅 `seekSettled` / `framePresented`，不需要自己的 seek 状态）；
/// 2. 同一批文件里对字段做 `--` / `-= 1` 的地方是一张登记清单（现存的都是引用计数），
///    新增一个倒计时就红；
/// 3. [SeekTracker] 的收场口、[SeekBackendEvent] 的构造、[SeekEventSource] 的实现各
///    只在后端文件里出现，页面 / 控制器逻辑不能自己「扮演后端」宣布落地；
/// 4. 对账按请求身份（`identical`），事件里没有可拿来比较的目标毫秒数。
///
/// 原先五套位置猜测（BUG-179 / 378 / 796 / 1288 / 2731 / 3313 / 3488 / 3561 /
/// 4906）：控制器的跳句高亮 16 拍、字幕活动集 16 拍、重开流「推进满 1 秒」、恢复进度
/// 80 拍，内置网页播放页的 9 秒目标寿命；另有暂停 OCR 截帧的退避表、细进度条的 500ms
/// 静默窗、漫画有声的「位置先到目标条目也算落地」。
void main() {
  String read(String path) => File(path).readAsStringSync();
  String norm(String path) => path.replaceAll(r'\', '/');

  /// 视频播放路径：控制器与各后端、播放页及其 part、内置网页播放页、漫画有声驱动。
  List<File> playbackPathFiles() {
    final List<File> files = <File>[
      File('lib/src/pages/implementations/video_fushi_page.dart'),
      File('lib/src/pages/implementations/web_video_fushi_page.dart'),
      File('lib/src/media/manga/audio/manga_audio_playback_driver.dart'),
    ];
    for (final String dir in <String>[
      'lib/src/media/video',
      'lib/src/pages/implementations/video_fushi',
    ]) {
      for (final FileSystemEntity e in Directory(
        dir,
      ).listSync(recursive: true)) {
        if (e is File && e.path.endsWith('.dart')) files.add(e);
      }
    }
    return files;
  }

  final String controller = read(
    'lib/src/media/video/video_player_controller.dart',
  );
  final String tracker = read('lib/src/media/video/seek_tracker.dart');
  final String webPage = read(
    'lib/src/pages/implementations/web_video_fushi_page.dart',
  );

  test('seek 状态字段 / 时长阈值常量是登记清单：新增一个就红', () {
    // 标量状态与时长常量的声明（类成员或顶层），名字带 seek / restore / landing。
    final RegExp declaration = RegExp(
      r'^(?:  )?(?:static\s+)?(?:late\s+)?(?:final\s+|const\s+)?'
      r'(?:int|bool|double|Duration|DateTime|Timer|Stopwatch)\??\s+'
      r'(\w*(?:[Ss]eek|[Rr]estor|[Ll]anding|[Ll]anded)\w*)\s*(?:=|;)',
    );
    // 布局尺寸 / 用户设置的步长：不是 seek 的在途状态。
    final RegExp layoutOrSetting = RegExp(
      r'SeekBar|SeekSeconds|seekSeconds|SeekStepMs|canRestore|^restored',
    );
    // 路径 → 名字 → 它为什么不是「猜 seek 落地」。
    const Map<String, Map<String, String>>
    allowed = <String, Map<String, String>>{
      'lib/src/media/video/video_player_controller.dart': <String, String>{
        '_seekTargetCueIndex': '跳句高亮快照：在途与否读 SeekTracker，自己不计时',
        '_seekGeneration': '发出过几次 seek 的计数（自适应画质区分用户 seek）',
        '_seekStreamIsHls': '当前流是不是 HLS（hr-seek 前移量的判据）',
        '_appliedHrSeekDemuxerOffset': '已下发给 mpv 的属性值缓存',
        '_hrSeekDemuxerOffsetGeneration': '属性写入请求的先后',
        '_lastSeekTargetForDiag': '诊断日志',
        '_relativeSeekBaseCaptureCount': '相对步进取过几次基准',
        '_lastRelativeSeekBaseMs': '一次横滑的基准快照',
        'kCueSeekPreRollMs': '跳句落点的前导余量（关键帧吸附）',
      },
      'lib/src/media/video/seek_tracker.dart': <String, String>{
        'landed': '后端事件自己的字段（落地 / 没发生）',
        '_landedPositionMs': 'SeekTracker 本体：后端报的落点',
      },
      'lib/src/media/video/video_slim_progress_bar.dart': <String, String>{
        '_dragSeekThrottle': '横拖时发 seek 的限频',
        '_lastSeekSentAt': '横拖限频的上次发送时刻',
      },
      'lib/src/media/video/mpv_cache_snapshot.dart': <String, String>{
        'kHlsOutOfCacheSeekDemuxerOffsetSeconds': 'mpv 属性取值',
        'kSeekableRangeStartMarginSeconds': '可 seek 区间的边界余量',
      },
      'lib/src/media/video/smart_subtitle_mask_sampler.dart': <String, String>{
        'kSmartSubtitleMaskSeekJumpMs': '相邻两次采样位置差多大算跳转',
      },
      'lib/src/media/video/video_mpv_config.dart': <String, String>{
        'kGraphicSubtitleSeekOffsetSeconds': 'mpv 属性取值',
      },
      'lib/src/media/video/web_mine_return_state.dart': <String, String>{
        'kWebMineRestoreSeekToleranceMs': '制卡返回后复位站点播放状态：按页面快照核对',
        'kWebMineRestoreMaxAttempts': '同上（重发复位命令的次数，不是 seek 在途记账）',
        'kWebMineRestoreRetryGap': '同上',
        'kWebMineRestoreDeadline': '同上',
        'seek': '复位计划里「要不要 seek、seek 到哪」的局部变量',
      },
      'lib/src/media/video/web_video_bridge.dart': <String, String>{
        'kWebVideoSeekDiagMaxChars': '诊断日志',
        'kWebVideoSeekDiagOkInterval': '诊断日志限流',
      },
      'lib/src/media/video/web_video_platform_player.dart': <String, String>{
        'kWebVideoSeekLandingTolerance':
            '后端自己的落地证据：页面上报的位置已到目标（经 WebVideoSeekLedger 回报）',
      },
      'lib/src/media/video/theme_song/video_theme_song_tracker.dart':
          <String, String>{'kThemeSongSkipLandingLeadMs': '跳过片头的落点提前量'},
      'lib/src/pages/implementations/video_fushi_page.dart': <String, String>{
        '_controlsHoldSeekDrag': '进度条拖动中控制条不自动隐藏',
        '_adaptiveSeenSeekGeneration': '自适应画质已见过的 seek 计数',
        '_videoJumpRestoring': '「跳转回退」正在执行：期间的 seek 不入历史栈（同步段标志）',
      },
    };
    final List<String> unexpected = <String>[];
    final Map<String, Set<String>> seen = <String, Set<String>>{};
    for (final File file in playbackPathFiles()) {
      final String path = norm(file.path);
      for (final String line in file.readAsLinesSync()) {
        final RegExpMatch? m = declaration.firstMatch(line);
        if (m == null) continue;
        final String name = m.group(1)!;
        if (layoutOrSetting.hasMatch(name)) continue;
        seen.putIfAbsent(path, () => <String>{}).add(name);
        if (!(allowed[path]?.containsKey(name) ?? false)) {
          unexpected.add('$path: $name');
        }
      }
    }
    expect(
      unexpected,
      isEmpty,
      reason:
          '视频播放路径上新增了 seek 状态字段 / 时长阈值。「这次 seek 落地了没有」读 '
          'SeekTracker（controller.seekInFlight / resumePositionMs / seekSettled / '
          'framePresented），不要自己记目标再按拍数 / 时间 / 位置去猜。确实不是这一类的，'
          '在本测试的清单里登记并写明理由。',
    );
    // 清单与现状相等：删掉的字段要从清单里一起拿掉。
    final List<String> stale = <String>[
      for (final MapEntry<String, Map<String, String>> e in allowed.entries)
        for (final String name in e.value.keys)
          if (!(seen[e.key]?.contains(name) ?? false)) '${e.key}: $name',
    ];
    expect(stale, isEmpty, reason: '清单里登记的字段已不存在，从清单删掉');
  });

  test('倒计时是登记清单：播放路径上对字段做 -- / -= 1 的只有这些引用计数', () {
    final RegExp decrement = RegExp(
      r'--\s*(_\w+)|(_\w+)\s*--|(_\w+)\s*-=\s*1\b',
    );
    const Set<String> allowed = <String>{
      'lib/src/media/video/underlay_composition.dart: _holders',
      'lib/src/media/video/video_graphic_subtitle_timing.part.dart: _holds',
      'lib/src/media/video/video_live_chat_replay.dart: _viewers',
      'lib/src/media/video/video_specs_service.dart: _running',
      'lib/src/pages/implementations/video_fushi/disc_menu.part.dart: '
          '_discSurfacePointers',
    };
    final Set<String> seen = <String>{};
    for (final File file in playbackPathFiles()) {
      final String path = norm(file.path);
      for (final String line in file.readAsLinesSync()) {
        if (line.trimLeft().startsWith('//')) continue;
        for (final RegExpMatch m in decrement.allMatches(line)) {
          seen.add('$path: ${m.group(1) ?? m.group(2) ?? m.group(3)}');
        }
      }
    }
    expect(
      seen.difference(allowed),
      isEmpty,
      reason:
          '播放路径上新增了一个递减的字段。若是给 seek / 恢复 / 截帧配的拍数配额，改成'
          '听后端事件（SeekTracker / framePresented）；若是引用计数，在清单里登记。',
    );
    expect(allowed.difference(seen), isEmpty, reason: '清单里的递减点已不存在');
  });

  test('收场只由后端宣布：收场口、事件构造、后端实现各只在这几个文件里', () {
    final Map<String, Set<String>> hits = <String, Set<String>>{
      '.onBackendEvent(': <String>{},
      'SeekBackendEvent(': <String>{},
      'SeekTracker()': <String>{},
      'SeekEventSource {': <String>{},
    };
    final RegExp implementsSource = RegExp(
      r'class \w+[^{]*implements[^{]*\bSeekEventSource\b[^{]*\{',
    );
    for (final FileSystemEntity e in Directory(
      'lib',
    ).listSync(recursive: true)) {
      if (e is! File || !e.path.endsWith('.dart')) continue;
      final String path = norm(e.path);
      if (path == 'lib/src/media/video/seek_tracker.dart') continue;
      final String source = e.readAsStringSync();
      for (final String needle in <String>[
        '.onBackendEvent(',
        'SeekBackendEvent(',
        'SeekTracker()',
      ]) {
        if (source.contains(needle)) hits[needle]!.add(path);
      }
      if (implementsSource.hasMatch(source)) {
        hits['SeekEventSource {']!.add(path);
      }
    }
    const String controllerPath =
        'lib/src/media/video/video_player_controller.dart';
    const String mangaDriver =
        'lib/src/media/manga/audio/manga_audio_playback_driver.dart';
    const String nativeSource =
        'lib/src/media/video/native_seek_event_source.dart';
    const String webLedger = 'lib/src/media/video/web_video_seek_ledger.dart';
    expect(hits['SeekTracker()'], <String>{controllerPath, mangaDriver});
    expect(hits['.onBackendEvent('], <String>{controllerPath, mangaDriver});
    expect(hits['SeekBackendEvent('], <String>{
      nativeSource,
      webLedger,
      mangaDriver,
    }, reason: '只有后端（libmpv 事件、站点 <video> 的回执、漫画有声播放器的 seek 返回）能造收场事件');
    expect(hits['SeekEventSource {'], <String>{
      nativeSource,
      webLedger,
      'lib/src/media/video/web_video_platform_player.dart',
    });
    // 控制器里收场口只有一处，且只转发后端事件。
    expect('_seekTracker.onBackendEvent('.allMatches(controller).length, 1);
    final int at = controller.indexOf('void _onBackendSeekEvent(');
    expect(at, isNonNegative);
    expect(
      controller
          .substring(at, at + 500)
          .contains('_seekTracker.onBackendEvent('),
      isTrue,
    );
  });

  test('按请求身份对账：事件不带目标毫秒数，对账用 identical', () {
    final int eventAt = tracker.indexOf('class SeekBackendEvent {');
    final int eventEnd = tracker.indexOf('\n}\n', eventAt);
    final String event = tracker.substring(eventAt, eventEnd);
    expect(event.contains('final Object? tag;'), isTrue);
    expect(
      event.contains('targetMs'),
      isFalse,
      reason: '事件里带目标毫秒数，就会有人拿它去和在途记录比',
    );
    final int at = tracker.indexOf('void onBackendEvent(');
    final String body = tracker.substring(at, tracker.indexOf('\n  }\n', at));
    expect(body.contains('identical(request, event.tag)'), isTrue);
    expect(
      RegExp(r'targetMs\s*[!=]=|[!=]=\s*\w*\.?targetMs').hasMatch(tracker),
      isFalse,
    );

    final String overlayPipeline = read(
      '../ci/patches/hosted/media_kit-1.2.6/lib/native_seek.dart',
    );
    expect(overlayPipeline.contains('final Object? tag;'), isTrue);
    expect(overlayPipeline.contains('final int? serial;'), isTrue);
  });

  test('在途记录只在「有会回报的后端」时登记，且只有固定的登记口', () {
    // _beginTrackedSeek（登记并绑到紧接着的那条命令上）+ load 在 open 之前预登记的起播点。
    expect('_seekTracker.begin('.allMatches(controller).length, 2);
    final int at = controller.indexOf('SeekRequest? _beginTrackedSeek(');
    expect(at, isNonNegative);
    final String body = controller.substring(
      at,
      controller.indexOf('\n  }\n', at),
    );
    expect(
      body.contains('if (backend == null) {'),
      isTrue,
      reason: '没有会回报收场的后端就不登记（内置网页播放页的回归：永久在途）',
    );
    expect(body.contains('backend.tagNextSeek(request)'), isTrue);
    expect(
      body.contains('_player'),
      isFalse,
      reason: '登记与否只看有没有后端，不看有没有 Player',
    );
    for (final String entry in <String>[
      'Future<void> seekMs(',
      'Future<void> _rawSeekMs(',
      'void notifyExternalSeek(',
    ]) {
      final int entryAt = controller.indexOf(entry);
      expect(entryAt, isNonNegative, reason: entry);
      expect(
        controller
            .substring(entryAt, entryAt + 2500)
            .contains('_noteSeekIssued('),
        isTrue,
        reason: '$entry 必须经 _noteSeekIssued 登记在途记录',
      );
    }
  });

  test('内置网页播放页：seek 只有一个出口，先登记再发，收场走 WebVideoSeekLedger', () {
    expect(
      "_js('window.__fushiWebVideo.seek(".allMatches(webPage).length,
      1,
      reason: '所有 seek 都经 _seekMs',
    );
    final int at = webPage.indexOf('Future<void> _seekMs(');
    expect(at, isNonNegative);
    final String body = webPage.substring(at, webPage.indexOf('\n  }\n', at));
    expect(body.contains('_controller.skipToCue(cue)'), isTrue);
    expect(body.contains('_controller.notifyExternalSeek(ms)'), isTrue);
    expect(body.contains('_seekLedger.begin(ms)'), isTrue);
    expect(body.contains('_seekLedger.notSent(id)'), isTrue);
    expect(
      webPage.contains('_controller.bindSeekBackend(_seekLedger)'),
      isTrue,
    );
    // 回执不会再来的三种情况都要收场：换视频、换文档、渲染进程没了。
    expect('_seekLedger.abort()'.allMatches(webPage).length, 3);
  });

  test('libmpv 后端：补丁把事件队列里的 seek 生命周期接了出来', () {
    final String overlay = read(
      '../ci/patches/hosted/media_kit-1.2.6/lib/src/player/native/player/real.dart',
    );
    for (final String needle in <String>[
      'Stream<NativeSeekEvent> get seekEvents',
      'void tagNextSeek(Object tag)',
      'generated.mpv_event_id.MPV_EVENT_SEEK',
      'generated.mpv_event_id.MPV_EVENT_PLAYBACK_RESTART',
      '_seekPipeline.fileChanged()',
      '_seekPipeline.disposed()',
    ]) {
      expect(overlay.contains(needle), isTrue, reason: needle);
    }
    expect(
      controller.contains('NativePlayer() => NativeSeekEventSource(platform)'),
      isTrue,
    );
  });
}
