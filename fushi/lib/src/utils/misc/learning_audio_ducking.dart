/// iOS：播放学习语音（单词发音、复习卡音频）时暂时压低其他 app 的声音，播完恢复
/// （反馈 L07-XukxxG）。可选，默认关。
///
/// `AVAudioSession` 整个 app 只有一个，语义（Apple 文档）：
/// - 类别选项 `duckOthers`：会话**激活期间**压低别家的声音，**停用**会话才恢复——只停
///   播放器不够，必须 `setActive(false)`；
/// - `notifyOthersOnDeactivation` 只在停用时有意义：通知被本会话打断的 app 可以续播。
///
/// 会话是有声书 / 视频 / 音乐共用的：替它们停用会话会掐断它们的声音。所以 app 内有媒体
/// 播放会话（[MediaPlaybackActivity]）时一律不压低、不停用，保持各自现状；压低期间别的
/// 媒体重新 `configure` 了会话，也不拿旧配置盖回去。
///
/// Android 不经这里：短预览不申请音频焦点（BUG-3311 / BUG-5505）。
library;

import 'package:audio_session/audio_session.dart';
import 'package:fushi_engine/media/media_playback_activity.dart';

import 'package:fushi/src/platform/host_platform.dart';
import 'package:fushi/src/settings/setting_applicability.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

/// 只有 iOS 有这项设置（设置行显隐与运行时共用）。
final SettingApplicability learningAudioDuckingApplicability =
    SettingApplicability(
      id: 'lookup.audio_duck_others',
      appliesWhen: (SettingApplicabilityInputs _) => hostPlatform.isIOS,
    );

/// 这台设备上此刻的生效值。
bool effectiveLearningAudioDucking(
  SettingApplicabilityInputs inputs,
  bool stored,
) => learningAudioDuckingApplicability.effective(
  inputs,
  stored: stored,
  inert: false,
);

/// 生效值的读口（主进程的 AppModel 装配）；每次现取，不另存副本。没装就是关。
bool Function() learningAudioDuckingEnabledReader = _disabled;

bool _disabled() => false;

/// 压低用到的系统会话操作（测试换成记录器）。
abstract interface class DuckingAudioSession {
  /// 会话当前配置；从没配置过为 null。
  Future<AudioSessionConfiguration?> configuration();

  Future<void> configure(AudioSessionConfiguration configuration);

  /// 停用会话并通知别家可以恢复。
  Future<void> deactivate();
}

/// 真实会话（audio_session 插件）。
class SystemDuckingAudioSession implements DuckingAudioSession {
  const SystemDuckingAudioSession();

  @override
  Future<AudioSessionConfiguration?> configuration() async =>
      (await AudioSession.instance).configuration;

  @override
  Future<void> configure(AudioSessionConfiguration configuration) async =>
      (await AudioSession.instance).configure(configuration);

  @override
  Future<void> deactivate() async {
    await (await AudioSession.instance).setActive(
      false,
      avAudioSessionSetActiveOptions:
          AVAudioSessionSetActiveOptions.notifyOthersOnDeactivation,
    );
  }
}

/// 压低期间的会话配置。激活由 just_audio 的 `play()` 做（`setActive(true)`）。
const AudioSessionConfiguration learningAudioDuckingConfiguration =
    AudioSessionConfiguration(
      avAudioSessionCategory: AVAudioSessionCategory.playback,
      avAudioSessionCategoryOptions: AVAudioSessionCategoryOptions.duckOthers,
      avAudioSessionMode: AVAudioSessionMode.defaultMode,
      avAudioSessionRouteSharingPolicy:
          AVAudioSessionRouteSharingPolicy.defaultPolicy,
      avAudioSessionSetActiveOptions: AVAudioSessionSetActiveOptions.none,
      androidAudioAttributes: AndroidAudioAttributes(
        contentType: AndroidAudioContentType.speech,
        usage: AndroidAudioUsage.assistanceAccessibility,
      ),
      androidAudioFocusGainType: AndroidAudioFocusGainType.gainTransientMayDuck,
    );

/// 会话压低状态的唯一持有者。[acquire] / [release] 不可重入，由
/// `DesktopAudioPlayback` 的激活串行队列依次调用。
class LearningAudioDucking {
  LearningAudioDucking({
    DuckingAudioSession session = const SystemDuckingAudioSession(),
    bool Function()? enabled,
    bool Function()? appMediaActive,
  }) : _session = session,
       _enabled = enabled ?? (() => learningAudioDuckingEnabledReader()),
       _appMediaActive =
           appMediaActive ?? (() => MediaPlaybackActivity.instance.isActive);

  final DuckingAudioSession _session;
  final bool Function() _enabled;
  final bool Function() _appMediaActive;

  bool _held = false;
  AudioSessionConfiguration? _previous;

  /// 会话正按压低配置占着，欠一次 [release]。
  bool get held => _held;

  /// 此刻开播的学习语音要不要压低别家。
  bool get wanted => _enabled() && !_appMediaActive();

  /// 开播前调：把会话换成压低配置，记下原配置。失败只记日志——片段照常播，只是不压低。
  Future<void> acquire() async {
    try {
      final AudioSessionConfiguration? current = await _session.configuration();
      if (_held && _isOurs(current)) return;
      // 上次还原没成功时会话还是压低配置，不能把它当成要还原的原配置。
      _previous = _isOurs(current) ? null : current;
      _held = true;
      await _session.configure(learningAudioDuckingConfiguration);
    } on Object catch (e, stack) {
      ErrorLogService.instance.log('LearningAudioDucking.acquire', e, stack);
    }
  }

  /// 播完 / 中断后调（播放器要先停下）：停用会话让别家恢复，再还原配置。
  Future<void> release() async {
    if (!_held) return;
    _held = false;
    final AudioSessionConfiguration? previous = _previous;
    _previous = null;
    try {
      // 压低期间别的媒体重新配置过会话：会话归它了，不停用、也不盖回旧配置。
      if (!_isOurs(await _session.configuration())) return;
      if (!_appMediaActive()) await _deactivate();
      // 从没配置过时还原成 audio_session 首次激活会用的缺省配置。
      await _session.configure(
        previous ?? const AudioSessionConfiguration.music(),
      );
    } on Object catch (e, stack) {
      ErrorLogService.instance.log('LearningAudioDucking.restore', e, stack);
    }
  }

  /// 停用失败不挡配置还原（Apple：还有音频 I/O 在跑时会报「正忙」，但会话照样停用）。
  Future<void> _deactivate() async {
    try {
      await _session.deactivate();
    } on Object catch (e, stack) {
      ErrorLogService.instance.log('LearningAudioDucking.deactivate', e, stack);
    }
  }

  /// 按内容比：插件会把配置经通道广播回来，拿到的不一定是同一个实例。
  static bool _isOurs(AudioSessionConfiguration? configuration) =>
      configuration != null &&
      _deepEquals(
        configuration.toJson(),
        learningAudioDuckingConfiguration.toJson(),
      );

  static bool _deepEquals(Object? a, Object? b) {
    if (a is Map && b is Map) {
      return a.length == b.length &&
          a.keys.every(
            (Object? k) => b.containsKey(k) && _deepEquals(a[k], b[k]),
          );
    }
    return a == b;
  }
}
