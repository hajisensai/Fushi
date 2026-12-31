import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:fushi_cli/fushi_cli.dart';

import 'package:fushi/src/media/audiobook/audiobook_controller.dart';
import 'package:fushi/src/media/audiobook/audiobook_session.dart';
import 'package:fushi/src/media/online/host/online_write_gate.dart';
import 'package:fushi/src/media/video/video_playback_remote.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/home_tab.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/module_registry.dart' show moduleOfHomeTab;
import 'package:fushi/src/ops/ctl_locked_works.dart';
import 'package:fushi/src/ops/ctl_online_support.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/pages/implementations/home_page.dart'
    show homeActiveTabs, homeShellTabNotifier;
import 'package:fushi/src/utils/misc/jump_history.dart' show JumpSource;

/// 播放遥控（`/playback`）与页面导航（`/navigation`）的控制通道路由：所有平台都有。
List<CtlRoute> buildPlaybackCtlRoutes(OpContext context) {
  final _PlaybackCtl ctl = _PlaybackCtl(context);
  final OpGates gates = context.gates;
  return <CtlRoute>[
    // ── 播放遥控 ──────────────────────────────────────────────────────────
    CtlRoute.get('/api/admin/playback', ctl.playbackStatus),
    CtlRoute.post('/api/admin/playback/control', ctl.playbackControl),
    CtlRoute.post('/api/admin/playback/seek', ctl.playbackSeek),
    CtlRoute.post('/api/admin/playback/rate', ctl.playbackRate),
    // ── 页面导航 ──────────────────────────────────────────────────────────
    CtlRoute.get('/api/admin/navigation', ctl.listNavigation),
    CtlRoute.post(
      '/api/admin/navigation',
      ctl.navigate,
      // 页签归哪个模块由 `page` 定；页签名写错先回 400。
      availabilityFor: gates.moduleOf(
        (CtlCall call) =>
            moduleOfHomeTab(homeTabFromCtlName(call.requireString('page'))),
        (CtlCall call, ModuleId _) =>
            '页面 ${ctlNavigationName(homeTabFromCtlName(call.requireString('page')))} '
            '在本平台不可用或已在「功能模块」里关闭',
      ),
    ),
  ];
}

/// 有声书的互联播放快照（wire）；视频的是 [ctlVideoPlaybackJson]。
Map<String, Object?> ctlAudiobookPlaybackJson(
  AudiobookPlayerController controller, {
  String? bookKey,
  String? title,
}) => <String, Object?>{
  'active': true,
  'kind': 'audiobook',
  'bookKey': bookKey,
  'title': title,
  'playing': controller.isPlaying,
  // 汇点：互联播放快照（wire）。
  'positionMs': controller.globalPosition.sinkMs,
  'durationMs': controller.totalDuration.inMilliseconds,
  // 用户选定的倍速：调速的撤销快照也取自这里，重听期间临时的 1× 不能进来。
  'speed': controller.selectedSpeed,
  'cue': controller.currentCue?.text,
};

class _PlaybackCtl {
  _PlaybackCtl(this.context);

  final OpContext context;

  AppModel get appModel => context.appModel;

  // ── 播放遥控 ────────────────────────────────────────────────────────────

  /// 可遥控的播放器有两种：视频播放页（页面在 initState 登记进
  /// [videoPlaybackRemotes]，叠加时最上层优先）与进程级有声书会话
  /// （[AudiobookSessionHost.audiobookSession]，脱离阅读器存活）。`target` 缺省时视频页开着就
  /// 控制视频（它盖在一切之上），否则有声书；见 [resolveCtlPlaybackTarget]。
  CtlPlaybackTarget? _playbackTarget(CtlCall call) => resolveCtlPlaybackTarget(
    requested: call.optString('target'),
    hasVideo: videoPlaybackRemotes.current.value != null,
    hasAudiobook: appModel.audiobookHost.audiobookSession.controller != null,
  );

  AudiobookPlayerController _requirePlayer() {
    final AudiobookPlayerController? controller =
        appModel.audiobookHost.audiobookSession.controller;
    if (controller == null) {
      throw const CtlFailure.conflict('没有正在播放的有声书');
    }
    return controller;
  }

  /// 视频页遥控面 + 就绪快照；没有视频页 / 控制器未就绪都是 409。
  (VideoPlaybackRemote, VideoPlaybackSnapshot) _requireVideo() {
    final VideoPlaybackRemote? remote = videoPlaybackRemotes.current.value;
    if (remote == null) throw const CtlFailure.conflict('没有打开的视频播放页');
    final VideoPlaybackSnapshot? snapshot = remote.snapshot();
    if (snapshot == null) {
      throw const CtlFailure.conflict('视频还在加载，稍后再试');
    }
    return (remote, snapshot);
  }

  /// 没指定 target 且两边都没有时的统一报错。
  CtlPlaybackTarget _requireTarget(CtlCall call) =>
      _playbackTarget(call) ??
      (throw const CtlFailure.conflict('没有正在播放的视频或有声书'));

  Future<CtlLockedWorks> get _locked => CtlLockedWorks.load(appModel.database);

  /// 正在放的是上锁（未解锁）的作品时只报状态，不说是哪部、也不给当前句。
  Future<Object?> playbackStatus(CtlCall call) async {
    final CtlLockedWorks locked = await _locked;
    return locked.row(_playbackSnapshot(call));
  }

  // UI 的播放控制不经过 ctl。进入对应播放器的命令前，在同一个同步段重新核对身份与拥有的字段
  // （记下身份之后才上锁 / 解锁的，一边是键一边是代号，仍是同一部）。
  void _checkPlayback(CtlCall call) {
    final Object? expected = call.body['expected'];
    if (expected is! Map) return;
    final Map<String, Object?> current = _playbackSnapshot(call);
    if (current['active'] != true ||
        expected.keys.any(
          (Object? field) => field == 'bookUid' || field == 'bookKey'
              ? !CtlLockedWorks.sameWork(current[field], expected[field])
              : current[field] != expected[field],
        )) {
      throw const CtlFailure.conflict('播放状态已改变');
    }
  }

  Map<String, Object?> _playbackSnapshot(CtlCall call) {
    switch (_playbackTarget(call)) {
      case null:
        return <String, Object?>{'active': false};
      case CtlPlaybackTarget.video:
        final VideoPlaybackRemote? remote = videoPlaybackRemotes.current.value;
        if (remote == null) {
          return <String, Object?>{'active': false, 'kind': 'video'};
        }
        return ctlVideoPlaybackJson(remote.snapshot());
      case CtlPlaybackTarget.audiobook:
        final AudiobookSession session =
            appModel.audiobookHost.audiobookSession;
        final AudiobookPlayerController? controller = session.controller;
        if (controller == null) {
          return <String, Object?>{'active': false, 'kind': 'audiobook'};
        }
        return _playbackJson(session, controller);
    }
  }

  static Map<String, Object?> _playbackJson(
    AudiobookSession session,
    AudiobookPlayerController controller,
  ) => ctlAudiobookPlaybackJson(
    controller,
    bookKey: session.book?.bookKey,
    title: session.book?.title,
  );

  static Never _unknownAction(String action) => throw CtlFailure.badRequest(
    '未知动作：$action（pause | resume | toggle | next | prev）',
  );

  Future<Object?> playbackControl(CtlCall call) =>
      onlineWriteGate.runReentrant('playback', () async {
        final String action = call.requireString('action');
        _checkPlayback(call);
        if (_requireTarget(call) == CtlPlaybackTarget.video) {
          final (VideoPlaybackRemote remote, _) = _requireVideo();
          switch (action) {
            case 'pause':
              await remote.pause();
            case 'resume' || 'play':
              await remote.play();
            case 'toggle':
              await remote.toggle();
            case 'next':
              await remote.nextCue();
            case 'prev':
              await remote.previousCue();
            default:
              _unknownAction(action);
          }
          return (await _locked).row(ctlVideoPlaybackJson(remote.snapshot()));
        }
        final AudiobookPlayerController controller = _requirePlayer();
        switch (action) {
          case 'pause':
            await controller.pause();
          case 'resume' || 'play':
            // play() 的 Future 在部分后端挂到暂停才 settle（BUG-1736），不能等。
            unawaited(controller.play());
          case 'toggle':
            if (controller.isPlaying) {
              await controller.pause();
            } else {
              unawaited(controller.play());
            }
          case 'next':
            await controller.skipToNextCue();
          case 'prev':
            await controller.skipToPrevCue();
          default:
            _unknownAction(action);
        }
        return (await _locked).row(
          _playbackJson(appModel.audiobookHost.audiobookSession, controller),
        );
      });

  Future<Object?> playbackSeek(CtlCall call) =>
      onlineWriteGate.runReentrant('playback', () async {
        final Object? raw = call.body['seconds'] ?? call.query['seconds'];
        final double? seconds = raw is num
            ? raw.toDouble()
            : double.tryParse('$raw');
        if (seconds == null) throw const CtlFailure.badRequest('seconds 必须是数字');
        final bool relative = call.optBool('relative') ?? false;
        final int deltaMs = (seconds * 1000).round();
        _checkPlayback(call);
        if (_requireTarget(call) == CtlPlaybackTarget.video) {
          final (VideoPlaybackRemote remote, VideoPlaybackSnapshot snapshot) =
              _requireVideo();
          if (relative) {
            // 与快捷键 ←/→ 同一入口（controller.seekRelative，含连按基准累积）。
            await remote.seekByMs(deltaMs);
          } else {
            final int total = snapshot.durationMs ?? 0;
            await remote.seekToMs(
              total > 0 ? deltaMs.clamp(0, total) : (deltaMs < 0 ? 0 : deltaMs),
            );
          }
          return (await _locked).row(ctlVideoPlaybackJson(remote.snapshot()));
        }
        final AudiobookPlayerController controller = _requirePlayer();
        final int targetMs = relative
            // 汇点：远程相对跳转的基准（发给播放器的 seek 命令）。
            ? controller.globalPosition.sinkMs + deltaMs
            : deltaMs;
        final int total = controller.totalDuration.inMilliseconds;
        // 有声书面板整书进度条同一入口（跨文件拆分在控制器里做）。
        await controller.seekGlobalMs(
          total > 0 ? targetMs.clamp(0, total) : (targetMs < 0 ? 0 : targetMs),
          jumpSource: JumpSource.remote,
        );
        return (await _locked).row(
          _playbackJson(appModel.audiobookHost.audiobookSession, controller),
        );
      });

  Future<Object?> playbackRate(CtlCall call) =>
      onlineWriteGate.runReentrant('playback', () async {
        final Object? raw = call.body['rate'] ?? call.query['rate'];
        final double? rate = raw is num
            ? raw.toDouble()
            : double.tryParse('$raw');
        if (rate == null || rate < 0.25 || rate > 4) {
          throw const CtlFailure.badRequest('rate 必须在 0.25–4 之间');
        }
        _checkPlayback(call);
        if (_requireTarget(call) == CtlPlaybackTarget.video) {
          final (VideoPlaybackRemote remote, _) = _requireVideo();
          // 页内倍速菜单同一入口（夹取 + 按 bookUid 持久化）。
          await remote.setRate(rate);
          return (await _locked).row(ctlVideoPlaybackJson(remote.snapshot()));
        }
        final AudiobookPlayerController controller = _requirePlayer();
        await controller.setSpeed(rate);
        return (await _locked).row(
          _playbackJson(appModel.audiobookHost.audiobookSession, controller),
        );
      });

  // ── 页面导航 ────────────────────────────────────────────────────────────

  Future<Object?> listNavigation(CtlCall call) async {
    final List<HomeTab> active = homeActiveTabs(appModel.moduleVisibility);
    return <String, Object?>{
      'current': ctlNavigationName(homeShellTabNotifier.value),
      'covered': context.navigator?.canPop() ?? false,
      'pages': <Map<String, Object?>>[
        for (final HomeTab tab in HomeTab.values)
          <String, Object?>{
            'name': ctlNavigationName(tab),
            'available': active.contains(tab),
            'current': homeShellTabNotifier.value == tab,
          },
      ],
    };
  }

  /// 切顶层页签：写 [homeShellTabNotifier]——dashboard 卡片 / 设置里的游戏入口用的
  /// 同一个程序化入口，HomePage 经 `_onShellTabRequested` 转交 `_selectTab`（模块
  /// 关掉的页签在那里被拒）。`pop` 时先退回首页外壳（等同连按返回）。
  Future<Object?> navigate(CtlCall call) async {
    final HomeTab tab = homeTabFromCtlName(call.requireString('page'));
    final NavigatorState? navigator = context.navigator;
    if (navigator == null) throw const CtlFailure.conflict('主窗口尚未就绪');
    if (call.optBool('pop') ?? false) {
      navigator.popUntil((Route<Object?> route) => route.isFirst);
    }
    homeShellTabNotifier.value = tab;
    await context.focusMainWindow();
    return <String, Object?>{
      'page': ctlNavigationName(tab),
      'covered': navigator.canPop(),
    };
  }
}
