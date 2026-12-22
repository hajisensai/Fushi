import 'dart:async';
import 'dart:io';

import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:fushi/src/storage/app_storage_areas.dart' show AppStorageArea;
import 'package:fushi_engine/foundation/engine_paths.dart' show appScratchPath;
import 'package:just_audio/just_audio.dart';

import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/learning_audio_ducking.dart';

/// Serializes the asynchronous operations that toggle a shared just_audio
/// player's platform activation, so two playback cycles can never interleave on
/// the single, never-disposed player id (BUG-342).
///
/// Every [run] body executes strictly one-at-a-time on a single future chain:
/// a queued body only starts after the previously queued body has fully settled
/// (returned or thrown). The chain itself always advances on a resolved future
/// so one failing body never stalls later callers, while each caller still
/// observes its own body's result or error.
///
/// `run` bodies must `await` *every* asynchronous operation that changes
/// activation — including `player.play()`, which in just_audio toggles
/// `_setPlatformActive(true)` when the native platform was not already active
/// (just_audio.dart play(): the `else` branch at L960-965). Leaving any such
/// operation un-awaited (fire-and-forget) lets the next body start while the
/// previous activation is still in flight, re-opening the exact interleaving
/// this queue exists to prevent.
///
/// [preempt] gives `stop` priority semantics: it bumps a generation counter so
/// a queued playback body that has not yet reached its `play()` step can detect
/// it has been superseded ([generation]) and bail out before starting a new
/// activation, instead of fighting an incoming dismiss-stop.
@visibleForTesting
class AudioActivationQueue {
  AudioActivationQueue();

  Future<void> _tail = Future<void>.value();
  int _generation = 0;

  /// Monotonically increasing token bumped by [preempt]. A playback body
  /// captures this before yielding and re-checks it before activating; a change
  /// means a newer stop superseded it.
  int get generation => _generation;

  /// Signals that any in-flight or queued playback should consider itself
  /// superseded (e.g. a dismiss-stop arrived). Returns the new generation.
  int preempt() => ++_generation;

  Future<T> run<T>(Future<T> Function() action) {
    final Completer<T> result = Completer<T>();
    _tail = _tail.then((_) async {
      try {
        result.complete(await action());
      } catch (e, stack) {
        result.completeError(e, stack);
      }
    });
    return result.future;
  }
}

/// Desktop (Windows/macOS/Linux) preview playback via just_audio (the media_kit
/// backend, initialised in main.dart). Mirrors the Android native MediaPlayer
/// used for the dictionary popup "play pronunciation" button — both local files
/// and remote URLs (Forvo / JapanesePod, etc.).
/// just_audio 在本平台走 media_kit 后端（`main.dart` 的 `JustAudioMediaKit.ensureInitialized()`
/// 用缺省参数：只接管 Windows / Linux），其余平台走 just_audio 自带的原生实现
/// （Android ExoPlayer、iOS / macOS AVPlayer）。
///
/// 两种后端的 `AudioPlayer.play()` **Future 语义不同**，这是平台契约，不是特例：
/// - media_kit：平台 `play` 请求一被接受就返回，`play()` 很快完成。
/// - 原生：just_audio 原生侧把这次 `play` 的结果挂起（Android `AudioPlayer.java` 的
///   `playResult`、darwin `AudioPlayer.m` 的 `_playResult`），直到**暂停 / 播完 / 释放**才
///   回复——`play()` 的 Future 覆盖整段播放（just_audio README：`await player.play()`
///   = 播放并等它结束）。
bool get justAudioUsesMediaKitBackend => Platform.isWindows || Platform.isLinux;

/// 共用预览播放器是否让 just_audio 在每次 `play()` 时激活 `audio_session`。
///
/// just_audio 缺省 `handleAudioSessionActivation: true`：每次 `play()` 先
/// `AudioSession.setActive(true)`，在 Android 上就是按会话配置（缺省 / 音乐会话都是
/// `AUDIOFOCUS_GAIN`）向系统申请音频焦点——后台别家 app 的音乐每读一个词就被暂停再恢复
/// （反馈 E--G5mP95S：复习卡发音 / 自动播放）。这与 BUG-3311 定下的意图矛盾：读一个
/// 一两秒的词 / 卡面音频不申请任何焦点，与用户正在听的东西叠播（查词发音已改走不申请焦点的
/// 原生 MediaPlayer）。所以 Android 上关掉；iOS / macOS 保留——AVPlayer 不经激活时落在缺省
/// 的 soloAmbient 类别，照样打断别家音频且受静音键影响，关掉只会更糟；Windows / Linux 上
/// audio_session 是空实现，开关无影响。
///
/// 这只管「每次 play() 自动激活」；长时连续播放（漫画朗读会话）仍要焦点（BUG-3311：长时播放
/// 保留焦点、收中断回调），由 [DesktopAudioPlayback.holdLongPlayback] 按会话显式激活 / 释放。
@visibleForTesting
bool previewPlayerHandlesAudioSession({required bool isAndroid}) => !isAndroid;

/// 长时连续播放会话申请音频焦点用的 Android 参数：朗读是语音、`AUDIOFOCUS_GAIN`（与 just_audio
/// 原先每次 play() 申请的同一档：别家音乐暂停；来电 / 别家抢焦点时经 audio_session 的中断流
/// 让共用播放器暂停）。只作为 `setActive` 的覆盖参数传，不 `configure` 全局会话（音乐 / 有声书
/// 各自 configure 的配置不被改掉）。
const AndroidAudioAttributes longPlaybackAndroidAudioAttributes =
    AndroidAudioAttributes(
      contentType: AndroidAudioContentType.speech,
      usage: AndroidAudioUsage.media,
    );

/// 真实的会话激活：`AudioSession.setActive`（Android 上 request / abandon 音频焦点）。
Future<bool> _setAudioSessionActive(bool active) async {
  final AudioSession session = await AudioSession.instance;
  return session.setActive(
    active,
    androidAudioFocusGainType: AndroidAudioFocusGainType.gain,
    androidAudioAttributes: longPlaybackAndroidAudioAttributes,
  );
}

class DesktopAudioPlayback {
  const DesktopAudioPlayback._();

  static AudioPlayer _player = AudioPlayer(
    handleAudioSessionActivation: _playerHandlesSession,
  );

  /// `_player.play()` 的 Future 是否覆盖整段播放（见 [justAudioUsesMediaKitBackend]）。
  static bool _playFutureSpansPlayback = !justAudioUsesMediaKitBackend;

  /// 共用播放器是否每次 play() 自己激活会话（见 [previewPlayerHandlesAudioSession]）。
  static bool _playerHandlesSession = previewPlayerHandlesAudioSession(
    isAndroid: Platform.isAndroid,
  );

  /// 会话激活的实现（测试换成记录器）。
  static Future<bool> Function(bool active) _sessionActivator =
      _setAudioSessionActive;

  /// 正在持有长时播放焦点的会话（[holdLongPlayback] 的 owner）。
  static final Set<Object> _longPlaybackOwners = <Object>{};

  /// 长时连续播放（漫画朗读会话）按次决定音频焦点（BUG-5505）：[owner] 开始往下读时
  /// `active: true`，暂停 / 停止 / 读完 / 页面销毁时 `active: false`（重复调用无害）。
  /// 有 owner 持有时激活会话（Android：speech + `AUDIOFOCUS_GAIN`，见
  /// [longPlaybackAndroidAudioAttributes]），最后一个释放时 `setActive(false)` 交还焦点。
  ///
  /// 短预览（复习卡发音、卡面自动播放、查词试听）不调它，Android 上就不申请焦点、与别家
  /// 音乐叠播。共用播放器每次 play() 自己激活会话的平台（iOS / macOS，及会话为空实现的
  /// Windows / Linux）这里什么都不做。
  static Future<void> holdLongPlayback(
    Object owner, {
    required bool active,
  }) async {
    if (_playerHandlesSession) return;
    final bool wasHeld = _longPlaybackOwners.isNotEmpty;
    if (active) {
      _longPlaybackOwners.add(owner);
    } else {
      _longPlaybackOwners.remove(owner);
    }
    final bool held = _longPlaybackOwners.isNotEmpty;
    if (held == wasHeld) return;
    try {
      final bool ok = await _sessionActivator(held);
      if (!ok && held) {
        ErrorLogService.instance.logDiagnostic(
          'DesktopAudioPlayback.holdLongPlayback',
          'audio focus request denied',
        );
      }
    } catch (e, stack) {
      ErrorLogService.instance.log(
        'DesktopAudioPlayback.holdLongPlayback',
        e,
        stack,
      );
    }
  }

  /// 学习语音播放期间压低别家声音（iOS 可选，[LearningAudioDucking]）。
  static LearningAudioDucking _ducking = LearningAudioDucking();

  /// 连着播几段的学习语音序列（复习卡自动播放）：段与段之间不松开压低。
  static final Set<Object> _learningSequenceOwners = <Object>{};

  /// 每个播放周期自增：播完的收尾据此知道播放器是否已换给下一段。
  static int _cycle = 0;

  /// 有一段压低着别家的学习语音还没到终态。
  static bool _duckedClipLive = false;

  /// [stop] 被调过的次数代号；调用方据此分辨「没播成」与「被停掉」。
  static int get stopGeneration => _activation.generation;

  /// 学习语音序列起止（[owner] 重复调用无害）。序列里两段之间有找文件 / 合成的空隙，
  /// 不按住的话背景音每段之间都会弹回来再压下去。
  static void holdLearningSequence(Object owner, {required bool active}) {
    if (active) {
      _learningSequenceOwners.add(owner);
      return;
    }
    if (!_learningSequenceOwners.remove(owner)) return;
    if (_learningSequenceOwners.isNotEmpty || !_ducking.held) return;
    unawaited(
      _activation.run<void>(() async {
        if (!_duckedClipLive) await _releaseDucking();
      }),
    );
  }

  /// 恢复别家的声音；只在 [_activation] 队列里调。先停播放器：还在跑的音频 I/O 会让
  /// 停用会话报「正忙」。
  static Future<void> _releaseDucking() async {
    if (!_ducking.held || _learningSequenceOwners.isNotEmpty) return;
    try {
      await _player.stop();
    } on Object catch (e, stack) {
      ErrorLogService.instance.log('DesktopAudioPlayback.ducking', e, stack);
    }
    await _ducking.release();
  }

  /// 这段播到终态（播完 / 被停 / 来电等打断而暂停）就恢复别家的声音。
  static Future<void> _releaseWhenClipEnds(int cycle) async {
    try {
      // `play()` 刚调完时流里可能还是开播前的状态，先等到「在播」再等终态。
      await _player.playerStateStream
          .skipWhile((PlayerState s) => !s.playing)
          .firstWhere(
            (PlayerState s) =>
                s.processingState == ProcessingState.completed ||
                s.processingState == ProcessingState.idle ||
                !s.playing,
          );
    } on Object catch (e, stack) {
      ErrorLogService.instance.log('DesktopAudioPlayback.ducking', e, stack);
    }
    await _activation.run<void>(() async {
      if (cycle != _cycle) return;
      _duckedClipLive = false;
      await _releaseDucking();
    });
  }

  /// 测试钩子：换成假播放器（[playFutureSpansPlayback] 模拟后端的 `play()` 语义），
  /// 重置串行队列；[skipWarmUp] 跳过冷启动预热（它要 path_provider 与真实设备）。
  @visibleForTesting
  static void debugReset({
    required AudioPlayer player,
    required bool playFutureSpansPlayback,
    bool skipWarmUp = true,
    bool? playerHandlesSession,
    Future<bool> Function(bool active)? sessionActivator,
    LearningAudioDucking? ducking,
  }) {
    _player = player;
    _playFutureSpansPlayback = playFutureSpansPlayback;
    _playerHandlesSession =
        playerHandlesSession ??
        previewPlayerHandlesAudioSession(isAndroid: Platform.isAndroid);
    _sessionActivator = sessionActivator ?? _setAudioSessionActive;
    _longPlaybackOwners.clear();
    _ducking = ducking ?? LearningAudioDucking();
    _learningSequenceOwners.clear();
    _cycle = 0;
    _duckedClipLive = false;
    _activation = AudioActivationQueue();
    _warmUpQueued = skipWarmUp;
  }

  /// Serializes every operation that changes the shared [_player]'s platform
  /// activation (`stop` ↔ `load` ↔ `play`). The single shared player keeps one
  /// fixed just_audio player id for the whole process; just_audio's
  /// `_setPlatformActive` toggles the native (media_kit) platform on/off under
  /// that id, and the activating call registers the id with media_kit via
  /// `init(id)` (just_audio.dart `_setPlatformActive` → `setPlatform` →
  /// `_pluginPlatform.init`, L1411) *before* it checks whether a newer
  /// activation interrupted it (`checkInterruption` after init, L1428).
  ///
  /// If two playback cycles overlap (e.g. rapid auto-read / manual re-taps of
  /// successive lookups), cycle A's `play()` can register the id during its
  /// activation while cycle B supersedes it; A then throws the `abort`
  /// exception (L1314-1317) *after* it already registered the id, leaking a
  /// native player whose id is never disposed. Every later activation calls
  /// `init` with the same id and just_audio_media_kit throws
  /// `Player <id> already exists!`, so all preview/auto-read audio goes silent
  /// until the app restarts (BUG-342).
  ///
  /// Chaining the activation-changing work on one queue guarantees the
  /// `stop`→`load`→`play` cycles never interleave on the shared id. Crucially
  /// `play()` is **awaited inside the run body** because it is the second
  /// activation trigger: just_audio's play() calls `_setPlatformActive(true)`
  /// in its `else` branch (L960-965) when the platform was not already active.
  /// Awaiting it keeps that activation inside the serial boundary. It does
  /// **not** block for the clip's full duration: just_audio's play() returns as
  /// soon as `playCompleter` resolves (L971), and that completer fires the
  /// moment the native play request is accepted (`_sendPlayRequest` →
  /// `await platform.play()`, L997), not when playback ends. So the body
  /// settles once activation is stable, while the clip keeps playing.
  static AudioActivationQueue _activation = AudioActivationQueue();

  /// 是否已把冷启动预热排进 [_activation] 队列，避免重复入队（幂等）。
  static bool _warmUpQueued = false;

  /// 冷启动惰性预热（BUG-1015 / BUG-1690）。
  ///
  /// just_audio_media_kit 在**进程内第一次**把播放平台激活（`_setPlatformActive(true)`
  /// → media_kit `Player.init`）时，第一段真实播放的音频输出会被这次冷激活吞掉：表现
  /// 为「本次 app 启动后第一次查词自动发音没声音、点第二次才响」（BUG-1015）。修法是
  /// 用一段极短的**全零 PCM 静音**（[_silentWavBytes]）先走一遍 `stop→load→play`，把
  /// 冷激活的首帧空窗在无声中消耗掉。
  ///
  /// 但预热**不能放在 app 启动时**（BUG-1690）：预热本质是在真实音频输出设备上开一条
  /// 渲染流——iOS 上这会激活音频会话、直接暂停其他 app 正在播的音乐；蓝牙多点/独占
  /// 设备上会把输出抢过来。「启动 app 打断音乐」的根因就是这条启动期音频流。
  ///
  /// 根因修法：预热改为**惰性**——首次真实播放（[playUrl]/[playFile] → [_play]）在
  /// 入队自己的播放周期**之前**，同步把预热周期排进同一条 [_activation] FIFO 串行队列。
  /// 队列保证预热完整跑完（含等静音片播放完成，见 body 内注释）后真实播放才开始，
  /// BUG-1015 的保护不变；而启动路径从此不碰音频设备，天然不可能打断任何音乐。
  ///
  /// 必须是**同步方法、内部无 await 先于入队**：否则触发它的那次真实播放可能先入队，
  /// FIFO 顺序被破坏，首个真实播放又撞上冷激活。临时文件的异步创建挪进队列 body 内。
  /// volume 0 + 全零采样双重保证无任何可听声响；任何失败都吞掉并记日志，绝不影响
  /// 触发它的真实播放。Android 不经本类（原生 MediaPlayer 无此冷启动），无需门控。
  ///
  /// 压低别家声音的学习语音（[LearningAudioDucking]，只在 iOS）不触发预热：预热治的是
  /// media_kit 的冷激活，iOS 走 AVPlayer；而预热会按不压低的配置激活会话，正好打断
  /// 本来要留着的背景音。
  static void _ensureWarmUpQueued() {
    if (_warmUpQueued) return;
    _warmUpQueued = true;
    _activation.run<void>(() async {
      try {
        final File silent = File(
          appScratchPath(AppStorageArea.audioWarmupTemp),
        );
        if (!silent.existsSync()) {
          silent.parent.createSync(recursive: true);
          silent.writeAsBytesSync(_silentWavBytes());
        }
        await _player.stop();
        await _player.setVolume(0.0);
        await _player.setFilePath(silent.path);
        final Stopwatch clock = Stopwatch()..start();
        await _player.play();
        // 等静音片走到**播放器自己的终态**再放行队列里的下一个（真实）播放周期：
        // 真实周期开头就是 `stop()`，而 just_audio 的 stop() 会把原生 mpv 播放器整个
        // 销毁重建（`_setPlatformActive(false)` → disposePlayer）。若此刻设备还没完成
        // 冷启动就把预热掐掉，预热等于白做，冷激活空窗漏给用户听得见的那次播放，
        // BUG-1015 复发（BUG-2495 的日志正是这条路径：2s 定时器到期 → 拆掉冷播放器）。
        //
        // 「设备热没热」不能由固定时钟判定：mpv 在 `pause=false` 后才首次打开 WASAPI /
        // CoreAudio 输出设备，休眠的 HDMI/蓝牙设备唤醒可到数秒。终态由播放器给出：
        // `completed` = 静音片播完（设备已出声）；`idle` = 平台出错被 just_audio 自动
        // 停用（0.9.x 丢掉 errorCode，只剩这个信号），两者都该立即放行。时钟只做
        // 卡死保险丝（设备永远打不开时不能把整条队列钉死、让此后所有查词发音全哑）。
        final ProcessingState end = await _player.processingStateStream
            .firstWhere(
              (ProcessingState s) =>
                  s == ProcessingState.completed || s == ProcessingState.idle,
            )
            .timeout(_warmUpStuckValve);
        clock.stop();
        ErrorLogService.instance.logDiagnostic(
          'DesktopAudioPlayback.warmUp',
          'silent clip reached $end in ${clock.elapsedMilliseconds}ms',
        );
      } catch (e, stack) {
        ErrorLogService.instance.log('DesktopAudioPlayback.warmUp', e, stack);
      }
    });
  }

  /// 预热等待的卡死保险丝：只在输出设备**永远**打不开（既不 completed 也不 idle）时
  /// 触发，防止串行队列被钉死。它**不是**「预热预算」——正常冷启动无论多慢都由
  /// 播放器终态放行，不该被这个值截断（BUG-2495：原 2s 预算在设备唤醒慢时到期，
  /// 反把正在冷启动的播放器拆掉）。
  static const Duration _warmUpStuckValve = Duration(seconds: 15);

  /// 构造一段 ~0.1s、8kHz、单声道、16-bit 的**全零（静音）** PCM WAV 字节。
  /// 只为触发 media_kit 首次平台激活，内容全零故绝对无声。
  static Uint8List _silentWavBytes() {
    const int sampleRate = 8000;
    const int channels = 1;
    const int bitsPerSample = 16;
    const int sampleCount = 800; // 0.1s
    const int dataSize = sampleCount * channels * (bitsPerSample ~/ 8);
    const int byteRate = sampleRate * channels * (bitsPerSample ~/ 8);
    const int blockAlign = channels * (bitsPerSample ~/ 8);
    final ByteData bd = ByteData(44 + dataSize);
    void writeAscii(int offset, String s) {
      for (int i = 0; i < s.length; i++) {
        bd.setUint8(offset + i, s.codeUnitAt(i));
      }
    }

    writeAscii(0, 'RIFF');
    bd.setUint32(4, 36 + dataSize, Endian.little);
    writeAscii(8, 'WAVE');
    writeAscii(12, 'fmt ');
    bd.setUint32(16, 16, Endian.little); // subchunk1 size (PCM)
    bd.setUint16(20, 1, Endian.little); // audioFormat = PCM
    bd.setUint16(22, channels, Endian.little);
    bd.setUint32(24, sampleRate, Endian.little);
    bd.setUint32(28, byteRate, Endian.little);
    bd.setUint16(32, blockAlign, Endian.little);
    bd.setUint16(34, bitsPerSample, Endian.little);
    writeAscii(36, 'data');
    bd.setUint32(40, dataSize, Endian.little);
    // data 区保持 ByteData 默认全零 = 静音。
    return bd.buffer.asUint8List();
  }

  /// 测试钩子：暴露静音预热 WAV 字节，供守卫断言其为合法全零 PCM WAV。
  @visibleForTesting
  static Uint8List debugSilentWavBytes() => _silentWavBytes();

  /// [learning]：短时学习语音（单词发音、复习卡音频），用户开了「压低其他音频」时按
  /// [LearningAudioDucking] 播。朗读、台词、句子片段等不传，行为不变。
  static Future<bool> playUrl(
    String url, {
    double volume = 1.0,
    double speed = 1.0,
    bool learning = false,
  }) => _play(() => _player.setUrl(url), 'playUrl', volume, speed, learning);

  /// [speed] 是倍速（变速不变调）。共用播放器每次开播都重设倍速，默认 1.0，
  /// 上一段 TTS 的倍速不会带到下一段单词音频上。
  static Future<bool> playFile(
    String path, {
    double volume = 1.0,
    double speed = 1.0,
    bool learning = false,
  }) => _play(
    () => _player.setFilePath(path),
    'playFile',
    volume,
    speed,
    learning,
  );

  /// 播一个本地文件并等它结束（复习卡面按顺序自动播放多段音频用）。
  ///
  /// 返回 true = 自然播完；false = 没能开播，或中途被别的播放 / [stop] 打断
  /// （共用播放器上一换内容就先 stop，状态回到 idle）。调用方据此决定还要不要
  /// 接着播下一段：被打断说明用户在别处点了播放，不该再抢回来。
  static Future<bool> playFileToEnd(
    String path, {
    double volume = 1.0,
    double speed = 1.0,
    bool learning = false,
  }) async {
    if (!await playFile(
      path,
      volume: volume,
      speed: speed,
      learning: learning,
    )) {
      return false;
    }
    final PlayerState end = await _player.playerStateStream.firstWhere(
      (PlayerState s) =>
          s.processingState == ProcessingState.completed ||
          s.processingState == ProcessingState.idle ||
          !s.playing,
    );
    return end.processingState == ProcessingState.completed;
  }

  static Future<bool> _play(
    Future<Duration?> Function() load,
    String tag,
    double volume,
    double speed,
    bool learning,
  ) {
    // Only players that activate the session on play() (iOS) can duck.
    final bool duck = learning && _playerHandlesSession && _ducking.wanted;
    // Lazy cold-start warm-up (BUG-1015/BUG-1690): queue the silent warm-up
    // cycle BEFORE this real cycle. Must stay synchronous up to this point so
    // FIFO order on _activation is guaranteed.
    if (!duck) _ensureWarmUpQueued();
    // Capture the activation generation at submission time. If a dismiss-stop
    // (which calls _activation.preempt()) supersedes this cycle before its body
    // reaches play(), the body bails out before starting a new activation
    // rather than racing the incoming stop.
    final int submittedGeneration = _activation.generation;
    return _activation.run<bool>(() async {
      final int cycle = ++_cycle;
      _duckedClipLive = false;
      try {
        await _player.stop();
        // The previous clip ducked but this one must not (read-aloud, or in-app
        // media has started since): give the session back before loading.
        if (!duck) await _ducking.release();
        if (_activation.generation != submittedGeneration) {
          // A stop superseded this playback while it was queued/loading; do not
          // start a fresh activation only to be torn down immediately.
          // BUG-1127 — log the bail: this used to be a fully silent swallow
          // (return false, zero traces), the same observability blind spot that
          // mis-rooted BUG-1015.
          ErrorLogService.instance.logDiagnostic(
            'DesktopAudioPlayback.$tag',
            'preempted by stop() before load — playback dropped',
          );
          return false;
        }
        await _player.setVolume(volume.clamp(0.0, 1.0));
        await _player.setSpeed(speed.isFinite && speed > 0 ? speed : 1.0);
        await load();
        // In-app media may have started while the clip was loading.
        final bool ducked = duck && _ducking.wanted;
        if (ducked) {
          await _ducking.acquire();
        } else {
          await _ducking.release();
        }
        if (_activation.generation != submittedGeneration) {
          // BUG-1127 — same as above, after load: observable, never silent.
          ErrorLogService.instance.logDiagnostic(
            'DesktopAudioPlayback.$tag',
            'preempted by stop() after load — playback dropped',
          );
          return false;
        }
        // play() can also toggle platform activation (_setPlatformActive(true)
        // in just_audio's play() else-branch). On the media_kit backend its
        // Future settles once the play request is accepted, so it is awaited
        // inside this serial body (BUG-342: activation must not escape).
        //
        // On the native backends (ExoPlayer / AVPlayer) the very same Future
        // only settles when playback pauses / completes / is released — it
        // spans the whole clip. Awaiting it here held the serial queue for the
        // clip's full length: a stop() (card change / flip / leaving review)
        // queued behind it could not run, the old clip played to its end and
        // the next card's audio only started afterwards (N-JACNGS-K /
        // MljlXfzZzL). There load() has already activated the platform
        // (preload), so play() only sends the play request (_sendPlayRequest
        // branch) — nothing left to serialize, and the request is ordered on
        // the platform channel before any later stop. The playback's end is
        // observed by [playFileToEnd] via playerStateStream; failures still
        // reach the error log.
        final Future<void> play = _player.play();
        if (ducked) {
          _duckedClipLive = true;
          unawaited(_releaseWhenClipEnds(cycle));
        }
        if (_playFutureSpansPlayback) {
          unawaited(
            play.catchError((Object e, StackTrace stack) {
              ErrorLogService.instance.log(
                'DesktopAudioPlayback.$tag',
                e,
                stack,
              );
            }),
          );
        } else {
          await play;
        }
        return true;
      } catch (e, stack) {
        ErrorLogService.instance.log('DesktopAudioPlayback.$tag', e, stack);
        // Still ducked from the clip this one replaced, or from acquire().
        await _releaseDucking();
        return false;
      }
    });
  }

  /// stop 在队列里排队超过这个时长就留一条诊断：stop 只该排在一次 stop→load→play
  /// 周期之后（毫秒级），排得久说明有周期把队列占住了（原生后端曾经把整段播放
  /// 留在队列里，换卡停不下上一张卡的音频）。只是取证阈值，不影响行为。
  static const Duration _slowStopReport = Duration(milliseconds: 750);

  static Future<void> stop() {
    // Preempt first (synchronously) so any playback cycle still queued/loading
    // sees a newer generation and bails before activating; then enqueue the
    // real stop so it runs serially on the same chain (no interleaving with a
    // load/play already past its check).
    _activation.preempt();
    final Stopwatch queued = Stopwatch()..start();
    return _activation.run<void>(() async {
      queued.stop();
      if (queued.elapsed > _slowStopReport) {
        ErrorLogService.instance.logDiagnostic(
          'DesktopAudioPlayback.stop',
          'stop waited ${queued.elapsedMilliseconds}ms behind a playback cycle',
        );
      }
      try {
        await _player.stop();
      } catch (_) {
        // Stopping an idle player is harmless.
      }
      _duckedClipLive = false;
      await _releaseDucking();
    });
  }
}
