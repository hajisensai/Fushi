/// 全屏歌词动画的 AI 主题状态（[AiFeature.musicVisualizerTheme]）：读每首缓存、按需生成、
/// 撤销 / 改回封面取色。宿主（`MusicLyricVisualizerView`）把 [themeFor] 当 `context.theme`
/// 交给样式。
///
/// 纪律（`fushi/CLAUDE.md` §13）：
/// - 没指派提供商（含 AI 模块关着——`resolveAiFeatureProvider` 那一处门）**一个请求都不发**：
///   手动生成进 [LyricVisualizerAiThemeStatus.noProvider]，由面板引导去「设置 › AI」；
///   自动生成静默跳过，不弹不扰。
/// - 结果过 `sanitizeAiMusicVisualizerTheme` 才落地；每次改动留上一版可撤销（见 store）。
/// - 自动生成只给「从没有过记录」的歌：用户改回过封面取色（记录非空）就不再自动生成。
/// - 上锁 / 临时授权的歌（[MusicTrackPrivacy]）不自动发给 AI，用户点「生成」才发；临时授权的歌主题只留在内存里。
library;

import 'dart:async';

import 'package:fushi_cli/fushi_cli.dart' show AiCallContext;
import 'package:fushi_engine/ai/ai_chat_client.dart';
import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:fushi_core/fushi_core.dart' show FushiDatabase;
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_music/fushi_music.dart' show LyricTimeline;
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/ai/ai_music_visualizer_theme_assistant.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/ai_theme/lyric_visualizer_ai_theme_store.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer_theme.dart';
import 'package:fushi/src/media/music/music_preferences.dart';
import 'package:fushi/src/media/privacy/music_track_privacy.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

/// 要生成主题的那首歌。
@immutable
class LyricVisualizerAiThemeTrack {
  const LyricVisualizerAiThemeTrack({
    required this.uid,
    this.path,
    this.albumUid,
    this.title,
    this.artist,
    this.timeline,
    this.lyricsResolved = true,
  });

  final String uid;

  /// 播放路径与所在专辑：判这首能不能自动发给 AI、能不能落盘。路径不知道时都不许。
  final String? path;
  final String? albumUid;
  final String? title;
  final String? artist;

  /// 歌词；null / 空 = 纯音乐（按歌名生成）。
  final LyricTimeline? timeline;

  /// [timeline] 是不是定论。false = 歌词还在加载 / 没查成，[timeline] 为 null 不代表
  /// 纯音乐：自动生成要等它为 true，否则有歌词的歌会按歌名生成并缓存下来（BUG-6313）。
  final bool lyricsResolved;
}

enum LyricVisualizerAiThemeStatus {
  /// 空闲（有没有主题看 [LyricVisualizerAiThemeController.record]）。
  idle,

  /// 正在读缓存。
  loading,

  /// 正在请求 AI。
  generating,

  /// 上一次生成失败（原因见 [LyricVisualizerAiThemeController.failure]）。
  failed,

  /// 手动生成时发现没有可用提供商：没发请求。
  noProvider,
}

/// 生成函数（测试替身注入点）：与 [requestAiMusicVisualizerTheme] 同签名的子集。
typedef LyricVisualizerAiThemeGenerator =
    Future<AiMusicVisualizerTheme?> Function({
      required AiProviderConfig provider,
      required String? title,
      required String? artist,
      required String lyricsSnippet,
    });

class LyricVisualizerAiThemeController extends ChangeNotifier {
  LyricVisualizerAiThemeController({
    required AiProviderConfig? Function() resolveProvider,
    required bool Function() autoGenerate,
    required bool Function() aiEnabled,
    required Future<MusicTrackPrivacy> Function(
      LyricVisualizerAiThemeTrack track,
    )
    privacyOf,
    LyricVisualizerAiThemeStore? store,
    LyricVisualizerAiThemeGenerator? generator,
    this.openAiSettings,
    int Function()? nowMs,
  }) : _resolveProvider = resolveProvider,
       _autoGenerate = autoGenerate,
       _aiEnabled = aiEnabled,
       _privacyOf = privacyOf,
       _store = store ?? LyricVisualizerAiThemeStore.instance,
       _generator = generator ?? _defaultGenerator,
       _nowMs = nowMs ?? _wallClockMs {
    _storeChanges = _store.changes.listen(_onStoreChange);
  }

  /// app 里的标准装配：提供商与模块门都走 [PreferencesRepository]。
  factory LyricVisualizerAiThemeController.forPrefs(
    PreferencesRepository prefs, {
    required FushiDatabase Function() database,
    Future<void> Function(BuildContext context)? openAiSettings,
  }) => LyricVisualizerAiThemeController(
    resolveProvider: () =>
        prefs.resolveAiFeatureProvider(AiFeature.musicVisualizerTheme),
    autoGenerate: () => MusicPreferences(prefs).musicVisualizerAiThemeAuto,
    aiEnabled: () => prefs.moduleEnabled(ModuleId.ai),
    privacyOf: (LyricVisualizerAiThemeTrack track) async =>
        switch (track.path) {
          final String path => await MusicTrackPrivacy.load(
            database(),
            trackUid: track.uid,
            path: path,
            albumUid: track.albumUid,
          ),
          null => MusicTrackPrivacy.unknown,
        },
    openAiSettings: openAiSettings,
  );

  final AiProviderConfig? Function() _resolveProvider;
  final bool Function() _autoGenerate;
  final bool Function() _aiEnabled;
  final Future<MusicTrackPrivacy> Function(LyricVisualizerAiThemeTrack track)
  _privacyOf;
  final LyricVisualizerAiThemeStore _store;
  late final StreamSubscription<
    ({String trackUid, LyricVisualizerAiThemeRecord now})
  >
  _storeChanges;
  final LyricVisualizerAiThemeGenerator _generator;
  final int Function() _nowMs;

  /// 「去设置 › AI」（面板里没有提供商时的按钮）。null = 不给跳转按钮。
  final Future<void> Function(BuildContext context)? openAiSettings;

  static int _wallClockMs() => DateTime.now().millisecondsSinceEpoch;

  static Future<AiMusicVisualizerTheme?> _defaultGenerator({
    required AiProviderConfig provider,
    required String? title,
    required String? artist,
    required String lyricsSnippet,
  }) async {
    final AiChatClient client = AiChatClient(
      feature: AiFeature.musicVisualizerTheme,
    );
    try {
      return await requestAiMusicVisualizerTheme(
        client: client,
        provider: provider,
        title: title,
        artist: artist,
        lyricsSnippet: lyricsSnippet,
        uiLanguage: LocaleSettings.currentLocale.languageTag,
      );
    } finally {
      client.close();
    }
  }

  LyricVisualizerAiThemeTrack? _track;
  LyricVisualizerAiThemeRecord _record = LyricVisualizerAiThemeRecord.empty;
  LyricVisualizerAiThemeStatus _status = LyricVisualizerAiThemeStatus.idle;
  String? _failure;

  /// 正在生成的曲目 uid（只允许一首在途：换歌后旧请求的结果照样写进它自己的缓存）。
  final Set<String> _inFlight = <String>{};
  bool _disposed = false;

  /// 每首最近一次判定。锁可能中途改，自动生成前重新判；落盘按最近这次。
  final Map<String, Future<MusicTrackPrivacy>> _privacy =
      <String, Future<MusicTrackPrivacy>>{};

  /// 不能在本机留痕的歌的主题：只活到本控制器销毁。
  final Map<String, LyricVisualizerAiThemeRecord> _untraced =
      <String, LyricVisualizerAiThemeRecord>{};

  bool _autoBlocked = false;

  /// 当前这首受保护，不会自动发给 AI（面板据此说明）。
  bool get autoBlocked => _autoBlocked;

  Future<MusicTrackPrivacy> _judge(LyricVisualizerAiThemeTrack track) =>
      _privacy[track.uid] = () async {
        try {
          return await _privacyOf(track);
        } on Exception catch (e, stack) {
          // 判不了就当受保护：不自动发、不落盘。
          ErrorLogService.instance.log(
            'LyricVisualizerAiTheme.privacy',
            e,
            stack,
          );
          return MusicTrackPrivacy.unknown;
        }
      }();

  Future<bool> _mayLeaveTrace(String uid) async =>
      (await (_privacy[uid] ??
              Future<MusicTrackPrivacy>.value(MusicTrackPrivacy.unknown)))
          .mayLeaveTrace;

  Future<LyricVisualizerAiThemeRecord> _load(String uid) async =>
      await _mayLeaveTrace(uid)
      // 与写入排同一条队：排在前面的写入读得到，后面的会另发通知。
      ? (await _store.change(
          uid,
          (LyricVisualizerAiThemeRecord current) => current,
        )).after
      : _untraced[uid] ?? LyricVisualizerAiThemeRecord.empty;

  Future<LyricVisualizerAiThemeRecord> _change(
    String uid,
    LyricVisualizerAiThemeRecord Function(LyricVisualizerAiThemeRecord current)
    next,
  ) async => await _mayLeaveTrace(uid)
      ? (await _store.change(uid, next)).after
      : _untraced[uid] = next(
          _untraced[uid] ?? LyricVisualizerAiThemeRecord.empty,
        );

  /// 别处（外部 AI 写回、它的撤销）改了正在显示的这首：立即换上。自己改的那次记录已经一样，不重复
  /// 通知；还在读缓存的由 [attach] 读到新的。
  void _onStoreChange(
    ({String trackUid, LyricVisualizerAiThemeRecord now}) change,
  ) {
    if (_track?.uid != change.trackUid ||
        _status == LyricVisualizerAiThemeStatus.loading ||
        change.now.sameThemes(_record)) {
      return;
    }
    _set(() {
      _record = change.now;
      if (_status != LyricVisualizerAiThemeStatus.generating) {
        _status = LyricVisualizerAiThemeStatus.idle;
      }
    });
  }

  /// 入口是否显示（AI 模块开着）。没指派提供商时入口仍显示，点了引导去设置。
  bool get available => _aiEnabled();

  LyricVisualizerAiThemeTrack? get track => _track;
  LyricVisualizerAiThemeRecord get record => _record;
  LyricVisualizerAiThemeStatus get status => _status;

  /// 失败短码（已脱敏，交 `aiFailureText` 转文案）；`empty` = 回复不可用。
  String? get failure => _failure;

  AiMusicVisualizerTheme? get current => _record.current;

  /// 交给样式的主题：只认当前这首的记录（换歌后、读到新记录前不把上一首的配色套过来）。
  /// AI 模块关着时一律不套（与「从没配过 AI」一致）。
  LyricVisualizerTheme? themeFor(String trackUid, Brightness brightness) {
    if (_track?.uid != trackUid || !_aiEnabled()) return null;
    return _record.current?.toVisualizerTheme(brightness);
  }

  void _set(VoidCallback change) {
    if (_disposed) return;
    change();
    notifyListeners();
  }

  /// 宿主换到 [track] 时调。同一首重复调只更新歌词等信息，不重读；歌词这时才有定论的，
  /// 补上换歌那次没做的自动生成。
  Future<void> attach(LyricVisualizerAiThemeTrack track) async {
    final LyricVisualizerAiThemeTrack? before = _track;
    _track = track;
    if (before?.uid == track.uid) {
      if (before!.lyricsResolved || !track.lyricsResolved) return;
      // 宿主在 didUpdateWidget 里调，让出这一帧的建树再通知（同下）。
      await Future<void>.microtask(() {});
      await AiCallContext.detached(() => _autoGenerateFor(track.uid));
      return;
    }
    // 不在这里通知：宿主在 initState / didUpdateWidget 里调，同步通知会在建树中途 setState。
    // 宿主随后的 build 本来就会读到新状态（[themeFor] 对新 uid 先回 null）。
    _record = LyricVisualizerAiThemeRecord.empty;
    _failure = null;
    _autoBlocked = false;
    _status = _inFlight.contains(track.uid)
        ? LyricVisualizerAiThemeStatus.generating
        : LyricVisualizerAiThemeStatus.loading;
    final Future<MusicTrackPrivacy> judged = _judge(track);
    final LyricVisualizerAiThemeRecord loaded;
    final MusicTrackPrivacy privacy;
    try {
      privacy = await judged;
      loaded = await _load(track.uid);
    } on Object catch (e, stack) {
      ErrorLogService.instance.log('LyricVisualizerAiTheme.load', e, stack);
      if (_track?.uid != track.uid) return;
      _set(() {
        _failure = 'unexpected';
        _status = LyricVisualizerAiThemeStatus.failed;
      });
      return;
    }
    if (_disposed || _track?.uid != track.uid) return;
    _set(() {
      _record = loaded;
      _autoBlocked = !privacy.mayAutoShare;
      if (_status == LyricVisualizerAiThemeStatus.loading) {
        _status = LyricVisualizerAiThemeStatus.idle;
      }
    });
    await AiCallContext.detached(() => _autoGenerateFor(track.uid));
  }

  /// [uid] 那首还在播、歌词有定论、本机没有主题时自动生成一份。缓存还在读
  /// （[LyricVisualizerAiThemeStatus.loading]）就不做：读完的那次 [attach] 会再判。
  Future<void> _autoGenerateFor(String uid) async {
    final LyricVisualizerAiThemeTrack? track = _track;
    if (_disposed ||
        track == null ||
        track.uid != uid ||
        !track.lyricsResolved ||
        _status != LyricVisualizerAiThemeStatus.idle ||
        !_record.isEmpty ||
        !_autoGenerate() ||
        !_aiEnabled() ||
        _resolveProvider() == null) {
      return;
    }
    final MusicTrackPrivacy privacy = await _judge(track);
    // 等判定期间换了歌、开始手动生成或主题已经有了：不再自动生成。
    if (_disposed ||
        _track?.uid != uid ||
        _status != LyricVisualizerAiThemeStatus.idle ||
        !_record.isEmpty) {
      return;
    }
    if (_autoBlocked == privacy.mayAutoShare) {
      _set(() => _autoBlocked = !privacy.mayAutoShare);
    }
    if (!privacy.mayAutoShare) return;
    await generate(auto: true);
  }

  /// 为当前这首生成（覆盖已有的，旧的进上一版）。返回是否生成成功。
  /// 没有可用提供商：不发请求，手动时进 [LyricVisualizerAiThemeStatus.noProvider]。
  Future<bool> generate({bool auto = false}) async {
    final LyricVisualizerAiThemeTrack? track = _track;
    if (track == null || track.uid.isEmpty) return false;
    if (_inFlight.contains(track.uid)) return false;
    final AiProviderConfig? provider = _aiEnabled() ? _resolveProvider() : null;
    if (provider == null) {
      if (!auto) {
        _set(() => _status = LyricVisualizerAiThemeStatus.noProvider);
      }
      return false;
    }
    _inFlight.add(track.uid);
    _set(() {
      _status = LyricVisualizerAiThemeStatus.generating;
      _failure = null;
    });
    String? failure;
    try {
      final AiMusicVisualizerTheme? theme = await _generator(
        provider: provider,
        title: track.title,
        artist: track.artist,
        lyricsSnippet: aiVisualizerLyricsSnippet(track.timeline),
      );
      if (theme != null) {
        await _keep(track.uid, theme);
        return true;
      }
      failure = 'empty';
    } on AiChatFailure catch (e) {
      failure = e.message;
    } on Object catch (e, stack) {
      // 生成 / 落盘的任何失败都要收口成 failed：漏出去的话 [_status] 一直停在
      // generating，面板转圈、按钮不能再点（BUG-6312）。
      ErrorLogService.instance.log('LyricVisualizerAiTheme.generate', e, stack);
      failure = 'unexpected';
    } finally {
      _inFlight.remove(track.uid);
    }
    if (_track?.uid == track.uid) {
      _set(() {
        _failure = failure;
        _status = LyricVisualizerAiThemeStatus.failed;
      });
    }
    return false;
  }

  /// 把 [theme] 存成 [uid] 那首的当前主题（旧的进上一版），那首还在播就换上。
  Future<void> _keep(String uid, AiMusicVisualizerTheme theme) async {
    // 以存着的为底：换歌期间界面上的 _record 可能已经是别的歌。
    final LyricVisualizerAiThemeRecord next = await _change(
      uid,
      (LyricVisualizerAiThemeRecord current) =>
          current.replacedWith(theme, nowMs: _nowMs()),
    );
    if (_track?.uid != uid) return;
    _set(() {
      _record = next;
      _status = LyricVisualizerAiThemeStatus.idle;
    });
  }

  /// 撤销上一次改动（生成 / 改回封面取色 / 撤销都算）。
  Future<void> revert() async {
    final LyricVisualizerAiThemeTrack? track = _track;
    if (track == null || !_record.hasPrevious) return;
    final LyricVisualizerAiThemeRecord next = await _change(
      track.uid,
      (LyricVisualizerAiThemeRecord current) =>
          current.reverted(nowMs: _nowMs()),
    );
    if (_track?.uid != track.uid) return;
    _set(() {
      _record = next;
      _status = LyricVisualizerAiThemeStatus.idle;
    });
  }

  /// 改回封面取色（当前主题进上一版，可撤销）。
  Future<void> clear() async {
    final LyricVisualizerAiThemeTrack? track = _track;
    if (track == null || _record.current == null) return;
    final LyricVisualizerAiThemeRecord next = await _change(
      track.uid,
      (LyricVisualizerAiThemeRecord current) =>
          current.replacedWith(null, nowMs: _nowMs()),
    );
    if (_track?.uid != track.uid) return;
    _set(() {
      _record = next;
      _status = LyricVisualizerAiThemeStatus.idle;
    });
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_storeChanges.cancel());
    super.dispose();
  }
}
