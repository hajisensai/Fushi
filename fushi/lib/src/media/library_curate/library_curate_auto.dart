/// AI 库管家的自动路径（spec `docs/specs/2026-11-18-ai-library-curator-design.md` §9）：
/// 入库 / 扫描后去抖跑一趟。**默认关**（用户 2026-11-26）：只有用户自己打开
/// `library_curate_auto` 后才自动跑，默认只有手动触发。
///
/// 触发点是各库页重载 / 来源扫描（[scheduleAutomaticLibraryCurate]），它们只表示
/// 「库可能变了」——书架连阅读进度、合集变化都会重载。真正的「有没有新内容」由
/// 编排器的 [LibraryCurator.runAuto] 按库变化戳判断，没有就什么都不做（BUG-5546）。
///
/// **这是 import 叶子**：只依赖引擎与 fushi_core，不 import `package:fushi` 的任何文件——
/// `AppModel` 与库整理 runner（都在 app 的 import 大环里）要 import 它，它再往回
/// 依赖就会把自己拖进大环（`test/build/import_cycle_guard_test.dart`）。编排器本身
/// （要用操作目录、AI 工具箱）由 `library_curate_host.dart` 组装，经
/// [registerLibraryCuratorProvider] 在根组件登记操作上下文时注入进来。
library;

import 'dart:async';

import 'package:fushi_cli/fushi_cli.dart' show AiCallContext;
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:fushi_core/fushi_core.dart' show CoalescedAsyncRunner;
import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:fushi_engine/ai/ai_key_rotation.dart';
import 'package:fushi_engine/ai/ai_library_organize_assistant.dart';
import 'package:fushi_engine/ai/ai_media_link_assistant.dart';
import 'package:fushi_engine/ai/ai_settings.dart';
import 'package:fushi_engine/ai/ai_video_identity_assistant.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/media/library_curate/library_curator.dart';

/// 各步自己的 AI 指派此刻是否可用（AI 模块关了全按没指派算）。
LibraryCurateAiAvailability libraryCurateAiOf(
  AiSettingsSource prefs, {
  required bool aiModuleEnabled,
}) => aiModuleEnabled
    ? (
        organize: resolveLibraryOrganizeAiProvider(prefs) != null,
        videoIdentify:
            PreferencesAiVideoIdentityAdvisor(prefs).capabilityKey != null,
        mediaLinks: resolveMediaLinkAiProvider(prefs) != null,
      )
    : kLibraryCurateNoAi;

/// 各步 AI 指派此刻的配置指纹（[LibraryCurator.aiConfig]）：三步各自指派的提供商
/// 任一换了提供商 / 模型 / 地址 / key 就变。AI 模块关了为空串。读配置本身：外部 AI 自己做的
/// 那一趟换上的占位不是配置变化，混进来会让停用记录对不上、提前解除。
String libraryCurateAiConfigOf(
  AiSettingsSource prefs, {
  required bool aiModuleEnabled,
}) => aiModuleEnabled
    ? <String>[
        for (final AiFeature feature in const <AiFeature>[
          AiFeature.libraryOrganize,
          AiFeature.videoIdentify,
          AiFeature.mediaLinks,
        ])
          aiProviderConfigFingerprint(
            prefs.configuredAiFeatureProvider(feature),
          ),
      ].join('/')
    : '';

/// 自动路径的 AI 此刻是不是停用着（设置页据此说明原因）：返回生效中的停用，没有 /
/// 已经不生效（配置换过、到期）为 null。[stateJson] 是偏好 `library_curate_state`。
LibraryCurateAiBlock? libraryCurateActiveAiBlock(
  AiSettingsSource prefs, {
  required String stateJson,
  required bool aiModuleEnabled,
  required DateTime now,
}) {
  final LibraryCurateAiBlock? block = LibraryCurateState.decode(
    stateJson,
  ).aiBlock;
  if (block == null) return null;
  return block.activeFor(
        libraryCurateAiConfigOf(prefs, aiModuleEnabled: aiModuleEnabled),
        now.millisecondsSinceEpoch,
      )
      ? block
      : null;
}

LibraryCurator? Function()? _curatorProvider;

/// 根组件登记操作上下文时注入「拿进程级编排器」的函数（`main.dart`）。
void registerLibraryCuratorProvider(LibraryCurator? Function()? provider) =>
    _curatorProvider = provider;

/// 进程级编排器；根组件还没登记时为 null。
LibraryCurator? appLibraryCurator() => _curatorProvider?.call();

final StreamController<LibraryCurateRun> _appRunFinished =
    StreamController<LibraryCurateRun>.broadcast();
StreamSubscription<LibraryCurateRun>? _relaySub;
LibraryCurator? _relayed;

/// 进程级「库管家一趟结束」（含单条重试、撤销）。始终跟着**当前**编排器：编排器
/// 重建（操作上下文换了）后由 [relayLibraryCuratorRuns] 改挂新实例，订阅方不用
/// 重订，也不会在编排器还没建出来时漏订。
Stream<LibraryCurateRun> get appLibraryCuratorRunFinished =>
    _appRunFinished.stream;

/// 编排器建出 / 换掉时调（`library_curate_host.dart`）：把它的 `runFinished` 转进
/// [appLibraryCuratorRunFinished]，旧实例的转发同时取消。
void relayLibraryCuratorRuns(LibraryCurator? curator) {
  if (identical(curator, _relayed)) return;
  _relayed = curator;
  unawaited(_relaySub?.cancel());
  _relaySub = curator?.runFinished.listen(_appRunFinished.add);
}

/// 自动路径的装配（主进程 `AppModel.initialise()` 里装一次；弹窗 / 悬浮词典进程
/// 不装 = 自动路径什么都不做）。
class LibraryCurateAutoHost {
  const LibraryCurateAutoHost({
    required this.settings,
    required this.autoOn,
    required this.aiModuleEnabled,
    this.curator = appLibraryCurator,
  });

  /// AI 指派（偏好仓库）。
  final AiSettingsSource settings;

  /// 偏好 `library_curate_auto`（默认关，用户自己打开才自动跑）。
  final bool Function() autoOn;
  final bool Function() aiModuleEnabled;

  /// 拿编排器（为 null：这一次不跑）。
  final LibraryCurator? Function() curator;
}

LibraryCurateAutoHost? _autoHost;
Timer? _debounce;

/// 去抖：连续导入 / 扫描合成一趟（与旧的自动整理同一形态）。
const Duration kLibraryCurateAutoDebounce = Duration(seconds: 30);

/// 当前宿主的自动路径。
_AutomaticCurate _auto = _AutomaticCurate(null);

void installLibraryCurateAutomatic(LibraryCurateAutoHost? host) {
  _autoHost = host;
  // 旧宿主还在等的那一趟（与待补的）发现宿主换了会自己收场，不占新宿主的位置。
  _auto = _AutomaticCurate(host);
  _debounce?.cancel();
  _debounce = null;
}

/// 自动路径此刻接管入库后的自动任务吗：装了宿主且开关开着（默认关）。接管时旧的
/// 「导入后自动整理」不再单独跑——库管家第一阶段就是同一个整理（两套自动任务不
/// 重复跑）。
bool libraryCurateAutoOwnsTriggers() =>
    _autoHost != null && _autoHost!.autoOn();

/// spec §9：开关开着也只对已经配了提供商的用户生效——三步一个 AI 都没指派时自动
/// 路径什么都不跑。
bool _autoEnabled(LibraryCurateAutoHost? host) {
  if (host == null || !host.autoOn()) return false;
  final LibraryCurateAiAvailability ai = libraryCurateAiOf(
    host.settings,
    aiModuleEnabled: host.aiModuleEnabled(),
  );
  return ai.organize || ai.videoIdentify || ai.mediaLinks;
}

/// 流水线之后的 AI 助手自动复查（spec `docs/specs/2026-11-22-ai-library-agent-design.md`
/// §7）。实现（`library_agent_review.dart`）要用操作上下文、在 import 大环外，经
/// [registerLibraryAgentAutoReviewer] 注入。
abstract interface class LibraryAgentAutoReviewer {
  /// 开关开着、AI 模块开着、「AI 助手」指派了提供商。
  bool get enabled;

  /// 复查一次（内部判断增量 / 全库 / 不必跑；失败自己记日志，不抛）。
  ///
  /// [newItemsOnly]：上一次刚复查完的补跑，只看期间新入库的条目，不接着推没走完的
  /// 全库分段——每次触发只花一份额度。
  Future<void> review({bool newItemsOnly = false});
}

LibraryAgentAutoReviewer? Function()? _reviewerProvider;

/// 根组件登记操作上下文时注入（`main.dart`）。
void registerLibraryAgentAutoReviewer(
  LibraryAgentAutoReviewer? Function()? provider,
) => _reviewerProvider = provider;

LibraryAgentAutoReviewer? _reviewer() {
  final LibraryAgentAutoReviewer? r = _reviewerProvider?.call();
  return r != null && r.enabled ? r : null;
}

/// 入库 / 来源扫描 / 库页加载后调：去抖后跑一趟（只看上一趟之后的新条目），再交 AI
/// 助手复查。不阻塞调用方。
void scheduleAutomaticLibraryCurate() {
  if (!_autoEnabled(_autoHost) && _reviewer() == null) return;
  _debounce?.cancel();
  // 后台任务，不继承触发它的那次调用（外部 AI 导入 / 整理也会触发）。
  _debounce = AiCallContext.detached(
    () => Timer(
      kLibraryCurateAutoDebounce,
      () => unawaited(runAutomaticLibraryCurate()),
    ),
  );
}

/// 跑一趟自动路径（去抖到点后调；测试直接调）：先跑库管家流水线（便宜、证据硬的
/// 部分），再交 AI 助手复查（全局判断，要看到流水线的结果）。
///
/// 触发不丢：自动那趟正在跑时到点的，跑完再补一趟（只看期间的新内容，没做完的活留给
/// 下一次触发）；被手动整理挡住时等它结束再跑——去抖定时器只到点一次，这次放过，期间
/// 入库的就要等下一次触发。手动那趟是被用户取消的则不跑：取消表示现在不想跑，留给下一次
/// 触发。
///
/// 返回最后一趟的结果；流水线没跑、没有新内容或没跑成时为 null。失败只记日志（自动
/// 路径没人看着）。
@visibleForTesting
Future<LibraryCurateRun?> runAutomaticLibraryCurate() {
  _debounce = null;
  return _auto.trigger();
}

/// 一个宿主的自动路径：同一时刻一趟，在跑时到点的补一趟。
class _AutomaticCurate {
  _AutomaticCurate(this._host);

  final LibraryCurateAutoHost? _host;
  late final CoalescedAsyncRunner<LibraryCurateRun?> _runs =
      CoalescedAsyncRunner<LibraryCurateRun?>(_round);

  /// 到点的次数，与其中随用户取消一起放弃的（含已登记待补的）。
  int _triggers = 0;
  int _declined = 0;

  /// 宿主还是装着的那个（没换、没拆）。
  bool get _installed => identical(_auto, this);

  Future<LibraryCurateRun?> trigger() {
    _triggers++;
    return _runs.trigger();
  }

  Future<LibraryCurateRun?> _round() async {
    if (!_installed || _triggers == _declined) return null;
    final bool followUp = _runs.isFollowUp;
    LibraryCurateRun? run;
    if (_autoEnabled(_host)) {
      try {
        run = await _runWhenIdle(_host!, newContentOnly: followUp);
      } on Object catch (error, stack) {
        engineLog.log('libraryCurate.automatic', error, stack);
      }
      if (!_installed || _triggers == _declined) return run;
    }
    final LibraryAgentAutoReviewer? reviewer = _reviewer();
    if (reviewer != null) {
      try {
        await reviewer.review(newItemsOnly: followUp);
      } on Object catch (error, stack) {
        engineLog.log('libraryAgentReview.automatic', error, stack);
      }
    }
    return run;
  }

  /// 等编排器空下来跑一趟。等待期间开关可能关掉、编排器可能重建，每次重新核对。
  Future<LibraryCurateRun?> _runWhenIdle(
    LibraryCurateAutoHost host, {
    required bool newContentOnly,
  }) async {
    while (_installed && _autoEnabled(host)) {
      final LibraryCurator? curator = host.curator();
      if (curator == null) return null;
      try {
        return await curator.runAuto(newContentOnly: newContentOnly);
      } on LibraryCurateBusy {
        if (await curator.whenIdle()) {
          _declined = _triggers;
          return null;
        }
      }
    }
    return null;
  }
}

@visibleForTesting
bool get debugLibraryCurateAutoScheduled => _debounce != null;
