/// Fushi 复习的「制卡后自动按词频重排新卡」（偏好 `srs_auto_reposition`，默认关）。
///
/// 与 Anki 的「制卡后自动重排」（`AnkiSettings.autoRepositionEnabled`）互相独立：那个只管写进 Anki 的卡，这个只管
/// 写进复习的卡。调度（防抖合并、单飞、失败上报）与排序是同一套实现：[AnkiAutoRepositionScheduler] +
/// [AnkiDeckRepositionRunner] + [SrsNewCardRepositionTarget]，与手动「按词频重排新卡」只差「谁来点」。
///
/// - 只排「新卡顺序 = 按位置」的牌组：别的顺序出卡时不按位置取（或先按词频名次），写位置只会白白多出同步记录。
/// - 一批制卡（最后一张之后 [AnkiAutoRepositionScheduler.kDefaultDebounce]）合并成一次重排；只移动必须移动的卡，
///   顺序没变一张都不写。开关关着时不排队、不写任何东西。
/// - 整组重排而不是只给新制的卡写位置：复习的卡可以从没排过位置、出卡时接在排过的后面，只写新卡会让它越过它们。
///   这也让漏掉的一次（防抖没到就退出 app、主界面不在时由写入宿主代写的卡）在下一批时自动补上。
///
/// 触发点是主进程的写入执行方（[LocalSrsNoteWriter.onMined]），查词弹窗、阅读器、视频、后台制卡、替对端制卡、
/// Android 辅助进程转交来的写入都经过那里。
library;

import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_engine/srs/srs_miner.dart';
import 'package:fushi_engine/srs/srs_mining_target.dart';
import 'package:fushi_engine/srs/srs_unavailable.dart';
import 'package:fushi_srs/fushi_srs.dart';

import 'package:fushi/src/anki/anki_auto_reposition.dart';
import 'package:fushi/src/anki/anki_deck_reposition_runner.dart';
import 'package:fushi/src/srs/srs_new_card_reposition_target.dart';

/// 按复习库（[SrsDbStore.profileUid]）各一个调度器。
class SrsAutoRepositioner {
  SrsAutoRepositioner({
    required Future<SrsMiner?> Function(
      String libraryUid,
      SrsMiningDestination destination,
    )
    resolveMiner,
    required bool Function() isEnabled,
    AnkiAutoRepositionFailureReporter? onFailure,
    Duration debounce = AnkiAutoRepositionScheduler.kDefaultDebounce,
    AnkiDeckRepositionRunner Function(NewCardRepositionTarget target)?
    runnerFor,
  }) : _resolveMiner = resolveMiner,
       _isEnabled = isEnabled,
       _onFailure = onFailure,
       _debounce = debounce,
       _runnerFor =
           runnerFor ??
           ((NewCardRepositionTarget target) => AnkiDeckRepositionRunner(
             target,
             snapshotFolder: AnkiDeckRepositionRunner.kSrsSnapshotFolder,
           ));

  /// 到期时按库现取制卡器：防抖这段时间里复习库可能已经关掉、换代或换了激活配置，不攥着制卡那一刻的副本。
  final Future<SrsMiner?> Function(
    String libraryUid,
    SrsMiningDestination destination,
  )
  _resolveMiner;
  final bool Function() _isEnabled;
  final AnkiAutoRepositionFailureReporter? _onFailure;
  final Duration _debounce;
  final AnkiDeckRepositionRunner Function(NewCardRepositionTarget target)
  _runnerFor;

  final Map<String, _LibraryReposition> _libraries =
      <String, _LibraryReposition>{};

  /// 一张新卡落进了 [deckName]（复习牌组全名）。[settings] 是这次制卡用的那份，词频来源 / 词典 / 复合方式 / 罕见词
  /// 优先与手动重排读同一处。
  void notifyMined(SrsMiner miner, AnkiSettings settings, String deckName) {
    if (!_isEnabled()) return;
    final String uid = miner.store.profileUid;
    final _LibraryReposition library = _libraries.putIfAbsent(
      uid,
      () => _LibraryReposition(this, uid),
    );
    library
      ..destination = miner.destination
      ..settings = settings;
    library.scheduler.notifyMined(deckName, null);
  }

  /// 跳过剩余防抖，立刻处理每份库的待办（测试用）。
  Future<void> flushNow() => Future.wait<void>(<Future<void>>[
    for (final _LibraryReposition l in _libraries.values)
      l.scheduler.flushNow(),
  ]);

  void dispose() {
    for (final _LibraryReposition l in _libraries.values) {
      l.scheduler.dispose();
    }
    _libraries.clear();
  }
}

/// 一份复习库的调度器，与最近一次制卡的落点 / 设置。
class _LibraryReposition {
  _LibraryReposition(this._owner, this._libraryUid);

  final SrsAutoRepositioner _owner;
  final String _libraryUid;
  SrsMiningDestination destination = const SrsMiningDestination();
  AnkiSettings settings = const AnkiSettings();

  late final AnkiAutoRepositionScheduler scheduler =
      AnkiAutoRepositionScheduler(
        runner: _owner._runnerFor(
          SrsNewCardRepositionTarget(() async {
            final SrsMiner? miner = await _miner();
            if (miner == null) {
              throw const SrsUnavailableException(
                'Fushi review is not available.',
              );
            }
            return miner;
          }),
        ),
        loadSettings: () async => settings,
        isEnabled: (AnkiSettings _) => _owner._isEnabled(),
        includesDeck: _ordersByPosition,
        onFailure: _owner._onFailure,
        debounce: _owner._debounce,
      );

  Future<SrsMiner?> _miner() => _owner._resolveMiner(_libraryUid, destination);

  /// 「新卡顺序」随参数继承，取 own 祖先的（与出卡同一条规则）。复习已关 / 牌组已删时为 false。
  Future<bool> _ordersByPosition(String deckName) async {
    final SrsMiner? miner = await _miner();
    if (miner == null) return false;
    final SrsDeckTree tree = await miner.store.deckTree();
    return tree.decks.any(
      (SrsDeckView d) =>
          tree.fullName(d.id) == deckName &&
          tree.paramsOwner(d.id).newCardOrder == SrsNewCardOrder.position,
    );
  }
}
