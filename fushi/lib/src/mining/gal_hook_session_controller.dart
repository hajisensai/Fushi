import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:fushi/src/storage/app_storage_areas.dart' show AppStorageArea;
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_core/entity_write_gate.dart';
import 'package:fushi_engine/mining/metadata/galgame_metadata_source.dart';

import 'package:fushi/src/mining/adts_duration.dart';
import 'package:fushi/src/mining/gal_game_exit_watch.dart';
import 'package:fushi/src/mining/galgame_process_group.dart';
import 'package:fushi/src/mining/galgame_audio_encode.dart';
import 'package:fushi/src/mining/galgame_char_count.dart';
import 'package:fushi/src/mining/galgame_audio_source.dart';
import 'package:fushi/src/mining/galgame_helper_installer.dart';
import 'package:fushi/src/mining/galgame_japanese_locale.dart';
import 'package:fushi/src/mining/galgame_hook_code_profile.dart';
import 'package:fushi/src/mining/galgame_hook_runtime_stage.dart';
import 'package:fushi/src/mining/galgame_library.dart';
import 'package:fushi/src/mining/galgame_line_voice_window.dart';
import 'package:fushi/src/mining/gal_loopback_voice_detector.dart';
import 'package:fushi/src/mining/galgame_play_tracker.dart';
import 'package:fushi/src/mining/galgame_repository.dart';
import 'package:fushi/src/mining/galgame_scrape_controller.dart';
import 'package:fushi/src/presence/presence_activity.dart';
import 'package:fushi/src/presence/presence_hub.dart';
import 'package:fushi/src/mining/gal_hook_tick_clock.dart';
import 'package:fushi/src/mining/gal_mining_settings.dart';
import 'package:fushi/src/mining/gal_measured_text_feed.dart';
import 'package:fushi/src/mining/gal_ocr_line_source.dart';
import 'package:fushi/src/mining/knife_text_websocket.dart';
import 'package:fushi/src/mining/gal_voice_resource_name.dart';
import 'package:fushi/src/mining/tyrano_dom/tyrano_dom_attach_probe.dart';
import 'package:fushi/src/mining/tyrano_dom/tyrano_dom_feed.dart';
import 'package:fushi/src/mining/tyrano_dom/tyrano_dom_frame.dart';
import 'package:fushi/src/mining/tyrano_dom/tyrano_dom_game_detect.dart';
import 'package:fushi/src/mining/tyrano_dom/tyrano_dom_launch.dart';
import 'package:fushi/src/mining/tyrano_dom/tyrano_dom_session.dart';
import 'package:fushi/src/mining/tyrano_dom/tyrano_dom_voice.dart';
import 'package:fushi/src/mining/serial_job_queue.dart';
import 'package:fushi/src/mining/galgame_system_ui_filter.dart';
import 'package:fushi/src/mining/galgame_text_process.dart';
import 'package:fushi/src/mining/magpie_upscaling_service.dart';
import 'package:fushi/src/mining/window_capture_channel.dart';
import 'package:fushi/src/startup/exit_flush_registry.dart';
import 'package:fushi/src/stats/galgame_line_study_gate.dart';
import 'package:fushi/src/stats/study_diag_log.dart';
import 'package:fushi/src/sync/texthooker_service.dart';
import 'package:fushi/src/lookup/gal_ingame_mining_binding.dart';
import 'package:fushi/src/sync/texthooker_ws_client.dart';
import 'package:fushi/src/sync/texthooker_ws_client_manager.dart';
import 'package:fushi_engine/foundation/engine_paths.dart'
    show appScratchDirectory;

/// hook 台词到达后多久把字数写穿（去抖：连续几行只写一次）。
///
/// BUG-2564：此前自家累计器攒满 500 字或 60 秒活跃才 insert 一条新 uid 的段，用户
/// 翻几行后打开统计页仍是 0 字。现在字数经 [StudyClock]（按 uid 绝对值 upsert）
/// 记到当前段，去抖后 [StudyClock.flushNow] 写穿，统计页随开随见。
const Duration kGalActivityFlushDebounce = Duration(seconds: 2);

/// 字数时钟的 tick。显式记账模式下 tick 只裁决段的生命周期：一整窗没有新台词
/// （读者离席 / 停在一句上）就封段，下一行开新 uid。活动流与会话流按 30 分钟 gap
/// 归并，封段不会把一局拆成多条；tick 越长段越少。
const Duration kGalActivityClockTick = Duration(minutes: 5);

/// 建游玩计时器的工厂（契约 §3.1 的时长侧）。生产默认建真 [GalgamePlayTracker]
/// （Windows 前台窗口 + 候选进程组计时）；单测注入带假 probe / 假时钟的实例。
///
/// 控制器只提供三件事实——游戏 id、游戏目录、结算落库回调——计时策略与平台细节
/// 全部留在 tracker 本体，工厂签名刻意不透传 mode / 间隔等调参项。
typedef GalgamePlayTrackerFactory =
    GalgamePlayTracker Function({
      required String gameId,
      required String gameDirectory,
      required GalgamePlaySessionSink onSessionEnded,
    });

/// 一次捕获会话的库内身份。launch 与 attach 的**唯一**身份表示。
///
/// 三件事实各自可缺，缺席的语义不同，不能混：[gameId] 缺 = 这个游戏不在库里
/// （`galgame_sessions.gameId` 的 FK 无处指向）；[executablePath] 缺 = 连 exe 路径
/// 都查不到（无权限 / 进程已退出），候选进程组没有归属判据。两者缺一都不能计时。
@immutable
class GalHookSessionIdentity {
  const GalHookSessionIdentity({
    required this.gameId,
    required this.title,
    required this.executablePath,
  });

  /// `galgames.id`；null = 不在库内。
  final String? gameId;

  /// 活动 / 游玩会话落账用的显示名（永不为空：兜底到窗口标题或 exe 文件名）。
  final String title;

  /// 游戏 exe 全路径；null = 查不到。
  final String? executablePath;

  /// 是否够格建计时器（两件必需事实都在）。
  bool get canTrackPlaytime =>
      (gameId?.isNotEmpty ?? false) && executablePath != null;

  @override
  String toString() =>
      'GalHookSessionIdentity(gameId: $gameId, '
      'title: $title, executablePath: $executablePath)';
}

enum GalHookSessionPhase {
  idle,
  resolving,
  launching,
  attaching,
  injecting,
  waitingSignals,
  running,
  degraded,
  stopping,
  error,
}

enum GalHookAudioBackend { none, gameResource, enginePcm, systemLoopback }

/// 「活跃音轨」空列表时的解释分支（BUG-1027，纯函数可单测）。
///
/// gameResource 模式语音按句直接提取资源文件、不进共享内存 PCM 环（native
/// `ListAudioTracks` 只枚举 PCM 环，voice_hook_reader.cpp:546），空列表是**常态**
/// 而非故障；systemLoopback 是整机混音单流，同样没有逐轨枚举。只有引擎 PCM /
/// 无音频后端时才保留通用「尚无音轨数据」空态。
///
/// BUG-1102：这个解释**不是空列表专用**。用户机器上列表非空（残留 PCM 环仍能枚举）
/// 却照样点不动选轨，原因就是当前后端根本不消费 `selectedAudioSourcePtr`。判据必须是
/// 「后端是不是引擎 PCM」（[galTrackSelectionAffectsCapture]），不是「列表空不空」。
enum GalTrackEmptyHint { generic, resourceMode, loopbackMode }

/// 单句语音的合理时长上限（毫秒）。超过它的切片多半不是「一句台词」而是长段混音
/// （典型：制卡时才收束的 loopback 回取，见 [_flushLoopbackFreeze]），入卡前换成
/// [kGalOverlongSliceSuspectReason] 让 UI 亮黄提醒，而不是静默当正常语音。
const int kGalOverlongSliceSuspectMs = 20000;

/// 自动降级链允许走到哪一级（取代旧的 bool `allowAudioFallback`）。
///
/// 旧 bool 把两件不同的事捆成一个开关：`false` 既禁掉了**整机混音**（真会混进 BGM），
/// 也顺手禁掉了**引擎 PCM**（混音前抓的干净语音，物理上不含 BGM），于是没有资源
/// hook 的引擎一关就一句音频都没有。三态把「干净与否」和「有没有原件」拆开：
///
/// - [full]：资源 → 引擎 PCM → 系统混音。抓不到就拿混音兜底（旧 `allow=true`）。
/// - [cleanOnly]：资源 → 引擎 PCM，**绝不碰系统混音**。都没有 = 这句没配音，
///   灰标 + 无音频成卡（旁白/心理描写句本来就该是这个结果）。
/// - [resourceOnly]：只认游戏原始资源文件；缺音频时拒绝制卡（旧 `allow=false`）。
///
/// 逐行选轨使用的仍是干净引擎 PCM，可以作为用户裁决保留；「重播并录音」
/// 物理上启动的是 process loopback，因此只有 [full] 允许。
enum GalAudioFallbackPolicy {
  full,
  cleanOnly,
  resourceOnly;

  /// 是否允许把引擎 PCM（混音前的干净语音）当作资源缺失时的兜底。
  bool get allowsEnginePcm => this != GalAudioFallbackPolicy.resourceOnly;

  /// 是否允许把系统 loopback 整机混音当作兜底（唯一会混进 BGM/SE 的一路）。
  bool get allowsLoopback => this == GalAudioFallbackPolicy.full;

  /// 抓不到音频时是否拒绝制卡。只有最严格的 [resourceOnly] 拒绝——[cleanOnly] 的
  /// 立场是「这句没配音很正常」，卡照做、只是不带音频。
  bool get blocksMiningWhenMissing =>
      this == GalAudioFallbackPolicy.resourceOnly;

  /// 偏好/记忆里的稳定存储名（枚举 index 会随重排漂移，不入库）。
  String get storageKey => name;

  static GalAudioFallbackPolicy fromStorageKey(String? key) {
    for (final GalAudioFallbackPolicy policy in GalAudioFallbackPolicy.values) {
      if (policy.storageKey == key) return policy;
    }
    return GalAudioFallbackPolicy.full;
  }
}

/// 每个游戏的捕获选择记忆（跨会话持久化的真值放偏好表）。
///
/// 三项都用**弱指纹**而非会话内 id：`source_ptr` 每次启动都变、native 文本
/// `thread_id` 混了 processId 同样每次都变，能跨会话锚住的只有
/// [GalHookSessionController.trackFingerprint]（音轨创建序 + PCM 格式）与
/// [GalHookSessionController.textThreadFingerprint]（LunaHook 的 hook code /
/// 标签）。指纹可能漂或撞，因此恢复必须是**可见且一键可改**的：三项恢复各记一条
/// 结构化事件，且工作台面板实时显示当前生效的选择。
@immutable
class GalCaptureMemory {
  const GalCaptureMemory({
    this.excludedTrackFingerprints = const <String>[],
    this.voiceTrackFingerprint,
    this.textThreadFingerprint,
    this.textThreadTypicalLength,
    this.audioFallbackPolicy = GalAudioFallbackPolicy.full,
    this.textProcess = kGalDefaultTextProcessPipeline,
    this.engineExactDeclined = false,
    this.ocrRegion,
    this.ocrBinarize = false,
  });

  factory GalCaptureMemory.fromJson(Map<Object?, Object?> json) {
    final Object? excluded = json['excludedTracks'];
    return GalCaptureMemory(
      excludedTrackFingerprints: excluded is List
          ? excluded.whereType<String>().toList(growable: false)
          : const <String>[],
      voiceTrackFingerprint: json['voiceTrack'] as String?,
      textThreadFingerprint: json['textThread'] as String?,
      textThreadTypicalLength: json['textThreadLen'] is int
          ? json['textThreadLen'] as int
          : null,
      audioFallbackPolicy: GalAudioFallbackPolicy.fromStorageKey(
        json['audioFallback'] as String?,
      ),
      // 没有这一项（从没改过管线）或脏值 → 默认管线；显式存的 `[]`（用户把步骤删光）
      // 原样读成空管线，两者必须分得开。
      textProcess: json['textProcess'] is List
          ? GalTextProcessPipeline.fromJson(json['textProcess'])
          : kGalDefaultTextProcessPipeline,
      engineExactDeclined: json['engineExactDeclined'] == true,
      ocrRegion: GalOcrRegion.fromJson(json['ocrRegion']),
      ocrBinarize: json['ocrBinarize'] == true,
    );
  }

  /// 用户标记为 BGM 的音轨指纹集合。
  final List<String> excludedTrackFingerprints;

  /// 用户选定的会话语音轨指纹；null = 自动选源。
  final String? voiceTrackFingerprint;

  /// 用户选定的文本线程指纹；null = 自动选线程。
  final String? textThreadFingerprint;

  /// 用户选定线程的典型行长（最近几行预览的中位字数）。指纹只锚到 hook code，同一
  /// hook 常有正文 / 名字牌等多条 context 线程（RealLive `0x415b00` 实测），它们指纹
  /// 相同、出行数也相近；行长是跨启动稳定、又能把「整句」与「名字」分开的唯一可用量。
  /// null = 旧记忆或无预览，恢复退回只按出行数消歧。
  final int? textThreadTypicalLength;

  /// 用户为这个游戏选定的降级策略。与「标记 BGM」同规格按游戏记住——两者都是
  /// 「这个游戏的音频该怎么抓」的判断，只记一半会让用户每次开游戏重设一遍。
  final GalAudioFallbackPolicy audioFallbackPolicy;

  /// 用户为这个游戏编排的文本处理管线（逐字重绘去重 / 注音花括号 / 正则替换等）。
  ///
  /// 从没改过的游戏是 [kGalDefaultTextProcessPipeline]，只有与它**值不等**时才落盘。
  /// 判据刻意不用 [GalTextProcessPipeline.isEmpty]：后者只回答「有没有生效步骤」，
  /// 把整条链**临时全禁用**或删光的用户仍然有东西要记——按 isEmpty 记就等于「全部
  /// 禁用一次 = 下次启动又被默认管线顶回来」。
  final GalTextProcessPipeline textProcess;

  /// 用户在**引擎精确线程已登记**的会话里亲手选了别的线程（或清空选择）。
  ///
  /// 引擎精确线程（[isEngineExactTextThread]）默认压过记忆里的 Luna 线程：记忆多半
  /// 是在这条精确线程出现之前手挑的（真机 Role player とろろ姉妹：旧会话记下的
  /// KiriKiriZX 线程把后来才有的 ENGINE:KIRIKIRI 整页线程挡在自动选择之外）。但用户
  /// 在两者并存时明确选了别的，就是在否决它——这一位把那次否决记下来，之后的会话
  /// 不再自动换掉用户的选择。用户再选回引擎精确线程时清零。
  final bool engineExactDeclined;

  /// OCR 游戏模式在这个游戏上框的台词区域（BUG-5141 ②）。各游戏的台词框位置不同，
  /// 只记一份全局会让换个游戏就得重框；null = 这个游戏没开过 OCR 模式。
  final GalOcrRegion? ocrRegion;

  /// OCR 游戏模式在这个游戏上是否开「二值化」预处理（低对比 / 描边字的游戏才开）。
  final bool ocrBinarize;

  bool get isEmpty =>
      excludedTrackFingerprints.isEmpty &&
      voiceTrackFingerprint == null &&
      textThreadFingerprint == null &&
      audioFallbackPolicy == GalAudioFallbackPolicy.full &&
      textProcess == kGalDefaultTextProcessPipeline &&
      !engineExactDeclined &&
      ocrRegion == null &&
      !ocrBinarize;

  GalCaptureMemory copyWith({
    List<String>? excludedTrackFingerprints,
    String? voiceTrackFingerprint,
    String? textThreadFingerprint,
    int? textThreadTypicalLength,
    GalAudioFallbackPolicy? audioFallbackPolicy,
    GalTextProcessPipeline? textProcess,
    bool? engineExactDeclined,
    GalOcrRegion? ocrRegion,
    bool? ocrBinarize,
    bool clearVoiceTrack = false,
    bool clearTextThread = false,
  }) => GalCaptureMemory(
    excludedTrackFingerprints:
        excludedTrackFingerprints ?? this.excludedTrackFingerprints,
    voiceTrackFingerprint: clearVoiceTrack
        ? null
        : voiceTrackFingerprint ?? this.voiceTrackFingerprint,
    textThreadFingerprint: clearTextThread
        ? null
        : textThreadFingerprint ?? this.textThreadFingerprint,
    textThreadTypicalLength: clearTextThread
        ? null
        : textThreadTypicalLength ?? this.textThreadTypicalLength,
    audioFallbackPolicy: audioFallbackPolicy ?? this.audioFallbackPolicy,
    textProcess: textProcess ?? this.textProcess,
    engineExactDeclined: engineExactDeclined ?? this.engineExactDeclined,
    ocrRegion: ocrRegion ?? this.ocrRegion,
    ocrBinarize: ocrBinarize ?? this.ocrBinarize,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'excludedTracks': excludedTrackFingerprints,
    if (voiceTrackFingerprint != null) 'voiceTrack': voiceTrackFingerprint,
    if (textThreadFingerprint != null) 'textThread': textThreadFingerprint,
    if (textThreadFingerprint != null && textThreadTypicalLength != null)
      'textThreadLen': textThreadTypicalLength,
    if (audioFallbackPolicy != GalAudioFallbackPolicy.full)
      'audioFallback': audioFallbackPolicy.storageKey,
    if (textProcess != kGalDefaultTextProcessPipeline)
      'textProcess': textProcess.toJson(),
    if (engineExactDeclined) 'engineExactDeclined': true,
    if (ocrRegion != null) 'ocrRegion': ocrRegion!.toJson(),
    if (ocrBinarize) 'ocrBinarize': true,
  };
}

/// [GalHookSessionController.rememberedOcrSettingsFor] 的结果：这个游戏上次的 OCR 框与
/// 二值化开关；[region] 为 null = 这个游戏没有记忆（调用方退到全局上次的框 / 默认框）。
typedef GalOcrRememberedSettings = ({GalOcrRegion? region, bool binarize});

/// [GalCaptureMemory] 的持久化端口（由
/// [GalHookSessionController.attachCaptureMemory] 注入）。gameKey 是启动 exe
/// 全路径小写——只有 launch 路径有稳定游戏身份，attach（绑窗口）没有，不猜。
typedef GalCaptureMemoryLoad = GalCaptureMemory Function(String gameKey);
typedef GalCaptureMemorySave =
    void Function(String gameKey, GalCaptureMemory memory);

/// 会话级选轨 / 排除是否真的影响取音（纯函数，可单测）。
///
/// 只有引擎 PCM 后端会走 `grabUtterance`，也只有它读
/// [EngineHookGalAudioSource.selectedAudioSourcePtr] / `excludedAudioSourcePtrs`；
/// 资源模式按句取原始资源文件、Loopback 是整机混音，两者都与轨选择无关。UI 据此禁用
/// 控件并说清原因，而不是让用户点一个不会生效的按钮（BUG-1102）。
/// 单条台词的选轨是另一回事——那是用户裁决，走
/// [GalHookSessionController.setLineVoiceTrack]。
bool galTrackSelectionAffectsCapture(GalHookAudioBackend backend) =>
    backend == GalHookAudioBackend.enginePcm;

/// 「本句音轨」对话框该展示什么（BUG-4206 审查，纯函数可单测）。
///
/// - [resourceAudio]：这行真配上了游戏资源原件（[TexthookerLineEntry.hasResourceAudio]），
///   展示原件并给试听；
/// - [resourceUnpaired]：会话在资源模式，这行却还没有原件（匹配中 / 无原件 / 其它
///   来源）。资源模式下 PCM 轨与这句无关（[GalTrackEmptyHint.resourceMode]），列出来
///   只会被读成「音频没抓到」；用户选了 PCM 轨还会把这行算成用户裁决、撤出待匹配
///   集合，之后资源晚落盘也不再升格。所以只说明资源模式与这句的当前状态，不给播放键
///   也不列轨；
/// - [pcmTracks]：引擎 PCM 等其它后端，列会话音轨供逐句改选（BUG-1102）。
enum GalLineTrackView { resourceAudio, resourceUnpaired, pcmTracks }

/// 按这行的音频与会话音频后端决定「本句音轨」对话框的形态。
GalLineTrackView galLineTrackViewFor(
  TexthookerLineEntry line,
  GalHookAudioBackend backend,
) {
  if (line.hasResourceAudio) return GalLineTrackView.resourceAudio;
  if (backend == GalHookAudioBackend.gameResource) {
    return GalLineTrackView.resourceUnpaired;
  }
  return GalLineTrackView.pcmTracks;
}

/// 按音频后端返回音轨空态解释分支。
GalTrackEmptyHint galTrackEmptyHintFor(GalHookAudioBackend backend) =>
    switch (backend) {
      GalHookAudioBackend.gameResource => GalTrackEmptyHint.resourceMode,
      GalHookAudioBackend.systemLoopback => GalTrackEmptyHint.loopbackMode,
      _ => GalTrackEmptyHint.generic,
    };

/// 一次启动失败的**结构化原因**（BUG-1142）。
///
/// 存在的理由：[GalHookSessionController.launchGame] 曾经返回 `bool`，而它有五条
/// `return false` 出口，其中四条**根本不设置任何原因**——会话被抢占那几条连
/// [GalHookSessionState] 都不碰。于是 UI 只能事后去 state 里翻，翻到的是
/// `injectorFailure == none` + `lastError == null`，最终甩给用户一句「游戏启动或捕获
/// 失败」：一个字的可执行信息都没有，用户无法自愈，排障时也判断不出到底停在哪一步。
///
/// 原因是在 `return false` 那一刻被丢掉的，任何下游补丁都救不回来（下游只能拿到一个
/// 比特）。所以修在返回类型上：**每条失败出口必须携带一个原因，由编译期强制**。
/// 本枚举**只列失败**，刻意不含 `none` 之类「未失败」哨兵（BUG-1169）：成功由
/// [GalHookLaunchResult.reason] 取 `null` 表达。哨兵留在值域里就等于允许构造
/// `failed(none)`——一个 `launched` 读起来是 `true` 的失败。当初拦住它的只有一个
/// `assert`，而 release 构建会把 assert 整个剥掉：最需要它的那个构建里它恰好不在。
enum GalHookLaunchFailureReason {
  /// 非 Windows 平台，整条 Hook 链不可用。
  unsupportedPlatform,

  /// 找不到与游戏架构匹配的 injector helper。
  helperMissing,

  /// 游戏没能起来，或早期注入失败且拿不到运行中的 PID。
  /// native 诊断在 [GalHookLaunchResult.diagnostics] 里，必须一路带到 UI。
  injectionFailed,

  /// **这不是失败**：本次启动被更新的会话操作取代（用户又点了一次、切到附着捕获、
  /// 或停止了捕获）。旧实现把它和真失败压成同一个 `false`，于是被取代的那次会抢先
  /// 弹一句「启动失败」，把真正生效的那次结果盖掉——用户看到的失败其实来自一次
  /// 已经作废的操作。
  superseded,
}

/// [GalHookSessionController.launchGame] 的结构化结果（BUG-1142）。
///
/// 取代原来的 `bool`：成功只有一种，失败必须说明是哪一种，并把 native 诊断一起带走。
@immutable
class GalHookLaunchResult {
  /// 启动成功（含「游戏在跑但音频降级」——那仍然是启动成功，降级由 outcome 分级表达）。
  const GalHookLaunchResult.launched() : this._();

  /// 启动未成功。[reason] 形参是**非空**的 [GalHookLaunchFailureReason]：该枚举已不含
  /// 「未失败」哨兵，`null` 又被空安全在编译期挡住，所以「没有原因的失败」在这里
  /// 根本构造不出来（BUG-1169）。这是类型约束而非运行期检查，不随 release 剥离 assert
  /// 而失效——上一版的 `assert` 恰恰在用户实际运行的构建里不存在。
  const GalHookLaunchResult.failed(
    GalHookLaunchFailureReason reason, {
    GalHookInjectorDiagnostics diagnostics = const GalHookInjectorDiagnostics(),
  }) : this._(reason: reason, diagnostics: diagnostics);

  /// 唯一的生成式构造器。私有：外部只能经 [launched]（reason 恒为 null）或
  /// [failed]（reason 恒非 null）二选一进入，两条路都写不出第三种状态。
  const GalHookLaunchResult._({
    this.reason,
    this.diagnostics = const GalHookInjectorDiagnostics(),
  });

  /// 失败原因；`null` **就是**「启动成功」这一个事实的唯一表示。
  ///
  /// 用 `null` 而不是枚举里的哨兵值：哨兵会同时出现在 `failed()` 的入参值域和
  /// `launched` 的判据里，两边一旦对不上就产生「读起来像成功的失败」。`null` 只能由
  /// [GalHookLaunchResult.launched] 写入，失败构造器压根拿不到它。
  final GalHookLaunchFailureReason? reason;

  /// injector 的结构化诊断（分类原因 + 退出码 + stderr 尾部原文）。
  /// 即便 [GalHookInjectorFailure] 归类不出来，这里的 stderr 尾部仍是唯一的一手证据，
  /// 必须让它到达用户和日志，而不是像旧实现那样停在 controller 内部。
  final GalHookInjectorDiagnostics diagnostics;

  /// 启动是否成功。判据是「没有失败原因」，而**每一个**失败原因都让它为 false——
  /// 这由值域本身保证（枚举里没有任何值代表成功），不依赖任何运行期断言。
  bool get launched => reason == null;
}

/// 一次「启动游戏」结束后**必须**告知用户的结果分级（BUG-1089，纯函数可单测）。
///
/// 存在的理由：[GalHookSessionController.launchGame] 返回 `bool`，把三种结果压成两个值
/// ——「彻底失败」「游戏在跑但注入降级」「完全成功」。于是每个调用方都得自己去
/// [GalHookSessionState] 里翻，结果两个调用方翻得不一样：texthooker 翻了 `boundWindow`，
/// 游戏库页**一个字都不提示**，用户点完「启动游戏」看不到游戏也看不到任何报错。
/// 把「结果分级」收成这一个判定，两个调用方共用，消灭那处不一致。
enum GalHookLaunchOutcome {
  /// 启动彻底失败：游戏进程都没起来。
  failed,

  /// 游戏进程起来了，但窗口始终没出现。**用户眼里就是「点了没反应、游戏没打开」**，
  /// 所以它比 [degradedLoopback] 更严重：注入恢复失败会让游戏主线程停在挂起态，
  /// 进程在、CPU 有、窗口永不出现。这种情况绝不能只说「捕获已运行」。
  windowMissing,

  /// 游戏在跑、窗口也绑上了，但引擎注入失败，只能拿整机混音兜底（会混入 BGM/音效）。
  degradedLoopback,

  /// 注入成功、窗口已绑定。
  running,

  /// 本次启动被更新的操作取代：**不得向用户播报任何结果**。取代它的那次操作会播报
  /// 自己的结果；这里再弹一句只会用一个作废操作的结局盖掉真实结局。
  superseded,
}

/// 把一次启动的结果判成 [GalHookLaunchOutcome]（纯函数，无 i18n、无 IO）。
///
/// 判「注入链通不通」用 [injectorFailure] 而不是 `phase == degraded`：
/// `_activateTextWithLoopback`（文本 hook 就绪、音频用 Loopback）同样把 phase 设成
/// `degraded`，但它显式把 injectorFailure 清成 [GalHookInjectorFailure.none]——那是
/// 「有台词、音频兜底」的可接受模式，不该报成降级去烦用户。
/// 被取代（[GalHookLaunchFailureReason.superseded]）先于一切判定：它既不是失败也不是
/// 成功，而是「这次操作的结论已经作废」，唯一正确的处置是闭嘴。
GalHookLaunchOutcome classifyGalHookLaunchOutcome({
  required GalHookLaunchResult result,
  required bool hasBoundWindow,
  required GalHookInjectorFailure injectorFailure,
}) {
  if (result.reason == GalHookLaunchFailureReason.superseded) {
    return GalHookLaunchOutcome.superseded;
  }
  if (!result.launched) return GalHookLaunchOutcome.failed;
  if (!hasBoundWindow) return GalHookLaunchOutcome.windowMissing;
  if (injectorFailure != GalHookInjectorFailure.none) {
    return GalHookLaunchOutcome.degradedLoopback;
  }
  return GalHookLaunchOutcome.running;
}

/// [GalHookSessionController.exportTrackPreview] 的产物：临时 WAV 路径 + 时长。
@immutable
class GalTrackPreview {
  const GalTrackPreview({required this.filePath, required this.durationMs});

  final String filePath;
  final int durationMs;
}

/// 试听临时 WAV 的文件名（纯函数，可单测）：轨指针十六进制 + 抓取用文本时间戳。
String galTrackPreviewFileName({
  required int sourcePtr,
  required int timestampMs,
}) => 'gal_track_preview_${sourcePtr.toRadixString(16)}_$timestampMs.wav';

enum GalHookEventSeverity { info, success, warning, error }

@immutable
class GalHookEvent {
  const GalHookEvent({
    required this.id,
    required this.timestamp,
    required this.severity,
    required this.stage,
    required this.code,
    required this.summary,
    this.details = const <String, Object?>{},
  });

  final int id;
  final DateTime timestamp;
  final GalHookEventSeverity severity;
  final String stage;
  final String code;
  final String summary;
  final Map<String, Object?> details;
}

@immutable
class GalHookSessionState {
  const GalHookSessionState({
    this.phase = GalHookSessionPhase.idle,
    this.externalWindowMode = false,
    this.audioFallbackPolicy = GalAudioFallbackPolicy.full,
    this.boundWindow,
    this.gamePid,
    this.launchExe,
    this.sessionStartedAt,
    this.audioBackend = GalHookAudioBackend.none,
    this.audioFormat,
    this.fallbackReason,
    this.injectorFailure = GalHookInjectorFailure.none,
    this.injectorDetail = '',
    this.lastError,
    this.textSignalReceived = false,
    this.textGapCount = 0,
    this.textDuplicateCount = 0,
    this.audioTracks = const <GalAudioTrack>[],
    this.selectedAudioSourcePtr = 0,
    this.excludedAudioSourcePtrs = const <int>{},
    this.japaneseLocaleApplied = false,
    this.japaneseLocaleVerdict,
    this.japaneseLocaleSkipReason,
    this.knifeTextServiceIniPath,
    this.knifeTextServiceIniWritten = false,
    this.knifeTextServiceIniWriteFailed = false,
    this.ocrRegion,
    this.ocrBinarize = false,
    this.ocrIssue = GalOcrSourceIssue.none,
    this.ocrPaused = false,
  });

  final GalHookSessionPhase phase;
  final bool externalWindowMode;

  /// 自动降级链的上限（见 [GalAudioFallbackPolicy]）。会话内可改，按游戏持久化到
  /// [GalCaptureMemory]。
  final GalAudioFallbackPolicy audioFallbackPolicy;
  final ExternalWindowInfo? boundWindow;
  final int? gamePid;
  final String? launchExe;
  final DateTime? sessionStartedAt;
  final GalHookAudioBackend audioBackend;
  final PcmFormat? audioFormat;
  final String? fallbackReason;

  /// 降级/失败的**结构化**原因。[fallbackReason] 是给日志的内部代码（UI 曾经原样
  /// 把 `engine_attach_failed` 甩给用户）；本字段才是 UI 该翻译成人话并给出处置的依据。
  final GalHookInjectorFailure injectorFailure;

  /// 与 [injectorFailure] 同生共死的**一手证据**（`exit=<码>` + native 诊断末行，例如
  /// `voice_hook open access_denied name=Local\FushiVoiceHook_1234 win32=5`）。
  ///
  /// 降级路径的启动结果是「已启动」，诊断挂不到 `GalHookLaunchResult` 上；没有这个字段，
  /// 用户在降级 toast 里只看得到一句归类结论，另一台机器上跑得通/跑不通无从对比
  /// （BUG-1216）。空串表示本次没有 native 证据，绝不编造。
  final String injectorDetail;
  final String? lastError;
  final bool textSignalReceived;
  final int textGapCount;
  final int textDuplicateCount;
  final List<GalAudioTrack> audioTracks;
  final int selectedAudioSourcePtr;
  final Set<int> excludedAudioSourcePtrs;

  /// 本局**实际**有没有给游戏套日文区域（CP932）。区别于用户选的档位：`auto` 是现算的，
  /// 设置页只显示「自动」，用户无从知道这一局到底转没转。
  ///
  /// 为什么要让它进状态：`auto` 判据（系统 ACP≠932 且目标 32 位）对多语言版 / 汉化版
  /// 必然误判为「要转区」，而误转区会把游戏自己的 GBK/UTF-8 字符串按 CP932 解坏。
  /// [resolveJapaneseLocale] 的注释已经承认 `auto` 不可能总判对、兜底是用户手动选
  /// [GalJapaneseLocaleMode.off]——但兜底够不着就等于没有。UI 据此显式告诉用户
  /// 「本局已转区」并给出关掉的入口，这是判错后唯一的自愈路径。
  final bool japaneseLocaleApplied;

  /// `auto` 档本局的判定结论与证据（BUG-2047）；attach / `on` / `off` 不判定，为 null。
  /// 与 [japaneseLocaleApplied] 同源同生命周期：UI 据此在「已转区」旁列判据，在
  /// 「未转区」时说清是证据不足还是判为不需要，用户才够得着 `on` / `off` 两头的兜底。
  final GalJapaneseLocaleVerdict? japaneseLocaleVerdict;

  /// `auto` 判定后没转区的原因；语义门（改 `on` 有用）与工程门（改 `on` 也没用）分开，
  /// 状态卡按它说话。转了、或不是 `auto`，为 null；生命周期与 [japaneseLocaleVerdict] 相同。
  final GalJapaneseLocaleSkipReason? japaneseLocaleSkipReason;

  /// knife（《月姬 -A piece of blue glass moon-》Switch 引擎的 Rust 重写版）的台词只经它
  /// 自带的 WebSocket 文本服务出来，而该服务默认关闭、只在游戏启动时读开关。附着到一个
  /// 没开服务的 knife 时，这里是需要打开开关的 knife.ini；UI 据此提示并提供一键写入。
  /// launch 路径自己带参数开服务，恒为 null。见 knife_text_websocket.dart。
  final String? knifeTextServiceIniPath;

  /// 本局已经替用户把开关写进 [knifeTextServiceIniPath]（重启游戏后生效）。
  final bool knifeTextServiceIniWritten;

  /// 本局写 [knifeTextServiceIniPath] 失败过（UI 改为提示手动添加那一行）。
  final bool knifeTextServiceIniWriteFailed;

  /// 非空 = 本局是 OCR 游戏模式（[GalHookSessionController.startOcrCapture]）：台词来自
  /// 定时截窗 + OCR，不注入游戏进程。值是台词框在客户区里的归一化位置。
  final GalOcrRegion? ocrRegion;

  /// OCR 游戏模式送识别前是否二值化。非 OCR 模式恒为 false。
  final bool ocrBinarize;

  /// OCR 泵的健康状况（截不到窗口 / 识别器不可用…），UI 据此提示。非 OCR 模式恒为 none。
  final GalOcrSourceIssue ocrIssue;

  /// OCR 游戏模式的识别被用户暂停了（[GalHookSessionController.setOcrPaused]）：不截窗、
  /// 不出句、游戏画面上没有命中框。按会话复位，非 OCR 模式恒为 false。
  final bool ocrPaused;

  bool get isOcrMode => ocrRegion != null;

  bool get isActive =>
      phase != GalHookSessionPhase.idle && phase != GalHookSessionPhase.error;
  bool get hasText => textSignalReceived;
  bool get hasAudio => audioBackend != GalHookAudioBackend.none;
  bool get hasWindow => boundWindow != null;
  bool get isDegraded => phase == GalHookSessionPhase.degraded;

  GalHookSessionState copyWith({
    GalHookSessionPhase? phase,
    bool? externalWindowMode,
    GalAudioFallbackPolicy? audioFallbackPolicy,
    ExternalWindowInfo? boundWindow,
    bool clearBoundWindow = false,
    int? gamePid,
    bool clearGamePid = false,
    String? launchExe,
    bool clearLaunchExe = false,
    DateTime? sessionStartedAt,
    bool clearSessionStartedAt = false,
    GalHookAudioBackend? audioBackend,
    PcmFormat? audioFormat,
    bool clearAudioFormat = false,
    String? fallbackReason,
    bool clearFallbackReason = false,
    GalHookInjectorFailure? injectorFailure,
    String? injectorDetail,
    String? lastError,
    bool clearLastError = false,
    bool? textSignalReceived,
    int? textGapCount,
    int? textDuplicateCount,
    List<GalAudioTrack>? audioTracks,
    int? selectedAudioSourcePtr,
    Set<int>? excludedAudioSourcePtrs,
    bool? japaneseLocaleApplied,
    GalJapaneseLocaleVerdict? japaneseLocaleVerdict,
    GalJapaneseLocaleSkipReason? japaneseLocaleSkipReason,
    bool clearJapaneseLocaleVerdict = false,
    String? knifeTextServiceIniPath,
    bool clearKnifeTextServiceIniPath = false,
    bool? knifeTextServiceIniWritten,
    bool? knifeTextServiceIniWriteFailed,
    GalOcrRegion? ocrRegion,
    bool clearOcrRegion = false,
    bool? ocrBinarize,
    GalOcrSourceIssue? ocrIssue,
    bool? ocrPaused,
  }) {
    return GalHookSessionState(
      phase: phase ?? this.phase,
      externalWindowMode: externalWindowMode ?? this.externalWindowMode,
      audioFallbackPolicy: audioFallbackPolicy ?? this.audioFallbackPolicy,
      boundWindow: clearBoundWindow ? null : boundWindow ?? this.boundWindow,
      gamePid: clearGamePid ? null : gamePid ?? this.gamePid,
      launchExe: clearLaunchExe ? null : launchExe ?? this.launchExe,
      sessionStartedAt: clearSessionStartedAt
          ? null
          : sessionStartedAt ?? this.sessionStartedAt,
      audioBackend: audioBackend ?? this.audioBackend,
      audioFormat: clearAudioFormat ? null : audioFormat ?? this.audioFormat,
      fallbackReason: clearFallbackReason
          ? null
          : fallbackReason ?? this.fallbackReason,
      // 降级原因与降级本身同生共死：clearFallbackReason 时必须一起复位，否则会话恢复后
      // 还挂着上一次的失败原因。
      injectorFailure: clearFallbackReason
          ? GalHookInjectorFailure.none
          : injectorFailure ?? this.injectorFailure,
      // 证据跟着原因走：原因复位了还留着上一次的 win32 码只会误导排障。
      injectorDetail: clearFallbackReason
          ? ''
          : injectorDetail ?? this.injectorDetail,
      lastError: clearLastError ? null : lastError ?? this.lastError,
      textSignalReceived: textSignalReceived ?? this.textSignalReceived,
      textGapCount: textGapCount ?? this.textGapCount,
      textDuplicateCount: textDuplicateCount ?? this.textDuplicateCount,
      audioTracks: audioTracks ?? this.audioTracks,
      selectedAudioSourcePtr:
          selectedAudioSourcePtr ?? this.selectedAudioSourcePtr,
      excludedAudioSourcePtrs:
          excludedAudioSourcePtrs ?? this.excludedAudioSourcePtrs,
      // 跟着 launchExe 复位：转区只属于 launch 会话，attach 路径必然没转。会话结束时
      // stopCapture 会 clearLaunchExe，那一刻这个标记也必须落回 false，否则空闲状态还
      // 挂着上一局的「已转区」。
      japaneseLocaleApplied: clearLaunchExe
          ? false
          : japaneseLocaleApplied ?? this.japaneseLocaleApplied,
      // 判定与「转没转」同生命周期：同样跟着 launchExe 复位。
      japaneseLocaleVerdict: clearLaunchExe || clearJapaneseLocaleVerdict
          ? null
          : japaneseLocaleVerdict ?? this.japaneseLocaleVerdict,
      // 原因只在「有判定且没转」时有意义：判定一复位它跟着清；新判定进来时它就是
      // 随判定一起传进来的那个值（转了 = null），不能拿旧值兜底。清判定时同理只丢旧值：
      // 「请求了转区却落空」（BUG-2891）在 `on` 档没有判定，却有原因，随同一次调用传入。
      japaneseLocaleSkipReason: clearLaunchExe
          ? null
          : clearJapaneseLocaleVerdict || japaneseLocaleVerdict != null
          ? japaneseLocaleSkipReason
          : japaneseLocaleSkipReason ?? this.japaneseLocaleSkipReason,
      knifeTextServiceIniPath: clearKnifeTextServiceIniPath
          ? null
          : knifeTextServiceIniPath ?? this.knifeTextServiceIniPath,
      knifeTextServiceIniWritten: clearKnifeTextServiceIniPath
          ? false
          : knifeTextServiceIniWritten ?? this.knifeTextServiceIniWritten,
      knifeTextServiceIniWriteFailed: clearKnifeTextServiceIniPath
          ? false
          : knifeTextServiceIniWriteFailed ??
                this.knifeTextServiceIniWriteFailed,
      ocrRegion: clearOcrRegion ? null : ocrRegion ?? this.ocrRegion,
      ocrBinarize: clearOcrRegion ? false : ocrBinarize ?? this.ocrBinarize,
      // 泵的健康状况只属于 OCR 会话：模式一结束就复位，不把上一局的「截不到窗口」带走。
      ocrIssue: clearOcrRegion
          ? GalOcrSourceIssue.none
          : ocrIssue ?? this.ocrIssue,
      ocrPaused: clearOcrRegion ? false : ocrPaused ?? this.ocrPaused,
    );
  }
}

/// 新建 OCR 台词流的泵（测试注入假泵，避免碰 window_capture channel 与 FFI）。
typedef GalOcrLineSourceFactory =
    GalOcrLineSource Function({
      required int hwnd,
      required GalOcrRegion region,
      required bool binarize,
      required GalOcrRecognize recognize,
      required void Function(String text) onLine,
      required void Function(GalOcrSourceIssue issue, Object? detail) onIssue,
    });

/// OCR 游戏模式产出的 texthooker 行的 `sourceLabel`。
const String kGalScreenOcrLineSourceLabel = 'screen_ocr';

/// 引擎 hook 失败后的重试退避表。
///
/// 只对**可能自愈**的失败生效（见 [galHookFailureIsRetryable]）：引擎初始化竞态、
/// DLL 加载慢、暂不可复用的旧映射。位数不符 / 需要提权 / 缺文件这类不会随时间
/// 改变的失败一次都不重试；residentHookMismatch 也必须重启游戏卸载驻留旧 DLL。
/// 重试只会掩盖必须告诉用户的处置。
///
/// 步长按「Unity/IL2CPP 游戏从进程创建到音频子系统就位」的量级取：首轮 3s 覆盖普通
/// 竞态，最后一轮 20s 覆盖带壳解包与首次着色器编译；再长就该让用户手动重来了。
const List<Duration> kGalEngineRetryBackoff = <Duration>[
  Duration(seconds: 3),
  Duration(seconds: 8),
  Duration(seconds: 20),
];

typedef GalEngineSourceFactory =
    EngineHookGalAudioSource Function({
      required int targetPid,
      required String? launchExe,
      required String injectorPath,
      required bool lunaPcHooks,
      int? lunaCodepage,
      // launch 专用且可选：attach 路径（引擎重试、窗口绑定）不传，行为不变。
      List<String> launchArguments,
      String launchWorkdir,
      // BUG-1477：该游戏的日语区域（转区）档位。以前整条 UI→source 的通路上**根本没有
      // 这个形参**，所以不是「忘了传」而是没有这个自由度——汉化版被强制转区后闪退，
      // 用户无法自救。attach 路径不传，转区在 source 侧必然短路（launchMode 为首个合取项）。
      GalJapaneseLocaleMode japaneseLocaleMode,
      // BUG-2047：该游戏声明的内容语言（`GalgameEntry.language`），转区 `auto` 判定的
      // 人工真值。三个启动点本来就拿着 entry，零额外查询。
      String? contentLanguage,
    });
typedef GalLoopbackSourceFactory = LoopbackGalAudioSource Function();
typedef GalTargetWow64Probe = Future<bool?> Function(int pid);
typedef GalExe32BitProbe = Future<bool?> Function(String path);

/// BUG-1267 — 由 **PID** 反查目标进程的 exe 绝对路径。
///
/// attach（捕获窗口 / 引擎重试）路径此前没有这条查询，于是
/// [shouldUseLunaPcHooksForExecutable] 唯一的输入拿不到，两个调用点就把
/// `lunaPcHooks` 直接写死成 `false`——**「判据取不到」被实现成了「判为否」**。
/// 后果是 Unity/IL2CPP 与 Siglus 目标只要不是由 Fushi 亲自拉起，就永远不补装
/// LunaHook 通用 PC hooks，文本线程一条都抓不到（injector 报 `text=0`）。
/// exe 路径本来就能从 PID 拿到（`QueryFullProcessImageNameW`），补上这条查询即可
/// 让两条路径共用同一套判据，而不是各自猜。
typedef GalTargetImagePathProbe = String? Function(int pid);

/// 为一次 launch 规划 TyranoScript DOM 源的调试端口与追加参数（非 Tyrano 游戏返回 null）。
typedef GalTyranoDomLaunchPlanner =
    Future<TyranoDomLaunchPlan?> Function(
      String exePath, {
      required List<String> userArgs,
    });

/// 连接游戏页面的 DOM 数据源（等页面目标出现，最长 [timeout]）。
typedef GalTyranoDomConnector =
    Future<TyranoDomFrameSource> Function({
      required int port,
      required Duration timeout,
    });

/// 取一条 DOM 语音事件对应的游戏原件（解析位置 + 读 asar 成员 / 文件 + 校验签名）。
typedef GalTyranoDomVoiceFetcher =
    Future<({TyranoDomVoiceBytes? voice, TyranoDomVoiceSkip? skip})> Function(
      TyranoDomVoiceEvent event,
    );

/// 从已运行进程的命令行读 `--remote-debugging-port`；读不到返回 null。
typedef GalRemoteDebuggingPortProbe = int? Function(int pid);

/// TyranoScript DOM 源产出的 texthooker 行的 `sourceLabel`（来源仍是
/// [TexthookerLineSource.engineHook]：它就是游戏引擎自己的正文，需要与引擎行同样的
/// 折叠 / 统计 / 制卡待遇）。
const String kTyranoDomLineSourceLabel = 'tyrano_dom';
typedef GalWindowListLoader = Future<List<ExternalWindowInfo>> Function();

/// 解析注入器可执行路径。**异步**：注入前要先把 hook 运行时暂存出安装目录
/// （[GalgameHookRuntimeStage]，BUG-1708），这一步是文件复制。
typedef GalInjectorResolver = Future<String?> Function({required bool is32Bit});

/// 制卡等待 loopback 暂定冻结到点的耐心上限（BUG-2127）：与引擎 PCM 的无条件收敛窗
/// `utteranceSettleWindow`（6s）对齐；冻结窗口剩余超过它就不等、按旧路径提前收束。
/// 引擎 PCM 收敛本身的等待以 `utteranceSettleMax` 兜底（长句 6s 后仍在变长）。
const Duration kGalMiningAudioSettleMaxWait = Duration(seconds: 6);

/// 滚动窗口录制启动口（制卡「视频片段」画面）。返回 false = 录制不可用。
typedef GalWindowRecordingStart = Future<bool> Function({required int hwnd});

/// 滚动窗口录制停止口。
typedef GalWindowRecordingStop = Future<void> Function();

/// App 级 galgame 捕获会话真相源。
///
/// 页面只发送 bind/launch/stop/select-track intent。音频源、文本轮询、稳定台词 id、
/// 句音缓存和结构化事件都在这里跨页面存活，避免切换侧边栏时隐式停止捕获。
class GalHookSessionController extends ChangeNotifier {
  GalHookSessionController({
    TexthookerService? textService,
    GalEngineSourceFactory? engineSourceFactory,
    GalLoopbackSourceFactory? loopbackSourceFactory,
    // BUG-5550：loopback 切片的人声检测。null = 不检测，锁定的切片一律标「未核实」
    // （单测默认走这条，不碰 ONNX / 模型下载）；会话单例接 silero-vad。
    GalLoopbackVoiceDetector? loopbackVoiceDetector,
    GalOcrLineSourceFactory? ocrSourceFactory,
    GalTargetWow64Probe? targetWow64Probe,
    GalTargetImagePathProbe? targetImagePathProbe,
    GalExe32BitProbe? exe32BitProbe,
    GalWindowListLoader? windowListLoader,
    GalInjectorResolver? injectorResolver,
    DateTime Function()? now,
    bool? isWindows,
    // Discord 动态（`presence_hub.dart`）的汇总点；测试注入独立实例。
    PresenceHub? presenceHub,
    // 滚动窗口录制（制卡「视频片段」画面）的启停口。默认走 runner 的
    // window_capture channel；测试注入 fake，避免碰 MethodChannel。
    GalWindowRecordingStart? startWindowRecording,
    GalWindowRecordingStop? stopWindowRecording,
    // 台词显示延迟直接由本间隔决定（浮窗只在 append 触发的 notify 后刷新）。native
    // `pollText` 只读共享内存环并拷贝新行，无 IO、无锁等待，400ms 纯粹是人为的
    // 感知延迟（平均 +200ms、最坏 +400ms）。降到 80ms 后仍是每秒 12.5 次廉价调用。
    Duration textPollInterval = const Duration(milliseconds: 80),
    Duration windowPollInterval = const Duration(milliseconds: 500),
    Duration resourceAudioWait = const Duration(milliseconds: 1200),
    Duration resourceAudioPollInterval = const Duration(milliseconds: 80),
    int windowPollAttempts = 20,
    Duration windowRebindInterval = const Duration(seconds: 2),
    Duration trackRefreshInterval = const Duration(seconds: 5),
    // BUG-1101：Loopback 是**纯后向**的环形缓冲，而 galgame 的时序永远是「文本先绘制
    // → 语音随后播放」。台词一到就 grabRecent 只会取到上一句 + BGM，错位一句是必然。
    // 因此台词到达后先延后这么久再冻结，让本句语音真的进环。默认 4s 覆盖绝大多数单句
    // 语音；文本仍立刻上屏，只有音频后补。
    Duration loopbackFreezeDelay = const Duration(milliseconds: 4000),
    // 逐行 loopback 窗口的**右界上限**。4s 冻结只是「先给一份能用的」：之后窗口继续
    // 张开，直到下一句到达（玩家推进 = 这句播完）才按真实时长定稿，迟迟没有下一句时
    // 到这个上限定稿。旧实现到 4s 就永久定格，长句一律只剩 4s+1s 预卷 = 5s。
    Duration loopbackLineMax = const Duration(milliseconds: kGalLineVoiceMaxMs),
    // BUG-1109：引擎 PCM 的整句拼接窗口在 native 是前向的（`[下界, ts+30000]`），
    // 但台词一到就读，窗口的前向部分还是空的——只能拼到这句语音**已提交给混音器**的
    // 开头。因此按这个间隔重取，把更长的结果写回缓存（见 [_settleLineUtterance]）。
    Duration utteranceSettleInterval = const Duration(milliseconds: 250),
    // 收敛硬上限：与 native 拼接窗口的前向上限（kUtteranceMaxForwardMs）对齐，超过就
    // 不可能再拼到新段。旧值 6s 与 native 旧窗口 ts+6000 一起把长句截在 6 秒处。
    Duration utteranceSettleMax = const Duration(
      milliseconds: kGalLineVoiceMaxMs,
    ),
    // 无条件收敛窗：这段时间内**不看**有没有变长，一直收（句中换气 / 演出停顿会让
    // 「连续 N 轮没变长」误判成播完，BUG-1109 删掉那条判据的理由）。绝大多数台词在
    // 这个窗内说完——与旧的 6s 上限逐字等价。
    Duration utteranceSettleWindow = const Duration(milliseconds: 6000),
    // 越过无条件窗后（长句），只在**仍在变长**时继续：最后一次变长之后静了这么久就
    // 收手。不设它就得对每一句都轮询满 30s——每次 grab 都持锁扫一遍共享内存环
    // （BUG-1769），停留在一句上查词的常态会变成持续的宿主开销。2s 远长于句中停顿。
    Duration utteranceSettleQuietStop = const Duration(milliseconds: 2000),
    List<Duration> engineRetryBackoff = kGalEngineRetryBackoff,
    Listenable? endpointListenable,
    List<TexthookerEndpointStatus> Function()? endpointStatusLoader,
    Duration activityFlushDebounce = kGalActivityFlushDebounce,
    GalgamePlayTrackerFactory? playTrackerFactory,
    // BUG-4002：游戏进程退出监视。null = 用默认 Windows probe（非 Windows 不监视）。
    GalgameProcessProbe? gameProcessProbe,
    Duration gameExitPollInterval = const Duration(seconds: 1),
    int gameExitConfirmSamples = 3,
    // TyranoScript（Electron / NW.js）DOM 数据源。测试注入 fake，避免碰文件系统 / CDP。
    GalTyranoDomLaunchPlanner? tyranoDomLaunchPlanner,
    GalTyranoDomConnector? tyranoDomConnector,
    GalTyranoDomVoiceFetcher? tyranoDomVoiceFetcher,
    GalRemoteDebuggingPortProbe? remoteDebuggingPortProbe,
    bool Function(String exePath)? isTyranoGame,
    // DOM 行时间戳的时钟：必须与 native 文本 / 语音资源事件同一时基（GetTickCount64）。
    int Function()? tickNow,
    Duration tyranoDomConnectTimeout = const Duration(seconds: 60),
    Duration tyranoDomReconnectTimeout = const Duration(seconds: 10),
    Duration tyranoDomReconnectDelay = const Duration(seconds: 2),
    int tyranoDomMaxReconnects = 3,
  }) : _textService = textService ?? TexthookerService.instance,
       _tyranoDomLaunchPlanner =
           tyranoDomLaunchPlanner ?? _defaultTyranoDomLaunchPlanner,
       _tyranoDomConnector = tyranoDomConnector ?? _defaultTyranoDomConnector,
       _tyranoDomVoiceFetcher = tyranoDomVoiceFetcher,
       _remoteDebuggingPortProbe =
           remoteDebuggingPortProbe ?? readRemoteDebuggingPortForPid,
       _isTyranoGame = isTyranoGame ?? isTyranoElectronGameDirectory,
       _tickNow = tickNow ?? galHookTickNowMs,
       _tyranoDomConnectTimeout = tyranoDomConnectTimeout,
       _tyranoDomReconnectTimeout = tyranoDomReconnectTimeout,
       _tyranoDomReconnectDelay = tyranoDomReconnectDelay,
       _tyranoDomMaxReconnects = tyranoDomMaxReconnects,
       _gameProcessProbeOverride = gameProcessProbe,
       _gameExitPollInterval = gameExitPollInterval,
       _gameExitConfirmSamples = gameExitConfirmSamples,
       _activityFlushDebounce = activityFlushDebounce,
       _playTrackerFactory = playTrackerFactory ?? _defaultPlayTrackerFactory,
       _engineSourceFactory = engineSourceFactory ?? _defaultEngineFactory,
       _loopbackSourceFactory =
           loopbackSourceFactory ?? LoopbackGalAudioSource.new,
       _loopbackVoiceDetector = loopbackVoiceDetector,
       _ocrSourceFactory = ocrSourceFactory ?? _defaultOcrSourceFactory,
       _targetWow64Probe =
           targetWow64Probe ?? EngineHookGalAudioSource.targetIsWow64,
       _targetImagePathProbe = targetImagePathProbe ?? _defaultTargetImagePath,
       _exe32BitProbe = exe32BitProbe ?? EngineHookGalAudioSource.exeIs32Bit,
       _windowListLoader = windowListLoader ?? WindowCaptureChannel.listWindows,
       _injectorResolver = injectorResolver ?? defaultInjectorResolver,
       _now = now ?? DateTime.now,
       _presenceHub = presenceHub ?? PresenceHub.instance,
       _isWindows = isWindows ?? Platform.isWindows,
       _startWindowRecording =
           startWindowRecording ?? _defaultStartWindowRecording,
       _stopWindowRecording =
           stopWindowRecording ?? _defaultStopWindowRecording,
       _textPollInterval = textPollInterval,
       _windowPollInterval = windowPollInterval,
       _resourceAudioWait = resourceAudioWait,
       _resourceAudioPollInterval = resourceAudioPollInterval,
       _windowPollAttempts = windowPollAttempts,
       _windowRebindInterval = windowRebindInterval,
       _trackRefreshInterval = trackRefreshInterval,
       _loopbackFreezeDelay = loopbackFreezeDelay,
       _utteranceSettleInterval = utteranceSettleInterval,
       _utteranceSettleMax = utteranceSettleMax,
       _utteranceSettleWindow = utteranceSettleWindow,
       _utteranceSettleQuietStop = utteranceSettleQuietStop,
       _loopbackLineMax = loopbackLineMax,
       _engineRetryBackoff = engineRetryBackoff,
       _endpointListenable =
           endpointListenable ?? TexthookerWsClientManager.instance,
       _endpointStatusLoader =
           endpointStatusLoader ??
           (() => TexthookerWsClientManager.instance.endpointStatuses) {
    final List<TexthookerLineEntry> initialEntries = _textService.entries;
    _lastObservedLineId = initialEntries.isEmpty
        ? null
        : initialEntries.last.id;
    _lastObservedLineText = initialEntries.isEmpty
        ? null
        : initialEntries.last.text;
    _state = _state.copyWith(textSignalReceived: initialEntries.isNotEmpty);
    _textService.addListener(_onTextBufferChanged);
    _endpointListenable.addListener(_onEndpointStatusChanged);
  }

  static final GalHookSessionController instance = GalHookSessionController(
    loopbackVoiceDetector: kSileroGalLoopbackVoiceDetector,
  );
  static const int _voiceCacheMax = 200;

  /// Loopback 环形缓冲的**真实**容量：native `kRingSeconds = 60`
  /// （fushi/windows/runner/audio_loopback_capture.cpp:21）。
  /// 这是 `grabRecent` 回取长度的唯一硬上限，与任何窗口时长无关（BUG-1094）。
  static const int _loopbackRingCapacityMs = 60000;

  /// 逐行 loopback 冻结时额外向前多取的余量：少数引擎的语音会略早于文本落地。
  static const int _loopbackPreRollMs = 1000;

  /// 提前收束（制卡/升格）时的最小回取长度，避免取出一段空 PCM。
  static const int _loopbackMinBackMs = 800;

  /// 资源语音就绪查询的最小间隔（见 [_lastReadinessRefreshAt]）。
  static const Duration _readinessRefreshInterval = Duration(milliseconds: 500);
  static const int _eventLimit = 400;

  final TexthookerService _textService;
  final GalTyranoDomLaunchPlanner _tyranoDomLaunchPlanner;
  final GalTyranoDomConnector _tyranoDomConnector;
  final GalTyranoDomVoiceFetcher? _tyranoDomVoiceFetcher;
  final TyranoDomVoiceReader _tyranoDomVoiceReader = TyranoDomVoiceReader();
  final GalRemoteDebuggingPortProbe _remoteDebuggingPortProbe;
  final bool Function(String exePath) _isTyranoGame;
  final int Function() _tickNow;
  final Duration _tyranoDomConnectTimeout;
  final Duration _tyranoDomReconnectTimeout;
  final Duration _tyranoDomReconnectDelay;
  final int _tyranoDomMaxReconnects;
  final GalEngineSourceFactory _engineSourceFactory;

  // -- TyranoScript DOM 源（生命周期挂在会话上：_stopSourcesInternal / dispose 收）--
  /// 每次停源 +1；连接 / 重连 / 结束回调凭它判断自己是否已作废。
  int _tyranoDomGeneration = 0;
  TyranoDomFrameSource? _tyranoDomSource;
  TyranoDomFeed? _tyranoDomFeed;
  StreamSubscription<TyranoDomFrame>? _tyranoDomFrameSubscription;
  Timer? _tyranoDomReconnectTimer;

  /// 本次连接是否已经产出过一句正文（仲裁「DOM 源在线」的判据，见 [tyranoDomTextOnline]）。
  bool _tyranoDomDeliveredLine = false;
  int _tyranoDomLastLineGeneration = -1;
  String _tyranoDomPreviousFrameText = '';
  int? _tyranoDomLineStartTick;

  // DOM 语音：按脚本句序号归属（见 [_onTyranoDomVoice]）。
  StreamSubscription<TyranoDomVoiceEvent>? _tyranoDomVoiceSubscription;
  String _tyranoDomVoiceDocument = '';
  final SplayTreeMap<int, _TyranoDomVoiceGroup> _tyranoDomVoiceGroups =
      SplayTreeMap<int, _TyranoDomVoiceGroup>();
  int _tyranoDomLastVoiceGroupId = 0;

  /// 语音归属由 DOM 语音事件决定的行（页面声明了语音缓冲区时入库的 DOM 行）。制卡取音
  /// 对它们只认已绑定的资源，不按时间戳去 native dump 里补猜（见 [_appendTyranoDomLine]）。
  final LinkedHashSet<String> _tyranoDomVoiceOwnedLines =
      LinkedHashSet<String>();
  Future<void> _tyranoDomVoiceQueue = Future<void>.value();
  final GalLoopbackSourceFactory _loopbackSourceFactory;
  final GalLoopbackVoiceDetector? _loopbackVoiceDetector;
  final GalOcrLineSourceFactory _ocrSourceFactory;

  /// OCR 游戏模式的泵（[startOcrCapture]）；生命周期挂在会话上，[_stopSourcesInternal] 收。
  GalOcrLineSource? _ocrSource;

  static GalOcrLineSource _defaultOcrSourceFactory({
    required int hwnd,
    required GalOcrRegion region,
    required bool binarize,
    required GalOcrRecognize recognize,
    required void Function(String text) onLine,
    required void Function(GalOcrSourceIssue issue, Object? detail) onIssue,
  }) => GalOcrLineSource(
    hwnd: hwnd,
    region: region,
    binarize: binarize,
    recognize: recognize,
    onLine: onLine,
    onIssue: onIssue,
  );
  final GalTargetWow64Probe _targetWow64Probe;
  final GalTargetImagePathProbe _targetImagePathProbe;
  final GalExe32BitProbe _exe32BitProbe;
  final GalWindowListLoader _windowListLoader;
  final GalInjectorResolver _injectorResolver;
  final DateTime Function() _now;
  final bool _isWindows;
  final Duration _textPollInterval;
  final Duration _windowPollInterval;
  final Duration _resourceAudioWait;
  final Duration _resourceAudioPollInterval;
  final int _windowPollAttempts;
  final Duration _windowRebindInterval;
  final GalgameProcessProbe? _gameProcessProbeOverride;
  final Duration _gameExitPollInterval;
  final int _gameExitConfirmSamples;
  final Duration _trackRefreshInterval;
  final Duration _loopbackFreezeDelay;
  final Duration _utteranceSettleInterval;
  final Duration _utteranceSettleMax;
  final Duration _utteranceSettleWindow;
  final Duration _utteranceSettleQuietStop;
  final Duration _loopbackLineMax;
  final List<Duration> _engineRetryBackoff;
  final Listenable _endpointListenable;
  final List<TexthookerEndpointStatus> Function() _endpointStatusLoader;

  GalHookSessionState _state = const GalHookSessionState();
  GalHookSessionState get state => _state;
  List<TexthookerLineEntry> get lines => _textService.entries;
  List<TexthookerTextThread> get textThreads =>
      _textService.textThreadsSince(_state.sessionStartedAt);

  /// 这一行能否进入正式消费面（工作台 / 浮窗 / 配对 / 制卡）。
  ///
  /// v12 起「未选线程」不再等于「全部线程」：**带线程身份的行**必须由用户显式
  /// 选中才发布（BUG-1193），没选就只在下拉的候选预览里可见，底层诊断 buffer
  /// 不删。
  ///
  /// 但判据是「这一行归不归一条被排除的线程」，而不是「有没有选过线程」。
  /// **不带线程身份的行**（`textThreadKey == null`：WebSocket / Textractor 端点
  /// 的行，以及 `threadId == 0` 的降级 hook 行）从来不进线程目录，也就永远不会
  /// 出现在选择器里——拿选择状态去门控它们等于永久丢弃，而且用户无法自救（下拉
  /// 本身按 `textThreads.isNotEmpty` 置灰）。所以**未选线程时**它们放行。
  ///
  /// 反过来，用户**已经选定**一条线程时无身份行必须让位：那是一句「我的正文来自
  /// 这条线程」的显式声明。此时再混进 Textractor 端点的平行文本，浮窗的 `latest`
  /// 会在两个来源之间跳，且无身份行没有 `textEventId`/`hookTimestampMs`
  /// （只有引擎行会写 `_lineTextEventIdCache`），逐句配对只能退回时间戳兜底窗
  /// —— 正是 BUG-1159 的失败链。这一支保持与 v12 之前逐字节同一行为。
  ///
  /// 有身份行的判据是「这条 key 被本次选择认领过」（见 [_selectedThreadClaimedKeys]），
  /// 而不是与选定 key 逐字节相等——后者会在剧情分支换调用点时把整段台词丢在发布期。
  static bool _publishesUnderSelection(
    TexthookerLineEntry entry,
    String? selectedKey,
    Set<String> claimedKeys,
  ) {
    final String? key = entry.textThreadKey;
    if (key == null || key.isEmpty) return selectedKey == null;
    if (selectedKey == null) return false;
    return key == selectedKey || claimedKeys.contains(key);
  }

  /// 「本局当前可用的台词行」——**工作台展示与游戏内制卡共用这一份**。
  ///
  /// 这两处过去各写各的，且在 `sessionStartedAt == null` 时方向相反：展示那份不过滤、
  /// 照常显示，制卡那份直接返回空。于是用户在工作台**看得见台词**，游戏内点「制卡」却
  /// 因为拿到空列表而静默失败（BUG-1734；Ren'Py 上实测：同一句台词，工作台点词能写出
  /// Anki 卡，游戏内卡片点「+」零反应）。
  ///
  /// 两个语义上必须同答案的判据分叉，本身就是 bug 的形状；所以合成一个，
  /// 而不是给制卡那条打补丁。`startedAt` 为空时按「还没开始计会话，不做时间过滤」处理，
  /// 与工作台原有的可见行为一致——真正的修复是**消除分歧**，不是改变用户看到的东西。
  List<TexthookerLineEntry> get _sessionScopedLines {
    final String? selectedKey = selectedTextThreadKey;
    final DateTime? startedAt = _state.sessionStartedAt;
    Iterable<TexthookerLineEntry> scoped = _textService.entries.where(
      (TexthookerLineEntry entry) => _publishesUnderSelection(
        entry,
        selectedKey,
        _selectedThreadClaimedKeys,
      ),
    );
    if (startedAt != null) {
      scoped = scoped.where(
        (TexthookerLineEntry entry) => !entry.receivedAt.isBefore(startedAt),
      );
    }
    return List<TexthookerLineEntry>.unmodifiable(scoped);
  }

  /// 捕获工作台当前应展示的正式行。
  List<TexthookerLineEntry> get workbenchLines => _sessionScopedLines;

  String? get selectedTextThreadKey {
    final String? selected = _selectedTextThreadKey;
    if (selected == null) return null;
    return textThreads.any((thread) => thread.key == selected)
        ? selected
        : null;
  }

  int? get selectedNativeTextThreadId => _selectedNativeTextThreadId;
  String? get currentLaunchExecutable => _state.launchExe;

  /// Captured game identity for both launched and attached sessions.
  String? get currentCaptureExecutable =>
      _state.launchExe ?? _attachedCaptureExecutable;
  TexthookerTextThread? get selectedTextThread {
    final String? key = selectedTextThreadKey;
    if (key == null) return null;
    for (final TexthookerTextThread thread in textThreads) {
      if (thread.key == key) return thread;
    }
    return null;
  }

  /// 当前捕获会话、当前线程的有效行。历史缓冲仍保留在 [lines]，但浮窗和场景
  /// 制卡只允许消费这里的行，防止跨会话或跨线程借用上下文。
  /// 游戏内制卡回溯台词行时用的集合。与 [workbenchLines] **必须是同一份**——
  /// 见 [_sessionScopedLines] 的说明（BUG-1734）。
  List<TexthookerLineEntry> get selectedSessionLines => _sessionScopedLines;

  /// 当前字幕（[selectedSessionLines] 最后一行）是由哪一份 hook 原文经文本处理管线
  /// 得来的；还没有这样的行（或该行不是经管线入库的引擎行）时为 null。
  ///
  /// 规则过滤页「使用最近抓到的一行」必须取这一份，而不是选定线程的 native 预览槽：
  /// 消费期还会放行同 hook 面的兄弟线程（BUG-1159），渐进折叠还会让更长的旧快照留在
  /// 字幕上——预览槽只看得见选定线程自己最近一次 Output，于是预览「正常」、字幕却是
  /// 另一份输入的结果（BUG-4029）。取这一份，预览与字幕就是同一输入过同一管线。
  String? get selectedLineProcessInput {
    final List<TexthookerLineEntry> lines = selectedSessionLines;
    if (lines.isEmpty) return null;
    return _lineProcessInputCache[lines.last.id];
  }

  TexthookerLineEntry? entryById(String lineId) =>
      _textService.entryById(lineId);

  bool isLineInCurrentSession(TexthookerLineEntry entry) {
    final DateTime? startedAt = _state.sessionStartedAt;
    return startedAt != null && !entry.receivedAt.isBefore(startedAt);
  }

  List<TexthookerEndpointStatus> get endpointStatuses =>
      _endpointStatusLoader();

  /// 当前是否存在引擎 hook 源。音轨选择 / 排除 / 试听等能力只在此时有意义；
  /// 诊断页据此把「选轨不生效」显式提示给用户（BUG-1027），不再静默失败。
  bool get hasEngineSource => _engineSource != null;

  final List<GalHookEvent> _events = <GalHookEvent>[];
  List<GalHookEvent> get events => List<GalHookEvent>.unmodifiable(_events);

  GalAudioSource? _audioSource;
  EngineHookGalAudioSource? _engineSource;
  // Engine constructed and possibly injecting, but not yet promoted to the
  // active text/audio source. Policy changes must include this window.
  EngineHookGalAudioSource? _startingEngineSource;
  Timer? _textPollTimer;
  Timer? _trackRefreshTimer;
  // BUG-1049：launch 后游戏窗口尚未出现时的重绑监视（见 [_startWindowRebindWatch]）。
  Timer? _windowRebindTimer;

  /// 游戏进程退出监视的定时器（见 [_startGameExitWatch]）。
  Timer? _gameExitTimer;

  final ValueNotifier<int> _gameExitedCount = ValueNotifier<int>(0);

  /// 每当会话因**游戏进程退出**而自动结束就 +1（BUG-4002）。游戏页据此把停在
  /// 捕获工作台上的用户送回游戏首页；手动停止不计（用户自己点的停，留在原页）。
  ValueListenable<int> get gameExitedCount => _gameExitedCount;

  bool _windowRebindInFlight = false;
  // A rebind completion must only release the request it started; operation
  // generation alone does not distinguish two watches in the same session.
  int _windowRebindGeneration = 0;
  // Lifecycle operations can overlap because the UI intentionally fires
  // stopCapture without awaiting it. Keep one source teardown in flight so a
  // newer attach cannot be torn down by an older stop after an async boundary.
  Future<void>? _stopSourcesInFlight;
  // 引擎 hook 失败后的有界重试（见 [_scheduleEngineRecovery]）。降级到 Loopback 曾是
  // 终态：一次注入竞态就让整局只剩整机混音、没有台词，用户只能重启游戏。
  Timer? _engineRetryTimer;
  int _engineRetryAttempt = 0;
  bool _engineRetryInFlight = false;
  bool _pollInFlight = false;
  // Polls can outlive an engine restart, including when the same source object
  // is reused, so their completion needs an owner token of its own.
  int _pollGeneration = 0;

  /// 上次向 native 问「资源语音是否就绪」的时刻。文本轮询降到 80ms 后不能每 tick
  /// 都跟着做一次 IPC 往返——就绪状态是秒级变化的会话属性，与单行台词无关。
  DateTime? _lastReadinessRefreshAt;
  int _lastTextSeq = 0;

  /// 选定线程时尚待回捞的历史上界（含）；0 = 没有待回捞的历史。
  ///
  /// 回捞不是另一个轮询者：它由下一趟 [_pollHookedText] 在同一次按 seq 升序的消费里
  /// 完成——先补上界以内的旧行、再收上界以后的新行，顺序由构造保证。曾经回捞自己
  /// 另拉一次 pollText(0) 再追加到工作台**尾部**，与并发的轮询抢先后：轮询先收进
  /// 最新一句，回捞再把更早的几句接在它后面，`lines.last` 变成旧句，当前台词、
  /// 制卡例句与语音配对一起错位（记忆恢复的现场百分之百踩中）。
  int _historyRecoveryCeiling = 0;
  int _eventId = 0;
  int _operationGeneration = 0;
  String? _lastObservedLineId;

  /// [_lastObservedLineId] 那一行上次看到的文本：外部行被渐进折叠（screenOcr 的打字机续写）
  /// 时行 id 不变、文本变长，靠它发现「同一行长出了新尾巴」并补计字数。
  String? _lastObservedLineText;
  String? _selectedTextThreadKey;
  int? _selectedNativeTextThreadId;

  /// 选定线程的 hook「面」id（native 算好的，随文本行带上来）。
  ///
  /// v13 起 native 采集期不再按选定线程丢行（每条线程写自己那条道，挤压结构上不可能），
  /// 过滤挪到本类的文本消费点。要**等价**替换旧的 native 过滤，就必须复刻它的判据：
  /// 精确 threadId 命中，或同一 hook 面命中——同一 hook 面在不同剧情分支下调用点 ctx 会变、
  /// thread_id 随之变，只按 threadId 精确匹配会把整段台词丢掉（BUG-1159 的原始症状）。
  /// face 从选定线程自己的行里学到，未见过为 0（此时退化为精确匹配，与旧实现同语义）。
  int _selectedTextThreadFaceId = 0;

  /// 本次选择已认领的线程 key 集合——发布期过滤器的唯一判据来源。
  ///
  /// 为什么不能让发布期自己再写一份判据（BUG-1470）：采集期 [_acceptsLineFromSelectedThread]
  /// 的判据是 `(threadId, faceId)`，带 BUG-1159 的同 hook 面兜底；发布期
  /// [_publishesUnderSelection] 拿到的却是字符串 `textThreadKey`，它由 threadId 派生
  /// （见 [GalHookedLine.textThreadKey]）。剧情一分支 ctx 变 → threadId 变 → key 变，
  /// 于是同一句台词**过了采集、被发布全丢**：工作台正文与游戏窗浮窗同时空白，
  /// 而线程预览区不受选择门控、照常有字——正是「预览有字、选进去没文字」的现场。
  ///
  /// 修法是让发布期成为采集期的**投影**而不是平行实现：采集放行一行就认领它的 key，
  /// 发布只查集合。选择时用选定 key 自身播种，使直接往 [TexthookerService] 塞行、
  /// 绕过采集期的调用方（既有测试与 WebSocket/剪贴板等无 helper 来源）保持原行为。
  final Set<String> _selectedThreadClaimedKeys = <String>{};
  final SerialJobQueue _audioQueue = SerialJobQueue();
  final SerialJobQueue _audioFallbackPolicyQueue = SerialJobQueue();
  Future<void> _audioFallbackPolicyApply = Future<void>.value();
  int _audioFallbackPolicyRevision = 0;
  final Set<String> _loopbackCacheInFlight = <String>{};

  /// 逐行 loopback「延迟冻结」定时器（BUG-1101）：lineId → 到点后把环形缓冲冻结成该行
  /// 语音的定时器。等待必须在队列**之外**——在串行音频队列里 sleep 会把后续台词的抓取
  /// 和制卡全部堵住。
  final Map<String, _LoopbackFreeze> _loopbackFreezeTimers =
      <String, _LoopbackFreeze>{};

  /// 每条待冻结行的台词到达时刻，用于提前收束（制卡 / 升格）时算真实已等待长度。
  final Map<String, DateTime> _loopbackFreezeStartedAt = <String, DateTime>{};

  final Map<String, GalAudioSlice> _lineVoiceCache = <String, GalAudioSlice>{};

  // 每游戏捕获选择记忆（见 [attachCaptureMemory]）。
  GalCaptureMemoryLoad? _captureMemoryLoad;
  GalCaptureMemorySave? _captureMemorySave;
  bool _captureMemoryLoaded = false;
  String? _captureMemoryGameKey;
  GalCaptureMemory _captureMemory = const GalCaptureMemory();

  /// 本会话生效的文本处理管线。真值随捕获记忆按游戏落盘，这里是热路径读的那一份
  /// 内存态——[_pollHookedText] 每条行都要问它，不能每次回偏好表取。
  GalTextProcessPipeline _textProcessPipeline = kGalDefaultTextProcessPipeline;

  /// 音轨记忆（排除集 + 语音轨）已对本会话首个非空快照应用过。
  bool _trackMemoryApplied = false;

  /// 文本线程记忆已在本会话应用过（或用户已手动选过线程）——两者都终止自动恢复。
  bool _textThreadMemoryApplied = false;

  /// 用户本会话亲手选过线程（工作台下拉 / 设置对话框 / ctl，`remember: true`）。
  /// 之后任何自动选择——记忆恢复与引擎精确线程接管——都不再碰选择。
  bool _textThreadUserSelected = false;

  /// 一次自动选择（记忆恢复或引擎精确接管）正在等 native 确认。两条自动路径共用：
  /// 恢复的 select 还没回来时引擎接管又发一次，晚回来的那次会把选择改回去。
  bool _textThreadAutoSelectInFlight = false;

  /// 本会话 native 拒绝过的引擎精确线程，及被拒时它已出的行数。它再出新行之前不再
  /// 重试接管：否则它每轮都抢在记忆恢复之前发起选择、每轮又被拒，记忆恢复永远轮
  /// 不到，两条自动路径一起卡死。出了新行就再试一次（冷启动的一次性拒绝能自愈）。
  ({String key, int lines})? _engineExactRejected;

  /// 记忆恢复文本线程所需的最小行数：native 线程 id 混了 processId，跨会话不稳定，
  /// 同一 hook 往往有多条并行线程共用同一指纹，只能靠「真的在出台词」来消歧。
  /// 门限设 3 行而不是 1 行，避免开局个别 UI 线程抢先蹦一行就把选择钉死。
  static const int _textThreadRestoreMinLines = 3;
  final Map<String, int> _lineTimestampCache = <String, int>{};
  final Map<String, int> _lineTextEventIdCache = <String, int>{};

  /// 行 id → 产出它**当前文本**的那份管线输入原文（见 [selectedLineProcessInput]）。
  final Map<String, String> _lineProcessInputCache = <String, String>{};
  final Map<String, ({int timestampMs, int? textEventId, bool eventOwnedOnly})>
  _pendingResourceMatches =
      <String, ({int timestampMs, int? textEventId, bool eventOwnedOnly})>{};

  /// 被折叠吞掉的行 id → 合并结果 id。
  ///
  /// [_redirectFoldedLines] 会把所有以 lineId 为键的会话态**即时**搬过去，但它
  /// 搬不动**已经在途的异步闭包**——`_scheduleLineAudioAttach` /
  /// `_settleLineUtterance` 捕获的是折叠前那个 `entry` 对象，最长要跑几秒。
  /// 那些闭包写缓存 / 判可否收敛之前必须过 [_liveLineId]。
  ///
  /// 链不会形成：合并结果永远复用尾巴上**最老**那条的 id，它自己不会再被指走。
  final Map<String, String> _foldedLineRedirect = <String, String>{};

  String _liveLineId(String id) => _foldedLineRedirect[id] ?? id;

  /// 折叠把 [absorbedIds] 这几行吞进了 [mergedId]：把以 lineId 为键的会话态搬过去。
  ///
  /// 时序：**先搬，再让调用方写本次事件**。本次事件的时间戳 / textEventId 随后会
  /// 覆盖掉这里搬来的旧值，这正是想要的——合并结果的身份元数据已经前移到最新那次
  /// 重绘（`TexthookerService` 的折叠分支同样把 sourceSequence / hookTimestampMs
  /// 前移）。
  void _redirectFoldedLines(List<String> absorbedIds, String mergedId) {
    if (absorbedIds.isEmpty) return;
    for (final String old in absorbedIds) {
      if (old == mergedId) continue;
      _foldedLineRedirect[old] = mergedId;

      // ① 语音切片：折叠制造出**两条**都想写这一句的 settle 循环（被吞那条捕获的
      //    旧 entry + 合并结果那条），各自的局部 bestBytes 互相看不见。缓存单调
      //    变长这个不变式只能在写入点守，所以这里也只留更长的那份。
      final GalAudioSlice? slice = _lineVoiceCache.remove(old);
      if (slice != null) {
        final GalAudioSlice? existing = _lineVoiceCache[mergedId];
        if (existing == null || slice.pcm.length > existing.pcm.length) {
          _lineVoiceCache[mergedId] = slice;
        }
      }

      // ② 用户裁决：任一被吞行裁决过，合并结果就算裁决过——否则 `_isUserAdjudicated`
      //    对新 id 恒 false，自动配对会把用户手动选的轨/补录盖回去。
      if (_manualRecaptureLines.remove(old)) {
        _manualRecaptureLines.add(mergedId);
      }
      final int? ptr = _lineVoiceSourcePtr.remove(old);
      if (ptr != null) _lineVoiceSourcePtr[mergedId] = ptr;

      // ③ 身份缓存**只删不搬**：合并结果的值由调用方紧接着按本次事件写入。留着死 id
      //    的后果是实打实的——`_nextLineTimestampAfter` 会拿它当封口 grab 的时间
      //    上界（窗口被截短），`_promoteLateResourceAudio` 会拿它重建 pending 并把
      //    晚到的原件语音配到一条已经不存在的行上（`updateLineAudio` 返回 false，
      //    静默丢弃）。
      _lineTimestampCache.remove(old);
      _lineTextEventIdCache.remove(old);
      _pendingResourceMatches.remove(old);

      // ④ loopback：掐掉被吞行的冻结定时器；起点取**最早**那个——这句话是从那一刻
      //    开始说的，用晚的那个会把回取窗口算短。
      _loopbackFreezeTimers.remove(old)?.resolve();
      final DateTime? startedAt = _loopbackFreezeStartedAt.remove(old);
      if (startedAt != null) {
        final DateTime? current = _loopbackFreezeStartedAt[mergedId];
        if (current == null || startedAt.isBefore(current)) {
          _loopbackFreezeStartedAt[mergedId] = startedAt;
        }
      }
      _loopbackCacheInFlight.remove(old);
    }
    _trimCache(_foldedLineRedirect);
  }

  // ── 游戏活动记账（首页「游戏」活动的字符侧写入方；时长侧见 _playTracker）──
  /// 统计字数的唯一计数口径（相邻去重 + 递增增量 + 标点剔除 + CJK 每字/西文
  /// 每词 + 超长垃圾行门），见 [GalgameLineCharCounter]。
  final GalgameLineCharCounter _activityCharCounter = GalgameLineCharCounter();

  /// 计数器之后的第二道门：会话内已入账台词不重复计（Backlog 回看）、快于可阅读
  /// 速度的连续快速流不计（快进 / 跳过），见 [GalgameLineStudyGate]（反馈
  /// LUgHjyc8By）。与 [_activityCharCounter] 同生命周期复位。
  final GalgameLineStudyGate _activityStudyGate = GalgameLineStudyGate();

  /// 被 [_activityStudyGate] 判为快进流的停留时长（毫秒），尚未从游玩会话里扣除。
  /// 游玩会话结算（[_makePlaySessionSink]）时扣掉并清零；新游玩计时器起时清零。
  int _activitySkippedMs = 0;

  /// 本会话是否已有引擎 hook 台词计入统计。置位后外部 WS/剪贴板行不再计数——
  /// 同一游戏同时开着 LunaTranslator 等外部 hook 时，每句台词会从两条通道各到
  /// 一次，一个会话只允许一个计数源。引擎侧一直无文本时（仅用外部工具喂文本、
  /// fushi 只管音频的场景）外部行仍照常计数。
  bool _engineTextCounted = false;

  /// 本会话的字数时钟：v92 统计域的唯一写入面 [StudyClock]，显式记账模式、只喂
  /// 字数、从不 [StudyClock.addActiveMs]——游玩时长的真相源是 `galgame_sessions`
  /// （契约 §3.1），所以落下的段时长恒 0，两者量纲分列、SUM 不会双计。
  ///
  /// 只有解析出库内身份（`galgames.id`）才建：统计永不按 title 认身份，attach 到不在
  /// 游戏库里的进程时字数不计。BUG-2564 之前这里是自家累计器 + 每次新 uid 的
  /// insert，攒满 500 字或 60 秒活跃才落一条，用户翻几行后统计页仍是 0；且 dateKey
  /// 走日历日而不是统计日边界 `statDateKeyOf`。
  StudyClock? _activityClock;

  /// 台词到达后的去抖落库（[StudyClock.flushNow] 不停表、不封段，只把当前段的
  /// 绝对值写穿）。
  Timer? _activityFlushTimer;
  final Duration _activityFlushDebounce;

  /// 有归属、但 DB 还没接上（App 初始化中）时先攒着的字数，时钟建起来时一次补记。
  int _activityPendingChars = 0;

  /// 登记进 [ExitFlushRegistry] 的字数时钟结算回调；首个时钟建起时登记（与
  /// [_playTrackerExitFlush] 同款：桌面点 X 走 `exit(0)` 快杀，[close] 不会被调用）。
  ExitFlushCallback? _activityClockExitFlush;

  /// 由桌面启动流程注入的 DB 惰性解析器（见 [attachActivityDatabase]）。首行有归属
  /// 台词到达时才解析——App 未初始化完/未注入时解析到 null 先攒着，下一行再试，
  /// 避免 start 时急切解引用未初始化的 late 字段。
  FushiDatabase? Function()? _activityDatabaseResolver;

  /// 游玩时钟段 dateKey 的统计历法（激活配置的偏好），与 [_activityDatabaseResolver]
  /// 一起由 [attachActivityDatabase] 注入。
  StatCalendar Function()? _activityCalendarResolver;

  /// 由桌面启动流程注入的窗口超分编排器（见 [attachMagpieUpscaling]）。
  ///
  /// 可空是刻意的：超分是**纯附加能力**，未注入（测试替身、非 Windows、用户没开）时
  /// 整条链路是 `?.` 空操作，会话行为与没有它时逐字节一致。
  MagpieUpscalingService? _magpieUpscaling;

  /// 已经告诉超分编排器「挂上去」的窗口 hwnd；null = 当前没挂。
  /// 开与关都只看它和 [magpieUpscalingTargetHwnd] 判据之间的差。
  int? _magpieArmedHwnd;

  /// 滚动窗口录制此刻挂在哪个游戏窗口上（null = 没在录）。开/关与超分共用同一条
  /// 纯函数判据 [windowRecordingTargetHwnd]，理由同 [magpieUpscalingTargetHwnd]：
  /// 判据同源就不存在「某条早退分支忘了停录」。
  int? _windowRecordingArmedHwnd;
  Future<void> _windowRecordingWork = Future<void>.value();
  final GalWindowRecordingStart _startWindowRecording;
  final GalWindowRecordingStop _stopWindowRecording;

  /// 制卡「完整句子音频」门：逐行在途的引擎 PCM 收敛 Future（[_settleLineUtterance]）。
  /// [captureAudioBytes] 在入队之前先等它结束，否则台词一出就制卡只会拿到语音的开头。
  final Map<String, Future<void>> _utteranceSettleInFlight =
      <String, Future<void>>{};

  /// 超分开 / 关边沿的串行队列。状态更新永不 await 它（超分不许拖慢 UI），但退出与
  /// [close] 路径 await 它排空，保证「先关干净再让进程死」。
  Future<void> _magpieWork = Future<void>.value();

  /// 登记进 [ExitFlushRegistry] 的退出清理回调；未注入超分时为 null。
  ExitFlushCallback? _magpieExitFlush;

  /// Discord 动态的汇总点与本会话的槽位（只报库内游戏：隐私要能按 `galgames.id` 判）。
  final PresenceHub _presenceHub;
  PresenceSlot? _presence;

  /// 当前会话归属的游戏显示名（窗口标题 / 可执行文件名）；null = 无可归属标题。
  String? _activityGameTitle;

  /// 当前会话的稳定游戏 id（launch 模式为可执行文件路径），无稳定 id 时为 null。
  String? _activityGameKey;

  /// [_activityGameKey] 的只读投影：**有归属的在跑 galgame 会话**的稳定 id；
  /// null = 没有（没开会话、会话已 [stopCapture]、或纯 WebSocket/剪贴板文本流这类
  /// 无可归属游戏身份的来源）。
  ///
  /// 供 app 外查词 / 制卡的统计来源判据（`overlay_stat_source.dart`）读——那条链路
  /// 不经页面、拿不到任何书/视频上下文，只能问「现在有没有在玩游戏」。它与
  /// [_activityGameTitle] 同生命周期（`_beginActivitySession` 置位、`stopCapture`
  /// 清空），所以不会在会话停掉后继续把查词记进游戏域。
  String? get activityGameKey => _activityGameKey;

  /// [_activityGameTitle] 的只读投影（与 [activityGameKey] 同生命周期）：制卡历史行
  /// 记下「哪个游戏」用的显示名快照。
  String? get activityGameTitle => _activityGameTitle;

  /// Stable executable path resolved from the PID of an attached game.
  /// This is separate from launchExe because Fushi did not launch that game.
  String? _attachedCaptureExecutable;

  // ── 游玩时长记账（galgame_sessions 事实表的唯一生产写入方）──────────────
  /// 建游玩计时器的工厂（见 [GalgamePlayTrackerFactory]）。
  final GalgamePlayTrackerFactory _playTrackerFactory;

  /// 当前游玩计时器；null = 没有从游戏库启动的在跑会话。
  ///
  /// 计时器自己不判活：游戏退出由会话的进程存活监视（[_startGameExitWatch]）确认，
  /// 走 [stopCapture] 结算；接手进程时只换计时主 PID（[GalgamePlayTracker.followMainProcess]）。
  /// 会停它的入口：[stopCapture]（含游戏退出）、再次 [launchGame] / 附着（换游戏 /
  /// 重开）、[close]（app 正常退出）、[ExitFlushRegistry]（点 X 快杀）。
  GalgamePlayTracker? _playTracker;

  /// 登记进 [ExitFlushRegistry] 的游玩计时落库回调；首个 tracker 启动时登记。
  ExitFlushCallback? _playTrackerExitFlush;

  /// 本会话的游戏窗口此刻是否正被串流到已连上的接收端（见 [setRemotePlayPresence]）。
  bool _remotePlayPresent = false;

  static GalgamePlayTracker _defaultPlayTrackerFactory({
    required String gameId,
    required String gameDirectory,
    required GalgamePlaySessionSink onSessionEnded,
  }) => GalgamePlayTracker(
    gameId: gameId,
    gameDirectory: gameDirectory,
    onSessionEnded: onSessionEnded,
  );

  static EngineHookGalAudioSource _defaultEngineFactory({
    required int targetPid,
    required String? launchExe,
    required String injectorPath,
    required bool lunaPcHooks,
    int? lunaCodepage,
    List<String> launchArguments = const <String>[],
    String launchWorkdir = '',
    GalJapaneseLocaleMode japaneseLocaleMode = kGalDefaultJapaneseLocaleMode,
    String? contentLanguage,
  }) {
    return EngineHookGalAudioSource(
      targetPid: targetPid,
      launchExe: launchExe,
      launchArguments: launchArguments,
      launchWorkdir: launchWorkdir,
      injectorPath: injectorPath,
      lunaPcHooks: lunaPcHooks,
      lunaCodepage: lunaCodepage,
      japaneseLocaleMode: japaneseLocaleMode,
      contentLanguage: contentLanguage,
    );
  }

  GalNativeLoopbackPolicy get _desiredNativeLoopbackPolicy =>
      _state.audioFallbackPolicy.allowsLoopback
      ? GalNativeLoopbackPolicy.allow
      : GalNativeLoopbackPolicy.deny;

  EngineHookGalAudioSource _trackStartingEngine(
    EngineHookGalAudioSource engine,
  ) {
    // Synchronous and before start(): this value is embedded in the injector
    // command line, so clean/resource-only sessions never briefly start the
    // injected WASAPI capture worker under a permissive default.
    engine.rememberNativeLoopbackPolicy(_desiredNativeLoopbackPolicy);
    _startingEngineSource = engine;
    return engine;
  }

  void _clearStartingEngine(EngineHookGalAudioSource engine) {
    if (identical(_startingEngineSource, engine)) {
      _startingEngineSource = null;
    }
  }

  Future<void> _stopEngine(EngineHookGalAudioSource engine) async {
    _clearStartingEngine(engine);
    await engine.stop();
  }

  /// 复用 [GalgameWindowsProcessProbe]（`QueryFullProcessImageNameW`）而不是再写
  /// 第四份 FFI 封装。probe 会 `DynamicLibrary.open`，因此**只在真的要查时**才实例化
  /// 并缓存——非 Windows 直接返回 null，让判据回落到与旧行为一致的「不装 PC hooks」。
  static GalgameProcessProbe? _sharedProcessProbe;

  static String? _defaultTargetImagePath(int pid) {
    if (!Platform.isWindows || pid <= 0) return null;
    try {
      return (_sharedProcessProbe ??= GalgameWindowsProcessProbe())
          .processImagePath(pid);
    } on Object {
      return null;
    }
  }

  /// 附着到 knife 时判断它的台词服务是否开着：knife.ini 没开 → 记下 ini 路径让 UI 提示。
  /// 用户若是用 `-t` 自己开的，第一句 knife 台词到达时提示随即撤掉（见
  /// [_onTextBufferChanged]）；进程命令行 host 读不到，这是唯一可靠的「已开」证据。
  void _noteKnifeTextServiceForAttach(String? executablePath) {
    if (executablePath == null || executablePath.isEmpty) return;
    final KnifeInstall? install = detectKnifeInstall(executablePath);
    if (install == null || install.iniTextWebSocket != null) return;
    _setState(_state.copyWith(knifeTextServiceIniPath: install.iniPath));
    _record(
      GalHookEventSeverity.warning,
      'text',
      'knife.text_service_off',
      'knife text WebSocket server is off; the game must be restarted with it '
          'enabled',
      details: <String, Object?>{'ini': install.iniPath},
    );
  }

  // ── TyranoScript（Electron / NW.js）DOM 数据源 ──────────────────────────────
  //
  // 生命周期：launch 时追加调试端口、游戏跑起来后连接；attach 时只复用游戏命令行里已有的
  // 端口。连接挂在会话上——停源 / 换游戏 / 游戏退出（stopCapture）/ dispose 都经
  // [_stopTyranoDom] 关闭；对端断开记事件，游戏进程仍在时最多重连
  // [_tyranoDomMaxReconnects] 次（间隔 [_tyranoDomReconnectDelay]，每次等页面
  // [_tyranoDomReconnectTimeout]），用尽或游戏已不在就停，不无限重连。

  /// 当前已连上的 DOM 源（查词几何的实测排版路线消费）；未连接为 null。
  TyranoDomFeed? get tyranoDomFeed => _tyranoDomFeed;

  /// 查词几何「实测排版路线」的数据源：TyranoScript DOM 源在线时是它；OCR 游戏模式下是 OCR 泵的
  /// 逐字几何（BUG-5299 ②，游戏画面内嵌查词）；都没有为 null（走校准 profile）。两者不会同时
  /// 存在：OCR 会话不注入、不连 DOM，任何新会话都先经 [_stopSourcesInternal] 收掉另一个。
  GalMeasuredTextFeed? get measuredTextFeed =>
      _tyranoDomFeed ?? _ocrSource?.measuredFeed;

  /// 正文来源仲裁：DOM 源已连上，**且**本次连接已经产出过一句完成的正文。
  ///
  /// 为真时 LunaHook 引擎文本道的行不再作为正文进 texthooker（线程目录照常观测）。
  /// 只连上还不够：观察脚本找不到消息层（非标准 Tyrano 页面）时 DOM 一句也给不出，
  /// 这时把引擎文本也掐掉就成了「什么都没有」。代价是连上后的第一句可能两路各进一份。
  bool get tyranoDomTextOnline =>
      _tyranoDomFeed != null && _tyranoDomDeliveredLine;

  /// 本会话的正文是否要靠用户选定一条 LunaHook 文本线程才能进工作台。
  ///
  /// 只有引擎文本道才需要选线程；TyranoScript DOM 源在线（[tyranoDomTextOnline]）时
  /// 正文与语音都由 DOM 源按句给出、根本不读引擎文本道，此时再报「等待选择台词线程」
  /// 就与屏幕上正在流入的台词和音频自相矛盾（真机：yurialice 工作台满屏 tyrano_dom
  /// 行，状态卡却停在「等待选择台词线程」）。
  bool get requiresTextThreadSelection =>
      hasEngineSource && !tyranoDomTextOnline;

  static Future<TyranoDomLaunchPlan?> _defaultTyranoDomLaunchPlanner(
    String exePath, {
    required List<String> userArgs,
  }) => planTyranoDomLaunch(exePath, userArgs: userArgs);

  static Future<TyranoDomFrameSource> _defaultTyranoDomConnector({
    required int port,
    required Duration timeout,
  }) => TyranoDomSession.connect(port: port, timeout: timeout);

  Future<TyranoDomLaunchPlan?> _planTyranoDomLaunch(
    String executablePath,
    List<String> launchArguments,
  ) async {
    try {
      return await _tyranoDomLaunchPlanner(
        executablePath,
        userArgs: launchArguments,
      );
    } on Object catch (error) {
      // 判定读的是游戏目录 / asar 头：读不了就当不是 Tyrano，照常启动。
      _record(
        GalHookEventSeverity.warning,
        'launch',
        'tyrano_dom.plan_failed',
        'Could not inspect the game directory for a TyranoScript build',
        details: <String, Object?>{'error': '$error'},
      );
      return null;
    }
  }

  /// attach：只复用游戏命令行里已有的调试端口；没有就不启用 DOM 源并记一条诊断，
  /// 不替用户重启游戏。
  void _startTyranoDomForAttach(
    int generation, {
    required String? executablePath,
    required int pid,
  }) {
    if (executablePath == null || executablePath.isEmpty || pid <= 0) return;
    bool isTyrano;
    try {
      isTyrano = _isTyranoGame(executablePath);
    } on Object {
      isTyrano = false;
    }
    if (!isTyrano) return;
    final int? port = _remoteDebuggingPortProbe(pid);
    if (port == null) {
      _record(
        GalHookEventSeverity.warning,
        'text',
        'tyrano_dom.attach_no_debug_port',
        'This TyranoScript game was started without a remote debugging port; '
            'launch it from Fushi to read dialogue and in-game lookup '
            'geometry from the page',
        details: <String, Object?>{'pid': pid},
      );
      return;
    }
    _startTyranoDom(generation, port: port, pid: pid);
  }

  void _startTyranoDom(int generation, {required int port, int? pid}) {
    if (generation != _operationGeneration) return;
    final int domGeneration = _tyranoDomGeneration;
    _record(
      GalHookEventSeverity.info,
      'text',
      'tyrano_dom.connecting',
      'Connecting to the TyranoScript page over the remote debugging port',
      details: <String, Object?>{'port': port, 'pid': ?pid},
    );
    unawaited(
      _connectTyranoDom(
        generation,
        domGeneration,
        port: port,
        pid: pid,
        attempt: 0,
      ),
    );
  }

  bool _tyranoDomCurrent(int generation, int domGeneration) =>
      generation == _operationGeneration &&
      domGeneration == _tyranoDomGeneration;

  Future<void> _connectTyranoDom(
    int generation,
    int domGeneration, {
    required int port,
    required int? pid,
    required int attempt,
  }) async {
    final TyranoDomFrameSource source;
    try {
      source = await _tyranoDomConnector(
        port: port,
        timeout: attempt == 0
            ? _tyranoDomConnectTimeout
            : _tyranoDomReconnectTimeout,
      );
    } on Object catch (error) {
      if (!_tyranoDomCurrent(generation, domGeneration)) return;
      _record(
        GalHookEventSeverity.warning,
        'text',
        'tyrano_dom.connect_failed',
        'Could not connect to the TyranoScript page; DOM dialogue and in-game '
            'lookup geometry are unavailable',
        details: <String, Object?>{
          'port': port,
          'attempt': attempt,
          'error': '$error',
        },
      );
      // 首连已经等满了整段超时（页面始终没出现）：不再重试。重连失败才继续计数。
      if (attempt > 0) {
        _scheduleTyranoDomReconnect(
          generation,
          domGeneration,
          port: port,
          pid: pid,
          failedAttempts: attempt,
        );
      }
      return;
    }
    if (!_tyranoDomCurrent(generation, domGeneration)) {
      await source.close();
      return;
    }
    final TyranoDomFeed feed = TyranoDomFeed(
      port: port,
      gamePid: pid ?? _state.gamePid,
    );
    _tyranoDomSource = source;
    _tyranoDomFeed = feed;
    _tyranoDomDeliveredLine = false;
    _tyranoDomLastLineGeneration = -1;
    _tyranoDomPreviousFrameText = '';
    _tyranoDomLineStartTick = null;
    _tyranoDomFrameSubscription = source.frames.listen(
      (TyranoDomFrame frame) => _onTyranoDomFrame(feed, frame),
    );
    _tyranoDomVoiceSubscription = source.voices.listen(
      (TyranoDomVoiceEvent voice) => _onTyranoDomVoice(feed, voice),
    );
    _record(
      GalHookEventSeverity.success,
      'text',
      'tyrano_dom.connected',
      'Connected to the TyranoScript page; dialogue and lookup geometry now '
          'come from the page',
      details: <String, Object?>{'port': port, 'attempt': attempt},
    );
    unawaited(
      source.done.then(
        (TyranoDomEndReason reason) => _onTyranoDomEnded(
          generation,
          domGeneration,
          feed,
          reason,
          port: port,
          pid: pid,
        ),
      ),
    );
  }

  Future<void> _onTyranoDomEnded(
    int generation,
    int domGeneration,
    TyranoDomFeed feed,
    TyranoDomEndReason reason, {
    required int port,
    required int? pid,
  }) async {
    // 停源路径自己收（feed 已被换掉）；这里只处理对端断开。
    if (!identical(_tyranoDomFeed, feed)) return;
    await _releaseTyranoDomConnection(notify: true);
    _record(
      GalHookEventSeverity.warning,
      'text',
      'tyrano_dom.disconnected',
      'The TyranoScript page connection ended; in-game lookup geometry was '
          'withdrawn',
      details: <String, Object?>{'port': port, 'reason': reason.name},
    );
    if (!_tyranoDomCurrent(generation, domGeneration)) return;
    _scheduleTyranoDomReconnect(
      generation,
      domGeneration,
      port: port,
      pid: pid,
      failedAttempts: 0,
    );
  }

  void _scheduleTyranoDomReconnect(
    int generation,
    int domGeneration, {
    required int port,
    required int? pid,
    required int failedAttempts,
  }) {
    final int next = failedAttempts + 1;
    if (next > _tyranoDomMaxReconnects) {
      _record(
        GalHookEventSeverity.warning,
        'text',
        'tyrano_dom.reconnect_gave_up',
        'Gave up reconnecting to the TyranoScript page',
        details: <String, Object?>{'port': port, 'attempts': failedAttempts},
      );
      return;
    }
    // 游戏进程已经不在 = 正常退出，不重连（会话本身由退出监视收）。
    final int? gamePid = pid ?? _state.gamePid;
    if (gamePid == null || _targetImagePathProbe(gamePid) == null) {
      _record(
        GalHookEventSeverity.info,
        'text',
        'tyrano_dom.game_gone',
        'The TyranoScript game is no longer running; not reconnecting',
        details: <String, Object?>{'port': port, 'pid': ?gamePid},
      );
      return;
    }
    _tyranoDomReconnectTimer?.cancel();
    _tyranoDomReconnectTimer = Timer(_tyranoDomReconnectDelay, () {
      _tyranoDomReconnectTimer = null;
      if (!_tyranoDomCurrent(generation, domGeneration)) return;
      _record(
        GalHookEventSeverity.info,
        'text',
        'tyrano_dom.reconnecting',
        'Reconnecting to the TyranoScript page',
        details: <String, Object?>{'port': port, 'attempt': next},
      );
      unawaited(
        _connectTyranoDom(
          generation,
          domGeneration,
          port: port,
          pid: pid,
          attempt: next,
        ),
      );
    });
  }

  /// 停源：作废所有在途连接 / 重连，关闭当前连接。
  Future<void> _stopTyranoDom({bool notify = true}) async {
    _tyranoDomGeneration++;
    _tyranoDomReconnectTimer?.cancel();
    _tyranoDomReconnectTimer = null;
    await _releaseTyranoDomConnection(notify: notify);
  }

  Future<void> _releaseTyranoDomConnection({required bool notify}) async {
    final TyranoDomFrameSource? source = _tyranoDomSource;
    final TyranoDomFeed? feed = _tyranoDomFeed;
    final Future<void>? cancelled = _tyranoDomFrameSubscription?.cancel();
    _tyranoDomFrameSubscription = null;
    final Future<void>? voicesCancelled = _tyranoDomVoiceSubscription?.cancel();
    _tyranoDomVoiceSubscription = null;
    _tyranoDomVoiceGroups.clear();
    _tyranoDomVoiceDocument = '';
    _tyranoDomSource = null;
    _tyranoDomFeed = null;
    _tyranoDomDeliveredLine = false;
    _tyranoDomLastLineGeneration = -1;
    _tyranoDomPreviousFrameText = '';
    _tyranoDomLineStartTick = null;
    // 先把 feed 换成 null 再通知：central sync 看到「没有 feed」就把查词几何整面撤掉
    // （attached 控制器也会在 feed 结束时自行 attachedDetach）。
    if (notify && feed != null) notifyListeners();
    if (cancelled != null) await cancelled;
    if (voicesCancelled != null) await voicesCancelled;
    if (feed != null) await feed.close();
    if (source != null) await source.close();
  }

  void _onTyranoDomFrame(TyranoDomFeed feed, TyranoDomFrame frame) {
    if (!identical(feed, _tyranoDomFeed)) return;
    // 句子开始的时刻 = 正文换成「不是上一帧的延续」的那一帧。语音在句子开始时播放，
    // 而 complete 帧要等逐字显示结束（可能晚几秒），所以配对用开始时刻而不是完成时刻。
    if (frame.text != _tyranoDomPreviousFrameText) {
      final bool continuation =
          _tyranoDomPreviousFrameText.isNotEmpty &&
          frame.text.startsWith(_tyranoDomPreviousFrameText);
      if (!continuation || _tyranoDomLineStartTick == null) {
        _tyranoDomLineStartTick = _tickNow();
      }
      _tyranoDomPreviousFrameText = frame.text;
    }
    if (frame.complete &&
        frame.generation != _tyranoDomLastLineGeneration &&
        frame.text.trim().isNotEmpty) {
      _tyranoDomLastLineGeneration = frame.generation;
      _appendTyranoDomLine(
        frame.text,
        tick: _tyranoDomLineStartTick ?? 0,
        frame: frame,
      );
    }
    // 几何在 texthooker 行之后发：attached 控制器拿到的帧与刚入库的行是同一句。
    feed.add(frame);
  }

  void _appendTyranoDomLine(
    String text, {
    required int tick,
    required TyranoDomFrame frame,
  }) {
    if (isGalgameSystemUiLine(text)) return;
    final EngineHookGalAudioSource? engine = _engineSource;
    // 仲裁：页面用 [voconfig] 声明了语音缓冲区时，这句有没有语音、是哪条，由 DOM 语音
    // 事件（引擎在语音缓冲区上播放的原件，按句序号归属）权威给出，DOM 行**只接受 DOM
    // 语音**，不再按时间戳去 native dump 里猜 —— 否则 native asar 截获（判据是
    // `data/sound/v_` 文件名猜测）的同一份语音会被时间邻近配到相邻句上，或与 DOM 语音
    // 重复配对。没声明语音缓冲区的游戏没有 DOM 语音事件，保持原有按时间戳配对。
    final _TyranoDomVoiceGroup? voiceGroup = frame.voiceDeclared
        ? _tyranoDomVoiceGroupFor(frame.documentId, frame.lineSeq)
        : null;
    final bool resourceReady =
        voiceGroup == null &&
        engine != null &&
        engine.rawVoiceReady &&
        tick > 0;
    final TexthookerLineAudioStatus initialStatus;
    if (voiceGroup != null) {
      initialStatus =
          voiceGroup.resourceIds.isNotEmpty || voiceGroup.inFlight > 0
          ? TexthookerLineAudioStatus.pending
          : TexthookerLineAudioStatus.unavailable;
    } else {
      initialStatus = resourceReady
          ? TexthookerLineAudioStatus.pending
          : TexthookerLineAudioStatus.unavailable;
    }
    final TexthookerLineEntry? entry = _textService.appendLine(
      text,
      source: TexthookerLineSource.engineHook,
      sourceLabel: kTyranoDomLineSourceLabel,
      // DOM 行没有 native 文本事件 seq；时间戳是 GetTickCount64，与语音资源事件同一时基。
      hookTimestampMs: tick > 0 ? tick : null,
      audioStatus: initialStatus,
    );
    if (entry == null) return;
    final bool firstDomLine = !_tyranoDomDeliveredLine;
    _tyranoDomDeliveredLine = true;
    // 第一句 DOM 正文翻转了 [requiresTextThreadSelection]：工作台的「等待选择台词线程」
    // 由会话通知驱动，必须在这里通知一次，不能等别的事件顺带刷新。
    if (firstDomLine) notifyListeners();
    _redirectFoldedLines(_textService.lastFoldedLineIds, entry.id);
    _pendingResourceMatches.remove(entry.id);
    _recordEngineDelta(
      _textService.lastAppendedDelta,
      entry: entry,
      atMs: tick,
    );
    if (tick > 0) {
      _lineTimestampCache[entry.id] = tick;
      _trimCache(_lineTimestampCache);
    }
    if (voiceGroup != null) {
      voiceGroup.lineId = entry.id;
      _tyranoDomVoiceOwnedLines.add(entry.id);
      while (_tyranoDomVoiceOwnedLines.length > 2048) {
        _tyranoDomVoiceOwnedLines.remove(_tyranoDomVoiceOwnedLines.first);
      }
      if (voiceGroup.resourceIds.isNotEmpty) {
        _applyTyranoDomVoice(voiceGroup);
      } else if (voiceGroup.inFlight == 0 && voiceGroup.events > 0) {
        // 引擎说这句有语音，但原件一条都取不到（远程 / base64 / 签名不符…）：明确降级。
        _scheduleLoopbackFreeze(entry);
      }
      // 没有语音事件 = 引擎没在语音缓冲区上播放任何东西：这句无语音，保持 unavailable，
      // 不借时间邻近的 native 资源，也不录 Loopback（录到的只会是 BGM / 环境音）。
    } else if (resourceReady) {
      // 只按时间戳配对（没有 native 事件 id 可认领 event-owned 资源）。
      final String? resourceId = engine.findPairedVoiceResourceId(tick);
      if (resourceId != null) {
        _textService.updateLineAudio(
          entry.id,
          status: TexthookerLineAudioStatus.matched,
          backend: 'game_resource',
          resourceId: resourceId,
        );
      } else {
        _pendingResourceMatches[entry.id] = (
          timestampMs: tick,
          textEventId: null,
          eventOwnedOnly: false,
        );
        _trimCache(_pendingResourceMatches);
        _textService.updateLineAudio(
          entry.id,
          status: TexthookerLineAudioStatus.pending,
          clearResourceId: true,
        );
      }
    } else {
      // 没有引擎资源通道时与外部行同一条降级（策略守卫在函数内部）。
      _scheduleLoopbackFreeze(entry);
    }
    if (_recapturingLineId != null) unawaited(finishLineRecapture());
    _setState(
      _state.copyWith(
        phase: _state.phase == GalHookSessionPhase.waitingSignals
            ? GalHookSessionPhase.running
            : _state.phase,
        textSignalReceived: true,
      ),
    );
  }

  // ── DOM 语音：按句序号把引擎原件绑到 DOM 行 ─────────────────────────────────
  //
  // 观察脚本在 `master_tag.playbgm.start`（target="se" 且 buf ∈ stat.map_vo.vobuf）上
  // 推语音事件，带脚本句序号 `ln`；帧带同一计数。Dart 以 (文档 id, ln) 为一句建一个
  // 组：语音先到（[vostart] 自动语音在正文出现前播放）就先把原件取出落盘、等行入库时
  // 绑定；行先到就记下行 id、等原件落盘后绑定。同一句的多条语音（多人同时配音）落进同
  // 一组，文件名带同一个 `fushi_domvoice<组 id>` 标记：主语音（组内第一条）作为行的
  // resourceId，制卡时 [EngineHookGalAudioSource.grabPairedVoiceBytes] 按组标记把其余
  // 作为伴音一起取（BUG-1605 约定）。组 id 取 GetTickCount64 且严格递增，跨会话不会撞号。
  // 原件按事件顺序串行取（[_tyranoDomVoiceQueue]），主语音因此恒为最先播放的那条。

  _TyranoDomVoiceGroup _tyranoDomVoiceGroupFor(String documentId, int lineSeq) {
    if (documentId != _tyranoDomVoiceDocument) {
      // 页面重载 / 观察脚本重注入：句序号重新从 0 数，旧组作废。
      _tyranoDomVoiceDocument = documentId;
      _tyranoDomVoiceGroups.clear();
    }
    final _TyranoDomVoiceGroup? existing = _tyranoDomVoiceGroups[lineSeq];
    if (existing != null) return existing;
    final int now = _tickNow();
    _tyranoDomLastVoiceGroupId = now > _tyranoDomLastVoiceGroupId
        ? now
        : _tyranoDomLastVoiceGroupId + 1;
    final _TyranoDomVoiceGroup group = _TyranoDomVoiceGroup(
      _tyranoDomLastVoiceGroupId,
    );
    _tyranoDomVoiceGroups[lineSeq] = group;
    while (_tyranoDomVoiceGroups.length > _kTyranoDomVoiceGroupLimit) {
      _tyranoDomVoiceGroups.remove(_tyranoDomVoiceGroups.firstKey());
    }
    return group;
  }

  static const int _kTyranoDomVoiceGroupLimit = 64;

  void _onTyranoDomVoice(TyranoDomFeed feed, TyranoDomVoiceEvent voice) {
    if (!identical(feed, _tyranoDomFeed)) return;
    final _TyranoDomVoiceGroup group = _tyranoDomVoiceGroupFor(
      voice.documentId,
      voice.lineSeq,
    );
    // 同一句里同一个原件播两次（重播 / 回退重放）仍是同一条语音。
    if (!group.storages.add(voice.storagePath)) return;
    group.events++;
    group.inFlight++;
    final int tick = _tickNow();
    final String? lineId = group.lineId;
    if (lineId != null && group.resourceIds.isEmpty) {
      // 行已入库（语音晚于正文）：先标成等待，原件落盘后绑定。
      _textService.updateLineAudio(
        lineId,
        status: TexthookerLineAudioStatus.pending,
        clearResourceId: true,
      );
    }
    _tyranoDomVoiceQueue = _tyranoDomVoiceQueue.then(
      (void _) => _materializeTyranoDomVoice(feed, group, voice, tick),
    );
  }

  Future<({TyranoDomVoiceBytes? voice, TyranoDomVoiceSkip? skip})>
  _fetchTyranoDomVoice(TyranoDomVoiceEvent voice) async {
    final GalTyranoDomVoiceFetcher? injected = _tyranoDomVoiceFetcher;
    if (injected != null) return injected(voice);
    final ({TyranoDomVoiceLocation? location, TyranoDomVoiceSkip? skip})
    resolved = resolveTyranoDomVoiceLocation(
      pageUrl: voice.pageUrl,
      storagePath: voice.storagePath,
      base64: voice.base64,
    );
    final TyranoDomVoiceLocation? location = resolved.location;
    if (location == null) return (voice: null, skip: resolved.skip);
    return _tyranoDomVoiceReader.read(location);
  }

  Future<void> _materializeTyranoDomVoice(
    TyranoDomFeed feed,
    _TyranoDomVoiceGroup group,
    TyranoDomVoiceEvent voice,
    int tick,
  ) async {
    String? resourceId;
    String? failure;
    String? member;
    try {
      final ({TyranoDomVoiceBytes? voice, TyranoDomVoiceSkip? skip}) fetched =
          await _fetchTyranoDomVoice(voice);
      final TyranoDomVoiceBytes? bytes = fetched.voice;
      if (bytes == null) {
        failure = fetched.skip?.name ?? 'unreadable';
      } else {
        member = bytes.asarMember;
        final EngineHookGalAudioSource? engine = _engineSource;
        if (engine == null) {
          // 语音 dump 目录与制卡取音都挂在引擎源上；没有它就没有地方落原件。
          failure = 'no_voice_store';
        } else {
          resourceId = await engine.storeDomVoiceResource(
            fileName: galDomVoiceResourceName(
              tick: tick > 0 ? tick : group.id,
              group: group.id,
              basename: tyranoVoiceDumpBasename(
                bytes.sourcePath,
                bytes.container,
              ),
            ),
            bytes: bytes.bytes,
          );
          if (resourceId == null) failure = 'store_failed';
        }
      }
    } on Object catch (error) {
      failure = 'error: $error';
    }
    group.inFlight--;
    if (!identical(feed, _tyranoDomFeed)) return;
    if (resourceId != null) {
      group.resourceIds.add(resourceId);
      _record(
        GalHookEventSeverity.info,
        'audio',
        'tyrano_dom.voice_stored',
        'Stored the original voice resource the TyranoScript engine played '
            'on a declared voice buffer',
        details: <String, Object?>{
          'resourceId': resourceId,
          'buffer': voice.buffer,
          'lineSeq': voice.lineSeq,
          if (member != null) 'asarMember': member,
        },
      );
    } else {
      group.failed++;
      _record(
        GalHookEventSeverity.warning,
        'audio',
        'tyrano_dom.voice_unpaired',
        'A TyranoScript voice could not be read from the game files; the line '
            'is not paired with it',
        details: <String, Object?>{
          'reason': failure,
          'buffer': voice.buffer,
          'lineSeq': voice.lineSeq,
        },
      );
    }
    _applyTyranoDomVoice(group);
  }

  /// 把组里的原件绑到组的行上；组里一条都取不到且已无在途时按降级处理。
  void _applyTyranoDomVoice(_TyranoDomVoiceGroup group) {
    final String? lineId = group.lineId;
    if (lineId == null) return;
    final TexthookerLineEntry? entry = _textService.entryById(lineId);
    if (entry == null) return;
    if (group.resourceIds.isNotEmpty) {
      if (entry.audioResourceId == group.resourceIds.first &&
          entry.audioStatus == TexthookerLineAudioStatus.matched) {
        return;
      }
      _textService.updateLineAudio(
        lineId,
        status: TexthookerLineAudioStatus.matched,
        backend: 'game_resource',
        resourceId: group.resourceIds.first,
      );
      return;
    }
    if (group.inFlight == 0 && group.events > 0) {
      _textService.updateLineAudio(
        lineId,
        status: TexthookerLineAudioStatus.unavailable,
        clearResourceId: true,
      );
      _scheduleLoopbackFreeze(entry);
    }
  }

  /// 经用户确认后把 knife 台词服务开关写进 knife.ini（重启游戏后生效）。
  /// 返回 false = 当前会话没有待开启的 knife，或写入失败。
  bool enableKnifeTextServiceInIni() {
    final String? iniPath = _state.knifeTextServiceIniPath;
    if (iniPath == null || _state.knifeTextServiceIniWritten) return false;
    try {
      final String address = enableKnifeTextWebSocketInIni(iniPath);
      _setState(_state.copyWith(knifeTextServiceIniWritten: true));
      _record(
        GalHookEventSeverity.success,
        'text',
        'knife.text_service_ini_written',
        'Enabled the knife text WebSocket server in knife.ini',
        details: <String, Object?>{'ini': iniPath, 'address': address},
      );
      return true;
    } on FileSystemException catch (error) {
      _setState(_state.copyWith(knifeTextServiceIniWriteFailed: true));
      _record(
        GalHookEventSeverity.error,
        'text',
        'knife.text_service_ini_failed',
        'Could not write knife.ini',
        details: <String, Object?>{'ini': iniPath, 'error': error.message},
      );
      return false;
    }
  }

  /// BUG-1267 — attach 路径的 `lunaPcHooks` 判据。
  ///
  /// 与 launch 路径**共用** [shouldUseLunaPcHooksForExecutable]：判据本身只认 exe
  /// 路径（basename 白名单 + 同目录 `UnityPlayer.dll`），launch 有路径、attach 也能
  /// 从 PID 查到，没有任何理由让两条路径给出不同答案。查不到路径时返回 false —— 这
  /// 与修复前的硬编码行为一致，所以「探测失败」不会比旧版更糟，只会不再更好。
  bool _lunaPcHooksForPid(int pid) {
    final String? imagePath = _targetImagePathProbe(pid);
    if (imagePath == null || imagePath.isEmpty) return false;
    return shouldUseLunaPcHooksForExecutable(imagePath);
  }

  /// 注入器路径解析：**只返回暂存副本里的 injector**（[GalgameHookRuntimeStage]）。
  ///
  /// 刻意不回退安装目录里那个 injector。从安装目录注入正是 BUG-1708 的根因：注入进宿主的
  /// hook DLL 由宿主持有到宿主退出，宿主若是常驻程序（实测现场是被注进微信、连开三天），
  /// 安装目录里那几个文件就永久不可替换，此后每次应用内更新都在 Inno 的 PrepareToInstall
  /// 撞死并整包回滚——而 app 早已为更新退出。回退到安装目录等于把根因原样留着，所以暂存
  /// 失败时宁可让 helper 判定为不可用（走既有的「helper 缺失」提示路径）。
  static Future<String?> defaultInjectorResolver({
    required bool is32Bit,
  }) async {
    if (!Platform.isWindows) return null;
    return GalgameHookRuntimeStage.instance.ensureStaged(
      arch: galgameHelperArch(is32Bit: is32Bit),
    );
  }

  Future<void> _attachPersistedHookProfiles(
    EngineHookGalAudioSource engine,
  ) async {
    try {
      final LunaHookCodeProfileStore store =
          await LunaHookCodeProfileStore.openDefault();
      engine.lunaHookProfilePath = store.file.path;
    } catch (_) {
      // Profile persistence must never prevent capture; injector built-ins and
      // automatic Luna engine detection remain available.
    }
  }

  Future<void> setExternalWindowMode(bool enabled) async {
    if (!enabled) {
      await stopCapture(keepBinding: true);
      return;
    }
    _setState(_state.copyWith(externalWindowMode: true));
    final ExternalWindowInfo? bound = _state.boundWindow;
    if (bound == null) {
      _record(
        GalHookEventSeverity.info,
        'window',
        'window.binding_required',
        'Capture enabled; waiting for a game window binding',
      );
      return;
    }
    await startAttachedCapture(bound);
  }

  Future<void> bindWindow(ExternalWindowInfo? window) async {
    if (window == null) {
      _setState(_state.copyWith(clearBoundWindow: true));
      _record(
        GalHookEventSeverity.warning,
        'window',
        'window.unbound',
        'Game window binding was removed',
      );
      if (_state.externalWindowMode) await stopCapture(keepBinding: false);
      return;
    }
    _setState(_state.copyWith(boundWindow: window, gamePid: window.pid));
    _record(
      GalHookEventSeverity.success,
      'window',
      'window.bound',
      'Bound game window',
      details: <String, Object?>{
        'pid': window.pid,
        'hwnd': window.hwnd,
        'title': window.title,
      },
    );
    if (_state.externalWindowMode) await startAttachedCapture(window);
  }

  Future<void> startAttachedCapture(ExternalWindowInfo window) async {
    final int generation = ++_operationGeneration;
    await _stopSources();
    // 换游戏 / launch→attach 切换：上一场游玩先结算落库，本次再起新计时器。
    // 缺了它，上一场 launch 的计时器会带着**旧 gameId** 继续累加（BUG-1892）。
    await _stopPlayTracker();
    if (!_isWindows || generation != _operationGeneration) return;
    _selectedTextThreadKey = null;
    _selectedNativeTextThreadId = null;
    _selectedTextThreadFaceId = 0;
    _selectedThreadClaimedKeys.clear();
    _setState(
      _state.copyWith(
        phase: GalHookSessionPhase.resolving,
        externalWindowMode: true,
        boundWindow: window,
        gamePid: window.pid,
        sessionStartedAt: _now(),
        clearLaunchExe: true,
        clearLastError: true,
        clearFallbackReason: true,
        textSignalReceived: false,
        clearKnifeTextServiceIniPath: true,
      ),
    );
    // BUG-1892 — attach 不是「没有稳定身份」，只是此前没去查：PID 查得到 exe 全路径，
    // exe 全路径就能反查回 `galgames.id`，与 launch 完全同一套解析。查不到才回落到
    // 窗口标题 + 空 mediaKey（旧行为）。
    final GalHookSessionIdentity identity = await _resolveSessionIdentity(
      pid: window.pid,
      fallbackTitle: window.title,
    );
    if (generation != _operationGeneration) return;
    _beginGameSession(identity, attachedExecutable: identity.executablePath);
    _noteKnifeTextServiceForAttach(identity.executablePath);
    _startTyranoDomForAttach(
      generation,
      executablePath: identity.executablePath,
      pid: window.pid,
    );
    // 计时与 hook 彻底解耦：附着时游戏**已经在跑**，注入成功与否、走哪条降级，都不
    // 改变「用户此刻正在玩」这个事实。所以计时起点就在这里，不挂在任何一条成功分支上。
    _startPlayTracker(
      generation: generation,
      identity: identity,
      mainPid: window.pid,
    );
    // 同理，游戏退出就该结束会话，与 hook 走哪条分支无关（BUG-4002）。
    _startGameExitWatch(
      generation: generation,
      pid: window.pid,
      identity: identity,
    );
    await _attachHooksToProcess(generation, pid: window.pid);
  }

  /// OCR 游戏模式：对 [window] 定时截窗、只识别 [region] 里的台词（spec
  /// `docs/specs/2026-11-22-game-ocr-line-stream-design.md`，拍板台 v5GSgDau9u / BUG-5083）。
  ///
  /// 与 [startAttachedCapture] 共用会话身份 / 计时 / 游戏退出监视，但**不探位数、不找
  /// helper、不注入、不连 Tyrano DOM**——给 Hook 进不去（联网游戏防作弊、模拟器、未适配引擎）
  /// 的游戏用。音频直接走系统回录（受音频降级策略约束），那是本模式设计内的音频来源，
  /// 不是降级，所以阶段是 waitingSignals → 第一句 OCR 行到达转 running，而不是 degraded。
  /// OCR 行以 [TexthookerLineSource.screenOcr] 进台词流，之后的字数统计、逐句回录冻结、
  /// 制卡都走既有的外部行路径（[_onTextBufferChanged]）。
  ///
  /// [region] / [binarize] 写进这个游戏的捕获记忆（[GalCaptureMemory.ocrRegion]），下次对同一
  /// 游戏开 OCR 模式时 [rememberedOcrSettingsFor] 交回它们（BUG-5141 ②）。
  Future<void> startOcrCapture(
    ExternalWindowInfo window, {
    required GalOcrRegion region,
    required GalOcrRecognize recognize,
    bool binarize = false,
  }) async {
    final int generation = ++_operationGeneration;
    await _stopSources();
    await _stopPlayTracker();
    if (!_isWindows || generation != _operationGeneration) return;
    _selectedTextThreadKey = null;
    _selectedNativeTextThreadId = null;
    _selectedTextThreadFaceId = 0;
    _selectedThreadClaimedKeys.clear();
    _setState(
      _state.copyWith(
        phase: GalHookSessionPhase.resolving,
        externalWindowMode: true,
        boundWindow: window,
        gamePid: window.pid,
        sessionStartedAt: _now(),
        clearLaunchExe: true,
        clearLastError: true,
        clearFallbackReason: true,
        textSignalReceived: false,
        clearKnifeTextServiceIniPath: true,
        ocrRegion: region,
        ocrBinarize: binarize,
        ocrIssue: GalOcrSourceIssue.none,
        ocrPaused: false,
      ),
    );
    _record(
      GalHookEventSeverity.info,
      'ocr',
      'ocr.session_starting',
      'Starting screen OCR capture (no injection)',
      details: <String, Object?>{
        'hwnd': window.hwnd,
        'pid': window.pid,
        'region': region.toJson(),
        'binarize': binarize,
      },
    );
    final GalHookSessionIdentity identity = await _resolveSessionIdentity(
      pid: window.pid,
      fallbackTitle: window.title,
    );
    if (generation != _operationGeneration) return;
    _beginGameSession(identity, attachedExecutable: identity.executablePath);
    _rememberOcrSettings(region: region, binarize: binarize);
    _startPlayTracker(
      generation: generation,
      identity: identity,
      mainPid: window.pid,
    );
    _startGameExitWatch(
      generation: generation,
      pid: window.pid,
      identity: identity,
    );
    await _activateOcrAudio(generation);
    if (generation != _operationGeneration) return;
    final GalOcrLineSource source = _ocrSourceFactory(
      hwnd: window.hwnd,
      region: region,
      binarize: binarize,
      recognize: recognize,
      onLine: (String text) {
        if (generation == _operationGeneration) _onOcrLine(text);
      },
      onIssue: (GalOcrSourceIssue issue, Object? detail) {
        if (generation == _operationGeneration) _onOcrIssue(issue, detail);
      },
    );
    _ocrSource = source;
    source.start();
    // 查词几何的实测数据源出现了（[measuredTextFeed]）：central overlay sync 据此切到实测路线。
    notifyListeners();
  }

  /// 会话中换识别区域（「调整识别区域」）。不是 OCR 模式时无动作。
  void setOcrRegion(GalOcrRegion region) {
    final GalOcrLineSource? source = _ocrSource;
    if (source == null || !_state.isOcrMode) return;
    source.setRegion(region);
    _setState(_state.copyWith(ocrRegion: region));
    _rememberOcrSettings(region: region, binarize: _state.ocrBinarize);
    _record(
      GalHookEventSeverity.info,
      'ocr',
      'ocr.region_changed',
      'Screen OCR region changed',
      details: <String, Object?>{'region': region.toJson()},
    );
  }

  /// 会话中开关「二值化」预处理。不是 OCR 模式时无动作。
  void setOcrBinarize(bool binarize) {
    final GalOcrLineSource? source = _ocrSource;
    final GalOcrRegion? region = _state.ocrRegion;
    if (source == null || region == null) return;
    if (binarize == _state.ocrBinarize) return;
    source.setBinarize(binarize);
    _setState(_state.copyWith(ocrBinarize: binarize));
    _rememberOcrSettings(region: region, binarize: binarize);
    _record(
      GalHookEventSeverity.info,
      'ocr',
      'ocr.binarize_changed',
      'Screen OCR binarize ${binarize ? 'on' : 'off'}',
      details: <String, Object?>{'binarize': binarize},
    );
  }

  /// 会话中暂停 / 恢复识别（游戏画面上的 OCR 浮条、台词工作台、`game.ocr.pause`）。不是
  /// OCR 模式时无动作。暂停只属于本局，不进按游戏的捕获记忆。
  void setOcrPaused(bool paused) {
    final GalOcrLineSource? source = _ocrSource;
    if (source == null || !_state.isOcrMode) return;
    if (paused == _state.ocrPaused) return;
    source.setPaused(paused);
    _setState(_state.copyWith(ocrPaused: paused));
    _record(
      GalHookEventSeverity.info,
      'ocr',
      paused ? 'ocr.paused' : 'ocr.resumed',
      paused ? 'Screen OCR paused' : 'Screen OCR resumed',
    );
  }

  /// 这个窗口所属游戏上次的 OCR 设置（BUG-5141 ②）：正在对它跑 OCR 会话时就是本局的
  /// 设置；否则按窗口 PID 反查 exe、读该游戏的捕获记忆。查不到 exe / 没注入记忆端口 /
  /// 这个游戏没开过 OCR 模式时 region 为 null。只读，不改会话状态。
  GalOcrRememberedSettings rememberedOcrSettingsFor(ExternalWindowInfo window) {
    final GalOcrRegion? live = _state.ocrRegion;
    if (live != null && _state.boundWindow?.hwnd == window.hwnd) {
      return (region: live, binarize: _state.ocrBinarize);
    }
    final GalCaptureMemoryLoad? load = _captureMemoryLoad;
    final String? exe = _targetImagePathProbe(window.pid)?.trim();
    if (load == null || exe == null || exe.isEmpty) {
      return (region: null, binarize: false);
    }
    final GalCaptureMemory memory = load(exe.toLowerCase());
    return (region: memory.ocrRegion, binarize: memory.ocrBinarize);
  }

  /// 把本局 OCR 设置写进当前游戏的捕获记忆（没有游戏身份就只活在会话内）。
  void _rememberOcrSettings({
    required GalOcrRegion region,
    required bool binarize,
  }) {
    if (!_ensureCaptureMemoryLoaded()) return;
    if (_captureMemory.ocrRegion == region &&
        _captureMemory.ocrBinarize == binarize) {
      return;
    }
    _saveCaptureMemory(
      _captureMemory.copyWith(ocrRegion: region, ocrBinarize: binarize),
    );
  }

  /// OCR 模式的音频：系统回录（策略禁止时只有文本）。不走 [_activateLoopback]——那条是
  /// 「引擎 hook 失败后的降级」，会把阶段置成 degraded 并记降级原因。
  Future<void> _activateOcrAudio(int generation) async {
    final (LoopbackGalAudioSource, PcmFormat)? started =
        await _startLoopbackIfAllowed(
          sessionGeneration: generation,
          policyRevision: _audioFallbackPolicyRevision,
        );
    if (generation != _operationGeneration) {
      await started?.$1.stop();
      return;
    }
    _audioSource = started?.$1;
    _engineSource = null;
    _setState(
      _state.copyWith(
        phase: _state.textSignalReceived
            ? GalHookSessionPhase.running
            : GalHookSessionPhase.waitingSignals,
        audioBackend: started == null
            ? GalHookAudioBackend.none
            : GalHookAudioBackend.systemLoopback,
        audioFormat: started?.$2,
        clearAudioFormat: started == null,
      ),
    );
    _record(
      started == null
          ? GalHookEventSeverity.info
          : GalHookEventSeverity.success,
      'audio',
      started == null ? 'ocr.audio_none' : 'ocr.audio_loopback',
      started == null
          ? 'Screen OCR session runs text-only (system loopback unavailable or disabled)'
          : 'Screen OCR session records sentence audio from system loopback',
    );
  }

  void _onOcrLine(String text) {
    // 之后的一切（textSignal、字数、逐句回录冻结、制卡）走 [_onTextBufferChanged] 的外部行路径。
    _textService.appendLine(
      text,
      source: TexthookerLineSource.screenOcr,
      sourceLabel: kGalScreenOcrLineSourceLabel,
    );
  }

  void _onOcrIssue(GalOcrSourceIssue issue, Object? detail) {
    _setState(_state.copyWith(ocrIssue: issue));
    _record(
      issue == GalOcrSourceIssue.none
          ? GalHookEventSeverity.success
          : issue == GalOcrSourceIssue.recognizerUnavailable
          ? GalHookEventSeverity.error
          : GalHookEventSeverity.warning,
      'ocr',
      'ocr.${issue.name}',
      issue == GalOcrSourceIssue.none
          ? 'Screen OCR recovered'
          : 'Screen OCR issue: ${issue.name}',
      details: <String, Object?>{
        if (detail != null) 'detail': detail.toString(),
      },
    );
  }

  /// 会话的游戏身份确立后、注入开始前的**唯一**入口（launch 与 attach 共用）。
  ///
  /// 依次：开新的活动记账（同时复位上一游戏的捕获记忆会话）→ 写入本会话的捕获
  /// exe 身份 → 按该身份恢复按游戏记忆的降级策略。三步必须在一处、按此顺序：记忆
  /// key 由 [currentCaptureExecutable] 派生，身份没写入就恢复只会加载到空 key；而
  /// 恢复散落在各条启动路径里时，附着已运行游戏的路径曾漏掉这一步，用户每次附着
  /// 都得重新选「音频降级」。
  ///
  /// [attachedExecutable] 是附着时由 PID 反查出的 exe 全路径；launch 传 null（它的
  /// 身份是 state.launchExe，调用前已写入）。
  ///
  /// 降级策略不能搭 [_applyTrackMemory] 的便车：资源模式压根不枚举音轨（native 只
  /// 枚举 PCM 环），等音轨快照就等不到，用户上次选的「禁止降级」会在最需要它的资源
  /// 模式游戏里静默失效。活动 mediaKey 的跨层契约统一为 galgames.id（历史版本写过
  /// exePath，读取侧保留兼容；新写入不再延续一字段两种身份的歧义）。
  void _beginGameSession(
    GalHookSessionIdentity identity, {
    required String? attachedExecutable,
  }) {
    _beginActivitySession(title: identity.title, mediaKey: identity.gameId);
    _attachedCaptureExecutable = attachedExecutable;
    _restoreAudioFallbackPolicy();
  }

  /// 按 PID 把 hook 挂到一个**已经在跑**的游戏进程上（附着与「接手进程」共用）：
  /// 探位数 → 找 helper → 引擎注入，失败按既有降级表退到 Loopback 并排引擎重试。
  /// 调用方负责换代、会话身份、计时与进程存活监视。
  Future<void> _attachHooksToProcess(int generation, {required int pid}) async {
    _record(
      GalHookEventSeverity.info,
      'resolve',
      'session.attach_resolving',
      'Resolving target process architecture',
      details: <String, Object?>{'pid': pid},
    );
    final bool? is32Bit = await _targetWow64Probe(pid);
    if (generation != _operationGeneration) return;
    final String? injector = await _injectorResolver(is32Bit: is32Bit ?? false);
    if (injector != null && pid > 0) {
      _setState(_state.copyWith(phase: GalHookSessionPhase.injecting));
      final EngineHookGalAudioSource engine = _trackStartingEngine(
        _engineSourceFactory(
          targetPid: pid,
          launchExe: null,
          injectorPath: injector,
          // BUG-1267 — 从 PID 反查 exe 后走与 launch 相同的判据，别再写死 false。
          lunaPcHooks: _lunaPcHooksForPid(pid),
        ),
      );
      await _attachPersistedHookProfiles(engine);
      final PcmFormat? format = await engine.start();
      if (generation != _operationGeneration) {
        await _stopEngine(engine);
        return;
      }
      if (format != null) {
        if (engine.rawVoiceReady) {
          await _activateResourceWithLoopback(generation, engine, gamePid: pid);
        } else {
          _activateEngine(engine, format, gamePid: pid);
        }
        return;
      }
      if (engine.textHookReady) {
        await _activateTextWithLoopback(generation, engine, gamePid: pid);
        return;
      }
      // 诊断必须在 stop() 之前取：stop 只负责杀进程，失败原因由本次 start 定格。
      final GalHookInjectorDiagnostics diagnostics = engine.lastFailure;
      await _stopEngine(engine);
      _record(
        GalHookEventSeverity.warning,
        'audio',
        'audio.engine_attach_failed',
        'Engine audio hook failed; falling back to system loopback',
        details: diagnostics.toDetails(),
      );
      await _activateLoopback(
        generation,
        fallbackReason: 'engine_attach_failed',
        failure: diagnostics.failure,
        detail: galHookDiagnosticsDetail(diagnostics),
      );
      _scheduleEngineRecovery(generation, pid: pid, diagnostics: diagnostics);
      return;
    }
    // 走到这里只有两种可能，原因不同、处置也不同：helper 没装（要装组件），或者这个
    // 窗口根本没带有效 PID（拿不到注入目标）。不能笼统都说成 helper 缺失。
    final bool helperMissing = injector == null;
    _record(
      GalHookEventSeverity.warning,
      'helper',
      helperMissing ? 'helper.missing' : 'window.pid_unavailable',
      helperMissing
          ? 'Matching voice-hook helper is unavailable; using loopback'
          : 'The bound window exposes no process id; using loopback',
      details: <String, Object?>{
        'arch': is32Bit == true ? 'x86' : 'x64',
        'pid': pid,
      },
    );
    await _activateLoopback(
      generation,
      fallbackReason: helperMissing ? 'helper_missing' : 'target_missing',
      failure: helperMissing
          ? GalHookInjectorFailure.helperMissing
          : GalHookInjectorFailure.targetMissing,
    );
  }

  /// 拉起游戏并注入。
  ///
  /// [launchArguments] 是用户为该游戏配置的启动参数（已按 Windows 规则拆成 argv
  /// token，见 `parseGameLaunchArguments`），[workdir] 是工作目录。[gameId] 必须是
  /// `galgames.id`，[gameTitle] 是当前库内显示名；游戏库入口应同时传入，使活动事件
  /// 使用与封面/详情反查相同的稳定身份。裸 exe 启动可以省略二者，此时活动仍保留
  /// exe 文件名快照，但 mediaKey 留空，不能再把路径伪装成 `galgames.id`。
  Future<GalHookLaunchResult> launchGame(
    String executablePath, {
    List<String> launchArguments = const <String>[],
    String workdir = '',
    String? gameId,
    String? gameTitle,

    /// 该游戏的日语区域（转区）档位（BUG-1477）。
    ///
    /// 缺省是 [kGalDefaultJapaneseLocaleMode]（`off`）：调用方没显式给档位就
    /// 不转区。真实调用方（games_library_page / galgame_home_page / texthooker）
    /// 都是从库里那一行读出来传进来的，走不到这个缺省。
    GalJapaneseLocaleMode japaneseLocaleMode = kGalDefaultJapaneseLocaleMode,

    /// 该游戏声明的内容语言（BUG-2047）；null = 未声明，`auto` 只靠自动证据。
    String? contentLanguage,
  }) async {
    final int generation = ++_operationGeneration;
    await _stopSources();
    // 换游戏/重开同一游戏：上一场游玩先结算落库，本次再起新计时器。
    await _stopPlayTracker();
    // 两种早退原因必须分开：非 Windows 是「这台机器不支持」，被抢占是「这次操作作废」。
    // 旧实现用同一个 `false` 表达，于是 UI 对二者说同一句无信息的话。
    if (!_isWindows) {
      return const GalHookLaunchResult.failed(
        GalHookLaunchFailureReason.unsupportedPlatform,
      );
    }
    if (generation != _operationGeneration) {
      return const GalHookLaunchResult.failed(
        GalHookLaunchFailureReason.superseded,
      );
    }
    _selectedTextThreadKey = null;
    _selectedNativeTextThreadId = null;
    _selectedTextThreadFaceId = 0;
    _selectedThreadClaimedKeys.clear();
    _setState(
      _state.copyWith(
        phase: GalHookSessionPhase.resolving,
        externalWindowMode: true,
        launchExe: executablePath,
        sessionStartedAt: _now(),
        clearBoundWindow: true,
        clearGamePid: true,
        clearLastError: true,
        clearFallbackReason: true,
        textSignalReceived: false,
        clearKnifeTextServiceIniPath: true,
      ),
    );
    // 身份解析与 attach 共用同一条：上层给了 galgames.id 就采信，没给就按 exe 路径
    // 反查（裸 exe 启动的游戏也可能早就在库里）。
    final GalHookSessionIdentity identity = await _resolveSessionIdentity(
      gameId: gameId,
      gameTitle: gameTitle,
      executablePath: executablePath,
      fallbackTitle: _displayNameForExecutable(executablePath),
    );
    if (generation != _operationGeneration) {
      return const GalHookLaunchResult.failed(
        GalHookLaunchFailureReason.superseded,
      );
    }
    // launch 的捕获身份是 state.launchExe（上面已写入），不需要附着反查的 exe。
    _beginGameSession(identity, attachedExecutable: null);
    final bool? is32Bit = await _exe32BitProbe(executablePath);
    final String? injector = await _injectorResolver(is32Bit: is32Bit ?? false);
    if (injector == null) {
      _fail(
        'helper',
        'helper.missing',
        'Voice-hook helper is missing for the selected executable architecture',
        details: <String, Object?>{'arch': is32Bit == true ? 'x86' : 'x64'},
        failure: GalHookInjectorFailure.helperMissing,
      );
      return const GalHookLaunchResult.failed(
        GalHookLaunchFailureReason.helperMissing,
      );
    }
    final bool lunaPcHooks = shouldUseLunaPcHooksForExecutable(executablePath);
    // TyranoScript（Electron / NW.js）：本次启动带上 Chrome 远程调试端口，台词与逐字几何
    // 改从游戏页面 DOM 取。与 knife 同一纪律：只加给这一次启动、不改用户保存的参数；
    // 转区回退递归 launchGame 时传的仍是用户原参数，重新规划，不会叠两份。
    final TyranoDomLaunchPlan? tyranoDomPlan = await _planTyranoDomLaunch(
      executablePath,
      launchArguments,
    );
    // knife 的台词服务默认关闭：没开就在本次启动参数里打开（只加给这一次启动，不改
    // 用户保存的参数；转区回退递归 launchGame 时仍传用户原参数，不会叠两份）。
    final List<String> gameArguments = <String>[
      ...launchArguments,
      if (knifeNeedsTextWebSocketLaunchArg(
        executablePath,
        userArgs: launchArguments,
        workingDirectory: workdir.isEmpty ? null : workdir,
      )) ...<String>[
        '--text-websocket',
        '127.0.0.1:${await pickFreeLoopbackPort()}',
      ],
      ...?tyranoDomPlan?.extraArgs,
    ];
    if (generation != _operationGeneration) {
      return const GalHookLaunchResult.failed(
        GalHookLaunchFailureReason.superseded,
      );
    }
    _setState(_state.copyWith(phase: GalHookSessionPhase.launching));
    _record(
      GalHookEventSeverity.info,
      'launch',
      'game.launch_started',
      'Launching game with early injection',
      details: <String, Object?>{
        'exe': executablePath,
        'arch': is32Bit == true ? 'x86' : 'x64',
        'lunaPcHooks': lunaPcHooks,
        'gameArgCount': launchArguments.length,
        'knifeTextServiceAuto':
            gameArguments.length - (tyranoDomPlan?.extraArgs.length ?? 0) !=
            launchArguments.length,
        if (tyranoDomPlan != null) 'tyranoDomPort': tyranoDomPlan.port,
        'hasWorkdir': workdir.isNotEmpty,
      },
    );
    final EngineHookGalAudioSource engine = _trackStartingEngine(
      _engineSourceFactory(
        targetPid: 0,
        launchExe: executablePath,
        launchArguments: gameArguments,
        launchWorkdir: workdir,
        injectorPath: injector,
        lunaPcHooks: lunaPcHooks,
        japaneseLocaleMode: japaneseLocaleMode,
        contentLanguage: contentLanguage,
      ),
    );
    await _attachPersistedHookProfiles(engine);
    _setState(_state.copyWith(phase: GalHookSessionPhase.injecting));
    final PcmFormat? format = await engine.start();
    if (generation != _operationGeneration) {
      await _stopEngine(engine);
      return const GalHookLaunchResult.failed(
        GalHookLaunchFailureReason.superseded,
      );
    }
    // 转区事实入状态：**注入成功与否都要写**。游戏进程是 injector 按这个档位创建的，
    // 即使随后注入失败降级到 loopback，游戏也已经在 CP932 下跑着了——而误转区正是
    // 「文字乱码 / 脚本加载失败」这类症状的常见来源，此时把标记丢掉等于让用户在最需要
    // 线索的那一刻失去线索。
    final GalJapaneseLocaleVerdict? verdict = engine.japaneseLocaleVerdict;
    final GalJapaneseLocaleSkipReason? skipReason =
        engine.japaneseLocaleSkipReason;
    _setState(
      _state.copyWith(
        japaneseLocaleApplied: engine.japaneseLocaleApplied,
        japaneseLocaleVerdict: verdict,
        japaneseLocaleSkipReason: skipReason,
        clearJapaneseLocaleVerdict: verdict == null,
      ),
    );
    // 事件里的 need / evidence 用稳定字面量 key，不用 enum.name / index。
    final Map<String, Object?> localeDetails = <String, Object?>{
      'mode': galJapaneseLocaleModeToKey(japaneseLocaleMode),
      'exe': executablePath,
      if (verdict != null) 'need': galJapaneseLocaleNeedToKey(verdict.need),
      if (verdict != null)
        'evidence': verdict.evidence
            .map(galJapaneseLocaleEvidenceToKey)
            .toList(growable: false),
      // 「跳过」配「需要」并不矛盾：reason 会说明是工程门（64 位 / 系统本就日文区）。
      if (skipReason != null)
        'reason': galJapaneseLocaleSkipReasonToKey(skipReason),
    };
    if (engine.japaneseLocaleApplied) {
      _record(
        GalHookEventSeverity.info,
        'launch',
        'launch.japanese_locale_applied',
        'Launched the game with a Japanese (CP932) locale',
        details: localeDetails,
      );
    } else if (skipReason == GalJapaneseLocaleSkipReason.runtimeUnavailable) {
      // BUG-2891：请求了转区、injector 却退回普通启动。`on` 档没有 verdict，旧代码在
      // 这里要么报「已转区」（把请求当事实），要么一声不吭。
      _record(
        GalHookEventSeverity.warning,
        'launch',
        'launch.japanese_locale_unavailable',
        'Requested a Japanese locale, but the helper launched the game '
            'without Locale Emulator',
        details: localeDetails,
      );
    } else if (verdict != null) {
      // `auto` 判为不转区也要留痕（BUG-2047）：证据空白的日文原版会先乱码，事后排障
      // 得能看到「当时为什么没转」。
      _record(
        GalHookEventSeverity.info,
        'launch',
        'launch.japanese_locale_skipped',
        'Launched the game without a Japanese locale (auto verdict)',
        details: localeDetails,
      );
    }
    if (format == null && !engine.textHookReady) {
      final GalHookInjectorDiagnostics diagnostics = engine.lastFailure;
      // injector 在 CreateProcess 成功后即回报 `LAUNCH pid=`，这个 PID 与注入是否成功
      // 无关。拿得到它就说明**游戏已经在跑**：此时把整个会话判成「启动失败」是错的——
      // 用户面前明明有个游戏窗口，Fushi 却停在终态错误，只能手动去「捕获目标」重绑。
      // 改为保留会话、降级到 Loopback，并按退避表重试附着。
      // A launcher (or an old/unknown role) is not a game target. In particular,
      // an exited Start with a surviving menu must not seed loopback/recovery.
      final int? runningPid = engine.gameLaunchConfirmed
          ? engine.launchedPid
          : null;
      final bool localeLaunchDied =
          engine.japaneseLocaleApplied &&
          engine.localeGameLaunchConfirmed &&
          runningPid != null &&
          _targetImagePathProbe(runningPid) == null;
      await _stopEngine(engine);
      // BUG-2355: a launcher may exit normally while StartMenu remains live.
      // Only an explicitly identified game target can authorize this fallback.
      // BUG-2126：Locale Emulator 拉起的进程在 LoaderDll 装载阶段就 APPCRASH（与注入
      // 无关，本机对每一款 x86 游戏都复现）。injector 已回报 `LAUNCH pid=`，但那个进程
      // 已经不在了——按「游戏在跑、降级 loopback、稍后重试附着」处理只会得到一串
      // `OpenProcess 87`。转区是 `auto` 档替用户做的决定，决定失效就退回不转区再拉一次；
      // 用户显式选 `on` 时不替他改主意，照常报失败。
      if (localeLaunchDied &&
          japaneseLocaleMode == GalJapaneseLocaleMode.auto) {
        _record(
          GalHookEventSeverity.warning,
          'launch',
          'launch.japanese_locale_fallback',
          'The Locale Emulator launch died before the game came up; '
              'relaunching without a Japanese locale',
          details: <String, Object?>{
            'pid': runningPid,
            'exe': executablePath,
            ...diagnostics.toDetails(),
          },
        );
        return launchGame(
          executablePath,
          launchArguments: launchArguments,
          workdir: workdir,
          gameId: gameId,
          gameTitle: gameTitle,
          japaneseLocaleMode: GalJapaneseLocaleMode.off,
          contentLanguage: contentLanguage,
        );
      }
      if (runningPid != null) {
        _record(
          GalHookEventSeverity.warning,
          'inject',
          'engine.launch_injection_degraded',
          'Game is running, but early engine injection failed; '
              'falling back to system loopback',
          details: <String, Object?>{
            'pid': runningPid,
            ...diagnostics.toDetails(),
          },
        );
        _setState(_state.copyWith(gamePid: runningPid));
        await _activateLoopback(
          generation,
          fallbackReason: 'launch_injection_failed',
          failure: diagnostics.failure,
          detail: galHookDiagnosticsDetail(diagnostics),
        );
        if (generation != _operationGeneration) {
          return const GalHookLaunchResult.failed(
            GalHookLaunchFailureReason.superseded,
          );
        }
        _startWindowRebindWatch(generation, runningPid);
        _scheduleEngineRecovery(
          generation,
          pid: runningPid,
          diagnostics: diagnostics,
        );
        // 注入失败但游戏在跑：hook 降级不影响时长记账（计时与 hook 彻底解耦）。
        _startPlayTracker(
          generation: generation,
          identity: identity,
          mainPid: runningPid,
        );
        _startGameExitWatch(
          generation: generation,
          pid: runningPid,
          identity: identity,
          launchedByFushi: true,
        );
        if (tyranoDomPlan != null) {
          _startTyranoDom(
            generation,
            port: tyranoDomPlan.port,
            pid: runningPid,
          );
        }
        return const GalHookLaunchResult.launched();
      }
      _fail(
        'inject',
        'engine.launch_or_inject_failed',
        'Game launch or early engine injection failed',
        details: diagnostics.toDetails(),
        failure: diagnostics.failure,
        detail: galHookDiagnosticsDetail(diagnostics),
      );
      // 诊断随结果一起返回：`diagnostics.failure` 归类不出来时（unknown），stderr 尾部
      // 就是唯一的一手证据，绝不能停在这里。
      return GalHookLaunchResult.failed(
        GalHookLaunchFailureReason.injectionFailed,
        diagnostics: diagnostics,
      );
    }
    final int? gamePid = engine.gamePid;
    if (format != null) {
      if (engine.rawVoiceReady) {
        await _activateResourceWithLoopback(
          generation,
          engine,
          gamePid: gamePid,
        );
      } else {
        _activateEngine(engine, format, gamePid: gamePid);
      }
    } else if (!await _activateTextWithLoopback(
      generation,
      engine,
      gamePid: gamePid,
    )) {
      // _activateTextWithLoopback 只在会话被抢占时返回 false（音频源起不来它仍返回
      // true，走 all_audio_sources_failed 降级）。所以这里唯一的语义就是「已作废」。
      return const GalHookLaunchResult.failed(
        GalHookLaunchFailureReason.superseded,
      );
    }
    ExternalWindowInfo? window;
    if (gamePid != null) {
      for (
        int attempt = 0;
        attempt < _windowPollAttempts && window == null;
        attempt++
      ) {
        final List<ExternalWindowInfo> windows = await _windowListLoader();
        for (final ExternalWindowInfo candidate in windows) {
          if (candidate.pid == gamePid) {
            window = candidate;
            break;
          }
        }
        if (window == null && attempt + 1 < _windowPollAttempts) {
          await Future<void>.delayed(_windowPollInterval);
        }
      }
    }
    if (generation != _operationGeneration) {
      return const GalHookLaunchResult.failed(
        GalHookLaunchFailureReason.superseded,
      );
    }
    if (window != null) {
      _setState(_state.copyWith(boundWindow: window, gamePid: gamePid));
      _record(
        GalHookEventSeverity.success,
        'window',
        'window.auto_bound',
        'Automatically bound the launched game window',
      );
    } else {
      _setState(
        _state.copyWith(
          phase: GalHookSessionPhase.degraded,
          gamePid: gamePid,
          fallbackReason: 'window_not_found',
        ),
      );
      _record(
        GalHookEventSeverity.warning,
        'window',
        'window.not_found',
        'Audio hook is active, but no game window was found for screenshots',
      );
      // BUG-1049：开场那 10 秒只是「窗口通常多快出现」的经验值，不是硬事实——带启动器 /
      // 壳解包 / 首次着色器编译的游戏常常更慢，而首帧一旦错过，旧实现就永久停在
      // window_not_found，用户只能自己去点「捕获目标」条手动选窗口（明明是 Fushi 自己
      // 启动的进程）。绑定因此改成会话级监视：只要这条会话还活着且仍没有窗口，就继续
      // 按同一个 pid 找，找到即自动绑上。
    }
    // 绑上之后同一个监视继续跟踪窗口生命周期（BUG-2890）。gamePid 为空表示 hook
    // 根本没拿到目标进程，没有可重试的匹配依据。
    if (gamePid != null) _startWindowRebindWatch(generation, gamePid);
    _startPlayTracker(
      generation: generation,
      identity: identity,
      mainPid: gamePid,
    );
    // gamePid 为空时监视按游戏目录认领进程（计时主 PID 的唯一来源）。
    _startGameExitWatch(
      generation: generation,
      pid: gamePid,
      identity: identity,
      launchedByFushi: true,
    );
    if (tyranoDomPlan != null) {
      _startTyranoDom(generation, port: tyranoDomPlan.port, pid: gamePid);
    }
    return const GalHookLaunchResult.launched();
  }

  /// 游戏进程存活监视（BUG-4002）：整条捕获会话「游戏还在不在」的**唯一**来源。
  ///
  /// 旧实现里「游戏退出」只有游玩计时器看得到，它结算完就自停，会话本身没人收：
  /// 游戏关了、工作台还停在「正在监听」，只能手动点停止。现在判活只此一路
  /// （判据见 [GalGameExitWatch]，归属见 [GalgameProcessGroup]），结论同时驱动
  /// 会话与计时，二者不会再各下各的结论：
  /// - 确认退出 → [stopCapture]（结算计时 / 超分 / 状态复位与手动停止同一条路）；
  /// - 接手进程（自重启、启动器换代）→ [_followGameProcessHandoff] 把整条会话
  ///   （hook、窗口绑定、计时主 PID）重新绑到新进程；
  /// - 开局不知道 PID（launch 没拿到目标）→ 认领游戏目录下的进程作为计时主进程。
  ///
  /// 不受 `canTrackPlaytime` 限制：库外附着的游戏同样要在退出时结束会话。
  /// 会话被换代（stop、重启、attach、接手）即自停；源停止时（[_stopSourcesInternal]）
  /// 一并取消。
  ///
  /// [launchedByFushi]：[pid] 是注入器 `LAUNCH pid=` 回报的、Fushi 自己拉起的进程，
  /// 它存在过是事实（见 [GalGameExitWatch] 的 `existenceConfirmed`）——转手即退的同目录
  /// 启动器 stub 在第一次采样前就死了，也必须能交接给它拉起的本体。附着路径不传：那里
  /// 的 PID 可能属于判活恒失败的受保护进程。
  void _startGameExitWatch({
    required int generation,
    required int? pid,
    required GalHookSessionIdentity identity,
    bool launchedByFushi = false,
  }) {
    _gameExitTimer?.cancel();
    _gameExitTimer = null;
    if (generation != _operationGeneration) return;
    final GalgameProcessProbe? probe = _resolveGameProcessProbe();
    if (probe == null) return;
    final GalGameExitWatch watch = GalGameExitWatch(
      pid: pid ?? 0,
      group: GalgameProcessGroup.forExecutable(
        identity.executablePath,
        probe: probe,
      ),
      confirmSamples: _gameExitConfirmSamples,
      existenceConfirmed: launchedByFushi,
    );
    // PID 未知又没有游戏目录可认领：没有任何判据，不起空转的定时器。
    if (watch.pid <= 0 && watch.group.gameDirectory == null) return;
    _runGameExitWatch(generation, watch, identity);
  }

  void _runGameExitWatch(
    int generation,
    GalGameExitWatch watch,
    GalHookSessionIdentity identity,
  ) {
    _gameExitTimer?.cancel();
    _gameExitTimer = Timer.periodic(_gameExitPollInterval, (Timer timer) {
      if (generation != _operationGeneration) {
        timer.cancel();
        if (identical(_gameExitTimer, timer)) _gameExitTimer = null;
        return;
      }
      final int watchedPid = watch.pid;
      switch (watch.sample()) {
        case GalGameExitStatus.alive:
        case GalGameExitStatus.unconfirmed:
          return;
        case GalGameExitStatus.adopted:
          _record(
            GalHookEventSeverity.info,
            'session',
            'session.game_process_adopted',
            'Found the running game process in the game folder',
            details: <String, Object?>{'pid': watch.pid},
          );
          _playTracker?.followMainProcess(watch.pid);
          return;
        case GalGameExitStatus.handedOff:
          timer.cancel();
          if (identical(_gameExitTimer, timer)) _gameExitTimer = null;
          _record(
            GalHookEventSeverity.info,
            'session',
            'session.game_process_handoff',
            'The game process exited, but another process from the game '
                'folder is still running; moving the capture session to it',
            details: <String, Object?>{'from': watchedPid, 'to': watch.pid},
          );
          unawaited(
            _followGameProcessHandoff(
              fromGeneration: generation,
              watch: watch,
              identity: identity,
            ),
          );
          return;
        case GalGameExitStatus.exited:
          timer.cancel();
          if (identical(_gameExitTimer, timer)) _gameExitTimer = null;
          _record(
            GalHookEventSeverity.info,
            'session',
            'session.game_exited',
            'The game exited; stopping capture',
            details: <String, Object?>{'pid': watchedPid},
          );
          unawaited(_stopCaptureAfterGameExit(generation));
      }
    });
  }

  /// 游戏换了进程（改设置后自重启、启动器拉起本体后退出）：把整条捕获会话搬到
  /// 接手进程上。只换监视器盯的 PID 是不够的——hook / helper 还挂在死进程上、
  /// `gamePid` 与窗口绑定也指着死进程，工作台会一直显示「正在监听」却收不到台词。
  ///
  /// 走与附着同一条注入链路（[_attachHooksToProcess]，游戏已经在跑，只能按 PID
  /// 附着），并换代以作废旧进程上的引擎重试 / 窗口监视。刻意**不**重启的两样：
  /// 活动会话与游玩计时——用户这一局没有中断，计时只换主 PID，不切成两段。
  Future<void> _followGameProcessHandoff({
    required int fromGeneration,
    required GalGameExitWatch watch,
    required GalHookSessionIdentity identity,
  }) async {
    if (fromGeneration != _operationGeneration) return;
    final int generation = ++_operationGeneration;
    final int successor = watch.pid;
    await _stopSources();
    if (generation != _operationGeneration) return;
    _selectedTextThreadKey = null;
    _selectedNativeTextThreadId = null;
    _selectedTextThreadFaceId = 0;
    _selectedThreadClaimedKeys.clear();
    _setState(
      _state.copyWith(
        phase: GalHookSessionPhase.resolving,
        gamePid: successor,
        clearBoundWindow: true,
        clearLastError: true,
        clearFallbackReason: true,
        textSignalReceived: false,
      ),
    );
    _playTracker?.followMainProcess(successor);
    _runGameExitWatch(generation, watch, identity);
    // 新进程的窗口通常还没建好：交给会话级窗口监视按新 PID 找到即绑。
    _startWindowRebindWatch(generation, successor);
    await _attachHooksToProcess(generation, pid: successor);
  }

  Future<void> _stopCaptureAfterGameExit(int generation) async {
    if (generation != _operationGeneration) return;
    await stopCapture(keepBinding: false);
    // stopCapture 自身换代一次；期间没有**别的**操作插进来（新 attach / launch）、
    // 会话此刻是 idle，才通知页面回首页。
    if (_operationGeneration != generation + 1) return;
    if (_state.phase != GalHookSessionPhase.idle) return;
    _gameExitedCount.value++;
  }

  /// 测试套件级默认：构造时没注入 `gameProcessProbe` 的控制器用它代替真实 Windows probe。
  ///
  /// `test/flutter_test_config.dart` 把它钉成「没有 probe」——与 Linux CI 上
  /// `Platform.isWindows == false` 的行为一致。否则 Windows 开发机上每个只造了假引擎
  /// （假 PID）的用例都会去读**真实进程表**：假 PID 在真机上不存在（或碰巧属于别的
  /// 进程），launch 路径又把注入器回报的 PID 视为确实存在过（`existenceConfirmed`），
  /// 跑得久一点的用例就会被判「游戏已退出」而中途停会话。要测退出监视的用例显式注入
  /// probe，优先于这里。生产代码从不设置它。
  @visibleForTesting
  static GalgameProcessProbe? Function()? debugDefaultGameProcessProbe;

  GalgameProcessProbe? _resolveGameProcessProbe() {
    final GalgameProcessProbe? injected = _gameProcessProbeOverride;
    if (injected != null) return injected;
    final GalgameProcessProbe? Function()? debugDefault =
        debugDefaultGameProcessProbe;
    if (debugDefault != null) return debugDefault();
    if (!_isWindows || !Platform.isWindows) return null;
    try {
      return _sharedProcessProbe ??= GalgameWindowsProcessProbe();
    } on Object {
      return null;
    }
  }

  /// launch 会话的窗口绑定监视，跟随整条会话的生命周期：
  /// - 还没绑上：周期性按 [gamePid] 找顶层窗口，找到就补上绑定并把因
  ///   `window_not_found` 降级的会话恢复回真实 phase（BUG-1049）；
  /// - 已绑上：绑定的窗口从该进程的存活窗口里消失、而同进程已有别的窗口时改绑过去
  ///   （BUG-2890：CatSystem2 / CMVS 先弹启动设置对话框，对话框关掉后主窗口才建，
  ///   只绑一次就会永远指着死掉的对话框）。没有替代窗口时保留原绑定，不清空——
  ///   主窗口切显示模式时短暂不可见不该让绑定在 null 与原窗口之间来回跳。
  ///
  /// 会话被换代（stop、重启、attach）即自停。只更新状态，不走 [bindWindow]——那条
  /// 路径是给「用户手动改绑另一个窗口」用的，会 [startAttachedCapture] 重启整条会话；
  /// 这里 hook 已经在跑，重启只会丢台词。
  void _startWindowRebindWatch(int generation, int gamePid) {
    final int rebindGeneration = ++_windowRebindGeneration;
    _windowRebindTimer?.cancel();
    _windowRebindTimer = Timer.periodic(_windowRebindInterval, (Timer timer) {
      if (generation != _operationGeneration || _state.gamePid != gamePid) {
        timer.cancel();
        _windowRebindTimer = null;
        return;
      }
      if (_windowRebindInFlight) return;
      _windowRebindInFlight = true;
      unawaited(
        _tryRebindWindow(generation, gamePid).whenComplete(() {
          if (rebindGeneration == _windowRebindGeneration) {
            _windowRebindInFlight = false;
          }
        }),
      );
    });
  }

  Future<void> _tryRebindWindow(int generation, int gamePid) async {
    final List<ExternalWindowInfo> windows = await _windowListLoader();
    if (generation != _operationGeneration || _state.gamePid != gamePid) {
      return;
    }
    final ExternalWindowInfo? bound = _state.boundWindow;
    if (bound != null) {
      _replaceDeadBoundWindow(bound, windows, gamePid);
      return;
    }
    for (final ExternalWindowInfo candidate in windows) {
      if (candidate.pid != gamePid) continue;
      final bool degradedForWindow =
          _state.phase == GalHookSessionPhase.degraded &&
          _state.fallbackReason == 'window_not_found';
      _setState(
        _state.copyWith(
          boundWindow: candidate,
          gamePid: gamePid,
          phase: degradedForWindow
              ? (_state.textSignalReceived
                    ? GalHookSessionPhase.running
                    : GalHookSessionPhase.waitingSignals)
              : _state.phase,
          clearFallbackReason: degradedForWindow,
        ),
      );
      _record(
        GalHookEventSeverity.success,
        'window',
        'window.auto_bound_late',
        'Bound the launched game window once it appeared',
        details: <String, Object?>{'pid': gamePid, 'hwnd': candidate.hwnd},
      );
      return;
    }
  }

  /// 已绑定的窗口不在 [gamePid] 的存活窗口里了：改绑到同进程的第一个存活窗口。
  /// 没有替代窗口时不动（见 [_startWindowRebindWatch]）。
  void _replaceDeadBoundWindow(
    ExternalWindowInfo bound,
    List<ExternalWindowInfo> windows,
    int gamePid,
  ) {
    ExternalWindowInfo? replacement;
    for (final ExternalWindowInfo candidate in windows) {
      if (candidate.pid != gamePid) continue;
      if (candidate.hwnd == bound.hwnd) return;
      replacement ??= candidate;
    }
    if (replacement == null) return;
    _setState(_state.copyWith(boundWindow: replacement));
    _record(
      GalHookEventSeverity.success,
      'window',
      'window.rebound',
      'The bound game window closed; bound the game window that replaced it',
      details: <String, Object?>{
        'pid': gamePid,
        'from': bound.hwnd,
        'to': replacement.hwnd,
      },
    );
  }

  Future<void> stopCapture({bool keepBinding = true}) async {
    final int generation = ++_operationGeneration;
    // 用户点「停止捕获」就是这一局游玩的终点（BUG-1892）：结算必须在这里发生，
    // 不能拖到游戏进程死或 App 退出——否则停了捕获、人早就不玩了，计时器还在跑。
    await _stopPlayTracker();
    // A newer attach/launch may have started while the old tracker was
    // settling. The old stop must not flush or reset the newer session.
    if (generation != _operationGeneration) return;
    // Preserve the author's awaited activity flush before releasing ownership.
    await _stopActivityClock();
    if (generation != _operationGeneration) return;
    _activityPendingChars = 0;
    _activityGameTitle = null;
    _activityGameKey = null;
    _endPresence();
    if (_state.phase == GalHookSessionPhase.idle && _audioSource == null) {
      _setState(
        _state.copyWith(
          externalWindowMode: false,
          clearBoundWindow: !keepBinding,
          textSignalReceived: false,
        ),
      );
      return;
    }
    _setState(_state.copyWith(phase: GalHookSessionPhase.stopping));
    _record(
      GalHookEventSeverity.info,
      'session',
      'session.stop_listening',
      'Stopping listeners and helper; injected game code may remain until exit',
    );
    // 超分的关闭**不在这里手写**：它跟着下面 phase → idle 的状态跃迁自动发生
    // （见 [_syncMagpieUpscaling]）。手写调用点正是早退分支漏关的根因。
    await _stopSources();
    // _stopSources is shared by concurrent lifecycle operations. A newer
    // operation owns the source fields now, so this stop must leave them
    // untouched and must not publish an idle state over the new session.
    if (generation != _operationGeneration) return;
    _setState(
      _state.copyWith(
        phase: GalHookSessionPhase.idle,
        externalWindowMode: false,
        audioBackend: GalHookAudioBackend.none,
        clearAudioFormat: true,
        clearGamePid: true,
        clearLaunchExe: true,
        clearSessionStartedAt: true,
        clearFallbackReason: true,
        clearLastError: true,
        textSignalReceived: false,
        clearBoundWindow: !keepBinding,
        audioTracks: const <GalAudioTrack>[],
        selectedAudioSourcePtr: 0,
        excludedAudioSourcePtrs: const <int>{},
      ),
    );
    _resetCaptureMemorySession();
    _record(
      GalHookEventSeverity.success,
      'session',
      'session.listeners_stopped',
      'Capture listeners stopped',
    );
  }

  /// 两份音轨快照的「轨成员」是否一致（只比 sourcePtr 序列）。低频自动刷新下
  /// clipCount / 能量持续变化，若纳入判等，事件日志会被每轮刷新刷成噪音——
  /// 只有轨的出现/消失才值得记一条结构化事件。
  @visibleForTesting
  static bool sameTrackMembership(
    List<GalAudioTrack> a,
    List<GalAudioTrack> b,
  ) {
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (a[i].sourcePtr != b[i].sourcePtr) return false;
    }
    return true;
  }

  /// 会话级音轨低频刷新定时器是否还在跑（[_syncTrackAutoRefresh] 起、[_stopSources] 收）。
  @visibleForTesting
  bool get trackAutoRefreshActive => _trackRefreshTimer?.isActive ?? false;

  Future<void> refreshAudioTracks() async {
    final EngineHookGalAudioSource? engine = _engineSource;
    if (engine == null) {
      if (_state.audioTracks.isNotEmpty) {
        _setState(_state.copyWith(audioTracks: const <GalAudioTrack>[]));
      }
      return;
    }
    final int timestamp = _lineTimestampCache.values.isEmpty
        ? 0
        : _lineTimestampCache.values.last;
    final List<GalAudioTrack> tracks = await engine.listAudioTracks(timestamp);
    // await 期间会话可能已停止/重启：旧 engine 的快照不落地（同 BUG-950 范式）。
    if (engine != _engineSource) return;
    final bool membershipChanged = !sameTrackMembership(
      _state.audioTracks,
      tracks,
    );
    _setState(_state.copyWith(audioTracks: tracks));
    if (tracks.isNotEmpty && !_trackMemoryApplied) {
      _trackMemoryApplied = true;
      _applyTrackMemory(engine, tracks);
    }
    // BUG-1027：刷新已由定时器/状态迁移自动驱动，只有轨成员变化才记事件，
    // 避免 5s 一条「已刷新」把事件日志淹掉。
    if (membershipChanged) {
      _record(
        GalHookEventSeverity.info,
        'audio',
        'audio.tracks_refreshed',
        'Audio track snapshot refreshed',
        details: <String, Object?>{'count': tracks.length},
      );
    }
  }

  /// BUG-1027：音轨快照不再依赖诊断页手动刷新。
  ///
  /// 每次会话激活 / 音频后端切换后（含 [_promoteLateResourceAudio]）先立即刷一次；
  /// 引擎 PCM 与「文本 + Loopback 混合」（engine 仍存活）两种形态另起**会话级**低频
  /// 定时器持续刷新。定时器挂在会话生命周期而非诊断页可见性上：控制器不感知页面
  /// 路由，且 [_trackRefreshInterval]（默认 5s）一次的共享内存枚举成本可忽略，为可见性
  /// 门控引入页面回调只会增加状态同步面。gameResource 模式语音走逐句资源文件、不进
  /// PCM 环（voice_hook_reader.cpp:546 只枚举 PCM 环），刷一次保持快照一致即可，不开
  /// 定时器。[_stopSources] 统一回收定时器。
  void _syncTrackAutoRefresh() {
    _trackRefreshTimer?.cancel();
    _trackRefreshTimer = null;
    if (_engineSource == null) return;
    unawaited(refreshAudioTracks());
    final GalHookAudioBackend backend = _state.audioBackend;
    if (backend == GalHookAudioBackend.enginePcm ||
        backend == GalHookAudioBackend.systemLoopback) {
      _trackRefreshTimer = Timer.periodic(
        _trackRefreshInterval,
        (_) => unawaited(refreshAudioTracks()),
      );
    }
  }

  /// 试听指定音轨（BUG-1027）：按最近一条 hook 台词时间戳，经既有 `grabUtterance`
  /// IPC 抓取该 [sourcePtr] 在 `[下界, ts+30000]` 窗口内的整句 PCM（native
  /// `GrabUtterance`，voice_hook_reader.cpp:408——`target_source` 非 0 时直接按轨过滤；
  /// exclude 传空集，试听已标记 BGM 的轨同样允许），拼成 WAV 写入系统临时目录，播放
  /// 器可直接播（无需 ffmpeg 转码）。无 engine / 尚无台词时间戳 / 该轨窗口内无 PCM /
  /// 写盘失败时返回 null 并记结构化事件（调用方 toast 提示，不静默）。
  Future<GalTrackPreview?> exportTrackPreview(int sourcePtr) async {
    final int timestamp = _lineTimestampCache.values.isEmpty
        ? 0
        : _lineTimestampCache.values.last;
    return _exportTrackPreviewAt(sourcePtr, timestamp);
  }

  /// 逐句选轨弹窗的试听必须与确认选轨共用同一 [lineId] 时间戳。旧实现调用
  /// [exportTrackPreview] 偷用了最新一句，导致用户能听见最新句，却为较早行确认时收到
  /// 「该句没有音轨」。
  Future<GalTrackPreview?> exportLineTrackPreview(
    String lineId,
    int sourcePtr,
  ) async {
    final TexthookerLineEntry? entry = _textService.entryById(lineId);
    final int timestamp = _lineTimestampCache[lineId] ?? 0;
    if (entry == null || !isLineInCurrentSession(entry) || timestamp <= 0) {
      _record(
        GalHookEventSeverity.warning,
        'audio',
        'audio.line_track_preview_unavailable',
        'Per-line track preview needs a current hooked line timestamp',
        details: <String, Object?>{
          'lineId': lineId,
          'sourcePtr': sourcePtr,
          'tsMs': timestamp,
        },
      );
      return null;
    }
    return _exportTrackPreviewAt(sourcePtr, timestamp, lineId: lineId);
  }

  Future<GalTrackPreview?> _exportTrackPreviewAt(
    int sourcePtr,
    int timestamp, {
    String? lineId,
  }) async {
    final EngineHookGalAudioSource? engine = _engineSource;
    if (engine == null) return null;
    final GalAudioSlice? slice = await engine.grabUtterance(
      timestamp,
      sourcePtr: sourcePtr,
      exclude: const <int>[],
    );
    if (slice == null || slice.isEmpty) {
      _record(
        GalHookEventSeverity.warning,
        'audio',
        'audio.track_preview_empty',
        'No recent PCM was available on the selected track',
        details: <String, Object?>{
          'sourcePtr': sourcePtr,
          'tsMs': timestamp,
          if (lineId != null) 'lineId': lineId,
        },
      );
      return null;
    }
    try {
      final Directory dir = appScratchDirectory(
        AppStorageArea.galTrackPreviewTemp,
      );
      await dir.create(recursive: true);
      final File out = File(
        '${dir.path}${Platform.pathSeparator}'
        '${galTrackPreviewFileName(sourcePtr: sourcePtr, timestampMs: timestamp)}',
      );
      await out.writeAsBytes(
        buildWavBytes(slice.pcm, slice.format),
        flush: true,
      );
      final int durationMs = pcmDurationMs(
        slice.pcm.length,
        slice.format.byteRate,
      );
      _record(
        GalHookEventSeverity.info,
        'audio',
        'audio.track_preview_ready',
        'Track preview clip exported',
        details: <String, Object?>{
          'sourcePtr': sourcePtr,
          'durationMs': durationMs,
        },
      );
      return GalTrackPreview(filePath: out.path, durationMs: durationMs);
    } catch (error, stack) {
      _record(
        GalHookEventSeverity.error,
        'audio',
        'audio.track_preview_failed',
        'Track preview export failed',
        details: <String, Object?>{'error': '$error', 'stack': '$stack'},
      );
      return null;
    }
  }

  /// 测试缝：向行级 PCM 缓存注入一条冻结切片（[exportLineAudioPreview] 的 ② 路径
  /// 依赖会话期缓存，单测无真实引擎会话）。
  @visibleForTesting
  void debugCacheLineVoice(String lineId, GalAudioSlice slice) {
    _lineVoiceCache[lineId] = slice;
  }

  /// 试听指定台词行已配的音频（实时台词列表行内播放按钮）：
  ///  ① `game_resource` 行 → 直接返回 dump 目录里的原始资源文件路径（OGG/WAV，
  ///     播放器原生可解，**不走** ffmpeg 转码链；时长未知记 0，调用方按上限兜底复位）；
  ///  ② 引擎 PCM / loopback 兜底行 → [_lineVoiceCache] 冻结切片拼 WAV 写临时目录。
  /// 只读既有配对结果，不改行状态、不影响制卡链路；取不到返回 null 并记结构化事件。
  Future<GalTrackPreview?> exportLineAudioPreview(String lineId) async {
    final EngineHookGalAudioSource? engine = _engineSource;
    // 用户裁决过的行只播它自己的冻结切片，绝不回头播资源原件。
    final String? resourceId = _isUserAdjudicated(lineId)
        ? null
        : _resourceIdForLine(lineId);
    if (engine != null && resourceId != null) {
      // BUG-1109：hook 可能还在写这个原件，直接播会听到被截断的半句。
      final String? path = await engine.settledPairedVoiceFilePathForResourceId(
        resourceId,
      );
      if (path != null) {
        return GalTrackPreview(filePath: path, durationMs: 0);
      }
    }
    final GalAudioSlice? slice = _lineVoiceCache[lineId];
    if (slice != null && !slice.isEmpty) {
      try {
        final Directory dir = appScratchDirectory(
          AppStorageArea.galTrackPreviewTemp,
        );
        await dir.create(recursive: true);
        final File out = File(
          '${dir.path}${Platform.pathSeparator}gal_line_preview_$lineId.wav',
        );
        await out.writeAsBytes(
          buildWavBytes(slice.pcm, slice.format),
          flush: true,
        );
        return GalTrackPreview(
          filePath: out.path,
          durationMs: pcmDurationMs(slice.pcm.length, slice.format.byteRate),
        );
      } catch (error) {
        _record(
          GalHookEventSeverity.error,
          'audio',
          'audio.line_preview_failed',
          'Line preview export failed',
          details: <String, Object?>{'lineId': lineId, 'error': '$error'},
        );
        return null;
      }
    }
    _record(
      GalHookEventSeverity.warning,
      'audio',
      'audio.line_preview_unavailable',
      'No playable audio for the selected line',
      details: <String, Object?>{'lineId': lineId},
    );
    return null;
  }

  // ── 手动补录（浮窗「重播并录音」）────────────────────────────────────────
  /// 补录窗口上限：够用户在游戏里找到并触发一次「重播这句语音」、再等它播完；到点自动收束。
  ///
  /// BUG-1094：旧值是 8000ms，注释说这是因为「loopback 环只保留这么长」——**那是错的**。
  /// native 环形缓冲实际保留 60 秒（audio_loopback_capture.cpp:21 `kRingSeconds = 60`）。
  /// 「补录窗口时长」与「回取长度上限」是两个互不相干的量：前者只由「用户要多久才能
  /// 去游戏里点一次重播」决定，后者是环的真实容量 [_loopbackRingCapacityMs]。把二者
  /// 绑在一个常量上，等于用一个不存在的存储限制去砍用户的操作时间。
  ///
  /// 窗口并非唯一收束源：再点一次 ⏺ 立即收束（[toggleLineRecapture]），
  /// 新台词到达（玩家已经翻页）也收束（见 [_pollHookedText]）。
  static const Duration _recaptureWindow = Duration(seconds: 20);

  /// 补录至少回取的毫秒数：用户手速极快时也别取出一段空 PCM。
  static const int _recaptureMinBackMs = 500;

  String? _recapturingLineId;
  Timer? _recaptureTimer;
  Stopwatch? _recaptureElapsed;

  /// 引擎资源/PCM 会话里临时拉起的 loopback 源（会话本身没有 loopback 时才有），
  /// 补录结束即停——不改变会话的常驻音源。
  LoopbackGalAudioSource? _recaptureTempSource;

  /// 手动补录过的行：制卡与试听时其冻结切片**优先于**资源配对。用户手动补录本身
  /// 就是「自动配对的结果不对」的判据，绝不能再被 game_resource 覆盖回去。
  final Set<String> _manualRecaptureLines = <String>{};

  /// 用户为**单条台词**显式指定的语音轨（会话内 source_ptr，见 [setLineVoiceTrack]）。
  /// 与 [_manualRecaptureLines] 同级的用户裁决：制卡、试听、延迟资源匹配都必须让路。
  /// 两者互斥——后做的那一次覆盖前一次。
  final Map<String, int> _lineVoiceSourcePtr = <String, int>{};

  String? get recapturingLineId => _recapturingLineId;
  bool get isRecapturing => _recapturingLineId != null;

  @visibleForTesting
  bool debugIsManualRecapture(String lineId) =>
      _manualRecaptureLines.contains(lineId);

  /// 浮窗「重播并录音」：正在补录同一行 → 立即收束；否则为 [lineId] 开一段补录窗口。
  Future<bool> toggleLineRecapture(String lineId) async {
    if (_recapturingLineId == lineId) {
      return finishLineRecapture();
    }
    if (_recapturingLineId != null) {
      await finishLineRecapture();
    }
    return startLineRecapture(lineId);
  }

  /// 开始为 [lineId] 补录：确保有一个在录的 loopback 环，随后等用户在游戏里重播该句
  /// 语音。到 [_recaptureWindow] 自动收束，也可再点一次按钮提前收束。
  Future<bool> startLineRecapture(String lineId) async {
    if (_recapturingLineId != null) return false;
    final TexthookerLineEntry? entry = _textService.entryById(lineId);
    if (entry == null || !isLineInCurrentSession(entry)) {
      _record(
        GalHookEventSeverity.warning,
        'audio',
        'audio.recapture_line_unavailable',
        'Recapture target line is not part of the current session',
        details: <String, Object?>{'lineId': lineId},
      );
      return false;
    }
    if (!_state.audioFallbackPolicy.allowsLoopback) {
      _record(
        GalHookEventSeverity.info,
        'audio',
        'audio.recapture_suppressed_by_policy',
        'Manual system-loopback recapture is disabled by the audio fallback '
            'policy',
        details: <String, Object?>{
          'lineId': lineId,
          'policy': _state.audioFallbackPolicy.storageKey,
        },
      );
      return false;
    }
    LoopbackGalAudioSource? temp;
    if (_audioSource is! LoopbackGalAudioSource) {
      final (LoopbackGalAudioSource, PcmFormat)? started =
          await _startLoopbackIfAllowed(
            sessionGeneration: _operationGeneration,
            policyRevision: _audioFallbackPolicyRevision,
          );
      if (started == null) {
        _record(
          GalHookEventSeverity.error,
          'audio',
          'audio.recapture_source_unavailable',
          'System loopback could not be started for manual recapture',
          details: <String, Object?>{'lineId': lineId},
        );
        return false;
      }
      temp = started.$1;
    }
    _recaptureTempSource = temp;
    _recapturingLineId = lineId;
    // 这行的自动延迟冻结已被用户裁决取代，别让它到点后再盖一次。
    _loopbackFreezeTimers.remove(lineId)?.resolve();
    _loopbackFreezeStartedAt.remove(lineId);
    _recaptureElapsed = Stopwatch()..start();
    _recaptureTimer = Timer(
      _recaptureWindow,
      () => unawaited(finishLineRecapture()),
    );
    _textService.updateLineAudio(
      lineId,
      status: TexthookerLineAudioStatus.pending,
      backend: 'system_loopback',
      fallbackReason: 'manual_recapture_recording',
    );
    _record(
      GalHookEventSeverity.info,
      'audio',
      'audio.recapture_started',
      'Manual voice recapture window opened',
      details: <String, Object?>{'lineId': lineId},
    );
    notifyListeners();
    return true;
  }

  /// 收束当前补录窗口：把窗口内的 loopback 环冻结成该行的语音（[discard] 时只收束
  /// 不取音，用于会话结束）。取不到声音时把行标成 missing，不留“录了但没有”的假象。
  Future<bool> finishLineRecapture({bool discard = false}) async {
    final String? lineId = _recapturingLineId;
    if (lineId == null) return false;
    _recaptureTimer?.cancel();
    _recaptureTimer = null;
    final int elapsedMs = _recaptureElapsed?.elapsedMilliseconds ?? 0;
    _recaptureElapsed = null;
    _recapturingLineId = null;
    final LoopbackGalAudioSource? temp = _recaptureTempSource;
    _recaptureTempSource = null;
    final GalAudioSource? live = _audioSource;
    final LoopbackGalAudioSource? source =
        temp ?? (live is LoopbackGalAudioSource ? live : null);
    notifyListeners();
    try {
      if (discard || source == null) {
        if (!discard) _markLineAudioMissing(lineId, 'manual_recapture_empty');
        return false;
      }
      // 回取长度只由本次窗口的**真实已用时间**决定，上限是环的真实容量。
      final int backMs = elapsedMs
          .clamp(_recaptureMinBackMs, _loopbackRingCapacityMs)
          .toInt();
      final GalAudioSlice? slice = await _audioQueue.enqueue<GalAudioSlice?>(
        () => source.grabRecent(backMs),
        buildFailure: (Object error, StackTrace stack) => null,
        onError: (Object error, StackTrace stack) => _record(
          GalHookEventSeverity.error,
          'audio',
          'audio.recapture_exception',
          'Manual voice recapture failed',
          details: <String, Object?>{'lineId': lineId, 'error': '$error'},
        ),
      );
      if (slice == null || slice.isEmpty) {
        _markLineAudioMissing(lineId, 'manual_recapture_empty');
        return false;
      }
      _lineVoiceCache[lineId] = slice;
      _trimCache(_lineVoiceCache);
      _manualRecaptureLines.add(lineId);
      // 补录即用户裁决：清掉这行的资源配对与逐行选轨，也别让延迟资源匹配改回去。
      _pendingResourceMatches.remove(lineId);
      _lineVoiceSourcePtr.remove(lineId);
      _textService.updateLineAudio(
        lineId,
        status: TexthookerLineAudioStatus.fallback,
        backend: 'system_loopback',
        durationMs: (slice.pcm.length * 1000) ~/ slice.format.byteRate,
        fallbackReason: 'manual_recapture',
        clearResourceId: true,
      );
      _record(
        GalHookEventSeverity.success,
        'match',
        'audio.recapture_locked',
        'Manually recaptured audio locked to the line',
        details: <String, Object?>{'lineId': lineId, 'backMs': backMs},
      );
      return true;
    } finally {
      await temp?.stop();
      notifyListeners();
    }
  }

  void selectVoiceTrack(int sourcePtr) {
    final EngineHookGalAudioSource? engine = _engineSource;
    if (engine == null) {
      // BUG-1027：此前静默 return，诊断页点 radio 毫无反馈。记结构化警告事件，
      // 页面另以 toast 明示「选轨需要引擎 hook 会话」。
      _record(
        GalHookEventSeverity.warning,
        'audio',
        'audio.voice_track_select_unavailable',
        'Voice-track selection requires an active engine hook session',
        details: <String, Object?>{'sourcePtr': sourcePtr},
      );
      return;
    }
    engine.selectedAudioSourcePtr = sourcePtr;
    _setState(_state.copyWith(selectedAudioSourcePtr: sourcePtr));
    _persistVoiceTrack(sourcePtr);
    _record(
      GalHookEventSeverity.success,
      'audio',
      'audio.voice_track_selected',
      sourcePtr == 0
          ? 'Automatic voice-track selection enabled'
          : 'Voice track selected',
      details: <String, Object?>{'sourcePtr': sourcePtr},
    );
  }

  /// 本行是否属于当前选定的文本线程（v13 消费期过滤，等价于旧的 native 采集期门控）。
  ///
  /// 判据逐条对应 native 的 `LunaSelectedThreadAccepts`：
  /// * 未选定线程 → 一行都不放行（与 v12 起的 UX 一致：由 UI 引导用户从线程预览里挑）；
  /// * 精确 threadId 命中 → 放行，并顺手记下它的 hook 面；
  /// * 要求精确上下文的引擎行 → 到此拒绝，保持 LunaHook 的线程边界；
  /// * 其余同一 hook 面命中 → 放行（BUG-1159：同 hook 面换调用点会让 threadId 变）。
  bool _acceptsLineFromSelectedThread(GalHookedLine line) {
    final int? selected = _selectedNativeTextThreadId;
    if (selected == null || selected == 0) return false;
    if (line.threadId == selected) {
      if (line.faceId != 0) _selectedTextThreadFaceId = line.faceId;
      _claimThreadKey(line);
      return true;
    }
    // HUNEX/TYPEMOON 的剧情文本与顶部控制栏共用一个 hook face，却由不同
    // ThreadParam.ctx 分成两条 Luna 线程。普通 face fallback 会把控制栏说明重新并入
    // 用户选中的剧情线程；native 的显式标志要求这里保持精确 threadId 语义。
    if (line.requiresExactThreadContext) return false;
    if (_selectedTextThreadFaceId != 0 &&
        line.faceId == _selectedTextThreadFaceId) {
      _claimThreadKey(line);
      return true;
    }
    return false;
  }

  /// 采集期放行一行 ⇒ 认领它的线程 key，供发布期 [_publishesUnderSelection] 查表。
  void _claimThreadKey(GalHookedLine line) {
    final String? key = line.textThreadKey;
    if (key != null && key.isNotEmpty) _selectedThreadClaimedKeys.add(key);
  }

  /// v13 文本分道的容量压力上报（每次计数增长各播一次，不刷屏）。
  ///
  /// 为什么必须报：道用尽时的症状——某些线程的台词就是不来——与 v13 要根治的 256 槽挤压
  /// **完全同形**，真机上光看现象分不出「分道没生效」还是「64 条道不够用」。而放开非胜出
  /// 线程本身就抬高了道满概率（以前只有选定线程占道，现在每条线程都占一条），把它做成
  /// 静默丢弃等于把要修的病换个地方藏起来。
  ///
  /// 两级分开报：`recycle` 是降级但没丢行（顶掉了最久没写的非选定道），`overflow` 是**真丢了行**。
  int _reportedLaneRecycles = 0;
  int _reportedLaneOverflows = 0;
  int _reportedXaudioDiagnostics = 0;
  int _reportedXaudioDiagnostics2 = 0;

  /// 把引擎侧两个 XAudio2 诊断字的**每一次变化**记进会话事件。
  ///
  /// 位是粘性的（只置不清），所以变化即「又走到了一条新的失败/成功路径」，事件数天然
  /// 有界。第二个字是身份分型位的唯一去处：hook 侧对「exe 摘要量不到」「哈希不是这个
  /// 发行版」「结构门断在 section roles / 某个锚点 / return sites」各置了一位，而在此
  /// 之前 Fushi 一侧一个读者都没有——写点有了、读点没有，整批分型位在真机上等于不存在。
  void _reportEngineDiagnostics(EngineHookGalAudioSource engine) {
    final int first = engine.xaudioDiagnostics;
    final int second = engine.xaudioDiagnostics2;
    if (first == _reportedXaudioDiagnostics &&
        second == _reportedXaudioDiagnostics2) {
      return;
    }
    _reportedXaudioDiagnostics = first;
    _reportedXaudioDiagnostics2 = second;
    _record(
      GalHookEventSeverity.info,
      'audio',
      'audio.engine_diagnostics',
      'Engine XAudio2 diagnostic words changed',
      details: <String, Object?>{
        'xaudioDiagnostics': '0x${first.toRadixString(16).padLeft(8, '0')}',
        'xaudioDiagnostics2': '0x${second.toRadixString(16).padLeft(8, '0')}',
      },
    );
  }

  void _reportTextLanePressure(EngineHookGalAudioSource engine) {
    _reportEngineDiagnostics(engine);
    final int recycles = engine.textLaneRecycles;
    final int overflows = engine.textLaneOverflows;
    if (recycles > _reportedLaneRecycles) {
      _reportedLaneRecycles = recycles;
      _record(
        GalHookEventSeverity.info,
        'text',
        'text.lane_recycled',
        'Text lanes exhausted; recycled the least recently used non-selected lane',
        details: <String, Object?>{'recycles': recycles},
      );
    }
    if (overflows > _reportedLaneOverflows) {
      _reportedLaneOverflows = overflows;
      _record(
        GalHookEventSeverity.warning,
        'text',
        'text.lane_overflow',
        'Text lanes exhausted with nothing recyclable; lines were dropped',
        details: <String, Object?>{'overflows': overflows},
      );
    }
  }

  /// 换线程后，把该线程留在**自己那条道**里的历史行补进工作台（v13 分道的直接收益）。
  ///
  /// v12 之前非选定线程的行在采集期就被丢了，选错线程 = 那段台词永远追不回来，只能重打
  /// 一遍剧情。v13 每条线程都在写自己的道，所以「刚才漏掉的那几句」其实还在共享内存里：
  /// 选中它的那一刻按道回捞即可。BUG-2346：已导出的逐句资源仍可按原始事件身份配对，
  /// 晚到资源沿待配队列处理；历史时刻的 PCM/loopback 不重新抓取。
  ///
  /// 本函数只处理一条候选行，由 [_pollHookedText] 在 [_historyRecoveryCeiling] 以内
  /// 按 seq 升序调用；返回是否真的补进了工作台。
  bool _recoverHistoryLine(GalHookedLine line, Set<int> appended) {
    if (line.eventKind != GalTextEventKind.line ||
        appended.contains(line.seq) ||
        line.text.trim().isEmpty ||
        isGalgameSystemUiLine(line.text) ||
        // 与 poll 路径同一仲裁：DOM 源在线时引擎文本道不再回捞成正文。
        tyranoDomTextOnline ||
        !_acceptsLineFromSelectedThread(line)) {
      return false;
    }
    // 回捞的是**同一条线程的正文**，与 poll 路径必须同样过管线：只处理一半会让
    // 回捞行（原文）与后续 poll 行（已处理）在 appendLine 的前后缀折叠判据上对不上，
    // 同一句台词在工作台里留两条。
    final String? processedText = _processSelectedThreadText(line.text);
    if (processedText == null) return false;
    final TexthookerLineEntry? entry = _textService.appendLine(
      processedText,
      source: TexthookerLineSource.engineHook,
      sourceLabel: 'engine_hook',
      sourceSequence: line.seq,
      hookTimestampMs: line.timestampMs,
      eventOwnedVoice: line.eventOwnedVoice,
      textThreadKey: line.textThreadKey,
      textThreadLabel: line.textThreadLabel,
      textHookCode: line.hookCode.isEmpty ? null : line.hookCode,
      nativeTextThreadId: line.threadId == 0 ? null : line.threadId,
      audioStatus: TexthookerLineAudioStatus.unavailable,
    );
    if (entry == null) return false;
    _recordLineProcessInput(entry.id, line.text);
    _redirectFoldedLines(_textService.lastFoldedLineIds, entry.id);
    _lineTimestampCache[entry.id] = line.timestampMs;
    _lineTextEventIdCache[entry.id] = line.seq;
    if (_isWindows &&
        !_isUserAdjudicated(entry.id) &&
        line.seq > 0 &&
        line.timestampMs > 0) {
      _pendingResourceMatches[entry.id] = (
        timestampMs: line.timestampMs,
        textEventId: line.seq,
        eventOwnedOnly: true,
      );
    }
    return true;
  }

  /// 选择文本线程。
  ///
  /// [remember] = true（用户在 UI 里主动选）时把选择写进每游戏记忆，并锁死本会话的
  /// 自动恢复；记忆恢复自身调用时传 false，免得把「恢复」当成一次新的用户选择再写回。
  Future<bool> selectTextThread(
    int? threadId, {
    String? threadKey,
    bool remember = false,
    bool Function()? ifCurrent,
  }) {
    final int generation = _operationGeneration;
    return _selectionWrites.run('thread', () async {
      if (generation != _operationGeneration || ifCurrent?.call() == false) {
        return false;
      }
      return _selectTextThread(
        threadId,
        threadKey,
        remember,
        generation,
        ifCurrent,
      );
    });
  }

  // UI、自动选择与条件还原排在同一条队列。逐句选轨只串行同一句。
  final EntityWriteGate<String> _selectionWrites = EntityWriteGate<String>();

  Future<bool> _selectTextThread(
    int? threadId,
    String? threadKey,
    bool remember,
    int generation,
    bool Function()? ifCurrent,
  ) async {
    final EngineHookGalAudioSource? engine = _engineSource;
    // WebSocket/剪贴板等外部 Hook 线程没有 native helper，也仍需由 app 级状态
    // 驱动工作台与浮窗过滤；有 helper 时再同步其 native thread id。
    final bool selected =
        engine == null || await engine.selectTextThread(threadId);
    if (generation != _operationGeneration || ifCurrent?.call() == false) {
      return false;
    }
    if (selected) {
      _selectedTextThreadKey = threadKey == null || threadKey.isEmpty
          ? null
          : threadKey;
      _selectedNativeTextThreadId = threadId == null || threadId == 0
          ? null
          : threadId;
      // 换线程就必须丢掉上一条线程的 hook 面，否则旧 face 会继续放行旧线程的行。
      _selectedTextThreadFaceId = 0;
      // 认领集合用选定 key 自身播种：绕过采集期直接塞行的来源（无 helper 的
      // WebSocket/剪贴板线程）据此保持原行为，引擎行则由采集期继续追加同 hook 面的
      // 兄弟 key。换线程必须整体重置，否则上一条线程的 key 会继续放行它的行。
      _selectedThreadClaimedKeys
        ..clear()
        ..addAll(<String>{
          if (_selectedTextThreadKey != null) _selectedTextThreadKey!,
        });
      // 有 helper 却拿不到 native thread id：采集期判据 (_selectedNativeTextThreadId)
      // 会对**所有**行返回 false，而 selectedTextThreadKey 非空又让就绪态判成
      // 「正在监听」——弹窗关掉、状态条正常、一行文本都不来的静默死态。显式报出来。
      if (engine != null &&
          _selectedTextThreadKey != null &&
          _selectedNativeTextThreadId == null) {
        _record(
          GalHookEventSeverity.warning,
          'text',
          'text.thread_selection_without_native_id',
          'Selected text thread has no native thread id; no lines will arrive',
          details: <String, Object?>{'threadKey': _selectedTextThreadKey},
        );
      }
      // BUG-2112：选中的是伪影主导线程（逐字 ×N 重绘）。它的行在 native 采集期就被
      // 伪影门丢在文本道之外，只有预览槽计数——选中后必然一行都不来，而预览折叠后
      // 又像干净整句。这里显式报出来，让「预览有字、选进去没文字」有一个可读的原因。
      final TexthookerTextThread? chosenNow = selectedTextThread;
      if (chosenNow != null && chosenNow.isArtifactDominated) {
        _record(
          GalHookEventSeverity.warning,
          'text',
          'text.thread_selection_artifact_dominated',
          'Selected text thread is artifact-dominated; its lines are dropped '
              'before the text lane and will not arrive',
          details: <String, Object?>{
            'threadKey': chosenNow.key,
            'observedLineCount': chosenNow.observedLineCount,
            'observedArtifactCount': chosenNow.observedArtifactCount,
          },
        );
      }
      // 新线程在被选中之前写进自己那条道的行，现在补回来（v13 分道的直接收益）。
      // 在飞的那次轮询是按旧选择取的批次，放它继续消费会抢在回捞之前收进新线程的
      // 最新一句——作废它（与引擎重启同一套 generation 所有权），由这里同步接管消费权
      // 跑一趟文本道消费：先补历史再收新行，下一个定时 tick 在它结束前一律让路。
      // 还没消费过任何行（_lastTextSeq == 0）就没有「之前」可补，也就没有顺序可争：
      // 交给定时 tick 照常消费，首行仍走 readiness 已刷新的那条主路径。
      if (engine != null &&
          _selectedNativeTextThreadId != null &&
          _lastTextSeq > 0) {
        _historyRecoveryCeiling = _lastTextSeq;
        final int pollGeneration = ++_pollGeneration;
        _pollInFlight = true;
        try {
          await _consumeTextLane(engine, pollGeneration);
        } finally {
          if (pollGeneration == _pollGeneration) _pollInFlight = false;
        }
      }
      if (remember) {
        // 用户已亲自表态：本会话不再自动恢复，并把这次选择记成新的真值。
        _textThreadMemoryApplied = true;
        _textThreadUserSelected = true;
        TexthookerTextThread? chosen;
        for (final TexthookerTextThread thread in textThreads) {
          if (thread.key == _selectedTextThreadKey) {
            chosen = thread;
            break;
          }
        }
        _persistTextThread(chosen);
      }
    }
    _record(
      selected ? GalHookEventSeverity.success : GalHookEventSeverity.warning,
      'text',
      selected ? 'text.thread_selected' : 'text.thread_select_failed',
      threadId == null || threadId == 0
          ? 'Text thread selection cleared'
          : 'Text thread selected',
      details: <String, Object?>{
        'threadId': threadId ?? 0,
        if (threadKey != null) 'threadKey': threadKey,
      },
    );
    if (selected) notifyListeners();
    return selected;
  }

  /// 单条台词改用指定音轨重抓语音（BUG-1102 的真正出口）。
  ///
  /// 会话级 [selectVoiceTrack] 只改自动选源的默认值，且只在引擎 PCM 是当前音源时生效；
  /// 用户在实时台词列表里对**某一句**说「这句应该用这条轨」是与手动补录同级的裁决，
  /// 因此这里显式绕开 `identical(_audioSource, engine)` 那道自动门（那道门防的是**自动**
  /// 误配，BUG-1060，不能因为本需求就放宽它），直接按 [sourcePtr] 重抓整句。
  ///
  /// 抓不到（该轨在该句窗口内无 PCM）返回 false 并记结构化事件，绝不静默改状态。
  /// 注意 source_ptr 只在**本次会话内**稳定（见 [EngineHookGalAudioSource.
  /// selectedAudioSourcePtr] 的 TODO），因此本映射刻意只活在内存里，不做跨会话持久化。
  Future<bool> setLineVoiceTrack(
    String lineId,
    int sourcePtr, {
    bool Function()? ifCurrent,
  }) {
    final int generation = _operationGeneration;
    return _selectionWrites.run('line:$lineId', () async {
      if (generation != _operationGeneration || ifCurrent?.call() == false) {
        return false;
      }
      return _setLineVoiceTrack(lineId, sourcePtr, ifCurrent);
    });
  }

  Future<bool> _setLineVoiceTrack(
    String lineId,
    int sourcePtr,
    bool Function()? ifCurrent,
  ) async {
    final EngineHookGalAudioSource? engine = _engineSource;
    final TexthookerLineEntry? entry = _textService.entryById(lineId);
    final int timestamp = _lineTimestampCache[lineId] ?? 0;
    if (engine == null ||
        entry == null ||
        !isLineInCurrentSession(entry) ||
        timestamp <= 0) {
      _record(
        GalHookEventSeverity.warning,
        'audio',
        'audio.line_track_unavailable',
        'Per-line voice-track override needs a live engine session and a hooked '
            'line timestamp',
        details: <String, Object?>{
          'lineId': lineId,
          'sourcePtr': sourcePtr,
          'tsMs': timestamp,
        },
      );
      return false;
    }
    final GalAudioSlice? slice = await _audioQueue.enqueue<GalAudioSlice?>(
      () => engine.grabUtterance(
        timestamp,
        sourcePtr: sourcePtr,
        exclude: const <int>[],
      ),
      buildFailure: (Object error, StackTrace stack) => null,
      onError: (Object error, StackTrace stack) => _record(
        GalHookEventSeverity.error,
        'audio',
        'audio.line_track_exception',
        'Per-line voice-track grab failed',
        details: <String, Object?>{'lineId': lineId, 'error': '$error'},
      ),
    );
    // BUG-950 范式：入队到执行之间可能夹一次 stop/重启，旧会话的结果不落地。
    if (engine != _engineSource) return false;
    if (slice == null || slice.isEmpty) {
      _record(
        GalHookEventSeverity.warning,
        'audio',
        'audio.line_track_empty',
        'The selected track has no PCM around this line',
        details: <String, Object?>{
          'lineId': lineId,
          'sourcePtr': sourcePtr,
          'tsMs': timestamp,
        },
      );
      return false;
    }
    if (ifCurrent?.call() == false) return false;
    _lineVoiceCache[lineId] = slice;
    _trimCache(_lineVoiceCache);
    _lineVoiceSourcePtr[lineId] = sourcePtr;
    _trimCache(_lineVoiceSourcePtr);
    // 选轨与补录互斥，且都要挡住延迟资源匹配 / 延迟 loopback 冻结把结果改回去。
    _manualRecaptureLines.remove(lineId);
    _pendingResourceMatches.remove(lineId);
    _loopbackFreezeTimers.remove(lineId)?.resolve();
    _loopbackFreezeStartedAt.remove(lineId);
    _textService.updateLineAudio(
      lineId,
      status: TexthookerLineAudioStatus.matched,
      backend: 'engine_pcm',
      durationMs: (slice.pcm.length * 1000) ~/ slice.format.byteRate,
      fallbackReason: 'manual_track_override',
      clearResourceId: true,
    );
    _record(
      GalHookEventSeverity.success,
      'match',
      'audio.line_track_selected',
      'User-selected voice track locked to the line',
      details: <String, Object?>{'lineId': lineId, 'sourcePtr': sourcePtr},
    );
    notifyListeners();
    return true;
  }

  /// **这一句**当前生效的音轨（用户逐行选轨的结果）；null = 未逐行指定，走会话
  /// 级选轨 / 自动选源。捕获工作台的逐句音轨面板据此显示"本句用的是哪条轨"。
  int? lineVoiceSourcePtr(String lineId) => _lineVoiceSourcePtr[lineId];

  /// 取**这一句时刻**的音轨快照（工作台逐句音轨面板的数据源）。
  ///
  /// 与会话级 [refreshAudioTracks] 的区别只在时间戳：那个用最近一条台词的 ts
  /// 做会话级概览，这里必须用该行自己的 ts——不然用户看到的能量/片段数属于别的
  /// 句子，"排除这句里的 BGM"就成了盲操作。行不属于当前会话 / 无时间戳时返回空。
  Future<List<GalAudioTrack>> tracksForLine(String lineId) async {
    final EngineHookGalAudioSource? engine = _engineSource;
    final TexthookerLineEntry? entry = _textService.entryById(lineId);
    final int timestamp = _lineTimestampCache[lineId] ?? 0;
    if (engine == null ||
        entry == null ||
        !isLineInCurrentSession(entry) ||
        timestamp <= 0) {
      return const <GalAudioTrack>[];
    }
    final List<GalAudioTrack> tracks = await engine.listAudioTracks(timestamp);
    // await 期间会话可能已停止/重启：旧 engine 的快照不落地（同 BUG-950 范式）。
    if (engine != _engineSource) return const <GalAudioTrack>[];
    return tracks;
  }

  /// 本行的语音是否由用户显式裁决过（手动补录或逐行选轨）。自动配对一律让路。
  bool _isUserAdjudicated(String lineId) =>
      _manualRecaptureLines.contains(lineId) ||
      _lineVoiceSourcePtr.containsKey(lineId);

  @visibleForTesting
  int? debugLineVoiceSourcePtr(String lineId) => _lineVoiceSourcePtr[lineId];

  void setTrackExcluded(int sourcePtr, bool excluded) {
    final EngineHookGalAudioSource? engine = _engineSource;
    if (engine == null) return;
    if (excluded) {
      engine.excludedAudioSourcePtrs.add(sourcePtr);
    } else {
      engine.excludedAudioSourcePtrs.remove(sourcePtr);
    }
    _setState(
      _state.copyWith(
        excludedAudioSourcePtrs: Set<int>.unmodifiable(
          engine.excludedAudioSourcePtrs,
        ),
      ),
    );
    _persistTrackExclusion(sourcePtr, excluded);
    _record(
      GalHookEventSeverity.info,
      'audio',
      excluded ? 'audio.track_excluded' : 'audio.track_restored',
      excluded ? 'Audio track marked as BGM/excluded' : 'Audio track restored',
      details: <String, Object?>{'sourcePtr': sourcePtr},
    );
  }

  /// 注入每游戏捕获选择记忆的持久化端口（桌面启动流程
  /// [GalHookTextOverlayController.start] 调用一次，真值落偏好表）。不注入 =
  /// 选择只活在会话内，行为与旧版一致。
  void attachCaptureMemory({
    required GalCaptureMemoryLoad load,
    required GalCaptureMemorySave save,
  }) {
    _captureMemoryLoad = load;
    _captureMemorySave = save;
  }

  /// 音轨的跨会话弱指纹。`source_ptr` 只在会话内稳定（跨启动是新指针），能锚的只有
  /// [GalAudioTrack.orderIndex]（创建顺序，跨启动相对稳定）+ PCM 格式。指纹可能撞/漂
  /// ——所以记忆只恢复用户显式选择的排除项和语音轨；排除优先，恢复结果在工作台可见，
  /// 用户可在映射漂移时立即纠正。
  @visibleForTesting
  static String trackFingerprint(GalAudioTrack track) =>
      '${track.orderIndex}:${track.format.sampleRate}:'
      '${track.format.channels}:${track.format.bitsPerSample}:'
      '${track.format.isFloat ? 1 : 0}';

  /// 文本线程的跨会话弱指纹。native `thread_id` 混了 processId（injector 侧
  /// FNV-1a），跨启动必变；能锚的只有 LunaHook 的 hook code（同一 hook 稳定）。
  /// 没有 hook code 的来源（GDI / Unity / WebSocket）退回标签。
  ///
  /// 同一 hook code 常有多条并行线程（ctx/ctx2 不同，未透出到 Dart），因此指纹
  /// **不足以唯一定位线程**——恢复时还要靠「谁真的在出台词」消歧，见
  /// [_maybeRestoreTextThread]。
  @visibleForTesting
  static String? textThreadFingerprint(TexthookerTextThread thread) {
    final String? code = thread.hookCode?.trim();
    if (code != null && code.isNotEmpty) return 'code:$code';
    final String label = thread.label.trim();
    return label.isEmpty ? null : 'label:$label';
  }

  /// 线程的典型行长：最近预览行（含当前预览）的非空行字数中位数；没有预览为 null。
  @visibleForTesting
  static int? textThreadTypicalLength(TexthookerTextThread thread) {
    final List<int> lengths = <int>[
      for (final String text in <String>[
        ...thread.recentPreviewTexts,
        if (thread.previewText != null &&
            !thread.recentPreviewTexts.contains(thread.previewText))
          thread.previewText!,
      ])
        if (text.trim().isNotEmpty) text.trim().runes.length,
    ]..sort();
    if (lengths.isEmpty) return null;
    return lengths[lengths.length ~/ 2];
  }

  /// 从本会话线程目录里挑出与记忆对应的线程（纯函数，可单测）。
  ///
  /// 指纹只锚到 hook code，同一 hook 的并行 context（逐字重绘兄弟、正文 / 名字牌）
  /// 指纹相同，所以：
  /// - 必须真出过 [minObservedLines] 行（`observedLineCount`，见 v12 注释）；
  /// - 伪影主导的线程不参与（BUG-2112）；
  /// - 记忆里有典型行长时，按行长比值最接近者优先，出行数只作平手判据；最接近者
  ///   仍相差两倍以上时**宁可暂不恢复**——此时往往只有名字牌线程先够了行数，
  ///   正文线程还没出够，提前恢复就会把名字牌钉成本会话的文本线程；
  /// - native 声明 hook code 只对应一条 lane 的线程
  ///   （[TexthookerTextThread.hookCodeLaneUnique]，如 SoftPal 把精灵尺寸编进了
  ///   hook code）不比行长：它没有同指纹的兄弟可混淆。`ENGINE:` 前缀**不**等于
  ///   唯一——FVP / Luca / BGI / YU-RIS / Kogado Hy 一个 hook code 下有正文与名字牌
  ///   等多条 lane，它们照常按行长消歧。
  @visibleForTesting
  static TexthookerTextThread? pickRememberedTextThread(
    Iterable<TexthookerTextThread> threads, {
    required String fingerprint,
    required int? typicalLength,
    required int minObservedLines,
  }) {
    final List<TexthookerTextThread> candidates = <TexthookerTextThread>[
      for (final TexthookerTextThread thread in threads)
        if (textThreadFingerprint(thread) == fingerprint &&
            thread.observedLineCount >= minObservedLines &&
            !thread.isArtifactDominated)
          thread,
    ];
    if (candidates.isEmpty) return null;
    double distance(TexthookerTextThread thread) {
      // native 声明 lane 唯一的线程没有要靠行长区分的兄弟；短句扎堆时行长对不上
      // 就不恢复，会让它一整局都选不上。
      if (thread.hookCodeLaneUnique) return 0;
      final int? length = textThreadTypicalLength(thread);
      if (typicalLength == null || typicalLength <= 0) return 0;
      if (length == null || length <= 0) return double.infinity;
      return (math.log(length / typicalLength)).abs();
    }

    candidates.sort((TexthookerTextThread a, TexthookerTextThread b) {
      final int byLength = distance(a).compareTo(distance(b));
      if (byLength != 0) return byLength;
      return b.observedLineCount.compareTo(a.observedLineCount);
    });
    final TexthookerTextThread best = candidates.first;
    if (distance(best) > math.ln2) return null;
    return best;
  }

  /// 记忆按游戏 exe 全路径锚定。launch 用启动路径；attach 用 PID 反查出的 exe 全路径
  /// （[_attachedCaptureExecutable]，BUG-1892 起就有）。此前这里只认 launchExe，附着的
  /// 会话一律没有记忆：每次附着同一款游戏都要重新手选文本线程、重新排除 BGM 轨。
  String? _captureMemoryKeyForGame() {
    final String? exe = currentCaptureExecutable?.trim();
    if (exe == null || exe.isEmpty) return null;
    return exe.toLowerCase();
  }

  /// 惰性加载当前游戏的记忆（每会话一次）。没有游戏身份（附着时 PID 查不到 exe 路径）
  /// 就没有记忆——宁可少记，不猜身份。
  bool _ensureCaptureMemoryLoaded() {
    if (_captureMemoryLoaded) return _captureMemoryGameKey != null;
    _captureMemoryLoaded = true;
    final GalCaptureMemoryLoad? load = _captureMemoryLoad;
    final String? gameKey = _captureMemoryKeyForGame();
    if (load == null || gameKey == null) return false;
    _captureMemoryGameKey = gameKey;
    _captureMemory = load(gameKey);
    // 文本处理管线随记忆一起回到内存态。放在这里而不是某个 restore* 里：热路径
    // 只读 [_textProcessPipeline]，而这是记忆真值进入本会话的唯一入口。
    _textProcessPipeline = _captureMemory.textProcess;
    return true;
  }

  void _saveCaptureMemory(GalCaptureMemory memory) {
    _captureMemory = memory;
    final GalCaptureMemorySave? save = _captureMemorySave;
    final String? gameKey = _captureMemoryGameKey;
    if (save == null || gameKey == null) return;
    save(gameKey, memory);
  }

  /// 首个非空音轨快照到达时，把上次会话的排除集与语音轨按指纹套回当前轨。
  /// 只应用一次：环形越新鲜 orderIndex 越贴近真实创建序，越晚匹配越容易漂。
  void _applyTrackMemory(
    EngineHookGalAudioSource engine,
    List<GalAudioTrack> tracks,
  ) {
    if (!_ensureCaptureMemoryLoaded() || _captureMemory.isEmpty) return;
    final Set<String> excludedFps = _captureMemory.excludedTrackFingerprints
        .toSet();
    final String? voiceFp = _captureMemory.voiceTrackFingerprint;
    int excluded = 0;
    int? restoredVoicePtr;
    for (final GalAudioTrack track in tracks) {
      final String fingerprint = trackFingerprint(track);
      if (excludedFps.contains(fingerprint) &&
          engine.excludedAudioSourcePtrs.add(track.sourcePtr)) {
        excluded++;
      }
      if (voiceFp != null && fingerprint == voiceFp) {
        restoredVoicePtr ??= track.sourcePtr;
      }
    }
    // 被排除的轨不能同时是语音轨（用户后来把它标成了 BGM）：排除优先。
    if (restoredVoicePtr != null &&
        engine.excludedAudioSourcePtrs.contains(restoredVoicePtr)) {
      restoredVoicePtr = null;
    }
    if (excluded == 0 && restoredVoicePtr == null) return;
    if (restoredVoicePtr != null) {
      engine.selectedAudioSourcePtr = restoredVoicePtr;
    }
    _setState(
      _state.copyWith(
        excludedAudioSourcePtrs: Set<int>.unmodifiable(
          engine.excludedAudioSourcePtrs,
        ),
        selectedAudioSourcePtr:
            restoredVoicePtr ?? _state.selectedAudioSourcePtr,
      ),
    );
    _record(
      GalHookEventSeverity.info,
      'audio',
      'audio.track_memory_restored',
      'Restored per-game track choices from the previous session',
      details: <String, Object?>{
        'excluded': excluded,
        if (restoredVoicePtr != null) 'voiceSourcePtr': restoredVoicePtr,
      },
    );
  }

  /// 用户显式排除/恢复后同步持久化。恢复会把指纹从记忆里删掉——用户说了这条轨
  /// 不是 BGM，下次会话不得再自动排除它。
  void _persistTrackExclusion(int sourcePtr, bool excluded) {
    if (!_ensureCaptureMemoryLoaded()) return;
    final String? fingerprint = _fingerprintForSourcePtr(sourcePtr);
    if (fingerprint == null) return; // 快照里已不存在的轨谈不上指纹。
    final Set<String> fingerprints = _captureMemory.excludedTrackFingerprints
        .toSet();
    final bool changed = excluded
        ? fingerprints.add(fingerprint)
        : fingerprints.remove(fingerprint);
    if (!changed) return;
    _saveCaptureMemory(
      _captureMemory.copyWith(
        excludedTrackFingerprints: fingerprints.toList()..sort(),
      ),
    );
  }

  /// 用户显式选定/取消会话语音轨后同步持久化（0 = 自动选源，清掉记忆）。
  void _persistVoiceTrack(int sourcePtr) {
    if (!_ensureCaptureMemoryLoaded()) return;
    if (sourcePtr == 0) {
      if (_captureMemory.voiceTrackFingerprint == null) return;
      _saveCaptureMemory(_captureMemory.copyWith(clearVoiceTrack: true));
      return;
    }
    final String? fingerprint = _fingerprintForSourcePtr(sourcePtr);
    if (fingerprint == null ||
        _captureMemory.voiceTrackFingerprint == fingerprint) {
      return;
    }
    _saveCaptureMemory(
      _captureMemory.copyWith(voiceTrackFingerprint: fingerprint),
    );
  }

  String? _fingerprintForSourcePtr(int sourcePtr) {
    for (final GalAudioTrack track in _state.audioTracks) {
      if (track.sourcePtr == sourcePtr) return trackFingerprint(track);
    }
    return null;
  }

  /// 每次线程目录变动时尝试恢复上次会话选定的文本线程。
  ///
  /// 只在**用户本会话尚未手动选过**且恢复尚未发生时生效，且要求候选线程已出
  /// [_textThreadRestoreMinLines] 行——指纹只能锚到 hook 而锚不到具体并行线程
  /// （ctx 未透出），靠「谁真的在出台词」消歧。选中后本会话不再自动改，避免
  /// 行数此消彼长导致选择反复跳动。
  void _maybeRestoreTextThread() {
    if (_textThreadUserSelected || _textThreadAutoSelectInFlight) return;
    // 引擎精确线程先于记忆：它一旦真出过行，就接管「没有用户本会话亲选」的任何选择
    // ——包括记忆恢复出来的 Luna 线程（见 [GalCaptureMemory.engineExactDeclined]）。
    if (_maybeAutoSelectEngineExactThread()) return;
    if (_textThreadMemoryApplied || _selectedTextThreadKey != null) return;
    // 记忆未接入 / 本局拿不到游戏 key / 记忆里没有线程指纹，三种情况都落到
    // 引擎精确线程的自动选择；只有真有记忆时才按指纹恢复（用户显式选择优先）。
    final String? wanted = _ensureCaptureMemoryLoaded()
        ? _captureMemory.textThreadFingerprint
        : null;
    if (wanted == null) return;
    // BUG-2706：必须是**本会话**的线程目录（全量目录里还留着上一次启动的死线程）。
    final TexthookerTextThread? best = pickRememberedTextThread(
      textThreads,
      fingerprint: wanted,
      typicalLength: _captureMemory.textThreadTypicalLength,
      minObservedLines: _textThreadRestoreMinLines,
    );
    if (best == null) return;
    _textThreadMemoryApplied = true;
    _textThreadAutoSelectInFlight = true;
    final EngineHookGalAudioSource? engine = _engineSource;
    unawaited(
      selectTextThread(best.nativeThreadId, threadKey: best.key).then((
        bool selected,
      ) {
        _textThreadAutoSelectInFlight = false;
        if (!selected) {
          // 引擎已换（停止 / 降级 / 重新附着）：这次失败属于旧引擎，不动恢复状态。
          if (!identical(engine, _engineSource)) return;
          // native 没接受这次选择（冷启动时 JIT hook 线程刚登记、helper 侧还没就绪
          // 等）：恢复并没有发生，必须让下一次目录 / 行数变动重试，否则本会话再也
          // 不恢复记忆（7vGmtj4A1t）。用户在飞期间亲选过就尊重用户。
          if (!_textThreadUserSelected) _textThreadMemoryApplied = false;
          return;
        }
        _record(
          GalHookEventSeverity.info,
          'text',
          'text.thread_memory_restored',
          'Restored the text thread remembered for this game',
          details: <String, Object?>{'threadKey': best.key},
        );
        // 恢复在飞期间引擎精确线程可能已出满行数，而那一轮的判定被在飞标记挡掉了；
        // 选择落定后按当前目录重评一次（引擎线程已选中时立即返回，不会往复）。
        _maybeRestoreTextThread();
      }),
    );
  }

  /// 没有跨会话记忆时，自动选定**引擎精确文本线程**（SGRE / Siglus 等适配器自己
  /// 从渲染边界取到的整句，hook code 以 `ENGINE:` 开头，见
  /// [isEngineExactTextThread]）。
  ///
  /// v12 取消的是 Luna 线程的自动选择：那些线程是启发式抓的，选错会把系统 UI
  /// 灌进工作台，所以交给用户。引擎精确线程不同——它由引擎适配器在已证明的
  /// 绘制边界上产出、一游戏只有一条、内容就是屏幕上那句，让用户第一次启动还要
  /// 在十几条 MultiByteToWideChar 噪声线程里手挑它，只是把确定的事推给人。
  /// 判据与记忆恢复同款：必须真出过 [_textThreadRestoreMinLines] 行，避免只登记
  /// 未出行的线程被选中后一行不来。选中后本会话不再自动改。
  ///
  /// 接管对象：没有选择，或选择来自自动路径（记忆恢复）且不是引擎精确线程。用户本会话
  /// 亲选过（[_textThreadUserSelected]）或记忆里记着用户否决过
  /// （[GalCaptureMemory.engineExactDeclined]）时不接管。
  ///
  /// 返回 true = 引擎精确线程已是当前选择或刚发起选择，调用方不再做记忆恢复。
  bool _maybeAutoSelectEngineExactThread() {
    final TexthookerTextThread? current = selectedTextThread;
    if (current != null && isEngineExactTextThread(current)) return true;
    if (_ensureCaptureMemoryLoaded() && _captureMemory.engineExactDeclined) {
      return false;
    }
    TexthookerTextThread? best;
    for (final TexthookerTextThread thread in textThreads) {
      if (!isEngineExactTextThread(thread)) continue;
      if (thread.nativeThreadId == null || thread.nativeThreadId == 0) continue;
      if (thread.observedLineCount < _textThreadRestoreMinLines) continue;
      if (thread.isArtifactDominated) continue; // BUG-2112，同记忆恢复
      final ({String key, int lines})? rejected = _engineExactRejected;
      if (rejected != null &&
          rejected.key == thread.key &&
          thread.observedLineCount <= rejected.lines) {
        continue;
      }
      if (best == null || thread.observedLineCount > best.observedLineCount) {
        best = thread;
      }
    }
    if (best == null) return false;
    final TexthookerTextThread chosen = best;
    final int chosenLines = chosen.observedLineCount;
    final String? replaced = current?.key ?? _selectedTextThreadKey;
    // 接管前是否已有选择：接管失败时据此判断记忆恢复是否还没发生过。
    final bool hadSelection = _selectedTextThreadKey != null;
    final bool memoryAppliedBefore = _textThreadMemoryApplied;
    _textThreadMemoryApplied = true;
    _textThreadAutoSelectInFlight = true;
    final EngineHookGalAudioSource? engine = _engineSource;
    unawaited(
      selectTextThread(chosen.nativeThreadId, threadKey: chosen.key).then((
        bool selected,
      ) {
        _textThreadAutoSelectInFlight = false;
        if (!selected) {
          if (!identical(engine, _engineSource)) return;
          // 接管没成：恢复到发起前的状态，别让一次失败的自动选择堵死记忆恢复；
          // 该线程出新行前不再重试，并立即按当前目录重评一次，让记忆恢复接上。
          _engineExactRejected = (key: chosen.key, lines: chosenLines);
          if (_textThreadUserSelected) return;
          if (!hadSelection) _textThreadMemoryApplied = memoryAppliedBefore;
          _maybeRestoreTextThread();
          return;
        }
        _engineExactRejected = null;
        _record(
          GalHookEventSeverity.info,
          'text',
          'text.thread_engine_exact_selected',
          'Selected the engine exact text thread automatically',
          details: <String, Object?>{
            'threadKey': chosen.key,
            if (replaced != null) 'replacedThreadKey': replaced,
          },
        );
      }),
    );
    return true;
  }

  /// 用户显式选定/取消文本线程后同步持久化（null = 未选择，清掉记忆）。
  void _persistTextThread(TexthookerTextThread? thread) {
    if (!_ensureCaptureMemoryLoaded()) return;
    // 引擎精确线程已登记时选了别的（或清空）= 否决它；选回它 = 撤销否决。
    final bool engineExactPresent = textThreads.any(
      (TexthookerTextThread t) =>
          isEngineExactTextThread(t) &&
          t.nativeThreadId != null &&
          t.nativeThreadId != 0,
    );
    final bool declined =
        engineExactPresent &&
        (thread == null || !isEngineExactTextThread(thread));
    final String? fingerprint = thread == null
        ? null
        : textThreadFingerprint(thread);
    if (fingerprint == null) {
      if (_captureMemory.textThreadFingerprint == null &&
          _captureMemory.engineExactDeclined == declined) {
        return;
      }
      _saveCaptureMemory(
        _captureMemory.copyWith(
          clearTextThread: true,
          engineExactDeclined: declined,
        ),
      );
      return;
    }
    final int? typicalLength = textThreadTypicalLength(thread!);
    if (_captureMemory.textThreadFingerprint == fingerprint &&
        _captureMemory.textThreadTypicalLength == typicalLength &&
        _captureMemory.engineExactDeclined == declined) {
      return;
    }
    _saveCaptureMemory(
      GalCaptureMemory(
        excludedTrackFingerprints: _captureMemory.excludedTrackFingerprints,
        voiceTrackFingerprint: _captureMemory.voiceTrackFingerprint,
        textThreadFingerprint: fingerprint,
        textThreadTypicalLength: typicalLength,
        audioFallbackPolicy: _captureMemory.audioFallbackPolicy,
        textProcess: _captureMemory.textProcess,
        engineExactDeclined: declined,
      ),
    );
  }

  /// 本会话当前生效的文本处理管线（来自每游戏记忆恢复或用户设置）。
  ///
  /// 没存过管线的游戏（以及附着时查不到 exe 路径、没有游戏身份的会话）是
  /// [kGalDefaultTextProcessPipeline]；用户把步骤全关 / 删光后 [_pollHookedText] 走
  /// [GalTextProcessPipeline.isEmpty] 短路，文本一个字符不动。
  GalTextProcessPipeline get textProcessPipeline => _textProcessPipeline;

  /// 设置文本处理管线，并按游戏记住（与选轨 / 选线程同规格）。
  ///
  /// 没有游戏身份（附着时 PID 查不到 exe 路径）时只活在会话内——与
  /// [_persistTextThread] 同口径的「宁可少记，不猜身份」。
  ///
  /// 顺序刻意是「先加载记忆再写内存态」：[_ensureCaptureMemoryLoaded] 自己会把磁盘上
  /// 的管线灌进 [_textProcessPipeline]，反过来写就会被这次惰性加载覆盖掉用户刚设的值。
  Future<void> setTextProcessPipeline(GalTextProcessPipeline pipeline) async {
    // 值没变就不落盘也不通知：可视化界面的拖动重排会连续产生大量中间态，
    // 少了这道短路，每一帧都要往偏好里写一次整份管线。
    if (pipeline == _textProcessPipeline) {
      return;
    }
    final bool persistable = _ensureCaptureMemoryLoaded();
    _textProcessPipeline = pipeline;
    if (persistable) {
      _saveCaptureMemory(_captureMemory.copyWith(textProcess: pipeline));
    }
    notifyListeners();
  }

  /// 对**所选线程的一行**套用用户编排的文本处理管线。
  ///
  /// 返回 null = 管线把整行处理空了（例如正则把整行替换掉），调用方按
  /// 系统 UI 行同样处置：推进 cursor、整行丢弃。
  ///
  /// 空管线（步骤全关 / 删光）在第一行就短路返回原串：这是每条 hook 行都要过的热路径，
  /// 不装配时不允许产生任何额外拷贝或扫描。
  String? _processSelectedThreadText(String text) {
    final GalTextProcessPipeline pipeline = _textProcessPipeline;
    if (pipeline.isEmpty) return text;
    final String processed = pipeline.apply(text);
    return processed.trim().isEmpty ? null : processed;
  }

  /// 记下 [appendLine] 刚返回的行 [lineId] 的文本出自哪份管线输入。
  ///
  /// 必须在 [TexthookerService.appendLine] 返回后立刻调用（读的是它的
  /// `lastAppendTextDonorId` / `lastFoldedLineIds`）：折叠时若胜出的是更长的旧快照，
  /// 字幕显示的就是那条旧行的文本，它的输入也随之沿用，而不是本次的 [rawText]。
  void _recordLineProcessInput(String lineId, String rawText) {
    final String? donorId = _textService.lastAppendTextDonorId;
    final String? input = donorId == null
        ? rawText
        : _lineProcessInputCache[donorId];
    for (final String folded in _textService.lastFoldedLineIds) {
      _lineProcessInputCache.remove(folded);
    }
    if (input == null) {
      _lineProcessInputCache.remove(lineId);
    } else {
      // 重新插入，让它排到最新，_trimCache 从最旧的开始淘汰。
      _lineProcessInputCache.remove(lineId);
      _lineProcessInputCache[lineId] = input;
    }
    _trimCache(_lineProcessInputCache);
  }

  /// 会话结束时复位记忆的会话内状态（持久化真值不动）。
  void _resetCaptureMemorySession() {
    _trackMemoryApplied = false;
    _textThreadMemoryApplied = false;
    _textThreadUserSelected = false;
    _textThreadAutoSelectInFlight = false;
    _engineExactRejected = null;
    _captureMemoryLoaded = false;
    _captureMemoryGameKey = null;
    _captureMemory = const GalCaptureMemory();
    _textProcessPipeline = kGalDefaultTextProcessPipeline;
    _attachedCaptureExecutable = null;
  }

  /// 该台词行到达时刻（hook 侧 `GetTickCount64()` 毫秒域，与语音 clip、窗口录制帧
  /// 同一时钟）。历史行被淘汰或纯 loopback 会话无 hook 时间戳时返回 null。
  int? lineTimestampMs(String lineId) {
    final int? timestamp = _lineTimestampCache[lineId];
    return (timestamp == null || timestamp <= 0) ? null : timestamp;
  }

  /// A Windows in-game popup retains its original event even when the display
  /// row folds a later event. Never read the row's replacement resource or PCM.
  Future<Uint8List?> captureAudioForOccurrence({
    required GalIngameMiningBinding occurrence,
    required String outputExtension,
    GalMiningAudioLimit limit = GalMiningAudioLimit.unlimited,
  }) async {
    bool current() =>
        occurrence.resolve(
          currentSessionStartedAt: _state.sessionStartedAt,
          currentTargetHwnd: _state.boundWindow?.hwnd,
          selectedLines: selectedSessionLines,
        ) !=
        null;
    if (!_isWindows || !current()) return null;
    final TexthookerLineEntry? original = occurrence.boundOccurrence;
    final int? seq = original?.sourceSequence;
    final int? tick = original?.hookTimestampMs;
    if (original == null ||
        seq == null ||
        tick == null ||
        seq <= 0 ||
        tick <= 0) {
      return null;
    }
    final TexthookerLineEntry? row = _textService.entryById(original.id);
    if (row?.sourceSequence == seq) {
      final Uint8List? bytes = await captureAudioBytes(
        lineId: original.id,
        sentence: row!.text,
        outputExtension: outputExtension,
        limit: limit,
      );
      if (!current()) return null;
      if (_textService.entryById(original.id)?.sourceSequence == seq) {
        return bytes;
      }
      // A fold during capture cannot change the popup's event. Discard the
      // mutable row result and resolve only the original event below.
    }
    final EngineHookGalAudioSource? engine = _engineSource;
    if (engine == null) return null;
    final Stopwatch elapsed = Stopwatch()..start();
    while (current() && identical(engine, _engineSource)) {
      final String? resource = engine.findEventOwnedVoiceResourceId(
        tick,
        textEventId: seq,
      );
      if (resource != null) {
        final Uint8List? bytes = await engine.grabPairedVoiceBytes(
          tick,
          textEventId: seq,
          resourceId: resource,
          outputExtension: outputExtension,
          allowLatestSessionFallback: false,
        );
        return current() && identical(engine, _engineSource) ? bytes : null;
      }
      if (!engine.rawVoiceReady || elapsed.elapsed >= _resourceAudioWait) {
        return null;
      }
      final Duration remaining = _resourceAudioWait - elapsed.elapsed;
      await Future<void>.delayed(
        _resourceAudioPollInterval > Duration.zero &&
                _resourceAudioPollInterval < remaining
            ? _resourceAudioPollInterval
            : remaining,
      );
    }
    return null;
  }

  /// [limit] 是本次制卡生效的句子音频长度策略（全局 + 本游戏覆盖，反馈
  /// II3jOBIhT5）：只裁截取出来的 PCM，资源原件与用户裁决不受影响，见
  /// [GalMiningAudioMode]。不带音频（off）由协调器在调用前短路，不会走到这里。
  Future<Uint8List?> captureAudioBytes({
    required String lineId,
    required String sentence,
    required String outputExtension,
    GalMiningAudioLimit limit = GalMiningAudioLimit.unlimited,
  }) async {
    final TexthookerLineEntry? entry = _textService.entryById(lineId);
    if (entry == null ||
        entry.text != sentence ||
        !isLineInCurrentSession(entry)) {
      _markLineAudioMissing(lineId, 'line_context_unavailable');
      return null;
    }
    // 完整句子音频：台词一出就点制卡时，这句语音多半还在播。引擎 PCM 的收敛循环 /
    // loopback 的延迟冻结都还在路上，此刻入队只会把开头那一小截写进卡。这里在队列
    // **之外**等它们收口（在队列里等会自锁：收敛的每次 grab 也排在同一条队列上）。
    final Future<void>? settling = _lineAudioSettleWait(lineId);
    if (settling != null) await settling;
    // 串行化 + 永不毒化（BUG-956）：单次语音采集异常（含事件记录自身抛）不得让后续采集永久挂起。
    return _audioQueue.enqueue<Uint8List?>(
      () => _captureAudioBytesNow(
        lineId: lineId,
        sentence: sentence,
        outputExtension: outputExtension,
        limit: limit,
      ),
      buildFailure: (Object error, StackTrace stack) => null,
      onError: (Object error, StackTrace stack) => _record(
        GalHookEventSeverity.error,
        'card',
        'card.audio_capture_exception',
        'Audio capture job failed',
        details: <String, Object?>{'error': '$error', 'stack': '$stack'},
      ),
    );
  }

  /// 等 [lineId] 这句的语音采集收口（有界）：
  ///  * 引擎 PCM：等在途的 [_settleLineUtterance]（下一句到达 / 6s 收敛上限时结束）；
  ///  * loopback：等延迟冻结定时器到点并把冻结作业排进队列（随后本次采集排在其后，
  ///    串行队列保证顺序）；
  ///  * 资源原件 / 用户裁决 / 历史行：无需等待，立即返回。
  /// 上限之外一律放行——宁可拿到一段偏短的音频，也不能把制卡挂死。
  @visibleForTesting
  Future<void> awaitLineAudioSettledForTest(String lineId) =>
      _lineAudioSettleWait(lineId) ?? Future<void>.value();

  /// 没有任何在途收敛 / 待到点冻结时返回 null：调用方据此保持**同步入队**，不引入
  /// 多余的事件循环间隙（旧契约下采集作业总是先于后续 attach 作业入队）。
  Future<void>? _lineAudioSettleWait(String lineId) {
    if (_isUserAdjudicated(lineId)) return null;
    // BUG-2127 §2.4：game_resource 行到达时资源常比文本晚落盘 → 先标 pending 并排了一个
    // loopback 冻结定时器兜底；随后 _refreshPendingResourceMatches 把行提成 matched、把
    // 源资源 id 固化到本行。制卡时 _captureAudioBytesNow 的资源原件分支
    // （_waitForPairedResourceAudio）会在首轮直接返回整段源 Ogg，那份 loopback 冻结片段
    // 注定被丢弃。此时若还为「冻结快到点」干等，就是让「台词一出就制卡」白等一个用不上的
    // 兜底窗（≤4s+1.5s）。资源已固化到本行即零等待放行。
    if (_resourceIdForLine(lineId) != null) return null;
    final bool settling = _utteranceSettleInFlight.containsKey(lineId);
    bool freezing = false;
    final _LoopbackFreeze? pendingFreeze = _loopbackFreezeTimers[lineId];
    // 续张不等：它的右界是下一句 / 上限，制卡时刻按真实已等待时长收束即可
    // （[_flushLoopbackFreeze]），干等只会白白拖慢制卡。
    if (pendingFreeze != null && !pendingFreeze.extension) {
      final int remainingMs = pendingFreeze.deadline
          .difference(_now())
          .inMilliseconds;
      // 只在窗口「快到点」时才等：默认冻结窗 4s 落在耐心上限之内；被测试或配置拉到
      // 几十秒的窗口不能让制卡跟着干等，仍走原来的提前收束（BUG-1101）。
      freezing = remainingMs <= kGalMiningAudioSettleMaxWait.inMilliseconds;
    }
    if (!settling && !freezing) return null;
    return _awaitLineAudioSettled(lineId);
  }

  Future<void> _awaitLineAudioSettled(String lineId) async {
    final Future<void>? settle = _utteranceSettleInFlight[lineId];
    if (settle != null) {
      // 收敛自己会收口（下一句 / 长句静默 / 上限），这里的超时只是兜底：用收敛
      // 上限而不是 6s——长句在 6s 后仍在变长，此刻放行就是把半句写进卡。
      await settle
          .timeout(
            _utteranceSettleMax + _utteranceSettleInterval * 6,
            onTimeout: () {},
          )
          .catchError((Object _) {});
    }
    final _LoopbackFreeze? pending = _loopbackFreezeTimers[lineId];
    if (pending == null || pending.extension) return;
    final int remainingMs = pending.deadline
        .difference(_now())
        .inMilliseconds
        .clamp(0, 1 << 30);
    if (remainingMs > kGalMiningAudioSettleMaxWait.inMilliseconds) return;
    // **一次 await，不是 100ms 轮询**。轮询是仓库明令禁止的「加延时掩盖时序」形状：
    // 冻结明明已经提前收束了，制卡还要再空等最多 100ms；而且「醒来」这件事挂在
    // 「有没有人记得从 map 里删掉这一项」上，六个移除点漏一个就永久空转到预算耗尽。
    // 定时器与等待点焊成一对（[_LoopbackFreeze]）之后，移除即完成，超时只剩兜底。
    final _LoopbackFreeze? freeze = _loopbackFreezeTimers[lineId];
    if (freeze == null) return;
    await freeze.done.future
        .timeout(Duration(milliseconds: remainingMs + 1500), onTimeout: () {})
        .catchError((Object _) {});
  }

  Future<Uint8List?> _captureAudioBytesNow({
    required String lineId,
    required String sentence,
    required String outputExtension,
    required GalMiningAudioLimit limit,
  }) async {
    final GalAudioSource? source = _audioSource;
    final EngineHookGalAudioSource? engine = _engineSource;
    if (source == null && engine == null) {
      _markLineAudioMissing(lineId, 'audio_source_unavailable');
      return null;
    }
    // 用户裁决优先于一切自动配对：点了浮窗「重播并录音」或为这句选了音轨，都说明
    // 自动结果不对；这里再去等资源配对会把用户选定的那段直接顶掉。两种裁决共用一条
    // 分支，只有 backend 标签不同——它必须如实说明字节到底来自哪条链路。
    final int? overriddenTrack = _lineVoiceSourcePtr[lineId];
    final GalAudioSlice? adjudicated = _isUserAdjudicated(lineId)
        ? _lineVoiceCache[lineId]
        : null;
    if (adjudicated != null && !adjudicated.isEmpty) {
      return _encodeLineSlice(
        lineId: lineId,
        slice: adjudicated,
        backend: overriddenTrack != null ? 'engine_pcm' : 'system_loopback',
        outputExtension: outputExtension,
        fallbackReason: overriddenTrack != null
            ? 'manual_track_override'
            : 'manual_recapture',
      );
    }
    // TyranoScript DOM 语音仲裁已经定论「这句没有语音」（声明了语音缓冲区、这句一条
    // 语音事件都没有、也没有在取的原件）：入库时就把它标成 unavailable、不借时间邻近的
    // native 资源、不录 Loopback（见 [_onTyranoDomFrame]）。制卡取音必须服从同一结论：
    // 以前这里照样空等资源等待窗（默认 1.2s）再走 PCM / Loopback 兜底链，而制卡动图
    // 的采样又要等本句音频有结论才收口——用户看到的就是浮窗「制卡」按钮一直转。
    if (_tyranoDomLineHasNoVoice(lineId)) {
      _record(
        GalHookEventSeverity.info,
        'match',
        'audio.dom_no_voice',
        'TyranoScript DOM voice arbitration reports no voice for this line',
        details: <String, Object?>{'lineId': lineId},
      );
      return null;
    }
    final int timestamp = _lineTimestampCache[lineId] ?? 0;
    if (engine != null && _isWindows) {
      final Uint8List? paired = await _waitForPairedResourceAudio(
        engine,
        lineId: lineId,
        timestamp: timestamp,
        outputExtension: outputExtension,
      );
      if (paired != null && paired.isNotEmpty) {
        _textService.updateLineAudio(
          lineId,
          status: TexthookerLineAudioStatus.encoded,
          // 资源来源可能是 Siglus OVK OGG，也可能是 Unity Addressables WAV；
          // 统一用不泄漏容器格式的名称，避免把 Unity 资源误报成 OGG。
          backend: 'game_resource',
          // PCM 路径在 [_encodeLineSlice] 里按采样数写时长；资源路径拿到的已是
          // 转码后的 ADTS 字节，从帧头读回来。制卡动图要按整句时长抓帧，缺这个
          // 数它只能退回默认 1.25 s。非 ADTS 字节（帧头对不上）读出 null，
          // 按未知处理——本分支被 `_isWindows` 门死，不存在移动端容器。
          durationMs: adtsDurationMs(paired),
        );
        _record(
          GalHookEventSeverity.success,
          'match',
          'audio.paired_voice_encoded',
          'Paired original voice audio encoded for mining',
          details: <String, Object?>{
            'lineId': lineId,
            'chars': sentence.length,
          },
        );
        return paired;
      }
      if (timestamp > 0) {
        _record(
          GalHookEventSeverity.warning,
          'match',
          'audio.paired_voice_not_found',
          'No paired original voice candidate; falling back to PCM',
          details: <String, Object?>{'lineId': lineId},
        );
      }
      if (!_state.audioFallbackPolicy.allowsEnginePcm) {
        _textService.updateLineAudio(
          lineId,
          status: TexthookerLineAudioStatus.missing,
          // BUG-4206 审查：没配上原件就没有 game_resource 来源，backend 只在真拿到
          // 资源时才写（操作目录 / UI 都按它描述「来自游戏资源直提」）。
          fallbackReason: 'paired_voice_not_found_fallback_disabled',
        );
        _record(
          GalHookEventSeverity.warning,
          'match',
          'audio.fallback_disabled',
          'No paired game resource audio and fallback is disabled',
          details: <String, Object?>{'lineId': lineId},
        );
        return null;
      }
    }
    // 干净源策略：会话音源是 Loopback 就说明下面整条兜底链只能取到**整机混音**
    // （资源模式把 `_audioSource` 指向 loopback，降级会话更是如此）。用户已经说了
    // 不要混音，就不能拿一段 BGM 冒充这句的语音——这条兜底链到此为止，卡以「无音频」落地。
    // 判据用音源类型而不是「缓存里有没有东西」：策略中途改时，早先冻结的切片同样
    // 是混音，必须一并失效。用户显式裁决（补录/选轨）走上面的分支，不受此限。
    // 但**报什么**必须按证据来：抑制掉唯一可用音源不等于「这句没配音」，
    // 见 [_classifySuppressedLoopbackMiss]。
    final bool loopbackSourced = source is LoopbackGalAudioSource;
    if (loopbackSourced && !_state.audioFallbackPolicy.allowsLoopback) {
      final String reason = await _classifySuppressedLoopbackMiss(
        lineId: lineId,
        engine: engine,
        timestampMs: timestamp,
      );
      _markLineAudioMissing(lineId, reason);
      _record(
        GalHookEventSeverity.info,
        'match',
        'audio.loopback_suppressed',
        'System loopback audio was suppressed by the clean-source policy',
        details: <String, Object?>{
          'lineId': lineId,
          'policy': _state.audioFallbackPolicy.storageKey,
          'reason': reason,
        },
      );
      return null;
    }
    // BUG-1101：这行的 loopback 冻结可能还在等窗口到点。制卡就是「现在就要这段声音」，
    // 因此提前收束（按真实已等待时长回取），而不是拿一份还没冻的空缓存报 missing。
    await _flushLoopbackFreeze(lineId);
    GalAudioSlice? slice = _lineVoiceCache[lineId];
    // 会话已经选用 Loopback 时，engine 仍需保活来提供文本/资源事件，但它的 PCM
    // 明确没有通过 readiness 门。此时绝不能因为共享内存里残留着可读 clip 就重新
    // 借用 engine PCM；否则会把错误格式/碎片缓存伪装成 system_loopback。
    if (engine != null && identical(source, engine) && timestamp > 0) {
      if (slice == null || slice.isEmpty) {
        slice =
            await engine.grabUtterance(timestamp) ??
            await engine.grabClipNear(timestamp);
      } else {
        // 制卡时刻的封口 grab：收敛在长句静默 [_utteranceSettleQuietStop] 后收手，若这句
        // 在那之后又接着说（长停顿后的后半句），段已经在环里、缓存里却没有。右界照旧
        // 收在下一句（BUG-1109 的不变量），没有下一句时取到 native 前向上限。
        final int? seq = _lineTextEventIdCache[lineId];
        final int? nextTs = seq == null ? null : _nextLineTimestampAfter(seq);
        final GalAudioSlice? latest = await engine.grabUtterance(
          timestamp,
          endTsMs: nextTs,
        );
        if (latest != null && latest.pcm.length > slice.pcm.length) {
          _cacheLineVoiceIfLonger(lineId, latest);
          slice = latest;
        }
      }
    }
    if (slice == null || slice.isEmpty) {
      // 制卡时刻仍两手空空：能给证据就给证据——引擎 PCM 会话下按「该句时刻
      // 是否有候选轨在响」区分无配音与疑似漏抓，别一律顶红标。
      final String reason =
          engine != null && identical(source, engine) && timestamp > 0
          ? await _classifyEnginePcmMiss(engine, timestamp, lineId: lineId)
          : 'line_audio_not_cached';
      _markLineAudioMissing(lineId, reason);
      return null;
    }
    // 长度策略只裁这里——自动截取的 PCM。上面的用户裁决分支与资源原件分支不经过它。
    // 缓存里留的仍是完整切片：工作台试听 / 换策略再制卡都要拿到原始捕获。
    final GalAudioSlice limited = applyGalMiningAudioLimit(slice, limit);
    if (!identical(limited, slice)) {
      _record(
        GalHookEventSeverity.info,
        'encode',
        'audio.mining_length_limited',
        'Captured slice length adjusted by the mining audio length setting',
        details: <String, Object?>{
          'lineId': lineId,
          'mode': limit.mode.wireName,
          'limitMs': limit.limitMs,
          'capturedMs': (slice.pcm.length * 1000) ~/ slice.format.byteRate,
        },
      );
    }
    return _encodeLineSlice(
      lineId: lineId,
      slice: limited,
      backend: identical(source, engine) ? 'engine_pcm' : 'system_loopback',
      outputExtension: outputExtension,
      fallbackReason: timestamp > 0
          ? 'paired_voice_not_found'
          : 'no_engine_timestamp',
      // 用户定了时长（最长 / 固定），这段长度就是他要的，不再按「单句超长」亮黄。
      lengthChosenByUser: limit.limitMs != null,
    );
  }

  /// 超长切片门（纯函数）：一句台词的语音极少超过 [kGalOverlongSliceSuspectMs]。
  /// 超长的多半是「制卡时才收束的 loopback 回取」把几十秒混音整段塞了进来
  /// （[_flushLoopbackFreeze] 的 backMs 上限是环容量 60s）。不丢数据——照样入卡，
  /// 但把 fallbackReason 换成明确的可疑标注让 UI 亮黄，别让一段混着 BGM 的长音频
  /// 顶着正常标签混过去。用户显式裁决（补录/选轨）是有意为之，不二次质疑。
  @visibleForTesting
  static String? sliceFallbackReasonFor({
    required int durationMs,
    required String? fallbackReason,
  }) {
    final bool userAdjudicated =
        fallbackReason == 'manual_recapture' ||
        fallbackReason == 'manual_track_override';
    if (!userAdjudicated && durationMs > kGalOverlongSliceSuspectMs) {
      return kGalOverlongSliceSuspectReason;
    }
    return fallbackReason;
  }

  /// 把一段冻结 PCM 切片转成制卡容器字节，并把该行标成 encoded。
  /// 制卡链路上「有切片了」之后的收尾只有这一份实现（PCM 兜底与手动补录共用）。
  Future<Uint8List?> _encodeLineSlice({
    required String lineId,
    required GalAudioSlice slice,
    required String backend,
    required String outputExtension,
    required String? fallbackReason,
    bool lengthChosenByUser = false,
  }) async {
    final int durationMs = (slice.pcm.length * 1000) ~/ slice.format.byteRate;
    final String? effectiveReason = lengthChosenByUser
        ? fallbackReason
        : sliceFallbackReasonFor(
            durationMs: durationMs,
            fallbackReason: fallbackReason,
          );
    if (effectiveReason != fallbackReason) {
      _record(
        GalHookEventSeverity.warning,
        'encode',
        'audio.slice_overlong',
        'Captured slice is suspiciously long for a single line',
        details: <String, Object?>{'lineId': lineId, 'durationMs': durationMs},
      );
    }
    final Directory jobDirectory = await createScratchTemp(
      'fushi-gal-mining-job-',
    );
    try {
      final Uint8List? encoded = await pcmSliceToAacBytes(
        pcm: slice.pcm,
        format: slice.format,
        tempDir: jobDirectory.path,
        outputExtension: outputExtension,
      );
      if (encoded == null || encoded.isEmpty) {
        _markLineAudioMissing(lineId, 'pcm_encode_failed');
        return null;
      }
      _textService.updateLineAudio(
        lineId,
        status: TexthookerLineAudioStatus.encoded,
        backend: backend,
        durationMs: durationMs,
        fallbackReason: effectiveReason,
      );
      _record(
        GalHookEventSeverity.success,
        'encode',
        'audio.pcm_encoded',
        'PCM fallback audio encoded for mining',
        details: <String, Object?>{'lineId': lineId, 'backend': backend},
      );
      return encoded;
    } finally {
      try {
        await jobDirectory.delete(recursive: true);
      } catch (_) {}
    }
  }

  /// [lineId] 是 DOM 语音仲裁管辖的行，且它的语音组已经定论无语音：一条语音事件
  /// 都没收到、没有在取的原件、也没有已落盘的资源。语音组已被淘汰 / 文档已重载
  /// （找不到组）时不下结论，返回 false，交给原有等待与兜底链。
  bool _tyranoDomLineHasNoVoice(String lineId) {
    if (!_tyranoDomVoiceOwnedLines.contains(lineId)) return false;
    for (final _TyranoDomVoiceGroup group in _tyranoDomVoiceGroups.values) {
      if (group.lineId != lineId) continue;
      return group.events == 0 &&
          group.inFlight == 0 &&
          group.resourceIds.isEmpty;
    }
    return false;
  }

  /// 资源 hook 已就绪时，资源文件仍可能比文本环晚几十到几百毫秒落盘。制卡不能在第一次
  /// 未命中后立刻录 Loopback；先给资源一个短暂、有上限的等待窗口，超时后才走既有降级链。
  Future<Uint8List?> _waitForPairedResourceAudio(
    EngineHookGalAudioSource engine, {
    required String lineId,
    required int timestamp,
    required String outputExtension,
  }) async {
    final Stopwatch elapsed = Stopwatch()..start();
    final int waitUs = _resourceAudioWait.inMicroseconds;
    final int pollUs = _resourceAudioPollInterval.inMicroseconds;
    while (true) {
      final bool eventOnly =
          _textService.entryById(lineId)?.eventOwnedVoice == true ||
          _pendingResourceMatches[lineId]?.eventOwnedOnly == true;
      String? resourceId = _resourceIdForLine(lineId);
      // DOM 语音仲裁：这句的语音由引擎语音缓冲区事件决定，只认已绑定的 DOM 资源。
      final bool domOwned = _tyranoDomVoiceOwnedLines.contains(lineId);
      // BUG-955：mine 阶段解析具体某行，绝不走「最新语音」兜底——历史行时间戳被淘汰后 timestamp=0，
      // 借最新语音会把当前语音错配给旧台词。晚附着 live 行的资源已在捕获期固化到 _resourceIdForLine，
      // 这里只按精确 resourceId / 正时间戳窗口取，取不到就交给下游 PCM/loopback 或明确 missing。
      if (!domOwned) {
        resourceId ??= eventOnly
            ? engine.findEventOwnedVoiceResourceId(
                timestamp,
                textEventId: _lineTextEventIdCache[lineId] ?? 0,
              )
            : engine.findPairedVoiceResourceId(
                timestamp,
                textEventId: _lineTextEventIdCache[lineId],
                allowLatestSessionFallback: false,
              );
      }
      if (resourceId != null && _resourceIdForLine(lineId) == null) {
        _textService.updateLineAudio(
          lineId,
          status: TexthookerLineAudioStatus.matched,
          backend: 'game_resource',
          resourceId: resourceId,
        );
      }
      final Uint8List? bytes = (eventOnly || domOwned) && resourceId == null
          ? null
          : await engine.grabPairedVoiceBytes(
              timestamp,
              outputExtension: outputExtension,
              textEventId: _lineTextEventIdCache[lineId],
              resourceId: resourceId,
              allowLatestSessionFallback: false,
            );
      if (bytes != null && bytes.isNotEmpty) return bytes;
      // DOM 行的原件可能还在取（语音事件已到、asar 读写未完）：与 native 资源同一个等待窗。
      if ((!engine.rawVoiceReady && !domOwned) ||
          waitUs <= 0 ||
          elapsed.elapsedMicroseconds >= waitUs) {
        return null;
      }
      final int remainingUs = waitUs - elapsed.elapsedMicroseconds;
      final int delayUs = pollUs <= 0
          ? remainingUs
          : (pollUs < remainingUs ? pollUs : remainingUs);
      if (delayUs <= 0) return null;
      await Future<void>.delayed(Duration(microseconds: delayUs));
    }
  }

  String? _resourceIdForLine(String lineId) {
    for (final TexthookerLineEntry line in _textService.entries) {
      if (line.id == lineId) return line.audioResourceId;
    }
    return null;
  }

  /// 把 native loopback 策略推给所有活跃引擎，返回**有多少个没确认**。
  ///
  /// 两处根因修复（原实现用 `throw StateError` 表示未确认）：
  ///   (1) 抛出会当场中断循环，后面的引擎连一次 deny 请求都收不到——而 deny 是隐私门，
  ///       漏掉任何一个引擎就意味着那个游戏进程里的 loopback 还在录。所以这里逐个都发，
  ///       单个引擎失败或抛出只累计计数，不打断其余引擎。
  ///   (2) 那个 StateError 被 [SerialJobQueue] 的 buildFailure 吞成 `false`，而调用方
  ///       `.then<void>((bool _) {})` 把它丢掉，于是 fail-closed 契约在用户那边表现为
  ///       fail-open：UI 一声不响，用户以为回环已经关了。计数返回给调用方，由它落进
  ///       可见状态。
  Future<({int unacknowledged, bool superseded})>
  _applyNativeLoopbackPolicyToLiveEngines({
    required GalNativeLoopbackPolicy policy,
    required int sessionGeneration,
    required int policyRevision,
  }) async {
    final Set<EngineHookGalAudioSource> engines =
        HashSet<EngineHookGalAudioSource>.identity();
    final EngineHookGalAudioSource? starting = _startingEngineSource;
    final EngineHookGalAudioSource? active = _engineSource;
    final GalAudioSource? audio = _audioSource;
    if (starting != null) engines.add(starting);
    if (active != null) engines.add(active);
    if (audio is EngineHookGalAudioSource) engines.add(audio);
    int unacknowledged = 0;
    for (final EngineHookGalAudioSource engine in engines) {
      bool applied = false;
      try {
        applied = await engine.requestNativeLoopbackPolicy(policy);
      } on Object {
        applied = false;
      }
      if (sessionGeneration != _operationGeneration ||
          policyRevision != _audioFallbackPolicyRevision) {
        return (unacknowledged: unacknowledged, superseded: true);
      }
      if (!applied) unacknowledged++;
    }
    return (unacknowledged: unacknowledged, superseded: false);
  }

  /// 策略没能全部落地时，必须让用户看见——尤其是 deny：没确认就等于那个游戏进程里的
  /// 回环可能还在录，而 UI 上策略已经显示成「干净源」了。
  void _reportNativeLoopbackPolicyUnacknowledged({
    required GalNativeLoopbackPolicy policy,
    required int unacknowledged,
  }) {
    final String message = policy == GalNativeLoopbackPolicy.deny
        ? 'Process loopback capture could not be confirmed stopped in '
              '$unacknowledged running game(s); restart the game to be sure'
        : 'Process loopback capture could not be re-enabled in '
              '$unacknowledged running game(s)';
    _setState(_state.copyWith(lastError: message));
    _record(
      GalHookEventSeverity.error,
      'audio',
      'audio.native_loopback_policy_unacknowledged',
      message,
      details: <String, Object?>{
        'policy': policy.cliValue,
        'unacknowledged': unacknowledged,
      },
    );
  }

  /// 用户切换降级策略：立即生效 + 按游戏记住。
  ///
  /// “不把 loopback 用于入卡”不够：[GalAudioFallbackPolicy.cleanOnly] /
  /// [GalAudioFallbackPolicy.resourceOnly] 表示进程回环根本不应在录。因此切换
  /// 除了取消待冻结的切片，还会停掉活跃/临时 loopback；切回 [full]
  /// 时只在当前活跃会话确实需要降级源时重启。公开 API 保持同步更新状态，
  /// 实际 stop/start 在专用串行队列里收敛。
  void setAudioFallbackPolicy(GalAudioFallbackPolicy policy) {
    if (_state.audioFallbackPolicy == policy) return;
    _setState(_state.copyWith(audioFallbackPolicy: policy));
    if (!policy.allowsLoopback) _cancelLoopbackFreezes();
    _persistAudioFallbackPolicy(policy);
    _record(
      GalHookEventSeverity.info,
      'audio',
      'audio.fallback_policy_changed',
      'Audio fallback policy changed to ${policy.storageKey}',
      details: <String, Object?>{'policy': policy.storageKey},
    );
    final int revision = ++_audioFallbackPolicyRevision;
    final int sessionGeneration = _operationGeneration;
    _audioFallbackPolicyApply = _audioFallbackPolicyQueue
        .enqueue<bool>(
          () async {
            if (revision != _audioFallbackPolicyRevision ||
                sessionGeneration != _operationGeneration) {
              return true;
            }
            final GalNativeLoopbackPolicy native = policy.allowsLoopback
                ? GalNativeLoopbackPolicy.allow
                : GalNativeLoopbackPolicy.deny;
            final ({int unacknowledged, bool superseded}) result;
            if (policy.allowsLoopback) {
              result = await _applyNativeLoopbackPolicyToLiveEngines(
                policy: native,
                sessionGeneration: sessionGeneration,
                policyRevision: revision,
              );
              await _enableLoopbackForFullPolicy(
                sessionGeneration: sessionGeneration,
                policyRevision: revision,
              );
            } else {
              // Stop host-side process loopback immediately; a starting engine may
              // still need to reach Open before its injected worker can ack deny.
              await _disableLoopbackForCleanPolicy(
                policy: policy,
                sessionGeneration: sessionGeneration,
                policyRevision: revision,
              );
              result = await _applyNativeLoopbackPolicyToLiveEngines(
                policy: native,
                sessionGeneration: sessionGeneration,
                policyRevision: revision,
              );
            }
            if (result.superseded) return true;
            if (result.unacknowledged > 0) {
              _reportNativeLoopbackPolicyUnacknowledged(
                policy: native,
                unacknowledged: result.unacknowledged,
              );
              return false;
            }
            return true;
          },
          buildFailure: (Object error, StackTrace stack) => false,
          onError: (Object error, StackTrace stack) => _record(
            GalHookEventSeverity.error,
            'audio',
            'audio.fallback_policy_apply_failed',
            'Failed to apply the audio fallback policy to the live source',
            details: <String, Object?>{'error': '$error'},
          ),
        )
        .then<void>((bool _) {});
    unawaited(_audioFallbackPolicyApply);
  }

  @visibleForTesting
  Future<void> debugWaitForAudioFallbackPolicy() => _audioFallbackPolicyApply;

  /// 会话启动时把上次为这个游戏选的策略套回来（没有记忆 = 保持 [GalAudioFallbackPolicy.full]）。
  void _restoreAudioFallbackPolicy() {
    if (!_ensureCaptureMemoryLoaded()) return;
    final GalAudioFallbackPolicy remembered =
        _captureMemory.audioFallbackPolicy;
    if (remembered == _state.audioFallbackPolicy) return;
    ++_audioFallbackPolicyRevision;
    _setState(_state.copyWith(audioFallbackPolicy: remembered));
    if (!remembered.allowsLoopback) _cancelLoopbackFreezes();
    _record(
      GalHookEventSeverity.info,
      'audio',
      'audio.fallback_policy_restored',
      'Restored the audio fallback policy remembered for this game',
      details: <String, Object?>{'policy': remembered.storageKey},
    );
  }

  void _persistAudioFallbackPolicy(GalAudioFallbackPolicy policy) {
    if (!_ensureCaptureMemoryLoaded()) return;
    if (_captureMemory.audioFallbackPolicy == policy) return;
    _saveCaptureMemory(_captureMemory.copyWith(audioFallbackPolicy: policy));
  }

  void clearEvents() {
    if (_events.isEmpty) return;
    _events.clear();
    notifyListeners();
  }

  Future<void> close() async {
    ++_operationGeneration;
    await _stopActivityClock();
    _activityPendingChars = 0;
    _activityCharCounter.reset();
    _activityStudyGate.reset();
    _textService.removeListener(_onTextBufferChanged);
    _endpointListenable.removeListener(_onEndpointStatusChanged);
    final ExitFlushCallback? exitFlush = _magpieExitFlush;
    if (exitFlush != null) {
      ExitFlushRegistry.instance.unregister(exitFlush);
      _magpieExitFlush = null;
    }
    final ExitFlushCallback? playFlush = _playTrackerExitFlush;
    if (playFlush != null) {
      ExitFlushRegistry.instance.unregister(playFlush);
      _playTrackerExitFlush = null;
    }
    final ExitFlushCallback? activityFlush = _activityClockExitFlush;
    if (activityFlush != null) {
      ExitFlushRegistry.instance.unregister(activityFlush);
      _activityClockExitFlush = null;
    }
    await _stopPlayTracker();
    await shutdownMagpieUpscaling();
    await shutdownWindowRecording();
    await _stopSources();
    dispose();
  }

  /// 释放会话自持的监听源。放在 [dispose] 而不是 [shutdown] 里：任何直接
  /// dispose 控制器的路径（测试、未来的重建）都不会漏掉退出监视定时器和
  /// [gameExitedCount] 通知器（BUG-4002 移植时补）。
  @override
  void dispose() {
    _endPresence();
    unawaited(_stopTyranoDom(notify: false));
    _gameExitTimer?.cancel();
    _gameExitTimer = null;
    _gameExitedCount.dispose();
    super.dispose();
  }

  /// 注入统计落库用的 DB 惰性解析器（桌面启动流程
  /// [GalHookTextOverlayController.start] 调用一次；首行有归属台词到达时才解析，
  /// App 尚未初始化完则返回 null、字数先攒着）。是首页「游戏」活动的唯一数据来源。
  ///
  /// [calendar] 是段 dateKey 的统计历法（激活配置的偏好，每次派生现取）：与库一起注入，
  /// 没有「只有库句柄、自己去猜日界」的路径。
  void attachActivityDatabase(
    FushiDatabase? Function() resolve, {
    required StatCalendar Function() calendar,
  }) {
    _activityDatabaseResolver = resolve;
    _activityCalendarResolver = calendar;
  }

  /// 注入窗口超分编排器（桌面启动流程 [GalHookTextOverlayController.start] 调用一次）。
  ///
  /// 不注入 = 完全没有超分，会话逻辑不受任何影响。
  void attachMagpieUpscaling(MagpieUpscalingService service) {
    _magpieUpscaling = service;
    // **注入即登记退出清理**：桌面点 X 走 `exit(0)`，没有任何 dispose / close 会帮我们
    // 收。登记点必须就在这里而不是调用方，否则「以后谁再注入一次」就又会漏掉。
    _magpieExitFlush ??= ExitFlushRegistry.instance.register(
      shutdownMagpieUpscaling,
    );
  }

  /// 窗口超分编排器（UI 订阅它显示超分状态）。未注入 / 非 Windows 时为 null，
  /// 调用方据此整行不显示。
  MagpieUpscalingService? get magpieUpscaling => _magpieUpscaling;

  /// 当前游玩计时器（单测断言接线/生命周期用）。
  @visibleForTesting
  GalgamePlayTracker? get playTracker => _playTracker;

  /// 串流宿主报告「本会话的游戏窗口正被串流到已连上的接收端」。
  ///
  /// 游玩计时默认只认主机前台是游戏；串流时玩家在接收端（iPad / 手机），主机上的
  /// 游戏窗口按设计留在后台，不转告这一位整场串流就累计 0 秒、被门槛丢弃，统计里
  /// 只剩字数没有时长（BUG-3616）。在场期间计时器与前台同等计时（取或，不双计）。
  ///
  /// 唯一写入方是 `FushiSyncServerController`（串流连上 / 断开 / 停止时同步）；
  /// 值跨计时器保留，之后（重新）启动的计时器起步即带上。
  void setRemotePlayPresence(bool present) {
    if (_remotePlayPresent == present) return;
    _remotePlayPresent = present;
    _playTracker?.remotePresent = present;
  }

  /// [setRemotePlayPresence] 的当前值（单测断言接线用）。
  @visibleForTesting
  bool get remotePlayPresent => _remotePlayPresent;

  /// 解析一次捕获会话的库内身份。**launch 与 attach 的唯一身份来源**（BUG-1892）。
  ///
  /// [gameId] / [gameTitle] 是库页启动时上层已经握着的身份，直接采信；缺席时才反查。
  /// exe 全路径优先取 [executablePath]（launch 自带），没有就由 [pid] 查——这正是
  /// attach 唯一的抓手（`QueryFullProcessImageNameW`）。反查本身走与库页启动同一个
  /// 纯函数 [findGalgameByExePath]，两条路径不可能给出不同答案。
  ///
  /// 反查不到（游戏不在库里 / DB 还没接上 / 进程查不到路径）时返回 gameId 为 null 的
  /// 身份，调用方据此不落游玩账——这是**唯一**的降级，且不吞掉任何本可解析的情况：
  /// 只要 exe 路径查得到且它在库里，attach 与 launch 拿到的就是同一个 `galgames.id`。
  Future<GalHookSessionIdentity> _resolveSessionIdentity({
    required String fallbackTitle,
    String? gameId,
    String? gameTitle,
    String? executablePath,
    int? pid,
  }) async {
    String? exePath = executablePath?.trim();
    if (exePath != null && exePath.isEmpty) exePath = null;
    // attach 唯一的抓手：上层没给 exe 路径时由 PID 反查（生产走
    // QueryFullProcessImageNameW，见 [_targetImagePathProbe]）。launch 自带路径，
    // 走不到这一步；两条路径此后共用完全相同的库内反查。
    if (exePath == null && pid != null) {
      final String? probed = _targetImagePathProbe(pid)?.trim();
      if (probed != null && probed.isNotEmpty) exePath = probed;
    }
    final GalgameEntry? known = exePath == null
        ? null
        : await _lookupGalgame(exePath);
    final String explicitId = gameId?.trim() ?? '';
    final String resolvedId = explicitId.isNotEmpty
        ? explicitId
        : (known?.id ?? '');
    String title = gameTitle?.trim() ?? '';
    if (title.isEmpty) title = known?.displayName.trim() ?? '';
    if (title.isEmpty) title = fallbackTitle.trim();
    return GalHookSessionIdentity(
      gameId: resolvedId.isEmpty ? null : resolvedId,
      title: title,
      executablePath: exePath,
    );
  }

  /// exe 路径 → 库内条目：读已接上的 DB 全表（`galgames` 是用户手工维护的小表，
  /// 库页本身也是一次批量取全量）再走**与库页启动同一个**纯函数判归属。
  /// DB 未接上（App 没初始化完 / 测试替身无 DB）或查询失败时返回 null。
  Future<GalgameEntry?> _lookupGalgame(String exePath) async {
    final FushiDatabase? database = _activityDatabaseResolver?.call();
    if (database == null) return null;
    try {
      final List<GalgameRow> rows = await database.getAllGalgames();
      return findGalgameByExePath(<GalgameEntry>[
        for (final GalgameRow row in rows) galgameEntryFromRow(row),
      ], exePath);
    } on Object {
      return null;
    }
  }

  /// 会话开始后接线游玩计时（P4 B1 接线；BUG-1892 起 attach 与 launch 共用）。
  ///
  /// 只有解析出库内身份才计时：不在库里的进程没有 `galgames.id`，
  /// `galgame_sessions.gameId` 无处指向（FK 到 [Galgames]），刻意不落账。
  /// [mainPid] 未知时喂 0：状态机对死 PID 连续判活失败后会按游戏目录重扫候选组，
  /// 前台逃逸检测也会当场收编真实进程，不丢账。
  void _startPlayTracker({
    required int generation,
    required GalHookSessionIdentity identity,
    required int? mainPid,
  }) {
    final String? gameId = identity.gameId;
    final String? executablePath = identity.executablePath;
    if (!identity.canTrackPlaytime ||
        gameId == null ||
        executablePath == null) {
      return;
    }
    // 换代守卫：本次会话已被更新的操作取代时不得再起计时器——新操作入口的
    // [_stopPlayTracker] 已经跑过，这里再起就是无人回收的泄漏。
    if (generation != _operationGeneration) return;
    final GalgamePlayTracker tracker = _playTrackerFactory(
      gameId: gameId,
      gameDirectory: File(executablePath).parent.path,
      onSessionEnded: _makePlaySessionSink(
        gameId: gameId,
        title: identity.title,
      ),
    );
    _playTracker = tracker;
    _activitySkippedMs = 0;
    tracker.remotePresent = _remotePlayPresent;
    tracker.start(mainPid: mainPid ?? 0);
    // 桌面点 X 走 `exit(0)` 快杀，[close] 不会被调用；与超分同款，登记退出 flush
    // 把结算写穿再放进程死（登记点就在启动处，换人再启动也不会漏）。
    _playTrackerExitFlush ??= ExitFlushRegistry.instance.register(
      _stopPlayTracker,
    );
  }

  /// 停止游玩计时并等待结算落库完成。幂等；无在跑计时器时是空操作。
  Future<void> _stopPlayTracker() async {
    final GalgamePlayTracker? tracker = _playTracker;
    if (tracker == null) return;
    _playTracker = null;
    await tracker.stop();
  }

  /// 一段游玩会话的结算落库：`galgame_sessions` 事实行 + 一条带时长的 game 活动行。
  ///
  /// 时长与字符数是**互补的两条写入**（契约 §3.1）：hook 文本路径只写 `charsDelta`
  /// （durationMs 恒 null），这里只写 `durationMs`（charsDelta 刻意不传）——
  /// 统计事实面（`loadStatFacts`）的游戏日面才不会把同一次游玩计两遍。
  /// `galgame_sessions` 刻意无统计投影，读取端一律现算 GROUP BY（表注释）。
  GalgamePlaySessionSink _makePlaySessionSink({
    required String gameId,
    required String title,
  }) {
    return (GalgamePlaySessionResult result) async {
      final FushiDatabase? database = _activityDatabaseResolver?.call();
      if (database == null) return;
      try {
        // 快进 / 跳过流的停留不算游玩（阅读）时长：字数已经撤回，时长也扣掉，阅读
        // 速度（字 / 时）才不被这两头一起扭曲（反馈 LUgHjyc8By）。
        final int skippedSeconds = _activitySkippedMs ~/ 1000;
        _activitySkippedMs = 0;
        final int durationSeconds = result.durationSeconds > skippedSeconds
            ? result.durationSeconds - skippedSeconds
            : 0;
        if (skippedSeconds > 0) {
          studyDiag(
            'galgame',
            'play session ${result.durationSeconds}s - skipped ${skippedSeconds}s',
          );
        }
        if (durationSeconds <= 0) return;
        // 日键由 DB 层按结束时刻派生（统计日，与 hook 字数段同一语义，BUG-5700）。
        await database.insertGalgameSession(
          gameId: result.gameId,
          startMs: result.startMs,
          endMs: result.endMs,
          durationSeconds: durationSeconds,
        );
        // v92：时长只落 galgame_sessions 这一张事实表；首页活动流 / 热力图从它
        // 派生，不再另写 activity 行（那是第二本账）。
      } catch (error, stack) {
        // 会话在游戏退出瞬间结算，游戏可能已被用户从库里删除（FK cascade 把
        // galgame_sessions 一并清了，这条账本来就该消失）——落库失败降级为
        // 结构化警告，不打断退出/换游戏路径。
        _record(
          GalHookEventSeverity.warning,
          'activity',
          'activity.session_write_failed',
          'Failed to persist a play session',
          details: <String, Object?>{'error': '$error', 'stack': '$stack'},
          notify: false,
        );
      }
    };
  }

  /// 开始一段游戏活动记账：先把上一段残留 flush（防上次异常未落），再复位累计器并
  /// 绑定本会话的游戏标题/稳定 id。会话开始（attach / launch）时调用。
  void _beginActivitySession({required String title, String? mediaKey}) {
    // 上一局的字数时钟先停表落库（stop 在首个 await 之前就清引用，新旧不串）。
    unawaited(_stopActivityClock());
    // 捕获记忆按**游戏身份**锚定，所以新会话必须重新加载：只在 [stopCapture] 里重置
    // 是漏的——用户不点「停止监听」直接从库里启动下一个游戏时，`_captureMemoryLoaded`
    // 还是 true，上一个游戏的排除集/语音轨/降级策略会原样套到新游戏上，而用户在新
    // 游戏里做的选择又会被写回**上一个游戏**的 key（`_captureMemoryGameKey` 没换）。
    _resetCaptureMemorySession();
    _activityCharCounter.reset();
    _activityStudyGate.reset();
    _activityPendingChars = 0;
    _engineTextCounted = false;
    final String trimmed = title.trim();
    _activityGameTitle = trimmed.isEmpty ? null : trimmed;
    _activityGameKey = mediaKey == null || mediaKey.isEmpty ? null : mediaKey;
    _ensureActivityClock();
    _beginPresence();
  }

  /// 开一段游戏动态：换游戏 / 新会话时把上一段清掉，按 `galgames.id` 从库里读回条目
  /// （成人向标记要合并刮削源才准，见 [galgameEntryFromRow]）后再报。读不到条目
  /// （不在库 / DB 未接上）就不报——判不了成人向宁可不发。只上报，不碰任何 hook 行为。
  void _beginPresence() {
    final String? gameId = _activityGameKey;
    final PresenceSlot slot = _presence ??= _presenceHub.open();
    slot.update(null);
    if (gameId == null) return;
    unawaited(_resolvePresence(slot, gameId, startedAt: _now()));
  }

  Future<void> _resolvePresence(
    PresenceSlot slot,
    String gameId, {
    required DateTime startedAt,
  }) async {
    final FushiDatabase? database = _activityDatabaseResolver?.call();
    if (database == null) return;
    final GalgameEntry entry;
    final List<GalgameSourceRow> sources;
    try {
      final GalgameRow? row = await database.getGalgame(gameId);
      if (row == null) return;
      sources = await database.getGalgameSources(gameId);
      entry = galgameEntryFromRow(row, sources: sources);
    } on Object {
      return;
    }
    // 读库期间换了游戏 / 停了会话：这段结果作废。
    if (slot.isClosed || _activityGameKey != gameId) return;
    slot.update(
      galgamePresenceActivity(
        entry,
        startedAt: startedAt,
        pageUrl: galgamePresencePageUrl(entry, sources),
      ),
    );
  }

  void _endPresence() {
    _presence?.close();
    _presence = null;
  }

  /// 本会话的字数时钟；有归属身份且 DB 已接上时才建（并起表），否则 null。
  ///
  /// 建起来时把 [_activityPendingChars]（DB 接上之前攒的字数）一次补记。
  StudyClock? _ensureActivityClock() {
    final StudyClock? existing = _activityClock;
    if (existing != null) return existing;
    final String? title = _activityGameTitle;
    final String? mediaKey = _activityGameKey;
    if (title == null || mediaKey == null) return null;
    final FushiDatabase? database = _activityDatabaseResolver?.call();
    final StatCalendar Function()? calendar = _activityCalendarResolver;
    if (database == null || calendar == null) return null;
    final StudyClock clock = StudyClock(
      database: database,
      calendar: calendar,
      mediaKind: kActivityMediaGame,
      mediaKey: mediaKey,
      title: title,
      accrual: StudyAccrual.explicit,
      tick: kGalActivityClockTick,
      now: _now,
      onWriteError: (Object error, StackTrace stack) => _record(
        GalHookEventSeverity.warning,
        'activity',
        'activity.write_failed',
        'Failed to persist hook text chars',
        details: <String, Object?>{'error': '$error', 'stack': '$stack'},
        notify: false,
      ),
    )..start();
    _activityClock = clock;
    final int pending = _activityPendingChars;
    _activityPendingChars = 0;
    if (pending > 0) {
      clock.addChars(pending);
      _scheduleActivityFlush(clock);
    }
    _activityClockExitFlush ??= ExitFlushRegistry.instance.register(
      _stopActivityClock,
    );
    return clock;
  }

  /// 停表并等最后一笔写完成。幂等；同步段（清引用 / 取消去抖）在首个 await 之前，
  /// 并发的第二次调用看到的是已清空的状态。
  Future<void> _stopActivityClock() async {
    _activityFlushTimer?.cancel();
    _activityFlushTimer = null;
    final StudyClock? clock = _activityClock;
    _activityClock = null;
    if (clock == null) return;
    await clock.stop();
  }

  /// 去抖后把当前段写穿；期间换了时钟（换游戏 / 停止监听）就作废。
  void _scheduleActivityFlush(StudyClock clock) {
    _activityFlushTimer?.cancel();
    _activityFlushTimer = Timer(_activityFlushDebounce, () {
      _activityFlushTimer = null;
      if (!identical(_activityClock, clock)) return;
      unawaited(clock.flushNow());
    });
  }

  /// 记一行 hook 文本的字数到本会话的字数时钟。仅在已开始游戏活动会话
  /// （[_activityGameTitle] 非空）时记账——纯 WebSocket/剪贴板文本流没有绑定游戏
  /// 进程、无可归属标题，不计入「游戏」活动。
  ///
  /// 字数走 [_activityCharCounter] 统一口径（BUG-1085：裸 `text.length` 把标点、
  /// 相邻重发、打字机递增、外部工具双通道全算成字数，统计虚高）。
  /// 引擎 hook 路径：上游折叠已经给出增量，字数走 [GalgameLineCharCounter.countDelta]
  /// （不再二次去重）。
  ///
  /// 计 0 的行（重发 / 纯标点）仍要调用：单计数源门（[_engineTextCounted]）要靠它
  /// 置位，外部通道的同句才不会补计。
  void _recordEngineDelta(
    String delta, {
    required TexthookerLineEntry entry,
    required int atMs,
  }) => _recordActivity(
    _activityCharCounter.countDelta(delta),
    fromEngineHook: true,
    lineId: entry.id,
    lineText: entry.text,
    atMs: atMs,
  );

  /// WS / 剪贴板路径：整行进来，去重与打字机增量仍由 [GalgameLineCharCounter] 负责
  /// ——那边没有上游折叠，这是唯一一份。
  void _recordExternalLine(TexthookerLineEntry entry) => _recordActivity(
    _activityCharCounter.countLine(entry.text),
    fromEngineHook: false,
    // 外部通道没有上游折叠：同一句的打字机续写由门按前缀判，不认行 id。
    lineId: null,
    lineText: entry.text,
    atMs: entry.receivedAt.millisecondsSinceEpoch,
  );

  void _recordActivity(
    int chars, {
    required bool fromEngineHook,
    required String? lineId,
    required String lineText,
    required int atMs,
  }) {
    if (_activityGameTitle == null) return;
    if (fromEngineHook) {
      _engineTextCounted = true;
    } else if (_engineTextCounted) {
      return; // 引擎 hook 是本会话计数源，外部通道的同句不再计（防双计）。
    }
    // 计 0 的行也要过门：行边界与到达时刻是快进判据的输入，重发 / 纯标点行同样
    // 「离开」了上一行。
    final GalgameLineStudyDecision decision = _activityStudyGate.admit(
      lineId: lineId,
      lineText: lineText,
      chars: chars,
      atMs: atMs,
    );
    if (decision.isNoop) return;
    _activitySkippedMs += decision.skippedDwellMs;
    if (decision.retractedLines > 0 || decision.retract > 0) {
      studyDiag(
        'galgame',
        decision.retractedLines > 0
            ? 'skip burst: ${decision.retractedLines} lines '
                  '-${decision.retract}c ${decision.skippedDwellMs}ms'
            : 'duplicate line -${decision.retract}c',
      );
    }
    final StudyClock? clock = _ensureActivityClock();
    if (clock == null) {
      // 有归属但 DB 还没接上：先攒着，时钟建起来时一次补记。无稳定身份（不在游戏
      // 库）的文本流没有可归属的 media_key，不计——统计永不按 title 认身份。
      if (_activityGameKey != null) {
        final int next =
            _activityPendingChars + decision.credit - decision.retract;
        _activityPendingChars = next > 0 ? next : 0;
      }
      return;
    }
    if (decision.retract > 0) clock.retractChars(decision.retract);
    if (decision.credit > 0) clock.addChars(decision.credit);
    _scheduleActivityFlush(clock);
  }

  /// 可执行文件路径 → 展示用游戏名：取文件名去扩展名（跨平台按 `/` 或 `\` 切分）。
  String _displayNameForExecutable(String path) {
    final String name = path.split(RegExp(r'[\\/]')).last;
    final int dot = name.lastIndexOf('.');
    return dot > 0 ? name.substring(0, dot) : name;
  }

  void _activateEngine(
    EngineHookGalAudioSource engine,
    PcmFormat format, {
    int? gamePid,
  }) {
    _audioSource = engine;
    _startEngineTextPolling(engine);
    _setState(
      _state.copyWith(
        phase: GalHookSessionPhase.waitingSignals,
        audioBackend: GalHookAudioBackend.enginePcm,
        audioFormat: format,
        gamePid: gamePid,
        clearFallbackReason: true,
        clearLastError: true,
      ),
    );
    // BUG-2131：这条事件此前**只由音频侧决定**（调用方判据是 `format != null`），
    // 于是「音频 hook 全好、LunaHook 文本 hook 一次都没装」的会话照样打出 success 级
    // 「Engine hook and IPC are ready」。真机 WoH 正是如此：26 条音轨、game_resource
    // 就绪，而 lines=0、phase 永远停在 waitingSignals。同一个函数体一边把 phase 写成
    // 「还在等信号」、一边宣布 ready，正是 SOP 禁止的「用前一阶段推断后一阶段」。
    //
    // 控制流刻意不动（文本或 PCM 晚到是常态，由 _refreshReadinessThrottled 负责升格）；
    // 改的只是「怎么说」：按文本侧事实拆成两条互斥事件，并且无论哪支都带上
    // textHookReady，让事件自解释。
    final bool textReady = engine.textHookReady;
    _record(
      textReady ? GalHookEventSeverity.success : GalHookEventSeverity.warning,
      'inject',
      textReady ? 'engine.hook_ready' : 'engine.audio_hook_ready_text_missing',
      textReady
          ? 'Engine hook and IPC are ready; waiting for text signals'
          : 'Engine audio hook and IPC are ready, but the text hook is NOT '
                'installed; no lines will arrive until it is',
      details: <String, Object?>{
        'pid': gamePid,
        'sampleRate': format.sampleRate,
        'channels': format.channels,
        'textHookReady': textReady,
      },
    );
    _syncTrackAutoRefresh();
  }

  /// 启动 process loopback 的唯一入口。策略在 `start` 前后各检一次：
  /// MethodChannel/native 启动是异步的，用户可能在 await 期间切到 cleanOnly，
  /// 旧启动完成后必须当场 stop，不得在新策略下“复活”。会话代次同理。
  Future<(LoopbackGalAudioSource, PcmFormat)?> _startLoopbackIfAllowed({
    required int sessionGeneration,
    required int policyRevision,
  }) async {
    if (sessionGeneration != _operationGeneration ||
        policyRevision != _audioFallbackPolicyRevision ||
        !_state.audioFallbackPolicy.allowsLoopback) {
      return null;
    }
    final LoopbackGalAudioSource loopback = _loopbackSourceFactory();
    final PcmFormat? format = await loopback.start();
    if (format == null ||
        sessionGeneration != _operationGeneration ||
        policyRevision != _audioFallbackPolicyRevision ||
        !_state.audioFallbackPolicy.allowsLoopback) {
      await loopback.stop();
      return null;
    }
    return (loopback, format);
  }

  Future<void> _disableLoopbackForCleanPolicy({
    required GalAudioFallbackPolicy policy,
    required int sessionGeneration,
    required int policyRevision,
  }) async {
    // 补录可能持有一只不在 _audioSource 里的临时 loopback，必须一起停。
    await finishLineRecapture(discard: true);
    if (sessionGeneration != _operationGeneration ||
        policyRevision != _audioFallbackPolicyRevision ||
        _state.audioFallbackPolicy != policy) {
      return;
    }
    final GalAudioSource? previous = _audioSource;
    if (previous is! LoopbackGalAudioSource) return;
    _audioSource = null;
    await previous.stop();
    if (sessionGeneration != _operationGeneration ||
        policyRevision != _audioFallbackPolicyRevision ||
        _state.audioFallbackPolicy != policy) {
      return;
    }

    final EngineHookGalAudioSource? engine = _engineSource;
    final bool resourcePrimary =
        engine != null &&
        (_state.audioBackend == GalHookAudioBackend.gameResource ||
            engine.rawVoiceReady);
    final PcmFormat? cleanPcm = engine != null && policy.allowsEnginePcm
        ? engine.readyPcmFormat
        : null;
    if (resourcePrimary) {
      _audioSource = engine;
      _setState(
        _state.copyWith(
          phase: _state.textSignalReceived
              ? GalHookSessionPhase.running
              : GalHookSessionPhase.waitingSignals,
          audioBackend: GalHookAudioBackend.gameResource,
          clearAudioFormat: true,
        ),
      );
    } else if (engine != null && cleanPcm != null) {
      _audioSource = engine;
      _setState(
        _state.copyWith(
          phase: _state.textSignalReceived
              ? GalHookSessionPhase.running
              : GalHookSessionPhase.waitingSignals,
          audioBackend: GalHookAudioBackend.enginePcm,
          audioFormat: cleanPcm,
        ),
      );
    } else {
      _setState(
        _state.copyWith(
          phase: GalHookSessionPhase.degraded,
          audioBackend: GalHookAudioBackend.none,
          clearAudioFormat: true,
        ),
      );
    }
    _record(
      GalHookEventSeverity.info,
      'audio',
      'audio.loopback_stopped_by_policy',
      'System loopback capture stopped because the fallback policy disallows '
          'mixed audio',
      details: <String, Object?>{'policy': policy.storageKey},
    );
    _syncTrackAutoRefresh();
  }

  Future<void> _enableLoopbackForFullPolicy({
    required int sessionGeneration,
    required int policyRevision,
  }) async {
    if (sessionGeneration != _operationGeneration ||
        policyRevision != _audioFallbackPolicyRevision ||
        !_state.audioFallbackPolicy.allowsLoopback ||
        _audioSource is LoopbackGalAudioSource) {
      return;
    }
    // 会话还在解析/注入时由后续 _activate* 决定来源；空闲/结束态更不得
    // 因为改了一个设置就单独拉起 WASAPI。
    if (_state.phase == GalHookSessionPhase.idle ||
        _state.phase == GalHookSessionPhase.resolving ||
        _state.phase == GalHookSessionPhase.launching ||
        _state.phase == GalHookSessionPhase.attaching ||
        _state.phase == GalHookSessionPhase.injecting ||
        _state.phase == GalHookSessionPhase.stopping ||
        _state.phase == GalHookSessionPhase.error) {
      return;
    }
    final EngineHookGalAudioSource? engine = _engineSource;
    final bool resourcePrimary =
        engine != null &&
        (_state.audioBackend == GalHookAudioBackend.gameResource ||
            engine.rawVoiceReady);
    final bool enginePcmPrimary =
        engine != null &&
        identical(_audioSource, engine) &&
        _state.audioBackend == GalHookAudioBackend.enginePcm;
    final bool textOnlyNeedsFallback =
        engine != null &&
        !resourcePrimary &&
        !enginePcmPrimary &&
        engine.readyPcmFormat == null;
    final bool engineMissingNeedsFallback =
        engine == null &&
        _state.phase == GalHookSessionPhase.degraded &&
        _state.audioBackend == GalHookAudioBackend.none;
    if (!resourcePrimary &&
        !textOnlyNeedsFallback &&
        !engineMissingNeedsFallback) {
      return;
    }
    final GalAudioSource? previous = _audioSource;
    final (LoopbackGalAudioSource, PcmFormat)? started =
        await _startLoopbackIfAllowed(
          sessionGeneration: sessionGeneration,
          policyRevision: policyRevision,
        );
    if (started == null) return;
    if (!identical(_audioSource, previous)) {
      await started.$1.stop();
      return;
    }
    _audioSource = started.$1;
    if (resourcePrimary) {
      _setState(
        _state.copyWith(
          audioBackend: GalHookAudioBackend.gameResource,
          clearAudioFormat: true,
        ),
      );
    } else {
      _setState(
        _state.copyWith(
          phase: GalHookSessionPhase.degraded,
          audioBackend: GalHookAudioBackend.systemLoopback,
          audioFormat: started.$2,
        ),
      );
    }
    _record(
      GalHookEventSeverity.warning,
      'audio',
      'audio.loopback_started_by_policy',
      'System loopback capture started because the full fallback policy is '
          'active',
      details: <String, Object?>{
        'sampleRate': started.$2.sampleRate,
        'channels': started.$2.channels,
      },
    );
    _syncTrackAutoRefresh();
  }

  /// 原始游戏资源音频是首选，系统回环只作为某句没有资源文件时的兜底。资源 hook 本身
  /// 不提供 PCM 环，因此两条来源必须同时保活：[_engineSource] 负责文本/资源配对，
  /// [_audioSource] 优先持回环（启动失败则保留 engine 空 PCM 源，资源制卡仍可继续）。
  Future<void> _activateResourceWithLoopback(
    int generation,
    EngineHookGalAudioSource engine, {
    int? gamePid,
  }) async {
    final int policyRevision = _audioFallbackPolicyRevision;
    final (LoopbackGalAudioSource, PcmFormat)? started =
        await _startLoopbackIfAllowed(
          sessionGeneration: generation,
          policyRevision: policyRevision,
        );
    if (generation != _operationGeneration) {
      await started?.$1.stop();
      await _stopEngine(engine);
      return;
    }
    _audioSource = started?.$1 ?? engine;
    _startEngineTextPolling(engine);
    _setState(
      _state.copyWith(
        phase: GalHookSessionPhase.waitingSignals,
        audioBackend: GalHookAudioBackend.gameResource,
        clearAudioFormat: true,
        gamePid: gamePid,
        clearFallbackReason: true,
        clearLastError: true,
      ),
    );
    _record(
      GalHookEventSeverity.success,
      'audio',
      'audio.game_resource_ready',
      'Game resource audio is primary; system loopback is fallback only',
      details: <String, Object?>{
        'pid': gamePid,
        'loopbackAvailable': started != null,
      },
    );
    _syncTrackAutoRefresh();
  }

  /// 保留已就绪的引擎文本 helper，同时以系统 Loopback 作为独立音频源。
  ///
  /// Unity/IL2CPP 游戏可能让 Luna 文本 hook 正常工作，却不经过当前 XAudio2/
  /// DirectSound PCM 钩子。文本与音频是两项独立能力，不能因为引擎 PCM 缺失就关闭
  /// helper、退化成“只有混音但没有台词”。
  ///
  /// BUG-1100：本状态是**临时**的。走到这里最常见的原因不是「这个引擎没有 PCM」，而是
  /// 「游戏刚启动、一句语音都还没播过」——共享内存里当然没有格式。`engine_pcm_unavailable`
  /// 因此只是当前事实，不是终局判决：[_refreshReadinessThrottled] 会持续复查
  /// [EngineHookGalAudioSource.readyPcmFormat]，首句语音出现即 [_promoteLateEnginePcm]。
  Future<bool> _activateTextWithLoopback(
    int generation,
    EngineHookGalAudioSource engine, {
    int? gamePid,
  }) async {
    final int policyRevision = _audioFallbackPolicyRevision;
    final (LoopbackGalAudioSource, PcmFormat)? started =
        await _startLoopbackIfAllowed(
          sessionGeneration: generation,
          policyRevision: policyRevision,
        );
    if (generation != _operationGeneration) {
      await started?.$1.stop();
      await _stopEngine(engine);
      return false;
    }
    final PcmFormat? format = started?.$2;
    final bool loopbackDisabled = !_state.audioFallbackPolicy.allowsLoopback;
    _audioSource = started?.$1;
    _startEngineTextPolling(engine);
    _setState(
      _state.copyWith(
        phase: GalHookSessionPhase.degraded,
        audioBackend: format == null
            ? GalHookAudioBackend.none
            : GalHookAudioBackend.systemLoopback,
        audioFormat: format,
        clearAudioFormat: format == null,
        gamePid: gamePid,
        fallbackReason: format != null
            ? 'engine_pcm_unavailable'
            : loopbackDisabled
            ? 'engine_pcm_unavailable_fallback_disabled'
            : 'all_audio_sources_failed',
        // 文本 hook 已就绪 = 注入这条链是通的：不能把上一次注入失败的原因留在状态里，
        // 否则 UI 会一直显示「需要管理员权限」之类早已不成立的处置。
        injectorFailure: GalHookInjectorFailure.none,
        lastError: format == null && !loopbackDisabled
            ? 'Text hook is ready, but no audio capture source could be started'
            : null,
        clearLastError: format != null || loopbackDisabled,
      ),
    );
    _record(
      GalHookEventSeverity.success,
      'text',
      'engine.text_hook_ready',
      'Engine text hook is ready',
      details: <String, Object?>{'pid': gamePid, 'audioMode': 'text_only'},
    );
    _record(
      format == null && !loopbackDisabled
          ? GalHookEventSeverity.error
          : loopbackDisabled
          ? GalHookEventSeverity.info
          : GalHookEventSeverity.warning,
      'audio',
      format != null
          ? 'audio.hybrid_loopback_active'
          : loopbackDisabled
          ? 'audio.loopback_suppressed_by_policy'
          : 'audio.all_sources_failed',
      format != null
          ? 'Text hook is active with system loopback audio'
          : loopbackDisabled
          ? 'Text hook is active; system loopback is disabled by policy'
          : 'Text capture is active, but no audio source is available',
      details: <String, Object?>{
        if (format != null) 'sampleRate': format.sampleRate,
        if (format != null) 'channels': format.channels,
        if (loopbackDisabled) 'policy': _state.audioFallbackPolicy.storageKey,
      },
    );
    _syncTrackAutoRefresh();
    return true;
  }

  void _startEngineTextPolling(EngineHookGalAudioSource engine) {
    _clearStartingEngine(engine);
    _engineSource = engine;
    _pollGeneration++;
    _lastTextSeq = 0;
    _historyRecoveryCeiling = 0;
    _pollInFlight = false;
    _lastReadinessRefreshAt = null;
    _lineVoiceCache.clear();
    _foldedLineRedirect.clear();
    _manualRecaptureLines.clear();
    _lineVoiceSourcePtr.clear();
    _lineTimestampCache.clear();
    _lineTextEventIdCache.clear();
    _lineProcessInputCache.clear();
    _loopbackCacheInFlight.clear();
    _cancelLoopbackFreezes();
    _pendingResourceMatches.clear();
    unawaited(engine.pruneVoiceDump());
    _textPollTimer?.cancel();
    _textPollTimer = Timer.periodic(
      _textPollInterval,
      (_) => unawaited(_pollHookedText()),
    );
  }

  /// [detail] 是本次降级的 native 一手证据（见 [GalHookSessionState.injectorDetail]）。
  Future<void> _activateLoopback(
    int generation, {
    required String fallbackReason,
    GalHookInjectorFailure failure = GalHookInjectorFailure.none,
    String detail = '',
  }) async {
    final int policyRevision = _audioFallbackPolicyRevision;
    final (LoopbackGalAudioSource, PcmFormat)? started =
        await _startLoopbackIfAllowed(
          sessionGeneration: generation,
          policyRevision: policyRevision,
        );
    if (generation != _operationGeneration) {
      await started?.$1.stop();
      return;
    }
    final PcmFormat? format = started?.$2;
    final bool loopbackDisabled = !_state.audioFallbackPolicy.allowsLoopback;
    if (format == null) {
      _audioSource = null;
      _engineSource = null;
      _setState(
        _state.copyWith(
          phase: GalHookSessionPhase.degraded,
          audioBackend: GalHookAudioBackend.none,
          fallbackReason: loopbackDisabled
              ? fallbackReason
              : 'all_audio_sources_failed',
          injectorFailure: failure,
          injectorDetail: detail,
          lastError: loopbackDisabled
              ? null
              : 'No audio capture source could be started',
          clearLastError: loopbackDisabled,
          clearAudioFormat: true,
        ),
      );
      _record(
        loopbackDisabled
            ? GalHookEventSeverity.info
            : GalHookEventSeverity.error,
        'audio',
        loopbackDisabled
            ? 'audio.loopback_suppressed_by_policy'
            : 'audio.all_sources_failed',
        loopbackDisabled
            ? 'Engine hook is unavailable; system loopback is disabled by '
                  'policy'
            : 'Engine hook and system loopback are both unavailable',
        details: <String, Object?>{
          if (loopbackDisabled) 'policy': _state.audioFallbackPolicy.storageKey,
        },
      );
      return;
    }
    _audioSource = started!.$1;
    _engineSource = null;
    _setState(
      _state.copyWith(
        phase: GalHookSessionPhase.degraded,
        audioBackend: GalHookAudioBackend.systemLoopback,
        audioFormat: format,
        fallbackReason: fallbackReason,
        injectorFailure: failure,
        injectorDetail: detail,
        clearLastError: true,
      ),
    );
    _record(
      GalHookEventSeverity.warning,
      'audio',
      'audio.loopback_active',
      'System loopback is active; captured audio may include BGM and effects',
      details: <String, Object?>{
        'fallbackReason': fallbackReason,
        'sampleRate': format.sampleRate,
        'channels': format.channels,
      },
    );
  }

  /// 引擎 hook 失败后的**有界恢复**调度。
  ///
  /// 旧实现里 `_activateLoopback` 是终态：一次注入竞态（DLL 还在加载、
  /// 引擎音频子系统尚未建好）就让整局只剩整机混音，用户只能关掉游戏重来。真实失败里
  /// 相当一部分会自愈，因此按退避表重试；不会自愈的失败（位数不符 / 需要提权 / 缺文件）
  /// 以及必须重启游戏的 residentHookMismatch 一次都不试，直接把原因留在事件里让 UI
  /// 说清处置。
  void _scheduleEngineRecovery(
    int generation, {
    required int pid,
    required GalHookInjectorDiagnostics diagnostics,
  }) {
    if (generation != _operationGeneration) return;
    _engineRetryTimer?.cancel();
    _engineRetryTimer = null;
    if (!_isWindows || pid <= 0) return;
    if (!diagnostics.isRetryable) {
      _record(
        GalHookEventSeverity.info,
        'inject',
        'engine.retry_skipped',
        'Engine hook failure needs user action; not retrying',
        details: diagnostics.toDetails(),
      );
      return;
    }
    if (_engineRetryAttempt >= _engineRetryBackoff.length) {
      _record(
        GalHookEventSeverity.warning,
        'inject',
        'engine.retry_exhausted',
        'Engine hook retries are exhausted; staying on system loopback',
        details: <String, Object?>{
          'attempts': _engineRetryAttempt,
          'reason': diagnostics.failure.name,
        },
      );
      return;
    }
    final Duration delay = _engineRetryBackoff[_engineRetryAttempt];
    final int attempt = _engineRetryAttempt + 1;
    _record(
      GalHookEventSeverity.info,
      'inject',
      'engine.retry_scheduled',
      'Retrying the engine hook while system loopback keeps running',
      details: <String, Object?>{
        'attempt': attempt,
        'delayMs': delay.inMilliseconds,
        'reason': diagnostics.failure.name,
      },
    );
    _engineRetryTimer = Timer(delay, () {
      if (generation != _operationGeneration) return;
      _engineRetryTimer = null;
      unawaited(_retryEngineAttach(generation, pid: pid, attempt: attempt));
    });
  }

  Future<void> _retryEngineAttach(
    int generation, {
    required int pid,
    required int attempt,
  }) async {
    if (generation != _operationGeneration || _engineRetryInFlight) return;
    // 只在仍处降级态时打扰：用户手动重绑、重启会话或引擎已自行恢复都不该被覆盖。
    if (_state.phase != GalHookSessionPhase.degraded) return;
    _engineRetryInFlight = true;
    _engineRetryAttempt = attempt;
    try {
      final bool? is32Bit = await _targetWow64Probe(pid);
      if (generation != _operationGeneration) return;
      final String? injector = await _injectorResolver(
        is32Bit: is32Bit ?? false,
      );
      if (generation != _operationGeneration) return;
      if (injector == null) return; // helper 缺失：重试不可能变好
      final EngineHookGalAudioSource engine = _trackStartingEngine(
        _engineSourceFactory(
          targetPid: pid,
          launchExe: null,
          injectorPath: injector,
          // BUG-1267 — 引擎重试同样走 PID→exe 判据，否则重试会把首次的 PC hooks 丢掉。
          lunaPcHooks: _lunaPcHooksForPid(pid),
        ),
      );
      await _attachPersistedHookProfiles(engine);
      if (generation != _operationGeneration) {
        await _stopEngine(engine);
        return;
      }
      final PcmFormat? format = await engine.start();
      if (generation != _operationGeneration) {
        await _stopEngine(engine);
        return;
      }
      if (format != null || engine.textHookReady) {
        await _swapLoopbackForEngine(
          generation,
          engine,
          format: format,
          gamePid: pid,
          attempt: attempt,
        );
        return;
      }
      final GalHookInjectorDiagnostics diagnostics = engine.lastFailure;
      await _stopEngine(engine);
      if (generation != _operationGeneration) return;
      _record(
        GalHookEventSeverity.warning,
        'inject',
        'engine.retry_failed',
        'Engine hook retry failed; still on system loopback',
        details: <String, Object?>{
          'attempt': attempt,
          ...diagnostics.toDetails(),
        },
      );
      _scheduleEngineRecovery(generation, pid: pid, diagnostics: diagnostics);
    } finally {
      if (generation == _operationGeneration) {
        _engineRetryInFlight = false;
      }
    }
  }

  /// 重试成功：停掉降级中的 Loopback，把音源升级回引擎 hook。
  Future<void> _swapLoopbackForEngine(
    int generation,
    EngineHookGalAudioSource engine, {
    required PcmFormat? format,
    required int gamePid,
    required int attempt,
  }) async {
    // 先停旧 Loopback：_activate* 会各自新建来源，两个 WASAPI 捕获并存只会白耗资源。
    final GalAudioSource? previous = _audioSource;
    _audioSource = null;
    await previous?.stop();
    if (generation != _operationGeneration) {
      await _stopEngine(engine);
      return;
    }
    _engineRetryAttempt = 0;
    // 上游门是 `format != null || engine.textHookReady`（**或**），所以「recovered」
    // 可能只恢复了音频一侧。必须说清恢复的是什么，否则又是一条让人误判整链已通的
    // success（BUG-2131）。
    final bool recoveredText = engine.textHookReady;
    _record(
      GalHookEventSeverity.success,
      'inject',
      'engine.attach_recovered',
      recoveredText
          ? 'Engine hook recovered after a bounded retry'
          : 'Engine AUDIO hook recovered after a bounded retry; the text hook '
                'is still missing',
      details: <String, Object?>{
        'attempt': attempt,
        'pid': gamePid,
        'textHookReady': recoveredText,
      },
    );
    if (format != null) {
      if (engine.rawVoiceReady) {
        await _activateResourceWithLoopback(
          generation,
          engine,
          gamePid: gamePid,
        );
      } else {
        _activateEngine(engine, format, gamePid: gamePid);
      }
      return;
    }
    await _activateTextWithLoopback(generation, engine, gamePid: gamePid);
  }

  Future<void> _stopSources() {
    final Future<void>? inFlight = _stopSourcesInFlight;
    if (inFlight != null) return inFlight;
    final Future<void> stopping = _stopSourcesInternal();
    _stopSourcesInFlight = stopping;
    // Do not let the cleanup bookkeeping turn a source-stop failure into an
    // unhandled future; callers still receive the original future/error.
    unawaited(
      stopping.then<void>(
        (_) {
          if (identical(_stopSourcesInFlight, stopping)) {
            _stopSourcesInFlight = null;
          }
        },
        onError: (Object _, StackTrace __) {
          if (identical(_stopSourcesInFlight, stopping)) {
            _stopSourcesInFlight = null;
          }
        },
      ),
    );
    return stopping;
  }

  Future<void> _stopSourcesInternal() async {
    // DOM 源跟会话走：停源 / 换游戏 / 游戏退出（stopCapture）都在这里收。
    await _stopTyranoDom();
    // OCR 泵同理：任何新会话（launch / attach / OCR）与停止监听都先经过这里。
    // OCR 模式按**状态**退出，不按泵在不在：startOcrCapture 先把 ocrRegion 写进状态、
    // 再经过身份解析 / 回录启动这些 await 才建泵，被停止或新会话抢先时泵从没建起来，
    // 只看泵会把「OCR 模式」留给下一局附着 / 启动。
    final GalOcrLineSource? ocr = _ocrSource;
    _ocrSource = null;
    // 先把实测数据源换成 null 再通知（同 [_releaseTyranoDomConnection]）：central sync 看到
    // 「没有 feed」就撤掉查词几何；泵停下时 feed 关闭，attached 控制器也会自行 detach。
    if (ocr != null) notifyListeners();
    if (ocr != null) await ocr.stop();
    if (_state.isOcrMode) {
      _setState(_state.copyWith(clearOcrRegion: true));
    }
    // 补录窗口挂在会话音源上，会话停就必须先收束（丢弃取音）：否则临时 loopback
    // 源泄漏，超时回调还会往已结束的会话行里写状态。
    await finishLineRecapture(discard: true);
    _textPollTimer?.cancel();
    _textPollTimer = null;
    _trackRefreshTimer?.cancel();
    _trackRefreshTimer = null;
    _windowRebindTimer?.cancel();
    _windowRebindTimer = null;
    _windowRebindGeneration++;
    _gameExitTimer?.cancel();
    _gameExitTimer = null;
    _engineRetryTimer?.cancel();
    _engineRetryTimer = null;
    _engineRetryAttempt = 0;
    _engineRetryInFlight = false;
    _pollGeneration++;
    _windowRebindInFlight = false;
    _pollInFlight = false;
    _lastReadinessRefreshAt = null;
    final EngineHookGalAudioSource? startingEngine = _startingEngineSource;
    _startingEngineSource = null;
    final EngineHookGalAudioSource? engine = _engineSource;
    _engineSource = null;
    _lastTextSeq = 0;
    _lineVoiceCache.clear();
    _foldedLineRedirect.clear();
    _manualRecaptureLines.clear();
    _lineVoiceSourcePtr.clear();
    _lineTimestampCache.clear();
    _lineTextEventIdCache.clear();
    _lineProcessInputCache.clear();
    _loopbackCacheInFlight.clear();
    _cancelLoopbackFreezes();
    _pendingResourceMatches.clear();
    final GalAudioSource? source = _audioSource;
    _audioSource = null;
    final Set<GalAudioSource> sources = HashSet<GalAudioSource>.identity();
    if (startingEngine != null) sources.add(startingEngine);
    if (engine != null) sources.add(engine);
    if (source != null) sources.add(source);
    for (final GalAudioSource captureSource in sources) {
      await captureSource.stop();
    }
  }

  /// 拉一次 native 线程预览快照并合进线程目录。
  ///
  /// 预览是**全量快照**，没有游标，漏一次不会丢数据；因此这里失败静默返回即可，不需要
  /// 补偿逻辑。native 不支持（旧 helper）返回 null，此时选择器退回旧行为（只有已发布
  /// 线程有内容）——不崩，只是选不动，与升级 helper 前的现状一致。
  Future<void> _pollThreadPreviews(
    EngineHookGalAudioSource engine, {
    required int pollGeneration,
  }) async {
    final List<GalTextThreadPreview>? previews = await engine
        .pollThreadPreviews();
    if (previews == null || !_isCurrentPoll(engine, pollGeneration)) return;
    _textService.applyTextThreadPreviews(<TexthookerThreadPreview>[
      for (final GalTextThreadPreview preview in previews)
        TexthookerThreadPreview(
          nativeThreadId: preview.threadId,
          text: preview.text,
          observedLineCount: preview.lineCount,
          observedArtifactCount: preview.artifactCount,
          isArtifact: preview.isArtifact,
        ),
    ]);
    if (!_isCurrentPoll(engine, pollGeneration)) return;
    // 预览带来了新的观测行数，跨会话记忆的消歧条件可能刚刚成立。
    _maybeRestoreTextThread();
  }

  bool _isCurrentPoll(EngineHookGalAudioSource engine, int pollGeneration) =>
      pollGeneration == _pollGeneration && identical(engine, _engineSource);

  /// 回捞前先把整批里选定线程的 hook 面学完，再逐行筛。
  ///
  /// 单趟不行——[_acceptsLineFromSelectedThread] 是带副作用的判据（精确命中时才学
  /// face），而批次按 seq 升序，排在第一条精确命中**之前**的同 hook 面兄弟行会被判
  /// false 且不再复评，静默漏捞。回捞本身就是「补回选中之前的行」，这个顺序依赖必然踩中。
  void _learnSelectedThreadFace(List<GalHookedLine> lines) {
    final int? selected = _selectedNativeTextThreadId;
    if (selected == null) return;
    for (final GalHookedLine line in lines) {
      if (line.eventKind != GalTextEventKind.line) continue;
      if (line.threadId == selected && line.faceId != 0) {
        _selectedTextThreadFaceId = line.faceId;
      }
    }
  }

  Future<void> _pollHookedText() async {
    if (_pollInFlight) return;
    final EngineHookGalAudioSource? engine = _engineSource;
    if (engine == null) return;
    final int pollGeneration = _pollGeneration;
    _pollInFlight = true;
    try {
      await _refreshReadinessThrottled(engine, pollGeneration: pollGeneration);
      if (!_isCurrentPoll(engine, pollGeneration)) return;
      _reportTextLanePressure(engine);
      if (!_isCurrentPoll(engine, pollGeneration)) return;
      // v12：预览区与文本环是两份独立数据，必须各poll各的。文本环在用户选定线程之前
      // 恒空，只轮询它会让选择器永远是一列空壳——那正是本次要修的症状。
      await _pollThreadPreviews(engine, pollGeneration: pollGeneration);
      if (!_isCurrentPoll(engine, pollGeneration)) return;
      await _consumeTextLane(engine, pollGeneration);
    } finally {
      if (pollGeneration == _pollGeneration) {
        _pollInFlight = false;
      }
    }
  }

  /// 消费一次文本道：按 seq 升序把新行喂进工作台；有待回捞的历史时（见
  /// [_historyRecoveryCeiling]）从头取整批，在同一趟里先补上界以内的旧行。
  ///
  /// 调用方必须持有 [_pollInFlight]：定时 tick 经 [_pollHookedText] 进来，选线程经
  /// [selectTextThread] 直接进来——后者只做这一段，readiness / 预览仍归定时 tick。
  Future<void> _consumeTextLane(
    EngineHookGalAudioSource engine,
    int pollGeneration,
  ) async {
    final int recoveryCeiling = _historyRecoveryCeiling;
    final GalTextPoll? poll = await engine.pollText(
      recoveryCeiling > 0 ? 0 : _lastTextSeq,
    );
    if (poll == null || !_isCurrentPoll(engine, pollGeneration)) return;
    final List<GalHookedLine> ordered = List<GalHookedLine>.from(poll.lines)
      ..sort((a, b) => a.seq.compareTo(b.seq));
    final Set<int> appended = recoveryCeiling > 0
        ? _lineTextEventIdCache.values.toSet()
        : const <int>{};
    if (recoveryCeiling > 0) _learnSelectedThreadFace(ordered);
    int cursor = _lastTextSeq;
    int recoveredCount = 0;
    bool receivedTextLine = false;
    // 线程目录观测整批只通知一次（见 [TexthookerService.observeTextThreadLine]）：
    // 一批最多几百行、绝大多数来自未选中的线程，逐行通知是 O(行数 × 监听者) 的同步
    // 重算，Unity 每帧 set_text 的游戏会因此冻住 UI（反馈 bfaVEbHL_s）。
    bool threadDirectoryObserved = false;
    try {
      for (final GalHookedLine line in ordered) {
        if (!_isCurrentPoll(engine, pollGeneration)) return;
        if (line.seq <= recoveryCeiling) {
          if (_recoverHistoryLine(line, appended)) recoveredCount++;
          continue;
        }
        if (line.seq <= cursor) {
          _setState(
            _state.copyWith(textDuplicateCount: _state.textDuplicateCount + 1),
          );
          continue;
        }
        if (line.seq > cursor + 1) {
          _setState(
            _state.copyWith(
              textGapCount: _state.textGapCount + line.seq - cursor - 1,
            ),
          );
          _record(
            GalHookEventSeverity.warning,
            'text',
            'text.sequence_gap',
            'Text sequence gap detected',
            details: <String, Object?>{'from': cursor, 'to': line.seq},
          );
        }
        // 重连到一个仍在运行、仍已注入的游戏时，旧的 threadDiscovered 事件不会重放。
        // 如果这里直接执行下面的“未选中就丢”过滤，自定义 hook（SGRE 的 UserHook1
        // 即为实测现场）虽然持续把正文写进文本环，却永远不会重新进入线程目录，跨会话
        // 记忆也就永远达不到恢复门槛。先用正文元数据补目录/观测计数；正文是否发布仍由
        // _acceptsLineFromSelectedThread 独占裁决，不会把噪声线程灌进工作台。
        if (line.eventKind == GalTextEventKind.line) {
          final String? threadKey = line.textThreadKey;
          final String? threadLabel = line.textThreadLabel;
          if (threadKey != null && threadLabel != null) {
            _textService.observeTextThreadLine(
              key: threadKey,
              label: threadLabel,
              text: line.text,
              hookCode: line.hookCode.isEmpty ? null : line.hookCode,
              hookCodeLaneUnique: line.hookCodeIsLaneUnique,
              dialogueSurface: line.isDialogueSurface,
              nativeThreadId: line.threadId == 0 ? null : line.threadId,
              notify: false,
            );
            threadDirectoryObserved = true;
            _maybeRestoreTextThread();
          }
        }
        // v13 消费期线程过滤。native 现在把**每条线程**的行都写进各自的道（这正是"多抓
        // 文本"要的：换线程后旧行仍在、选错线程不再等于那段语音永久孤儿），所以喂进
        // texthooker / 配对 / 制卡之前必须在这里挑出选定线程的行——否则工作台会被所有
        // hook 线程的文本灌满。判据与旧 native 门控等价，见 [_selectedTextThreadFaceId]。
        if (line.eventKind == GalTextEventKind.line &&
            !_acceptsLineFromSelectedThread(line)) {
          cursor = line.seq;
          continue;
        }
        if (line.eventKind == GalTextEventKind.threadDiscovered) {
          final String? threadKey = line.textThreadKey;
          final String? threadLabel = line.textThreadLabel;
          if (threadKey != null && threadLabel != null) {
            _textService.registerTextThread(
              key: threadKey,
              label: threadLabel,
              hookCode: line.hookCode.isEmpty ? null : line.hookCode,
              hookCodeLaneUnique: line.hookCodeIsLaneUnique,
              dialogueSurface: line.isDialogueSurface,
              nativeThreadId: line.threadId,
            );
          }
          cursor = line.seq;
          continue;
        }
        // 系统 UI 文字（读/存档菜单确认句、存档槽号/时间戳）在 native hook 侧无法与台词区分，
        // 会被 injector 的 hook 赢家选择放行——在喂进文本服务/查词面板前用实证启发式剔除。
        // 推进 cursor 消费掉该 seq，但不置 receivedTextLine（菜单文字不算收到台词信号）。
        if (isGalgameSystemUiLine(line.text)) {
          cursor = line.seq;
          continue;
        }
        // 正文来源仲裁：TyranoScript DOM 源在线（见 [tyranoDomTextOnline]）时，正文只认
        // DOM 行。Electron 里 LunaHook 抓到的是 V8 / Chromium 内部字符串，与 DOM 正文同
        // 一句会进两份，且夹着脚本 / UI 噪声；DOM 行还带着查词几何依赖的逐字下标。线程
        // 目录观测（上面）照旧，cursor 照常推进；语音资源事件不经这里，配对不受影响。
        if (tyranoDomTextOnline) {
          cursor = line.seq;
          continue;
        }
        // 用户编排的文本处理管线（LunaTranslator 同款：逐字重绘去重 / 去整块重复 /
        // 花括号注音 / 正则替换……）。位置有两条硬约束，不能挪：
        //   ① 必须在 [_acceptsLineFromSelectedThread] **之后** —— 管线是给「所选线程的
        //      正文」配的，线程目录/预览仍然要看引擎原样吐出来的串，否则用户在选择器里
        //      看到的和他为之写规则的东西对不上；
        //   ② 必须在 appendLine **之前** —— 注音剥离（parseRubyMarkup）与渐进折叠都在
        //      appendLine 内部按入参文本建坐标系，管线放到后面跑就等于让 rubySpans 的
        //      下标指向一份已经不存在的文本，振假名会整片错位。
        final String? processedText = _processSelectedThreadText(line.text);
        if (processedText == null) {
          cursor = line.seq;
          continue;
        }
        final TexthookerLineEntry? entry = _textService.appendLine(
          processedText,
          source: TexthookerLineSource.engineHook,
          sourceLabel: 'engine_hook',
          sourceSequence: line.seq,
          hookTimestampMs: line.timestampMs,
          eventOwnedVoice: line.eventOwnedVoice,
          textThreadKey: line.textThreadKey,
          textThreadLabel: line.textThreadLabel,
          textHookCode: line.hookCode.isEmpty ? null : line.hookCode,
          nativeTextThreadId: line.threadId == 0 ? null : line.threadId,
          audioStatus: TexthookerLineAudioStatus.pending,
        );
        if (entry == null) {
          cursor = line.seq;
          continue;
        }
        receivedTextLine = true;
        _recordLineProcessInput(entry.id, line.text);
        // 折叠吞掉的那几条行的 id 在下面这一整批 map/timer 里还是活键，必须**先**
        // 迁走再写本次事件（本次的时间戳 / seq 会覆盖掉搬来的旧值，那正是想要的）。
        _redirectFoldedLines(_textService.lastFoldedLineIds, entry.id);
        // A folded row has a new event owner, even when its next resource is
        // already available. Retire the preceding event's pending request.
        _pendingResourceMatches.remove(entry.id);
        // 字数按 appendLine 报出来的**新增量**计，不按 entry.text 计：同一句台词被
        // 引擎分多次重绘时会折成一条，按整条计会让这句话每重绘一次就再算一遍
        // （增量为空 = 这次重绘没带来新字，不算新活动）。
        _recordEngineDelta(
          _textService.lastAppendedDelta,
          entry: entry,
          // hook 事件自带的 GetTickCount64：到达间隔按游戏推出台词的真实节奏算，
          // 不受文本轮询把几行攒成一批的影响。
          atMs: line.timestampMs,
        );
        _lineTimestampCache[entry.id] = line.timestampMs;
        _trimCache(_lineTimestampCache);
        _lineTextEventIdCache[entry.id] = line.seq;
        _trimCache(_lineTextEventIdCache);
        final bool resourceReady = engine.rawVoiceReady;
        final String? resourceId = resourceReady
            ? line.eventOwnedVoice
                  ? engine.findEventOwnedVoiceResourceId(
                      line.timestampMs,
                      textEventId: line.seq,
                    )
                  : engine.findPairedVoiceResourceId(
                      line.timestampMs,
                      textEventId: line.seq,
                    )
            : null;
        final bool resourceMatched = resourceId != null;
        if (resourceMatched) {
          _textService.updateLineAudio(
            entry.id,
            status: TexthookerLineAudioStatus.matched,
            backend: 'game_resource',
            resourceId: resourceId,
          );
          _record(
            GalHookEventSeverity.success,
            'match',
            'audio.game_resource_matched',
            'Original game resource audio matched to captured line',
            details: <String, Object?>{'lineId': entry.id, 'seq': line.seq},
          );
        } else if (resourceReady) {
          _pendingResourceMatches[entry.id] = (
            timestampMs: line.timestampMs,
            textEventId: line.seq,
            eventOwnedOnly: line.eventOwnedVoice,
          );
          _trimCache(_pendingResourceMatches);
          // BUG-4206：还没配上的行不是 game_resource——backend 只在真的拿到资源
          // （有 resourceId）时才写。以前这里先写了 backend，UI 就凭它弹出带播放键的
          // 资源弹窗、面板显示 game_resource，点了却没有声音。折叠进来的行若还带着
          // 上一条事件的 resourceId，也一并清掉：那个资源属于旧事件。
          _textService.updateLineAudio(
            entry.id,
            status: TexthookerLineAudioStatus.pending,
            clearResourceId: true,
          );
        }
        // BUG-1063：台词已进缓冲、UI 已被通知；余下的语音抓取（PCM 拷贝、loopback
        // 环冻结）一律离开文本主路径，改由串行音频队列执行。此前它们 await 在本循环
        // 里：同一批的后续台词要排在前一句语音抓取之后，且 _pollInFlight 会让下一个
        // tick 整轮跳过——台词显示被自己的语音配对拖慢。
        if (!resourceMatched) {
          _scheduleLineAudioAttach(
            engine: engine,
            entry: entry,
            line: line,
            resourceReady: resourceReady,
          );
        }
        cursor = line.seq;
      }
    } finally {
      if (threadDirectoryObserved) _textService.notifyTextThreadsObserved();
    }
    if (!_isCurrentPoll(engine, pollGeneration)) return;
    if (recoveryCeiling > 0) {
      _historyRecoveryCeiling = 0;
      _trimCache(_lineTimestampCache);
      _trimCache(_lineTextEventIdCache);
      _trimCache(_pendingResourceMatches);
      if (recoveredCount > 0) {
        _record(
          GalHookEventSeverity.info,
          'text',
          'text.thread_history_recovered',
          'Recovered buffered lines from the newly selected text thread',
          details: <String, Object?>{
            'threadId': _selectedNativeTextThreadId ?? 0,
            'lines': recoveredCount,
          },
        );
      }
    }
    _refreshPendingResourceMatches(engine);
    if (!_isCurrentPoll(engine, pollGeneration)) return;
    // 只推进到实际看见并处理完成的最大 seq；不能盲用 native header count 跳过未提交槽。
    if (cursor > _lastTextSeq) _lastTextSeq = cursor;
    // BUG-1094：新台词到达 = 玩家已经翻过这句，补录窗口没有继续开着的理由。
    // 定时器不再是唯一的自动收束源（另一个是用户再点一次 ⏺）。只认引擎 hook 的台词：
    // 剪贴板 / 外部 WS 通道可能与游戏进度无关，不该替用户结束录音。
    if (receivedTextLine && _recapturingLineId != null) {
      unawaited(finishLineRecapture());
    }
    if (receivedTextLine) {
      if (!_isCurrentPoll(engine, pollGeneration)) return;
      _setState(
        _state.copyWith(
          phase: _state.fallbackReason == null
              ? GalHookSessionPhase.running
              : GalHookSessionPhase.degraded,
          textSignalReceived: true,
        ),
      );
      if (!_isCurrentPoll(engine, pollGeneration)) return;
      // 行数变了才值得重评：恢复要求候选线程已出够行数（见 [_maybeRestoreTextThread]）。
      _maybeRestoreTextThread();
    }
  }

  /// 资源语音就绪查询降频：文本轮询每 tick 都跑，但这一次 IPC 往返最多每
  /// [_readinessRefreshInterval] 做一次。首次调用（会话刚起）不节流；晚到的资源
  /// hook 仍在这里升格为主音源（[_promoteLateResourceAudio]），只是最迟晚半秒。
  Future<void> _refreshReadinessThrottled(
    EngineHookGalAudioSource engine, {
    required int pollGeneration,
  }) async {
    if (!_isCurrentPoll(engine, pollGeneration)) return;
    final DateTime now = _now();
    final DateTime? last = _lastReadinessRefreshAt;
    if (last != null && now.difference(last) < _readinessRefreshInterval) {
      return;
    }
    _lastReadinessRefreshAt = now;
    final bool hadResourceAudio = engine.rawVoiceReady;
    await engine.refreshReadiness();
    if (!_isCurrentPoll(engine, pollGeneration)) return;
    if (!hadResourceAudio && engine.rawVoiceReady) {
      _promoteLateResourceAudio(engine, pollGeneration: pollGeneration);
      return;
    }
    // BUG-1100：引擎 PCM 与资源语音是两条各自会「晚到」的能力，升格必须对称。
    // 只有资源侧有升格分支时，「hook 装好了但游戏还没播过语音」这一条就是终态：
    // 第一个 poll tick 判死后，整局再也回不到引擎 PCM。
    final PcmFormat? readyFormat = engine.readyPcmFormat;
    if (readyFormat != null && !engine.rawVoiceReady) {
      await _promoteLateEnginePcm(
        engine,
        readyFormat,
        pollGeneration: pollGeneration,
      );
    }
  }

  /// 引擎 PCM 晚到时把主音源从降级的 Loopback 升格回引擎（BUG-1100，与
  /// [_promoteLateResourceAudio] 对称）。
  ///
  /// [_activateTextWithLoopback] 之所以选 Loopback，只是因为握手那一刻共享内存里还没有
  /// 任何 PCM 格式——hook 本身早就装好了，游戏只是还没播过语音。这是**临时**状态：首句
  /// 语音一出现，helper 立刻通过与 [EngineHookGalAudioSource.start] 完全相同的就绪门给出
  /// 格式，此时必须把音源换回来。
  ///
  /// 刻意**不**走 [_activateEngine] / [_swapLoopbackForEngine]：engine 实例仍存活、不需要
  /// 重新注入，而 [_startEngineTextPolling] 会把文本轮询游标归零并清掉逐行缓存与用户裁决，
  /// 那会让整段历史台词重放一遍。
  Future<void> _promoteLateEnginePcm(
    EngineHookGalAudioSource engine,
    PcmFormat format, {
    required int pollGeneration,
  }) async {
    if (!_isCurrentPoll(engine, pollGeneration) ||
        identical(_audioSource, engine)) {
      return;
    }
    if (_state.audioBackend != GalHookAudioBackend.systemLoopback &&
        _state.audioBackend != GalHookAudioBackend.none) {
      return;
    }
    // 补录窗口正持有当前 Loopback：用户裁决优先，等它收束后的下一个 tick 再升格。
    if (_recapturingLineId != null) return;
    // 还在等窗口的行属于旧音源，先按真实已等待时长冻结，别把它们的声音丢掉。
    await _flushAllLoopbackFreezes();
    if (!_isCurrentPoll(engine, pollGeneration)) return;
    final GalAudioSource? previous = _audioSource;
    _audioSource = engine;
    await previous?.stop();
    if (!_isCurrentPoll(engine, pollGeneration)) return;
    _setState(
      _state.copyWith(
        phase: _state.textSignalReceived
            ? GalHookSessionPhase.running
            : GalHookSessionPhase.waitingSignals,
        audioBackend: GalHookAudioBackend.enginePcm,
        audioFormat: format,
        clearFallbackReason: true,
        clearLastError: true,
      ),
    );
    if (!_isCurrentPoll(engine, pollGeneration)) return;
    _record(
      GalHookEventSeverity.success,
      'audio',
      'audio.engine_pcm_late_ready',
      'Engine PCM became available and is now the primary audio source',
      details: <String, Object?>{
        'pid': _state.gamePid,
        'sampleRate': format.sampleRate,
        'channels': format.channels,
      },
    );
    if (!_isCurrentPoll(engine, pollGeneration)) return;
    _syncTrackAutoRefresh();
  }

  /// 把某行的语音抓取排进串行音频队列（BUG-1063）。与制卡采集共用同一队列：native
  /// 语音缓冲同一时刻只该有一个读取者，串行也保证补录/制卡不与逐行抓取交错。
  void _scheduleLineAudioAttach({
    required EngineHookGalAudioSource engine,
    required TexthookerLineEntry entry,
    required GalHookedLine line,
    required bool resourceReady,
  }) {
    unawaited(() async {
      await _audioQueue.enqueue<bool>(
        () async {
          await _attachLineAudio(
            engine: engine,
            entry: entry,
            line: line,
            resourceReady: resourceReady,
          );
          return true;
        },
        buildFailure: (Object error, StackTrace stack) => false,
        onError: (Object error, StackTrace stack) => _record(
          GalHookEventSeverity.error,
          'match',
          'audio.line_attach_exception',
          'Line audio attach job failed',
          details: <String, Object?>{'lineId': entry.id, 'error': '$error'},
        ),
      );
      // BUG-1109：首取只拿到这句语音的开头，剩下的段还没进环。收敛必须在队列**之外**
      // 等待（队列里 sleep 会堵住后续台词抓取和制卡），只有单次 grab 入队。
      final Future<void> settle = _settleLineUtterance(
        engine: engine,
        entry: entry,
        line: line,
        resourceReady: resourceReady,
      );
      _utteranceSettleInFlight[entry.id] = settle;
      try {
        await settle;
      } catch (error) {
        _record(
          GalHookEventSeverity.error,
          'match',
          'audio.utterance_settle_exception',
          'Utterance settle loop failed',
          details: <String, Object?>{'lineId': entry.id, 'error': '$error'},
        );
      } finally {
        if (identical(_utteranceSettleInFlight[entry.id], settle)) {
          _utteranceSettleInFlight.remove(entry.id);
        }
      }
    }());
  }

  /// 引擎 PCM 逐句语音的**增长收敛**（BUG-1109）。
  ///
  /// native `VoiceHookReader::GrabUtterance` 的拼接窗口是 `[下界, ts+30000]`
  /// （`windows/runner/voice_hook_reader.cpp`，上限 `kUtteranceMaxForwardMs`）——前向
  /// 窗口是有意设计，等的就是这句语音后续的段。但文本轮询 80ms 一跳，台词一到就读时窗口的前向部分还是空的，只能拼到
  /// 游戏**当时已经提交给混音器**的那一小段。整段一次性提交的引擎看不出问题；分块流式提交
  /// 的引擎必然缺尾巴。而 [_lineVoiceCache] 先到先得、制卡只读缓存，于是这句语音**永远**
  /// 停在被截断的版本，隔多久制卡都一样。
  ///
  /// 修法与 [_scheduleLoopbackFreeze] 同纪律（前向等待、等待在队列外）：按
  /// [_utteranceSettleInterval] 重取，每轮把**更长**的结果写回缓存——制卡随时都能取到
  /// 当前最完整的一段，不需要额外的收束通道。收敛只终止于两者之一：
  /// - [_canSettleLine] 不再成立（下一句到达 / 会话或音源换走 / 用户裁决 / 资源升格）；
  /// - 越过 [_utteranceSettleWindow] 之后，最后一次变长已过去 [_utteranceSettleQuietStop]
  ///   （长句已说完）；
  /// - 到 [_utteranceSettleMax]（越过 native 窗口，不可能再有新段）。
  ///
  /// 无条件窗内刻意**没有**「连续 N 轮没变长就算播完」：句中一个 >2 轮的停顿（换气、
  /// 演出停顿）就会把收敛骗停在半句上。旧实现到 6s 无条件收手，长句因此永远只剩前
  /// 6 秒；现在 6s 后只要还在变长就继续（每 2s 静默才收），兼顾长句与轮询开销。
  Future<void> _settleLineUtterance({
    required EngineHookGalAudioSource engine,
    required TexthookerLineEntry entry,
    required GalHookedLine line,
    required bool resourceReady,
  }) async {
    // 资源语音（原始 OGG/WAV）走的是文件链，与 PCM 环无关；Loopback 会话有自己的
    // 延迟冻结。只有「本会话确实在用这个 engine 的 PCM」时才需要收敛。
    if (resourceReady || !identical(_audioSource, engine)) {
      return;
    }
    int bestBytes = _lineVoiceCache[entry.id]?.pcm.length ?? 0;
    final Stopwatch elapsed = Stopwatch()..start();
    Duration lastGrowth = Duration.zero;
    bool quietAfterWindow() =>
        elapsed.elapsed >= _utteranceSettleWindow &&
        elapsed.elapsed - lastGrowth >= _utteranceSettleQuietStop;
    while (elapsed.elapsed < _utteranceSettleMax && !quietAfterWindow()) {
      if (!_canSettleLine(engine: engine, entry: entry, line: line)) {
        await _closingUtteranceGrab(
          engine: engine,
          entry: entry,
          line: line,
          bestBytes: bestBytes,
        );
        return;
      }
      await Future<void>.delayed(_utteranceSettleInterval);
      // 判据必须在**每个** await 之后复查：只在 delay 之前查一次时，下一句在 delay
      // 期间到达仍会多抓一次，把下一句的段拼进上一句（BUG-1109 审查实测）。
      if (!_canSettleLine(engine: engine, entry: entry, line: line)) {
        await _closingUtteranceGrab(
          engine: engine,
          entry: entry,
          line: line,
          bestBytes: bestBytes,
        );
        return;
      }
      final GalAudioSlice? next = await _audioQueue.enqueue<GalAudioSlice?>(
        () => engine.grabUtterance(line.timestampMs),
        buildFailure: (Object error, StackTrace stack) => null,
      );
      if (next == null || next.isEmpty || next.pcm.length <= bestBytes) {
        continue;
      }
      // grab 期间也可能夹一次 stop / 补录 / 选轨 / 资源升格。
      if (!_canSettleLine(engine: engine, entry: entry, line: line)) {
        await _closingUtteranceGrab(
          engine: engine,
          entry: entry,
          line: line,
          bestBytes: bestBytes,
        );
        return;
      }
      bestBytes = next.pcm.length;
      lastGrowth = elapsed.elapsed;
      if (!_cacheLineVoiceIfLonger(entry.id, next)) return;
      _textService.updateLineAudio(
        _liveLineId(entry.id),
        status: TexthookerLineAudioStatus.matched,
        backend: 'engine_pcm',
        durationMs: (next.pcm.length * 1000) ~/ next.format.byteRate,
      );
    }
  }

  /// 收敛因「下一句到达」而收手时的**封口 grab**（BUG-1475 / BUG-1710）。
  ///
  /// 从最后一次成功 grab 到下一句到达之间，最多有一个 [_utteranceSettleInterval]
  /// （250ms）的 PCM 已经进了共享内存环、却从未被读出来。这段数据的时间戳**严格早于**
  /// 下一句的 ts，根本不属于 [[BUG-1109]] 要防的东西（那条防的是把**下一句**的段拼进
  /// 上一句），纯属误伤——用户报的「上一句音频没播完就切下一句会打断已捕获的音频」
  /// 丢的就是它。
  ///
  /// 三条纪律：
  /// * **只在「下一句到达」这一种终止原因下补**。会话/音源换走、用户裁决、补录窗口、
  ///   资源升格这几种终止意味着这行的所有权已经不在收敛手上，此时再写缓存就是越权。
  /// * 前向窗口用下一句的 ts 收口（`endTsMs`），BUG-1109 的不变量原样保住。
  /// * 仍然只在**更长**时才写回：缓存单调变长的性质不变。
  /// * 某些 XAudio2 引擎（SGRE）先发布下一句文本，随后才 DestroyVoice；XAPO 的整句
  ///   PCM 要等 DestroyVoice 才安全发布。因此首个封口 grab 可能合法地为空。此时最多
  ///   再等四个 [_utteranceSettleInterval]（默认总窗 1s）；每次都带同一个下一句 ts
  ///   上界，既能接住晚发布的上一句，也绝不会把下一句语音拼进去。
  Future<void> _closingUtteranceGrab({
    required EngineHookGalAudioSource engine,
    required TexthookerLineEntry entry,
    required GalHookedLine line,
    required int bestBytes,
  }) async {
    // 除「下一句到达」之外的任何一条不成立 ⇒ 所有权已易主，不补。
    bool stillOwnsClosingGrab() =>
        engine == _engineSource &&
        identical(_audioSource, engine) &&
        isLineInCurrentSession(entry) &&
        _recapturingLineId == null &&
        !_isUserAdjudicated(_liveLineId(entry.id)) &&
        _resourceIdForLine(_liveLineId(entry.id)) == null &&
        !_pendingResourceMatches.containsKey(_liveLineId(entry.id)) &&
        _lastTextSeq > line.seq;
    if (!stillOwnsClosingGrab()) return;
    final int? nextTs = _nextLineTimestampAfter(line.seq);
    if (nextTs == null || nextTs <= line.timestampMs) return;
    for (int attempt = 0; attempt < 5; attempt++) {
      if (attempt != 0) {
        await Future<void>.delayed(_utteranceSettleInterval);
        if (!stillOwnsClosingGrab()) return;
      }
      final GalAudioSlice? closing = await _audioQueue.enqueue<GalAudioSlice?>(
        () => engine.grabUtterance(line.timestampMs, endTsMs: nextTs),
        buildFailure: (Object error, StackTrace stack) => null,
      );
      if (closing == null ||
          closing.isEmpty ||
          closing.pcm.length <= bestBytes) {
        continue;
      }
      // 等待/队列期间仍可能夹进一次易主，写回前再核一次。
      if (!stillOwnsClosingGrab()) return;
      if (!_cacheLineVoiceIfLonger(entry.id, closing)) return;
      _textService.updateLineAudio(
        _liveLineId(entry.id),
        status: TexthookerLineAudioStatus.matched,
        backend: 'engine_pcm',
        durationMs: (closing.pcm.length * 1000) ~/ closing.format.byteRate,
      );
      return;
    }
  }

  /// 已消费行里 seq **紧接** [seq] 之后那一行的时间戳；没有则 null。
  ///
  /// 取「最小的 seq > 传入 seq」而不是「最新一行」：一次轮询可能一口气交付好几行，
  /// 拿最新那行当上界会把中间那些行的语音一起圈进来。
  int? _nextLineTimestampAfter(int seq) {
    int? bestSeq;
    int? bestTs;
    for (final MapEntry<String, int> e in _lineTextEventIdCache.entries) {
      if (e.value <= seq) continue;
      if (bestSeq != null && e.value >= bestSeq) continue;
      final int? ts = _lineTimestampCache[e.key];
      if (ts == null) continue;
      bestSeq = e.value;
      bestTs = ts;
    }
    return bestTs;
  }

  /// 收敛循环每次 await 之后的存活判据（BUG-1109）。任一不成立就必须收手——收敛是
  /// 「best-effort 补齐」，绝不能反过来盖掉旧会话、用户裁决或更权威的音源。
  ///
  /// 判据都要**每轮**复查，不能只在进入循环前查一次：循环里的每个 await 都可能夹进
  /// 一次下一句到达、一次补录、一次延迟资源升格。
  bool _canSettleLine({
    required EngineHookGalAudioSource engine,
    required TexthookerLineEntry entry,
    required GalHookedLine line,
  }) =>
      engine == _engineSource &&
      identical(_audioSource, engine) &&
      isLineInCurrentSession(entry) &&
      // 下一句台词已经到了 = 这句语音要么播完、要么被玩家跳过。再等下去，下一句的段
      // 会落进同一个 `[下界, ts+30000]` 窗口被拼进上一句。
      _lastTextSeq <= line.seq &&
      // 补录窗口开着 = 用户正在为某行重录，此刻这行的状态由用户裁决拥有。窗口期内
      // `_manualRecaptureLines` 还没写（只有 [finishLineRecapture] 才 add），所以
      // `_isUserAdjudicated` 兜不住这一段，必须与 [_promoteLateEnginePcm] 的
      // `_recapturingLineId != null` 守卫对称显式挡掉，否则收敛会把「录音中」刷成
      // matched/engine_pcm。
      _recapturingLineId == null &&
      !_isUserAdjudicated(_liveLineId(entry.id)) &&
      // 这行已被延迟资源匹配升格成 game_resource（已配到原件，或正等着配）：原件永远
      // 优先于 PCM 拼接，收敛绝不能把 backend 改回 engine_pcm。与 [_cacheLoopbackForLine]
      // 里的同名判据同纪律。
      _resourceIdForLine(_liveLineId(entry.id)) == null &&
      !_pendingResourceMatches.containsKey(_liveLineId(entry.id));

  /// 逐行语音抓取（原先内联在 [_pollHookedText] 循环里的三条降级分支，语义不变）：
  /// 引擎 PCM 整句 → 时间窗碎片 → loopback 环冻结 → 明确 missing。
  ///
  /// BUG-950：这里的 await 可能跨越一次 stop/重启，期间 engine 被换掉则本任务属于
  /// 旧会话，立即收手，绝不把旧数据写进新会话的行。
  Future<void> _attachLineAudio({
    required EngineHookGalAudioSource engine,
    required TexthookerLineEntry entry,
    required GalHookedLine line,
    required bool resourceReady,
  }) async {
    // BUG-950：入队到执行之间、以及下面每个 await 之间都可能夹一次 stop/重启。
    if (engine != _engineSource || !isLineInCurrentSession(entry)) return;
    GalAudioSlice? clip;
    // BUG-1060：只有 readiness 已选择 engine PCM 作为当前音频源时才读取 engine clip。
    // 文本 helper 在 Loopback 降级会话中仍然保活，但它暴露的残留/未通过门控 PCM 不能
    // 覆盖真正的逐行 Loopback 缓存（下方 _cacheLoopbackForLine 分支）。
    if (!resourceReady && identical(_audioSource, engine)) {
      clip =
          await engine.grabUtterance(line.timestampMs) ??
          await engine.grabClipNear(line.timestampMs);
      if (engine != _engineSource) return;
    }
    if (clip != null && !clip.isEmpty) {
      if (!_cacheLineVoiceIfLonger(entry.id, clip)) return;
      _textService.updateLineAudio(
        _liveLineId(entry.id),
        status: TexthookerLineAudioStatus.matched,
        backend: 'engine_pcm',
        durationMs: (clip.pcm.length * 1000) ~/ clip.format.byteRate,
      );
      _record(
        GalHookEventSeverity.success,
        'match',
        'audio.utterance_locked',
        'Audio utterance locked to captured line',
        details: <String, Object?>{'lineId': entry.id, 'seq': line.seq},
      );
      return;
    }
    final bool loopbackSourced = _audioSource is LoopbackGalAudioSource;
    // 干净源策略下这一步整个跳过：这里排的每一个定时器到点后都会把一段整机混音
    // 写进本行缓存，没配音的句子（旁白/心理描写）拿到的必然是纯 BGM。
    final bool loopbackSuppressed =
        loopbackSourced && !_state.audioFallbackPolicy.allowsLoopback;
    if (loopbackSourced && !loopbackSuppressed) {
      // Loopback 必须按本行自己的时间窗冻结环形片段；制卡时再抓“最近声音”会把
      // 后续台词/BGM 错配给旧行。BUG-1101：窗口必须是前向的，故只在这里排定时器，
      // 到点后才冻结（见 [_scheduleLoopbackFreeze]）。资源音频尚未落盘时也先保留这份
      // 逐行兜底，稍后若资源匹配成功会覆盖为 game_resource。
      _scheduleLoopbackFreeze(entry);
      return;
    }
    if (!resourceReady) {
      // 混音被策略挡掉时走「抑制」分类器：有证据才敢说无配音，没证据就如实说是
      // 策略抑制（见 [_classifySuppressedLoopbackMiss]）。引擎 PCM 会话仍走原分类器。
      final String reason = loopbackSuppressed
          ? await _classifySuppressedLoopbackMiss(
              lineId: entry.id,
              engine: engine,
              timestampMs: line.timestampMs,
            )
          : await _classifyEnginePcmMiss(
              engine,
              line.timestampMs,
              lineId: entry.id,
            );
      if (engine != _engineSource || !isLineInCurrentSession(entry)) return;
      _textService.updateLineAudio(
        entry.id,
        status: TexthookerLineAudioStatus.missing,
        fallbackReason: reason,
      );
      final (GalHookEventSeverity, String, String) event = switch (reason) {
        kGalLineNoVoiceReason => (
          GalHookEventSeverity.info,
          'audio.line_no_voice',
          'No PCM was active at this line; treating it as unvoiced',
        ),
        kGalCleanSourceSuppressedReason => (
          GalHookEventSeverity.info,
          'audio.loopback_suppressed',
          'System loopback audio was suppressed by the clean-source policy',
        ),
        _ => (
          GalHookEventSeverity.warning,
          'audio.utterance_not_found',
          'No engine utterance matched the captured line',
        ),
      };
      _record(
        event.$1,
        'match',
        event.$2,
        event.$3,
        details: <String, Object?>{'lineId': entry.id, 'seq': line.seq},
      );
    }
  }

  /// 引擎 PCM 窗口内没抓到这句语音时，区分「这句本来就没配音」与「疑似漏抓」。
  ///
  /// 证据来自 [EngineHookGalAudioSource.listAudioTracks]：`avgEnergy >= 0` 表示该轨
  /// 在**该句文本时刻窗**（native `[ts-150, ts+450]`）内确有 16-bit clip——
  /// - 候选轨（未被排除、且未被逐轨锁定到别的轨）在该时刻有能量 → 疑似漏抓，红标提醒；
  /// - 候选轨全部沉默（声音只在被排除的 BGM 轨上，或根本没有）→ 判无配音，灰标不告警。
  /// 这样旁白/选项句不再顶着「missing」红标吓人，真正的抓取失败也不会被无配音淹没。
  Future<String> _classifyEnginePcmMiss(
    EngineHookGalAudioSource engine,
    int timestampMs, {
    String? lineId,
  }) async {
    // 资源原件仍在配对窗内，本身就是「这句本该有语音」的直接证据；
    // 切掉 loopback 后不能因 PCM 轨暂时为空就把它降格成「无配音」。
    if (lineId != null && _pendingResourceMatches.containsKey(lineId)) {
      return 'utterance_not_found';
    }
    if (timestampMs <= 0) return 'utterance_not_found';
    try {
      final List<GalAudioTrack> tracks = await engine.listAudioTracks(
        timestampMs,
      );
      return _hasSoundingCandidateTrack(engine, tracks)
          ? 'utterance_not_found'
          : kGalLineNoVoiceReason;
    } catch (_) {
      return 'utterance_not_found';
    }
  }

  /// 候选轨（未被排除、且未被逐轨锁定到别的轨）在该句时刻窗内是否响过。抽出来供
  /// [_classifyEnginePcmMiss] 与 [_classifySuppressedLoopbackMiss] 共用，保证两条路径
  /// 用的是同一套「什么算候选轨」的定义。
  ///
  /// 判据用 [GalAudioTrack.isSilentAtCue] 而不是 `avgEnergy >= 0`：`avgEnergy == -1`
  /// 有两义（窗内无片段 / 该轨不是 16-bit 算不了能量，见 BUG-1165）。拿它当「有没有
  /// 声音」用，会把一条**真响过的非 16-bit 语音轨**判成静默，于是整句被宣布「无配音」
  /// ——和本 bug 要修的正是同一类错误：把「我判不出」说成「它没有」。
  bool _hasSoundingCandidateTrack(
    EngineHookGalAudioSource engine,
    List<GalAudioTrack> tracks,
  ) {
    final Set<int> excluded = engine.excludedAudioSourcePtrs;
    final int selected = engine.selectedAudioSourcePtr;
    return tracks.any(
      (GalAudioTrack track) =>
          !excluded.contains(track.sourcePtr) &&
          (selected == 0 || track.sourcePtr == selected) &&
          !track.isSilentAtCue,
    );
  }

  /// 干净源策略把整机混音挡掉之后，这一行到底该报什么。
  ///
  /// 铁律：**只有拿到证据才敢说「这句没配音」**。抑制掉唯一可用音源本身不是证据——
  /// 纯 loopback 降级会话里每一行都会走到这里，全标成「无配音」等于把用户的显式降级
  /// 说成「这游戏没配音」；资源模式下的真漏抓也会被同一句话盖掉。
  ///
  /// 证据只认两种：
  /// - 这行还挂着**原件配对在途**（[_pendingResourceMatches]）= 引擎原件通道是活的、
  ///   这行还在等配对，属于「抓过但没配上」，报疑似漏抓而不是没配音；
  /// - 引擎能枚举出该句时刻窗的**非空**候选轨列表 = 能用 [_hasSoundingCandidateTrack] 判有没有
  ///   声音。空列表不是证据（资源模式根本不枚举 PCM 环），不得据此宣称无配音。
  ///
  /// 两种都拿不到 → [kGalCleanSourceSuppressedReason]，如实说是策略挡掉了本会话唯一
  /// 可用的音源，而不是替游戏宣布这句没有配音。
  Future<String> _classifySuppressedLoopbackMiss({
    required String lineId,
    required EngineHookGalAudioSource? engine,
    required int timestampMs,
  }) async {
    if (_pendingResourceMatches.containsKey(lineId)) {
      return 'utterance_not_found';
    }
    if (engine != null && timestampMs > 0) {
      try {
        final List<GalAudioTrack> tracks = await engine.listAudioTracks(
          timestampMs,
        );
        if (tracks.isNotEmpty) {
          return _hasSoundingCandidateTrack(engine, tracks)
              ? 'utterance_not_found'
              : kGalLineNoVoiceReason;
        }
      } catch (_) {
        // 枚举失败同样不是「没配音」的证据，落到下面的如实说明。
      }
    }
    return kGalCleanSourceSuppressedReason;
  }

  void _promoteLateResourceAudio(
    EngineHookGalAudioSource engine, {
    required int pollGeneration,
  }) {
    if (!_isCurrentPoll(engine, pollGeneration)) return;
    if (_state.audioBackend == GalHookAudioBackend.gameResource) return;
    for (final MapEntry<String, int> line in _lineTimestampCache.entries) {
      if (!_isCurrentPoll(engine, pollGeneration)) return;
      final int? textEventId = _lineTextEventIdCache[line.key];
      if (textEventId == null) continue;
      // 用户已经为这行裁决过音频（补录 / 选轨），晚到的资源不得改回去。
      if (_isUserAdjudicated(line.key)) continue;
      _pendingResourceMatches.putIfAbsent(
        line.key,
        () => (
          timestampMs: line.value,
          textEventId: textEventId,
          eventOwnedOnly:
              _textService.entryById(line.key)?.eventOwnedVoice ?? false,
        ),
      );
    }
    _trimCache(_pendingResourceMatches);
    if (!_isCurrentPoll(engine, pollGeneration)) return;
    _setState(
      _state.copyWith(
        phase: _state.textSignalReceived
            ? GalHookSessionPhase.running
            : GalHookSessionPhase.waitingSignals,
        audioBackend: GalHookAudioBackend.gameResource,
        clearAudioFormat: true,
        clearFallbackReason: true,
        clearLastError: true,
      ),
    );
    if (!_isCurrentPoll(engine, pollGeneration)) return;
    _record(
      GalHookEventSeverity.success,
      'audio',
      'audio.game_resource_late_ready',
      'Late game resource hook is ready and is now the primary audio source',
      details: <String, Object?>{'pid': _state.gamePid},
    );
    if (!_isCurrentPoll(engine, pollGeneration)) return;
    _refreshPendingResourceMatches(engine);
    // audioBackend 已切到 gameResource：立即重刷一次音轨快照并停掉 PCM 低频定时器
    //（BUG-1027，资源模式不进 PCM 环，快照保持一致的空/残留态即可）。
    if (!_isCurrentPoll(engine, pollGeneration)) return;
    _syncTrackAutoRefresh();
  }

  void _refreshPendingResourceMatches(EngineHookGalAudioSource engine) {
    if (!engine.rawVoiceReady || _pendingResourceMatches.isEmpty) return;
    // 本会话见过的最新一句的 hook 时刻（与资源 tick 同一 GetTickCount64 时钟）。
    final int newestLineTs = _lineTimestampCache.values.fold<int>(
      0,
      (int newest, int ts) => ts > newest ? ts : newest,
    );
    final List<String> matched = <String>[];
    for (final MapEntry<
          String,
          ({int timestampMs, int? textEventId, bool eventOwnedOnly})
        >
        pending
        in _pendingResourceMatches.entries) {
      final TexthookerLineEntry? row = _textService.entryById(pending.key);
      if (row?.sourceSequence != pending.value.textEventId ||
          row?.hookTimestampMs != pending.value.timestampMs ||
          _lineTextEventIdCache[pending.key] != pending.value.textEventId ||
          _lineTimestampCache[pending.key] != pending.value.timestampMs) {
        matched.add(pending.key);
        continue;
      }
      if (_isUserAdjudicated(pending.key)) {
        matched.add(pending.key); // 用户已裁决：撤出待匹配集合，不再自动改写。
        continue;
      }
      final int? pendingEventId = pending.value.textEventId;
      final String? resourceId =
          pending.value.eventOwnedOnly && pendingEventId != null
          ? engine.findEventOwnedVoiceResourceId(
              pending.value.timestampMs,
              textEventId: pendingEventId,
            )
          : engine.findPairedVoiceResourceId(
              pending.value.timestampMs,
              textEventId: pending.value.textEventId,
            );
      if (resourceId == null) {
        // BUG-4206：「匹配中」必须有终态。后面已经有一句开始的时刻超出本句的配对
        // 容差（带标资源 ±[kGalVoicePairingWindowMs]，无标记窗更窄），说明播放已经
        // 走过了这句的配对范围，再等也只是一直显示「匹配中」（无配音的旁白句在资源
        // 模式下尤其如此）。只把行状态收束成 missing，不撤出待匹配集合：资源晚落盘
        // 时下一轮仍会把它升格成 matched，制卡路径也照旧按时间戳去找原件。
        if (row?.audioStatus == TexthookerLineAudioStatus.pending &&
            newestLineTs - pending.value.timestampMs >
                kGalVoicePairingWindowMs) {
          _textService.updateLineAudio(
            pending.key,
            status: TexthookerLineAudioStatus.missing,
            fallbackReason: kGalResourceNotPairedReason,
          );
        }
        continue;
      }
      _textService.updateLineAudio(
        pending.key,
        status: TexthookerLineAudioStatus.matched,
        backend: 'game_resource',
        resourceId: resourceId,
      );
      // 资源原件配上后，为这一行排的 loopback 冻结兜底已经无意义：制卡走整段源 Ogg，
      // 那段整机混音永远不会被读取，留着定时器只会到点抓一段纯 BGM 并让制卡按
      // _lineAudioSettleWait 白等（BUG-2127 §2.4）。撤掉它。
      _loopbackFreezeTimers.remove(pending.key)?.resolve();
      _loopbackFreezeStartedAt.remove(pending.key);
      matched.add(pending.key);
    }
    for (final String lineId in matched) {
      _pendingResourceMatches.remove(lineId);
    }
  }

  void _onTextBufferChanged() {
    final List<TexthookerLineEntry> entries = _textService.entries;
    final String? latestId = entries.isEmpty ? null : entries.last.id;
    if (latestId != null && latestId != _lastObservedLineId) {
      final TexthookerLineEntry latest = entries.last;
      if (_state.knifeTextServiceIniPath != null &&
          (latest.textThreadKey?.startsWith('knife:') ?? false)) {
        // 台词服务其实开着（例如用户自己带了 -t）：提示作废。
        _state = _state.copyWith(clearKnifeTextServiceIniPath: true);
      }
      if (latest.source != TexthookerLineSource.engineHook) {
        _record(
          GalHookEventSeverity.success,
          'text',
          'text.external_line_received',
          'Text line received from external source',
          details: <String, Object?>{
            'lineId': latest.id,
            'source': latest.sourceLabel ?? latest.source.name,
          },
          notify: false,
        );
        if (_state.phase == GalHookSessionPhase.waitingSignals) {
          _state = _state.copyWith(
            phase: GalHookSessionPhase.running,
            textSignalReceived: true,
          );
        } else {
          _state = _state.copyWith(textSignalReceived: true);
        }
        _recordExternalLine(latest);
        _scheduleLoopbackFreeze(latest);
      }
    } else if (latestId != null) {
      final TexthookerLineEntry latest = entries.last;
      // 同一行文本变了 = 外部行被渐进折叠（OCR 游戏模式的打字机续写：先识别到半句、再识别到
      // 整句，台词流把它并进最早那条、沿用其 id）。字数门按整行前缀算增量
      // （[GalgameLineCharCounter.countLine] / 学习门的前缀续写判据），所以把整句再记一次，
      // 只补新尾巴；不重排回录冻结——这一句的起点没变。引擎行的增量由上游折叠
      // （[_recordEngineDelta]）记，这里不碰。
      if (latest.source != TexthookerLineSource.engineHook &&
          latest.text != _lastObservedLineText) {
        _recordExternalLine(latest);
      }
    }
    _lastObservedLineId = latestId;
    _lastObservedLineText = latestId == null ? null : entries.last.text;
    notifyListeners();
  }

  void _onEndpointStatusChanged() => notifyListeners();

  /// 为 [entry] 排一次「延迟冻结」（BUG-1101），并把**之前各行**的 loopback 窗口在此刻
  /// 收口（[_closeEarlierLoopbackWindows]）。
  ///
  /// `grabRecent(backMs)` 的语义是**当前时刻往前** backMs，纯后向、零前向等待
  /// （契约见 [GalAudioSource.grabRecent]）。galgame 的时序恒为「文本先绘制 → 语音随后
  /// 播放」，所以在台词到达那一刻抓，窗口里装的全是**上一句** + BGM，一个本句采样都没有
  /// ——错位一句是旧实现的设计必然，不是抖动。引擎 PCM 路径的 native 窗口本就是前向的
  /// （`grabUtterance`，前向上限 `kUtteranceMaxForwardMs`；但**调用时刻**同样太早，见
  /// BUG-1109 的 [_settleLineUtterance]），Loopback 必须对称：记下 t0，等到
  /// t0+[_loopbackFreezeDelay] 先冻一份 `[t0-preRoll, t0+delay]`。
  ///
  /// 这份 4s 冻结只是**暂定稿**：一句话的真实右界是下一句到达，不是「语音一般不超过
  /// 4 秒」。旧实现在这里永久定格，长句因此一律只剩 4s+1s 预卷 = 5s（用户报：句子长
  /// 的卡音频被截、短的完整）。冻结之后窗口继续张开（[_scheduleLoopbackExtension]），
  /// 下一句到达时按真实时长定稿，迟迟没有下一句时到 [_loopbackLineMax] 定稿。
  ///
  /// 等待刻意放在串行音频队列**之外**：在队列里 sleep 会把后续台词的抓取和制卡一起堵住。
  /// 文本上屏完全不受影响，只有音频后补。
  void _scheduleLoopbackFreeze(TexthookerLineEntry entry) {
    // 新的一句到了 = 之前各句的右界。放在下面的守卫之前：这一句本身被裁决 / 已在冻结，
    // 都不改变「前面那句到此为止」这个事实。
    _closeEarlierLoopbackWindows(entry.id);
    // 策略守卫放在这里而不是只放调用点：[_settleLineUtterance] 的收敛路径也会排
    // 冻结，漏一个调用点就等于「禁止降级」在某条路径上静默失效。
    if (!_state.audioFallbackPolicy.allowsLoopback ||
        _audioSource is! LoopbackGalAudioSource ||
        !isLineInCurrentSession(entry) ||
        _isUserAdjudicated(_liveLineId(entry.id)) ||
        _loopbackFreezeTimers.containsKey(entry.id) ||
        _loopbackCacheInFlight.contains(entry.id)) {
      return;
    }
    final DateTime startedAt = _now();
    _loopbackFreezeStartedAt[entry.id] = startedAt;
    _trimCache(_loopbackFreezeStartedAt);
    final int backMs = _loopbackFreezeDelay.inMilliseconds + _loopbackPreRollMs;
    late final _LoopbackFreeze freeze;
    freeze = _LoopbackFreeze(
      Timer(_loopbackFreezeDelay, () {
        // 到点也要 resolve：等待方等的是「这一行的冻结结束了」，到点与提前收束同义。
        if (identical(_loopbackFreezeTimers[entry.id], freeze)) {
          _loopbackFreezeTimers.remove(entry.id);
        }
        freeze.resolve();
        // 起点取表里的值：行合并（[_foldLine]）会把起点挪成被吞行里最早的那个。
        final DateTime windowStart =
            _loopbackFreezeStartedAt[entry.id] ?? freeze.startedAt;
        unawaited(
          _audioQueue.enqueue<bool>(
            () async {
              await _cacheLoopbackForLine(entry, backMs: backMs);
              return true;
            },
            buildFailure: (Object error, StackTrace stack) => false,
            onError: (Object error, StackTrace stack) => _record(
              GalHookEventSeverity.error,
              'match',
              'audio.loopback_freeze_exception',
              'Delayed loopback freeze failed',
              details: <String, Object?>{'lineId': entry.id, 'error': '$error'},
            ),
          ),
        );
        // **同步**接上续张：若等冻结作业跑完再排，下一句恰好在两者之间到达时就没有
        // 可收口的窗口，续张会一路开到上限，把后面几句的混音收进这一句。
        _scheduleLoopbackExtension(entry, startedAt: windowStart);
      }),
      startedAt: startedAt,
      deadline: startedAt.add(_loopbackFreezeDelay),
    );
    _loopbackFreezeTimers[entry.id] = freeze;
  }

  /// 新的一句 [newLineId] 到达：除它之外所有还开着的 loopback 窗口（暂定冻结或续张）
  /// 一律以**此刻**为右界定稿。
  ///
  /// 右界必须是到达时刻本身：`grabRecent` 只能取「现在往前」，回取作业排在串行队列里，
  /// 真正执行时环里已经录进了下一句的开头。所以记下 [boundary]，取完再把 boundary
  /// 之后的那一截切掉（[_cacheLoopbackForLine] 的 `windowEnd`）。
  void _closeEarlierLoopbackWindows(String newLineId) {
    if (_audioSource is! LoopbackGalAudioSource) return;
    final DateTime boundary = _now();
    for (final MapEntry<String, _LoopbackFreeze> open
        in _loopbackFreezeTimers.entries.toList()) {
      if (open.key == newLineId) continue;
      _loopbackFreezeTimers.remove(open.key);
      open.value.resolve();
      final TexthookerLineEntry? line = _textService.entryById(open.key);
      final DateTime windowStart =
          _loopbackFreezeStartedAt[open.key] ?? open.value.startedAt;
      if (line == null) {
        _loopbackFreezeStartedAt.remove(open.key);
        continue;
      }
      // 暂定冻结还没到点就被下一句截断：这是它的**首份**音频，取空要如实标 missing；
      // 续张只是在已冻结的那份上加长，取空 / 取短都保持原样。
      final bool onlyIfLonger = open.value.extension;
      unawaited(
        _audioQueue.enqueue<bool>(
          () async {
            final int elapsedMs = _now().difference(windowStart).inMilliseconds;
            final int backMs = (elapsedMs + _loopbackPreRollMs)
                .clamp(_loopbackMinBackMs, _loopbackRingCapacityMs)
                .toInt();
            await _cacheLoopbackForLine(
              line,
              backMs: backMs,
              onlyIfLonger: onlyIfLonger,
              windowEnd: boundary,
            );
            return true;
          },
          buildFailure: (Object error, StackTrace stack) => false,
          onError: (Object error, StackTrace stack) => _record(
            GalHookEventSeverity.error,
            'match',
            'audio.loopback_close_exception',
            'Loopback line window close failed',
            details: <String, Object?>{'lineId': open.key, 'error': '$error'},
          ),
        ),
      );
    }
  }

  /// 提前收束 [lineId] 的延迟冻结 / 续张：按**真实已等待时长**回取，而不是白等满窗口。
  /// 制卡（用户现在就要这段声音）与引擎 PCM 升格（音源即将换走）都用它。
  /// 已经定稿 / 没排过的行是 no-op。
  ///
  /// BUG-1287 — 「现在就要」不等于「就此定格」。用户在台词播到中后段才查词/制卡时，
  /// elapsedMs 可能只有一秒多，回取到的自然只有这句语音的前半段。旧实现在这里
  /// `timer.cancel()` 之后就再也不碰这一行，那半句话被永久钉死。因此收束之后重新接上
  /// 续张（[_scheduleLoopbackExtension]）：立刻给出能用的，窗口真正收口（下一句 /
  /// 上限）时若拿到更长的再覆盖。这与引擎 PCM 路径的 [_settleLineUtterance] 是同一条
  /// 纪律。
  Future<void> _flushLoopbackFreeze(String lineId, {bool settle = true}) async {
    final _LoopbackFreeze? freeze = _loopbackFreezeTimers.remove(lineId);
    if (freeze == null) return;
    freeze.resolve();
    final TexthookerLineEntry? entry = _textService.entryById(lineId);
    if (entry == null) {
      _loopbackFreezeStartedAt.remove(lineId);
      return;
    }
    final DateTime windowStart =
        _loopbackFreezeStartedAt[lineId] ?? freeze.startedAt;
    final int elapsedMs = _now().difference(windowStart).inMilliseconds;
    final int backMs = (elapsedMs + _loopbackPreRollMs)
        .clamp(_loopbackMinBackMs, _loopbackRingCapacityMs)
        .toInt();
    await _cacheLoopbackForLine(
      entry,
      backMs: backMs,
      onlyIfLonger: freeze.extension,
    );
    if (settle) {
      _scheduleLoopbackExtension(entry, startedAt: windowStart);
    }
  }

  /// 为已冻结过暂定稿的 [entry] 接上「窗口续张」：到 `startedAt + [_loopbackLineMax]`
  /// 再按完整长度取一次（只在更长时覆盖）。下一句先到时由
  /// [_closeEarlierLoopbackWindows] 提前以到达时刻定稿——那才是这句话真正的右界。
  ///
  /// 复用 [_loopbackFreezeTimers] 装这只定时器，因此会话结束 / 禁止降级
  /// （[_cancelLoopbackFreezes]）、用户补录与选轨（各自 remove 该 lineId）都能像取消
  /// 普通冻结一样把它取消掉，不需要第二套生命周期。
  void _scheduleLoopbackExtension(
    TexthookerLineEntry entry, {
    required DateTime startedAt,
  }) {
    final DateTime deadline = startedAt.add(_loopbackLineMax);
    final int remainingMs = deadline.difference(_now()).inMilliseconds;
    // 已经张满上限才收束的，续张取不到任何新东西。
    if (remainingMs <= 0) return;
    if (!_state.audioFallbackPolicy.allowsLoopback ||
        _audioSource is! LoopbackGalAudioSource ||
        !isLineInCurrentSession(entry) ||
        _isUserAdjudicated(_liveLineId(entry.id)) ||
        _resourceIdForLine(_liveLineId(entry.id)) != null ||
        _loopbackFreezeTimers.containsKey(entry.id)) {
      return;
    }
    late final _LoopbackFreeze extension;
    extension = _LoopbackFreeze(
      Timer(Duration(milliseconds: remainingMs), () {
        if (identical(_loopbackFreezeTimers[entry.id], extension)) {
          _loopbackFreezeTimers.remove(entry.id);
        }
        extension.resolve();
        unawaited(
          _audioQueue.enqueue<bool>(
            () async {
              final int elapsedMs = _now().difference(startedAt).inMilliseconds;
              await _cacheLoopbackForLine(
                entry,
                backMs: (elapsedMs + _loopbackPreRollMs)
                    .clamp(_loopbackMinBackMs, _loopbackRingCapacityMs)
                    .toInt(),
                onlyIfLonger: true,
                windowEnd: deadline,
              );
              return true;
            },
            buildFailure: (Object error, StackTrace stack) => false,
            onError: (Object error, StackTrace stack) => _record(
              GalHookEventSeverity.error,
              'match',
              'audio.loopback_settle_exception',
              'Delayed loopback settle failed',
              details: <String, Object?>{'lineId': entry.id, 'error': '$error'},
            ),
          ),
        );
      }),
      startedAt: startedAt,
      deadline: deadline,
      extension: true,
    );
    _loopbackFreezeTimers[entry.id] = extension;
  }

  /// 收束所有待冻结行（音源即将被换走时调用；此刻还持有旧 Loopback）。
  ///
  /// 这里**不补排** BUG-1287 的补全：补全靠的就是这个 Loopback 源再多录一会儿，而
  /// 调用方的下一步正是把它换掉——排了也只会在到点时被音源检查挡掉，白留一只定时器。
  Future<void> _flushAllLoopbackFreezes() async {
    for (final String lineId in _loopbackFreezeTimers.keys.toList()) {
      await _flushLoopbackFreeze(lineId, settle: false);
    }
  }

  /// 丢弃所有待冻结行（会话结束/重启）。
  void _cancelLoopbackFreezes() {
    // **resolve 而不是只 cancel**：会话结束时还挂在 `_awaitLineAudioSettled` 上的制卡
    // 必须当场醒来。旧实现只 cancel，等待方那条 `while (containsKey(...))` 轮询会一直
    // 空转到预算耗尽——这正是把定时器与等待点焊成一对要消掉的那类洞。
    for (final _LoopbackFreeze freeze in _loopbackFreezeTimers.values) {
      freeze.resolve();
    }
    _loopbackFreezeTimers.clear();
    _loopbackFreezeStartedAt.clear();
  }

  Future<void> _cacheLoopbackForLine(
    TexthookerLineEntry entry, {
    required int backMs,
    // BUG-1287 — 补全模式（[_scheduleLoopbackExtension]）：这一取是**锦上添花**，只有
    // 拿到更长的切片才覆盖，取空或取短都保持已冻结的结果不动。普通冻结走 false。
    bool onlyIfLonger = false,
    // 窗口右界（下一句到达 / 续张上限）。回取作业在队列里排队期间录进环的声音属于
    // 下一句，取完按「现在 - windowEnd」切掉尾巴。null = 右界就是现在（制卡收束）。
    DateTime? windowEnd,
  }) async {
    final GalAudioSource? source = _audioSource;
    if (source is! LoopbackGalAudioSource ||
        !isLineInCurrentSession(entry) ||
        // 用户裁决与已配到的原始资源都优先：延迟冻结到点时它们可能已经落定，
        // 这一段回环混音绝不能反过来把它们盖掉。
        _isUserAdjudicated(_liveLineId(entry.id)) ||
        _resourceIdForLine(_liveLineId(entry.id)) != null ||
        !_loopbackCacheInFlight.add(entry.id)) {
      return;
    }
    try {
      final GalAudioSlice? grabbed = await source.grabRecent(backMs);
      // 右界之后的那截切掉，再裁语音结束后的底噪尾巴：窗口右界不再是「4 秒」而是
      // 「下一句 / 制卡时刻」，停在一句上越久，尾巴上就越长一段 BGM / 静音。
      final GalAudioSlice? slice = grabbed == null
          ? null
          : trimLoopbackTrailingFloor(
              windowEnd == null
                  ? grabbed
                  : dropPcmTailMs(
                      grabbed,
                      _now().difference(windowEnd).inMilliseconds,
                    ),
            );
      if (slice == null || slice.isEmpty || _audioSource != source) {
        // BUG-1287 — 补全取空只说明「这次没拿到更好的」，提前收束时冻下来的那段短
        // 语音仍然有效。把它标 missing 等于用一次失败的加取，毁掉一份已经能用的音频。
        if (!onlyIfLonger) {
          _markLineAudioMissing(entry.id, 'loopback_line_slice_unavailable');
        }
        return;
      }
      if (onlyIfLonger) {
        final GalAudioSlice? existing = _lineVoiceCache[entry.id];
        if (existing != null && slice.pcm.length <= existing.pcm.length) {
          return;
        }
      }
      if (!_cacheLineVoiceIfLonger(entry.id, slice)) return;
      // BUG-5550：切片只证明「电脑在出声」，不证明「这句有配音」。先标检测中，人声
      // 检测落定后再改成有 / 无人声（[_classifyLoopbackLineVoice]）。
      _textService.updateLineAudio(
        _liveLineId(entry.id),
        status: TexthookerLineAudioStatus.fallback,
        backend: 'system_loopback',
        durationMs: (slice.pcm.length * 1000) ~/ slice.format.byteRate,
        fallbackReason: kGalLoopbackVoiceCheckingReason,
      );
      _record(
        GalHookEventSeverity.info,
        'match',
        'audio.loopback_line_locked',
        'System loopback audio was locked to the captured line',
        details: <String, Object?>{'lineId': entry.id, 'backMs': backMs},
      );
      // 检测放在串行音频队列之外：它要几百毫秒，排在队列里会堵住后面几句的回取。
      unawaited(_classifyLoopbackLineVoice(entry.id, slice));
    } finally {
      _loopbackCacheInFlight.remove(entry.id);
      _loopbackFreezeStartedAt.remove(entry.id);
    }
  }

  /// 给刚锁定的 loopback 切片 [slice] 做人声检测，把结论写回该行（BUG-5550）。
  ///
  /// 只为「仍挂着这份切片、仍在检测中」的行落结论：检测期间被更长的切片（续张）、
  /// 资源原件、用户补录 / 选轨换掉的，结论作废——新切片自有它自己的那次检测。
  Future<void> _classifyLoopbackLineVoice(
    String lineId,
    GalAudioSlice slice,
  ) async {
    final GalLoopbackVoiceDetector? detector = _loopbackVoiceDetector;
    bool? speech;
    if (detector != null) {
      try {
        speech = await detector.hasSpeech(slice, leadInMs: _loopbackPreRollMs);
      } on Object catch (error) {
        _record(
          GalHookEventSeverity.warning,
          'match',
          'audio.loopback_voice_detect_failed',
          'Voice detection on the loopback slice failed',
          details: <String, Object?>{'lineId': lineId, 'error': '$error'},
        );
      }
    }
    final String liveId = _liveLineId(lineId);
    final TexthookerLineEntry? line = _textService.entryById(liveId);
    if (line == null ||
        !identical(_lineVoiceCache[liveId], slice) ||
        line.audioStatus != TexthookerLineAudioStatus.fallback ||
        line.fallbackReason != kGalLoopbackVoiceCheckingReason) {
      return;
    }
    final String reason = switch (speech) {
      true => kGalLoopbackVoiceDetectedReason,
      false => kGalLineNoVoiceReason,
      null => kGalLoopbackVoiceUnverifiedReason,
    };
    _textService.updateLineAudio(
      liveId,
      status: TexthookerLineAudioStatus.fallback,
      backend: line.audioBackend,
      durationMs: line.audioDurationMs,
      fallbackReason: reason,
    );
    _record(
      GalHookEventSeverity.info,
      'match',
      'audio.loopback_voice_classified',
      'Voice detection classified the loopback slice',
      details: <String, Object?>{'lineId': liveId, 'reason': reason},
    );
  }

  void _markLineAudioMissing(String lineId, String reason) {
    _textService.updateLineAudio(
      lineId,
      status: TexthookerLineAudioStatus.missing,
      fallbackReason: reason,
    );
    _record(
      GalHookEventSeverity.warning,
      'audio',
      'audio.capture_missing',
      'No audio was available for the selected line',
      details: <String, Object?>{'lineId': lineId, 'reason': reason},
    );
  }

  void _fail(
    String stage,
    String code,
    String message, {
    Map<String, Object?> details = const <String, Object?>{},
    GalHookInjectorFailure failure = GalHookInjectorFailure.none,
    String detail = '',
  }) {
    _setState(
      _state.copyWith(
        phase: GalHookSessionPhase.error,
        lastError: message,
        injectorFailure: failure,
        injectorDetail: detail,
        audioBackend: GalHookAudioBackend.none,
        clearAudioFormat: true,
      ),
    );
    _record(GalHookEventSeverity.error, stage, code, message, details: details);
  }

  /// 超分**此刻应该挂在哪个游戏窗口上** —— 开与关唯一的共同判据。
  ///
  /// 这是本轮修复的核心。此前「开」挂在 `_setState` 的窗口「无 → 有」跃迁上、「关」
  /// 挂在 `stopCapture` / `close` 的方法调用点上，两边判据不同源，于是长出三个特殊
  /// 情况：① `stopCapture` 的 idle 早退分支在通知结束之前就 return，Magpie 成孤儿；
  /// ② `keepBinding: true` 保留 `boundWindow`，「无 → 有」跃迁第二局永远不再发生，
  /// 超分静默失效；③ 正常退出根本没人调 `close`。把两边收回同一个纯函数判据后，这三
  /// 类特殊情况一次性消失 —— 没有分支可漏，因为压根没有分支。
  ///
  /// 判据本身：**会话真的在跑**（phase 不是 idle）**且**绑定了游戏窗口。只在窗口列表
  /// 里选中一个窗口（phase 仍 idle）不算 —— 那时用户还没开始玩，没有理由动他的显示。
  @visibleForTesting
  static int? magpieUpscalingTargetHwnd(GalHookSessionState state) {
    final ExternalWindowInfo? window = state.boundWindow;
    if (window == null) return null;
    if (state.phase == GalHookSessionPhase.idle) return null;
    return window.hwnd;
  }

  /// 测试接缝：直接把会话置成给定状态（布局测试要「捕获中」的版面，不必真起
  /// helper / 注入链路）。生产代码不调用；测试 tearDown 置回 `GalHookSessionState()`。
  @visibleForTesting
  void debugSetStateForTesting(GalHookSessionState next) => _setState(next);

  void _setState(GalHookSessionState next) {
    _state = next;
    _syncMagpieUpscaling();
    _syncWindowRecording();
    notifyListeners();
  }

  /// 滚动录制**此刻应该挂在哪个游戏窗口上**——与超分同一判据（会话真的在跑且绑定了
  /// 游戏窗口）。录制持续在后台保留最近几十秒的低频 JPEG 帧，制卡「视频片段」模式
  /// 据此导出**台词出现到制卡时刻**的画面；不录就只能拍制卡之后的画面。
  @visibleForTesting
  static int? windowRecordingTargetHwnd(GalHookSessionState state) =>
      magpieUpscalingTargetHwnd(state);

  void _syncWindowRecording() {
    final int? target = windowRecordingTargetHwnd(_state);
    final int? armed = _windowRecordingArmedHwnd;
    if (target == armed) return;
    _windowRecordingArmedHwnd = target;
    if (armed != null) _enqueueWindowRecordingWork(_stopWindowRecordingSafely);
    if (target != null) {
      _enqueueWindowRecordingWork(() => _startWindowRecordingSafely(target));
    }
  }

  void _enqueueWindowRecordingWork(Future<void> Function() job) {
    final Future<void> next = _windowRecordingWork.then((_) => job());
    _windowRecordingWork = next.catchError((Object _) {});
    unawaited(next);
  }

  /// 仅测试：等录制开/关边沿队列排空。
  @visibleForTesting
  Future<void> get windowRecordingSettled => _windowRecordingWork;

  /// 仅测试：当前挂着录制的窗口 hwnd（null = 没录）。
  @visibleForTesting
  int? get windowRecordingArmedHwnd => _windowRecordingArmedHwnd;

  /// 销毁前停录并**等它真的停完**。录制器随进程死亡，不需要像超分那样登记退出清理。
  Future<void> shutdownWindowRecording() async {
    if (_windowRecordingArmedHwnd != null) {
      _windowRecordingArmedHwnd = null;
      _enqueueWindowRecordingWork(_stopWindowRecordingSafely);
    }
    await _windowRecordingWork;
  }

  /// 录制是锦上添花：起不来（非 Windows / 窗口不可捕获）只记事件，不影响会话。
  Future<void> _startWindowRecordingSafely(int hwnd) async {
    bool started = false;
    Object? failure;
    try {
      started = await _startWindowRecording(hwnd: hwnd);
    } catch (error) {
      failure = error;
    }
    if (started) return;
    _record(
      GalHookEventSeverity.info,
      'window',
      'window.recording_unavailable',
      'Rolling window recording did not start; video-clip cards fall back '
          'to animation/still capture',
      details: <String, Object?>{
        'hwnd': hwnd,
        if (failure != null) 'error': '$failure',
      },
      notify: false,
    );
  }

  Future<void> _stopWindowRecordingSafely() async {
    try {
      await _stopWindowRecording();
    } catch (_) {}
  }

  static Future<bool> _defaultStartWindowRecording({required int hwnd}) =>
      WindowCaptureChannel.startWindowRecording(hwnd: hwnd);

  static Future<void> _defaultStopWindowRecording() =>
      WindowCaptureChannel.stopWindowRecording();

  /// 把超分的实际状态对齐到 [magpieUpscalingTargetHwnd]。开与关走**同一条**路，所以
  /// 不存在「某条早退分支忘了关」。fire-and-forget（超分绝不阻塞状态更新），但每条
  /// 边沿都排进 [_magpieWork]，退出 / [close] 可以 await 它真的收完。
  void _syncMagpieUpscaling() {
    final int? target = magpieUpscalingTargetHwnd(_state);
    final int? armed = _magpieArmedHwnd;
    if (target == armed) return;
    _magpieArmedHwnd = target;
    // 换窗口 = 先关旧的再开新的，顺序由队列保证。
    if (armed != null) _enqueueMagpieWork(_notifyMagpieSessionEnded);
    if (target != null) {
      _enqueueMagpieWork(() => _notifyMagpieWindowReady(target));
    }
  }

  /// 仅测试：等超分的开 / 关边沿队列排空。生产代码不该 await 它（那会让状态更新
  /// 等在一个跨进程操作上），退出路径用 [shutdownMagpieUpscaling]。
  @visibleForTesting
  Future<void> get magpieUpscalingSettled => _magpieWork;

  /// 仅测试：当前挂着超分的窗口 hwnd（null = 没挂）。
  @visibleForTesting
  int? get magpieArmedHwnd => _magpieArmedHwnd;

  void _enqueueMagpieWork(Future<void> Function() job) {
    final Future<void> next = _magpieWork.then((_) => job());
    _magpieWork = next.catchError((Object _) {});
    unawaited(next);
  }

  /// 退出 / 销毁前把超分收干净，并**等它真的收完**。
  ///
  /// 为什么必须显式登记进 [ExitFlushRegistry]：桌面点 X 走 `exit(0)` 快杀，[close] 在
  /// fushi/lib 里一次都没被调用过。不接这一步，我们 detached 起的 Magpie 会活过 Fushi
  /// 的死亡，配置里那条 `autoScale=Fullscreen` 也留着 —— 用户下次**不经 Fushi**双击
  /// 游戏就被自动全屏超分，那是我们没被授权做的事。
  Future<void> shutdownMagpieUpscaling() async {
    if (_magpieArmedHwnd != null) {
      _magpieArmedHwnd = null;
      _enqueueMagpieWork(() => _notifyMagpieSessionEnded(urgent: true));
    }
    await _magpieWork;
  }

  /// 把「游戏窗口就绪」转给超分编排器。**吞掉一切异常**：超分是锦上添花，它出问题
  /// 不能让 hook 会话跟着倒。
  Future<void> _notifyMagpieWindowReady(int hwnd) async {
    try {
      await _magpieUpscaling?.onGameWindowReady(hwnd: hwnd);
    } catch (_) {}
  }

  /// 会话收尾时关掉超分（关 autoScale profile + 退出我们自己起的 Magpie）。同样吞异常。
  Future<void> _notifyMagpieSessionEnded({bool urgent = false}) async {
    try {
      await _magpieUpscaling?.onSessionEnded(urgent: urgent);
    } catch (_) {}
  }

  void _record(
    GalHookEventSeverity severity,
    String stage,
    String code,
    String summary, {
    Map<String, Object?> details = const <String, Object?>{},
    bool notify = true,
  }) {
    _events.add(
      GalHookEvent(
        id: _eventId++,
        timestamp: _now(),
        severity: severity,
        stage: stage,
        code: code,
        summary: summary,
        details: Map<String, Object?>.unmodifiable(details),
      ),
    );
    if (_events.length > _eventLimit) {
      _events.removeRange(0, _events.length - _eventLimit);
    }
    if (notify) notifyListeners();
  }

  /// 逐行语音缓存的**唯一**写入口：只在比缓存里那份更长时才写，并把 id 过一遍
  /// [_liveLineId]。
  ///
  /// 为什么必须收在写入点：折叠让「被吞那条」和「合并结果那条」的两条 settle 循环
  /// 并发写同一个 key，各自的局部 `bestBytes` 互相看不见——「缓存单调变长」这条
  /// 不变式在局部变量里守不住，短的那份会把长的盖掉。
  /// 返回是否真的写了，调用方据此决定要不要跟着推 `updateLineAudio`。
  bool _cacheLineVoiceIfLonger(String lineId, GalAudioSlice slice) {
    final String liveId = _liveLineId(lineId);
    final GalAudioSlice? existing = _lineVoiceCache[liveId];
    if (existing != null && slice.pcm.length <= existing.pcm.length) {
      return false;
    }
    _lineVoiceCache[liveId] = slice;
    _trimCache(_lineVoiceCache);
    return true;
  }

  void _trimCache<T>(Map<String, T> cache) {
    while (cache.length > _voiceCacheMax) {
      cache.remove(cache.keys.first);
    }
  }
}

/// 一行正在冻结的 loopback：定时器 **+ 「冻结结束」的等待点**。
///
/// 两者必须成对存在。此前等待方写的是
/// `while (timers.containsKey(id)) await Future.delayed(100ms)`——轮询把「冻结结束」
/// 这个事件退化成了「隔一会儿去看一眼」，制卡因此最多白等 100ms；更要命的是叫醒
/// 等待方这件事被摊派给了六个各自独立的移除点，漏一个就是永久空转到预算耗尽。
/// 把 completer 焊在 timer 旁边之后，「从表里移除」与「叫醒等待方」成了同一个动作。
class _LoopbackFreeze {
  _LoopbackFreeze(
    this.timer, {
    required this.startedAt,
    required this.deadline,
    this.extension = false,
  });

  final Timer timer;

  /// 这一行 loopback 窗口的起点（台词到达时刻）。随定时器一起走：暂定冻结作业结束后
  /// `_loopbackFreezeStartedAt` 里的那一项会被清掉，续张 / 收口仍要知道从哪算起。
  final DateTime startedAt;

  /// 本定时器到点的时刻。
  final DateTime deadline;

  /// true = 暂定冻结之后的「窗口续张」（只在更长时覆盖、制卡不必等它）；false = 首份
  /// 暂定冻结。
  final bool extension;
  final Completer<void> done = Completer<void>();

  /// 冻结结束（提前收束 / 到点 / 被裁决取代 / 行被吞并 / 升格成引擎 PCM 都算）。
  /// 幂等。
  void resolve() {
    timer.cancel();
    if (!done.isCompleted) done.complete();
  }
}

/// TyranoScript DOM 的一句（脚本句序号）上的语音组。
class _TyranoDomVoiceGroup {
  _TyranoDomVoiceGroup(this.id);

  /// 组 id（写进文件名的 `fushi_domvoice<id>` 标记）。
  final int id;

  /// 已收到的语音存储路径（去重）。
  final Set<String> storages = <String>{};

  /// 已落盘的资源 ID，按播放顺序；首个是主语音。
  final List<String> resourceIds = <String>[];

  /// 收到的语音事件数。
  int events = 0;

  /// 还在取 / 写的原件数。
  int inFlight = 0;

  /// 取不到的原件数。
  int failed = 0;

  /// 这一句入库后的 texthooker 行 id（续行折叠后指向最新一行）。
  String? lineId;
}

/// 一局 galgame 的动态作品事实。空闲判定靠 hook 字数时钟的 touch（`kActivityMediaGame` /
/// `galgames.id`，与 [GalHookSessionController] 的活动时钟同一身份）。封面只用刮削源给的
/// 远程 URL（`GalgameMetadataDraft.coverUrl`），本地封面不报。
PresenceActivity galgamePresenceActivity(
  GalgameEntry entry, {
  required DateTime startedAt,
  Uri? pageUrl,
}) => PresenceActivity(
  kind: PresenceKind.game,
  subject: PresenceGameSubject(entry.id, adult: entry.isNsfw),
  title: entry.displayName,
  remoteCoverUrl: presenceRemoteCoverUrl(entry.metadata.coverUrl),
  remotePageUrl: pageUrl,
  startedAt: startedAt,
  studyMediaKind: kActivityMediaGame,
  studyMediaKey: entry.id,
);

/// 一部 galgame 在刮削源上的公开条目页（动态「查看作品」按钮的后备链接）：主显示源绑了
/// 外部 id 就用它，否则按 bgm → vndb → dlsite 取第一个绑了的。外链写法只认各源 adapter
/// （`GalgameScrapeController.externalUrl`，与详情页「查看条目」同一处）。
Uri? galgamePresencePageUrl(
  GalgameEntry entry,
  List<GalgameSourceRow> sources,
) {
  Uri? urlOf(GalgameSourceRow row) {
    final GalgameMetadataSource? source = GalgameMetadataSource.fromKey(
      row.source,
    );
    final String? id = row.externalId?.trim();
    if (source == null || id == null || id.isEmpty) return null;
    return presenceRemoteUrl(
      GalgameScrapeController.instance.externalUrl(source, id),
    );
  }

  final GalgameMetadataSource? primary = GalgameMetadataSource.fromKey(
    entry.primarySource,
  );
  final List<GalgameSourceRow> ordered = <GalgameSourceRow>[
    ...sources.where((GalgameSourceRow r) => r.source == primary?.key),
    for (final GalgameMetadataSource s in GalgameMetadataSource.values)
      ...sources.where((GalgameSourceRow r) => r.source == s.key),
  ];
  for (final GalgameSourceRow row in ordered) {
    final Uri? url = urlOf(row);
    if (url != null) return url;
  }
  return null;
}
