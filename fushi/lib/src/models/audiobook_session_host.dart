/// 有声书会话域服务（F7 第二轮：从 AppModel 拆出）：进程级常驻有声书会话、书架「后台听书」、
/// 悬浮字幕的开关 / 通知栏翻转 / 同时显示句数，以及 app 级（无阅读器）悬浮字幕的样式、原生字体与
/// 窗口矩形读写（音乐桌面歌词共用同一个悬浮窗设置）。
///
/// 宿主（AppModel）经 [AudiobookSessionContext] 给出偏好、音频控制、连接，以及只有它拿得到的东西：
/// 会话启动请求解析（连阅读器源）、悬浮字幕点词的查词路由（全局查词覆盖窗 / 主窗口查词宿主）、
/// 阅读器设置与跳读秒数、音乐桌面歌词的重推。本文件不 import AppModel（`import_cycle_guard_test`）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/media/audiobook/audiobook_launch_result.dart';
import 'package:fushi/src/media/audiobook/audiobook_session.dart';
import 'package:fushi/src/media/audiobook/audiobook_session_start_request.dart';
import 'package:fushi/src/media/audiobook/floating_lyric_channel.dart';
import 'package:fushi/src/media/audiobook/floating_lyric_style.dart';
import 'package:fushi/src/media/privacy/media_surface_privacy.dart';
import 'package:fushi/src/models/app_font_loader.dart';
import 'package:fushi/src/models/audio_controller.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/utils/derived_value_listenable.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

/// 书架长按「悬浮字幕」启动后台听书的结果（供 UI 决定提示）。每种结局一个类型，
/// UI 按 `switch` 穷举——「音频缺文件」要带上缺的是哪个文件，不能混进「没有音频」。
sealed class BackgroundListenResult {
  const BackgroundListenResult();
}

/// 已启动后台听书会话。
final class BackgroundListenStarted extends BackgroundListenResult {
  const BackgroundListenStarted();
}

/// 该书没有可播放的有声书 / 字幕书（无记录或无音频文件）。
final class BackgroundListenNoAudio extends BackgroundListenResult {
  const BackgroundListenNoAudio();
}

/// 登记了本机音频但缺文件，不起会话（BUG-6019）；[refusal] 说缺的是哪几个。
final class BackgroundListenAudioIncomplete extends BackgroundListenResult {
  const BackgroundListenAudioIncomplete(this.refusal);

  final AudiobookLaunchAudioIncomplete refusal;
}

/// 找到了音频但加载失败。
final class BackgroundListenLoadFailed extends BackgroundListenResult {
  const BackgroundListenLoadFailed();
}

/// [AudiobookSessionHost] 对宿主（AppModel）的最小接口：每次用到时现读（不在构造时绑定某一代）。
abstract interface class AudiobookSessionContext {
  /// 当前装载的偏好仓库。
  PreferencesRepository get prefsRepo;

  /// 进程级音频控制（媒体会话、控制流、audio handler）。
  AudioController get audioCtrl;

  /// 当前有没有开着的库（后台听书的学习统计只在库开着时写）。装载状态：经本接口的读取同样进
  /// ready-check 账本。
  @loadState
  bool get isDatabaseReady;

  /// 当前这一代的连接。
  FushiDatabase get database;

  /// 全局的偏好变化广播（换档案换仓库也跟得上）。
  Listenable get preferenceChanges;

  /// 当前主题（app 级悬浮字幕配色取它的明暗方案）。
  ThemeNotifier get themeNotifier;

  /// app 数据目录（自定义字体目录在它下面）。
  Directory get appDirectory;

  /// 阅读器设置（悬浮字幕字体链在里面）；还没加载时为 null。
  ReaderSettings? get readerSettings;

  /// 阅读器的「跳读秒数」（媒体通知的快进 / 快退）。
  int get readerSkipActionSeconds;

  /// 桌面悬浮字幕 / 歌词点词的查词路由：Windows 优先弹 app 外全局查词覆盖窗，不可用才回落常驻
  /// 主窗口的查词宿主（空白文本不弹）。真要弹卡时先调 [onShown]。[hostModule] 是这次查词替哪个
  /// 模块弹（决定「制卡后行为」听哪一行）。
  Future<void> routeFloatingLyricLookup(
    String text,
    int index,
    Rect? wordRect, {
    ModuleId? hostModule,
    VoidCallback? onShown,
  });

  /// 查词卡收场的两条进程级信号（桌面全局查词卡被关掉、主窗常驻查词宿主关到一层不剩 →
  /// [onClosed]；制卡后按「关闭弹窗、不续播」关卡之前 → [onPauseDropped]）。悬浮字幕
  /// 点词按住播放的一方据此放手。
  void listenFloatingLyricLookupEnds({
    required VoidCallback onClosed,
    required VoidCallback onPauseDropped,
  });

  /// 阅读器的「查词时暂停」（悬浮字幕点词开的查词卡同样听它）。
  bool get readerPauseOnLookup;

  /// 阅读器的「查词后从句首重播」。
  bool get readerRestartSentenceAfterLookup;

  /// 把一本书解析成后台听书的启动请求（[AudiobookSessionLauncher.resolve]）。
  Future<AudiobookLaunchResult> resolveAudiobookSessionStart(String bookKey);
}

/// 有声书会话这一域（架构重构 F7 第二轮）。进程级；状态变化经本类自己的通知发出
/// （[audiobookHostProvider] 的依赖方据此重建；AppModel 把它接到自己的全局广播上，与拆分前
/// 的重建时机一致）。
class AudiobookSessionHost extends ChangeNotifier {
  AudiobookSessionHost(this._context);

  final AudiobookSessionContext _context;

  PreferencesRepository get _prefsRepo => _context.prefsRepo;

  AudioController get _audioCtrl => _context.audioCtrl;

  FushiDatabase? _databaseIfReady() =>
      _context.isDatabaseReady ? _context.database : null;

  /// 书类作品在窗口外（系统媒体卡 / 桌面小组件 / 实时活动）的上锁与 NSFW 判定。
  late final MediaSurfacePrivacy surfacePrivacy = MediaSurfacePrivacy(
    database: _databaseIfReady,
    blurNsfwCovers: DerivedValueListenable<bool>(
      _context.preferenceChanges,
      () => _prefsRepo.blurNsfwCovers,
    ),
  );

  /// 进程级常驻有声书会话（TODO-291 阶段2）：唯一持有 AudiobookPlayerController +
  /// 当前书元数据，常驻执行 cue→悬浮窗/媒体通知/位置落库同步，脱离 reader 页生命周期。
  /// reader 在场时经 [AudiobookSession.attachReader] 注册 WebView 侧回调。
  late final AudiobookSession audiobookSession =
      AudiobookSession(
          audioHandler: () => _audioCtrl.audioHandler,
          showFloatingLyric: () => _prefsRepo.showFloatingLyric,
          showMediaNotification: () => _prefsRepo.showMediaNotification,
          floatingLyricStyle: appLevelFloatingLyricStyle,
          floatingLyricVisibleLines: () => _prefsRepo.floatingLyricVisibleLines,
          audioJumpThresholdSec: () => _prefsRepo.audiobookJumpThresholdSec,
          imagePauseSec: () => _prefsRepo.audiobookImagePauseSec,
          relistenAtNormalSpeed: () => _prefsRepo.audiobookRelistenNormalSpeed,
          floatingLyricClickLookup: () => _prefsRepo.floatingLyricClickLookup,
          // app 级（无 reader attach）桌面悬浮窗点词：Windows 优先弹 867 app 外全局
          // 查词覆盖窗（TODO-872，主窗最小化/被遮挡也看得见）；覆盖窗不可用才回落
          // 常驻主窗口的 in-app 查词宿主（main.dart 根 builder 挂载），不依赖进任何书
          // （TODO-354 ①）。reader attach 时会换成 reader 的点词处理器。
          onFloatingLyricLookup: (String text, int index, Rect? wordRect) =>
              unawaited(
                _context.routeFloatingLyricLookup(
                  text,
                  index,
                  wordRect,
                  // 真要弹卡时才按住播放（关卡信号只对弹出过的卡有意义）。
                  onShown: () =>
                      audiobookSession.noteFloatingLyricLookupShown(),
                ),
              ),
          pauseOnLookup: () => _context.readerPauseOnLookup,
          restartSentenceAfterLookup: () =>
              _context.readerRestartSentenceAfterLookup,
          // 媒体会话与音乐 / 后台视频互斥（音乐模块 §7.5、拍板台 42UUu_kcwD-media）：
          // 会话归别人时，锁屏 / 耳机键不发给有声书。
          controlStreams: AudioControlStreams(
            playIntentStream: _audioCtrl.streamFor(
              _audioCtrl.playIntentStream,
              MediaSessionOwner.audiobook,
            ),
            seekStream: _audioCtrl.streamFor(
              _audioCtrl.seekStream,
              MediaSessionOwner.audiobook,
            ),
            skipNextStream: _audioCtrl.streamFor(
              _audioCtrl.skipNextStream,
              MediaSessionOwner.audiobook,
            ),
            skipPreviousStream: _audioCtrl.streamFor(
              _audioCtrl.skipPreviousStream,
              MediaSessionOwner.audiobook,
            ),
            toggleFloatingLyricStream: _audioCtrl.toggleFloatingLyricStream,
          ),
          // BUG-2558：后台听书（reader 已 dispose）期间的学习统计写入方。两个 getter 都是
          // 闭包——库没开时给 null（会话按「不记统计 / 不监听 cue 表」降级），不去碰连接。
          database: _databaseIfReady,
          statCalendar: () => _prefsRepo.statCalendar,
          studyIdleTimeout: () => _prefsRepo.readingIdleTimeout,
          // 与音乐 / 后台视频争同一个系统媒体会话：后开播的认领，被抢的暂停。
          mediaSeat: _audioCtrl.seat(MediaSessionOwner.audiobook),
          surfacePrivacy: surfacePrivacy,
        )
        ..skipActionSeconds = (() => _context.readerSkipActionSeconds)
        ..onFloatingLyricClosePersist = (() =>
            _prefsRepo.setShowFloatingLyric(false))
        ..floatingLyricWindowRect = floatingLyricWindowRect
        ..onFloatingLyricBoundsPersist = persistFloatingLyricWindowRect
        ..onToggleFloatingLyricFromNotification =
            toggleFloatingLyricFromControls
        .._listenLookupEnds(_context)
        // 同步 sweep 覆盖有声书文件前问它这本书在不在播（BUG-6374）。
        ..registerAsSyncPlayback();

  /// app 级（无 reader）悬浮窗样式：M3E 配色取当前 app 明暗下的配色方案。reader
  /// attach 时会用 reader 明暗的同一套构造覆盖（`_readerFloatingLyricStyle`）。音乐桌面歌词
  /// 用同一份。
  FloatingLyricStyle appLevelFloatingLyricStyle() {
    final ThemeNotifier theme = _context.themeNotifier;
    return buildFloatingLyricStyle(
      theme: theme.themeMode == ThemeMode.dark ? theme.darkTheme : theme.theme,
      settings: floatingLyricStyleSettings(),
    );
  }

  /// 悬浮字幕设置快照（两个样式构造点共用；[fontSize] 供快捷设置即时预览覆盖）。
  FloatingLyricStyleSettings floatingLyricStyleSettings({double? fontSize}) =>
      FloatingLyricStyleSettings.fromPreferences(
        _prefsRepo,
        fontSize: fontSize,
        font: _floatingLyricNativeFont(),
      );

  /// 悬浮字幕字体（`FontTarget.floatingLyric` 第一条可用 ttf/otf/ttc）。只有
  /// 桌面原生窗（Windows / macOS / Linux）吃字体；阅读器设置尚未加载时返回 null（原生用
  /// 默认字族）。
  ({String family, String? path})? _floatingLyricNativeFont() {
    if (!isFontTargetAvailableOnPlatform(FontTarget.floatingLyric)) return null;
    final ReaderSettings? settings = _context.readerSettings;
    if (settings == null) return null;
    return AppFontLoader.resolveForNativeOverlay(
      settings.floatingLyricFonts,
      allowedDirectories: <String>[
        AppStorageArea.customFonts.pathUnder(_context.appDirectory.path),
      ],
    );
  }

  /// 用户上次拖出来的悬浮窗矩形（没记过 / 存值坏了为 null）。
  FloatingLyricWindowRect? floatingLyricWindowRect() {
    final String raw = _prefsRepo.floatingLyricWindowRect;
    if (raw.isEmpty) return null;
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is! Map<Object?, Object?>) return null;
      return FloatingLyricWindowRect.fromMap(decoded);
    } on FormatException {
      return null;
    }
  }

  /// 用户拖动 / 拖角缩放后记住矩形。拖出来的宽度就是用户要的宽度，所以「宽度」
  /// 偏好回到 0（= 不再强制改窗宽），否则下一次样式推送会把窗宽弹回旧值。
  Future<void> persistFloatingLyricWindowRect(
    FloatingLyricWindowRect rect,
  ) async {
    await _prefsRepo.setFloatingLyricWindowRect(jsonEncode(rect.toMap()));
    if (_prefsRepo.floatingLyricWidth != 0) {
      await _prefsRepo.setFloatingLyricWidth(0);
    }
  }

  /// 通知栏「悬浮字幕」custom action / 设置开关翻转悬浮窗（含偏好读写）。返回 false
  /// 表示开启失败（如缺 overlay 权限）。
  Future<bool> toggleFloatingLyricFromControls() async {
    final bool currentlyOn = _prefsRepo.showFloatingLyric;
    final bool ok = await audiobookSession.toggleFloatingLyric(
      currentlyOn: currentlyOn,
    );
    if (!ok) return false;
    await _prefsRepo.setShowFloatingLyric(!currentlyOn);
    notifyListeners();
    return true;
  }

  /// 书架长按「悬浮字幕」入口：启动该书的后台听书会话（无正在播则用该书启动；已有
  /// 别的书在播则顶掉切到该书）。同时打开悬浮窗偏好并拉起悬浮窗。返回结果供 UI 提示。
  Future<BackgroundListenResult> startBackgroundListening(
    String bookKey,
  ) async {
    await _audioCtrl.initialiseHandler();
    final AudiobookSessionStartRequest req;
    switch (await _context.resolveAudiobookSessionStart(bookKey)) {
      case AudiobookLaunchReady(:final AudiobookSessionStartRequest request):
        req = request;
      case AudiobookLaunchNoAudio():
        return const BackgroundListenNoAudio();
      case final AudiobookLaunchAudioIncomplete refusal:
        return BackgroundListenAudioIncomplete(refusal);
    }
    // 开启悬浮窗偏好，让 session.start 的 _startBackgroundSurfaces 自动拉起悬浮窗。
    if (!_prefsRepo.showFloatingLyric) {
      await _prefsRepo.setShowFloatingLyric(true);
    }
    try {
      final controller = await audiobookSession.start(
        info: req.info,
        audioFiles: req.audioFiles,
        prefs: req.prefs,
        persist: req.persist,
        // 灌全书 cue：后台听书无 reader 喂 cue，否则悬浮窗推空串（TODO-354 根因②）。
        cues: req.cues,
        remote: req.remote,
        companion: req.companion,
      );
      if (controller == null) return const BackgroundListenLoadFailed();
    } catch (e, stack) {
      ErrorLogService.instance.log(
        'AudiobookSessionHost.startBackgroundListening',
        e,
        stack,
      );
      return const BackgroundListenLoadFailed();
    }
    // 无正在播则用该书开播（用户决策④：无正在播 → 用该书启动）。
    final controller = audiobookSession.controller;
    if (controller != null && !controller.isPlaying) {
      await controller.play();
    }
    notifyListeners();
    return const BackgroundListenStarted();
  }

  /// 停止后台听书会话（迷你条 / 悬浮窗关闭 → 完全停止）。
  Future<void> stopBackgroundListening() async {
    await audiobookSession.stop();
    if (_prefsRepo.showFloatingLyric) {
      await _prefsRepo.setShowFloatingLyric(false);
    }
    notifyListeners();
  }

  /// TODO-1069/1070：悬浮字幕「用户意图」开关的唯一语义入口（设置页开关委托此处）。
  ///
  /// 历史 bug：设置页开关只裸写 `setShowFloatingLyric` 旁路，不真正拉起/隐藏原生
  /// 悬浮窗——「意图 pref」与「窗实际可见」两语义混用，导致设置页置位与书内翻转
  /// （[toggleFloatingLyricFromControls]）显隐反相、开关不即时。此方法把两语义收成
  /// 一个「置位（非翻转）+ 有会话时原子拉/隐窗 + 写意图 pref」的入口：
  /// - 有活动会话：先按 [value] 拉起/隐藏原生窗（拉起可能因缺 overlay 权限失败，此
  ///   时不写 pref、返回 false，由调用方提示）。窗与 pref 保持同步。
  /// - 无活动会话：仅置意图 pref；下次进书 `_startBackgroundSurfaces` 以同一 pref 为
  ///   唯一门控自动拉起，退书 `stop()` 隐窗时不改意图 pref（保持用户意图）。
  ///
  /// 返回 false 表示开启失败（缺 overlay 权限等），pref 维持原值。
  Future<bool> setFloatingLyricEnabled(bool value) async {
    if (value == _prefsRepo.showFloatingLyric && !audiobookSession.isActive) {
      // 无会话且意图未变：幂等 no-op。
      return true;
    }
    if (audiobookSession.isActive) {
      // 有活动会话：拉/隐窗要与 pref 原子同步。toggleFloatingLyric 按「当前显隐」
      // 翻转，这里以意图 pref 当作「当前显隐」的真值（二者已同步），把翻转转成置位。
      final bool currentlyShown = _prefsRepo.showFloatingLyric;
      if (value != currentlyShown) {
        final bool ok = await audiobookSession.toggleFloatingLyric(
          currentlyOn: currentlyShown,
        );
        if (!ok) return false;
      }
    }
    await _prefsRepo.setShowFloatingLyric(value);
    notifyListeners();
    return true;
  }

  /// 「同时显示句数」。音乐桌面歌词共用这个设置：改完经 [floatingLyricVisibleLinesChanges]
  /// 通知它立即按新行数重推（有声书由设置页 resync）。
  Future<void> setFloatingLyricVisibleLines(int value) async {
    await _prefsRepo.setFloatingLyricVisibleLines(value);
    _visibleLinesChanged.fire();
  }

  final _FloatingLyricSettingSignal _visibleLinesChanged =
      _FloatingLyricSettingSignal();

  /// 「同时显示句数」经 [setFloatingLyricVisibleLines] 改过的信号：共用这个设置的音乐桌面歌词
  /// 订阅它重推（音乐会话建起来时订阅，进程级不注销）。
  Listenable get floatingLyricVisibleLinesChanges => _visibleLinesChanged;

  /// 拆会话的控制流订阅（引用 [AudioController] 的 stream，须在它 dispose 之前调）。
  @override
  void dispose() {
    audiobookSession.dispose();
    surfacePrivacy.dispose();
    _visibleLinesChanged.dispose();
    super.dispose();
  }
}

class _FloatingLyricSettingSignal extends ChangeNotifier {
  void fire() => notifyListeners();
}

extension on AudiobookSession {
  /// 悬浮字幕查词的收场接到会话上（会话与进程同寿，监听不拆）。
  void _listenLookupEnds(AudiobookSessionContext context) =>
      context.listenFloatingLyricLookupEnds(
        onClosed: noteFloatingLyricLookupClosed,
        onPauseDropped: noteFloatingLyricLookupPauseDropped,
      );
}
