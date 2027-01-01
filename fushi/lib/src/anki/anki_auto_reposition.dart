/// 制卡后自动按词频重排新卡——**调度层**（防抖 + 单飞，无 UI 依赖）。
///
/// 数据流：制卡成功 → [AnkiAutoRepositionScheduler.notifyMined] 收下**后端实际
/// 落卡的牌组名**（`MineOutcome.deckName`）与**新卡的 note id** → 防抖窗口内的多次
/// 制卡合并成一批 → 一次 `plan(onlyNoteIds:)` + `apply` 只把这批新卡插到正确位置
/// （牌组里已有的卡一张都不写）→ 清理过期快照。
///
/// 为什么只写这批新卡（反馈 aA3fKlAm45）：改写一张卡的位置会刷新它的修改时间，而
/// Anki 同步按修改时间裁决卡片冲突。已有新卡可能已在手机上学过、只是电脑还没同步到，
/// 电脑把它当新卡改位置，同步后手机上的学习进度就被覆盖成新卡。刚制的卡只存在于
/// 本机，改它不会和任何设备冲突。
///
/// Fushi 复习没有这个冲突（位置是单独一条字段修改记录，不碰复习记录），而且它的卡可以从没排过位置——
/// 只给新卡写位置反而会让它排到所有没排过的卡前面。所以那一端走整组重排，由
/// `assignNewCardPositions` 只移动必须移动的卡（见 `srs_auto_reposition.dart`）。两边的开关各自独立。
///
/// Anki 的触发点接在 `AutoRepositionAnkiRepository`（`auto_reposition_anki_repository.dart`）
/// 上，它包在 `ankiRepositoryProvider` 最外层，因此查词/阅读器/视频/漫画所有制卡
/// 入口都自动经过，无需逐个调用点改动。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:fushi_anki/fushi_anki.dart';

import 'package:fushi/src/anki/anki_deck_reposition.dart';
import 'package:fushi/src/anki/anki_deck_reposition_runner.dart';

/// 自动重排失败时报给用户的通道（生产实现是 toast + 错误日志）。
///
/// 入参是**出问题的牌组名**与**真实失败原因**（error / stack）。传牌组名而不是
/// 现成的句子：本类要保持无 Flutter 依赖、可纯 Dart 单测，够不到 `t.*`；文案在
/// 注入点（`anki_view_model.dart`）用 i18n 渲染。
///
/// 原因必须一路带出去（BUG-3272）：这条路径无人值守，用户唯一能交给开发者的
/// 证据是上传的错误日志。只给牌组名 = 日志里一行都没有，「一直自动重排失败」
/// 无从查起。
///
/// 只在**失败**时调用：成功是静默的——用户没点任何按钮，不该为此收到通知。
/// 「部分卡没移动」（error 是 [AnkiAutoRepositionWriteFailures]）与「整轮抛
/// 异常」共用这一条通道，因为用户能做的动作一样。
typedef AnkiAutoRepositionFailureReporter =
    void Function(String deckName, Object error, StackTrace? stack);

/// 写回时有卡被 AnkiConnect 拒绝（原生 `scheduling.repositionNewCards` 逐条报告，
/// 一条失败不抛整批），带上失败数与第一条原因供错误日志使用。
@immutable
class AnkiAutoRepositionWriteFailures implements Exception {
  const AnkiAutoRepositionWriteFailures({
    required this.failed,
    required this.attempted,
    required this.firstReason,
  });

  final int failed;
  final int attempted;
  final String firstReason;

  @override
  String toString() =>
      'AnkiConnect rejected $failed of $attempted position writes; '
      'first reason: $firstReason';
}

/// 一次自动重排跑完的结果，仅供测试与诊断断言（生产路径不消费）。
@immutable
class AnkiAutoRepositionRun {
  const AnkiAutoRepositionRun({
    required this.deckName,
    required this.written,
    required this.skipped,
    required this.failed,
  });

  final String deckName;
  final int written;
  final int skipped;
  final int failed;
}

/// 制卡后自动重排的防抖调度器。
///
/// 三条不变式：
/// * **防抖**：窗口内的多次制卡只触发一次重排。一张卡一次全牌组重写既没必要
///   （位置是按整组算的），又会把 AnkiConnect 打满。
/// * **单飞**：同一时刻只有一次重排在跑。重排期间新来的牌组进 [_pending]，由
///   正在跑的那一轮的循环捡走，不并发——两次 `apply` 并发写同一牌组的位置，
///   后写的那份会基于过期的 `plan`。
/// * **静默**：只有失败才经 [_onFailure] 出声。
class AnkiAutoRepositionScheduler {
  AnkiAutoRepositionScheduler({
    required AnkiDeckRepositionRunner runner,
    required Future<AnkiSettings> Function() loadSettings,
    AnkiAutoRepositionFailureReporter? onFailure,
    bool Function(AnkiSettings settings)? isEnabled,
    Future<bool> Function(String deckName)? includesDeck,
    Duration debounce = kDefaultDebounce,
    int keepSnapshots = AnkiDeckRepositionRunner.kDefaultAutoSnapshots,
  }) : _runner = runner,
       _loadSettings = loadSettings,
       _isEnabled =
           isEnabled ??
           ((AnkiSettings settings) => settings.autoRepositionEnabled),
       _includesDeck = includesDeck,
       _onFailure = onFailure,
       _debounce = debounce,
       _keepSnapshots = keepSnapshots;

  /// 默认防抖窗口。够长到把「连着挖十个词」合成一批，又短到用户切回 Anki
  /// 时位置已经排好。
  static const Duration kDefaultDebounce = Duration(seconds: 30);

  final AnkiDeckRepositionRunner _runner;
  final Future<AnkiSettings> Function() _loadSettings;
  final AnkiAutoRepositionFailureReporter? _onFailure;

  /// 开关（每轮现读）。缺省 = Anki 的 [AnkiSettings.autoRepositionEnabled]；Fushi 复习给自己的偏好。
  final bool Function(AnkiSettings settings) _isEnabled;

  /// 这个牌组要不要自动重排；null = 都要。
  final Future<bool> Function(String deckName)? _includesDeck;
  final Duration _debounce;
  final int _keepSnapshots;

  /// 牌组名 → 这一批在该牌组里新制的 note id。
  final Map<String, Set<int>> _pending = <String, Set<int>>{};
  Timer? _timer;
  bool _running = false;
  bool _disposed = false;

  /// 每跑完一个牌组回调一次，供测试观测。生产不接。
  @visibleForTesting
  void Function(AnkiAutoRepositionRun run)? onRunForTesting;

  /// 既没在等防抖也没在跑、且没有待办（测试与诊断用）。
  bool get isIdle => _timer == null && !_running && _pending.isEmpty;

  /// 制卡成功后调用。[deckName] 是**后端实际落卡**的牌组名，[noteId] 是新卡所属
  /// note——重排只会写这些 note 的卡。整组重排的那一端（Fushi 复习）用不到它，给 null。
  ///
  /// 这里不查开关也不查后端支持：那两项要读设置（异步），而本方法在制卡的
  /// 返回路径上，必须是同步且极廉价的。真正的判据在 [_flush] 里、防抖窗口
  /// 到期后统一查一次——顺带让「制卡途中把开关关掉」立即生效。
  void notifyMined(String deckName, int? noteId) {
    if (_disposed || deckName.isEmpty) return;
    final Set<int> notes = _pending.putIfAbsent(deckName, () => <int>{});
    if (noteId != null) notes.add(noteId);
    _timer?.cancel();
    _timer = Timer(_debounce, () {
      _timer = null;
      unawaited(_flush());
    });
  }

  /// 跳过剩余防抖，立刻处理待办。
  ///
  /// **已经有一轮在跑时立即返回、不等它跑完**（单飞由 [_flush] 保证）——待办
  /// 不会丢，正在跑的那轮收尾时会捡走。目前只有测试调它。
  Future<void> flushNow() {
    _timer?.cancel();
    _timer = null;
    return _flush();
  }

  Future<void> _flush() async {
    // 单飞：已经在跑就直接返回。待办已经进了 [_pending]，正在跑的那轮的
    // while 会捡走——`_pending` 的读取与清空之间没有 await，不会漏。
    if (_disposed || _running) return;
    _running = true;
    try {
      while (_pending.isNotEmpty) {
        final Map<String, Set<int>> batch = Map<String, Set<int>>.of(_pending);
        _pending.clear();
        final List<String> decks = batch.keys.toList()..sort();
        final AnkiSettings settings = await _loadSettings();
        // 开关与后端支持每轮都重新判：用户可能在防抖窗口里关掉开关，或者
        // 「制卡到已配对设备」把仓库换成了没有卡片级读写的那种。
        if (!_isEnabled(settings)) return;
        if (!_runner.isSupported) return;
        final AnkiRepositionRankOptions options =
            AnkiRepositionRankOptions.fromSettings(settings);
        for (final String deck in decks) {
          if (_disposed) return;
          await _runDeck(deck, batch[deck]!, settings, options);
        }
      }
    } finally {
      _running = false;
    }
  }

  Future<void> _runDeck(
    String deckName,
    Set<int> minedNoteIds,
    AnkiSettings settings,
    AnkiRepositionRankOptions options,
  ) async {
    try {
      if (await _includesDeck?.call(deckName) == false) return;
      final bool freshOnly = _runner.autoOnlyFreshCards;
      final AnkiRepositionPlan? plan = await _runner.plan(
        deckName: deckName,
        settings: settings,
        options: options,
        shouldCancel: () => _disposed,
        onlyNoteIds: freshOnly ? minedNoteIds : null,
      );
      // plan == null：后端不支持（已在 _flush 里挡过，这里是兜底）。
      if (plan == null) return;

      // 🔴 判据是 `changed`，**不是** `updates.isEmpty`：`planCardPositions` 给
      // 每张新卡都发一条 update（位置 = 1..N），所以只要牌组里有新卡，
      // `updates` 就永远非空。用它当判据等于「每批制卡都把整个牌组的位置重写
      // 一遍、并写一份全量快照」——挖一个词就给 2000 张卡发 2000 条
      // 重排写入，哪怕排完与原来一模一样。
      if (plan.changed == 0) return;

      // 词典来源下一张都没查到词频 = 这次重排没有任何排序依据，`planCardPositions`
      // 会保持原有相对顺序但把位置重编成 1..N——一次没有信息量的全牌组重写。
      // 成因是真实的：用户在弹窗里选过的词频词典后来被删/被隐藏（弹窗自己会把
      // 选择与已装载求交，`fromSettings` 不会），或这个 entry point 的词典引擎
      // 没初始化（`defaultAnkiFrequencyLookup` 返回空）。手动路径有预览给用户
      // 看，自动路径没有，只能在这里挡掉。
      // 整组重排时来源是笔记字段也一样：一张都没有名次，就没有可排的依据。
      if (plan.ranked == 0 &&
          (!freshOnly || options.source == AnkiRepositionSource.dictionaries)) {
        return;
      }

      // apply 一旦开始就让它跑完，即使中途 dispose：它是一批位置写入，
      // 半途停下留下的是「排了一半」的队列，比写完更糟。
      if (_disposed) return;
      final AnkiRepositionOutcome outcome = await _runner.apply(
        plan,
        auto: true,
      );
      onRunForTesting?.call(
        AnkiAutoRepositionRun(
          deckName: deckName,
          written: outcome.written,
          skipped: outcome.skipped,
          failed: outcome.failures.length,
        ),
      );
      if (outcome.failures.isNotEmpty) {
        _onFailure?.call(
          deckName,
          AnkiAutoRepositionWriteFailures(
            failed: outcome.failures.length,
            attempted: outcome.written + outcome.failures.length,
            firstReason: outcome.failures.values.first,
          ),
          null,
        );
      }
      await _runner.pruneSnapshots(keep: _keepSnapshots);
    } on AnkiRepositionCancelled {
      // 自动路径没有取消按钮，走到这里只可能是 runner 内部的兜底；不打扰用户。
      return;
    } on AnkiRepositionUnsupportedException {
      // 连着的 AnkiConnect 没有原生重排接口：plan 在读卡前就挡下，一张都没写。
      // 这不是一次失败，是能力缺失——设置页的开关已置灰并写明原因，每挖一张卡
      // 弹一次「自动重排失败」只会是噪音。
      return;
    } catch (e, stack) {
      debugPrint('AnkiAutoRepositionScheduler: $deckName failed: $e\n$stack');
      _onFailure?.call(deckName, e, stack);
    }
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    _pending.clear();
  }
}
