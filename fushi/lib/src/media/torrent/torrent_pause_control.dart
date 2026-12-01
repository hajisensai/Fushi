/// 下载任务面板的暂停 / 恢复：能力闸门问**种子所在那台**后端，不问新任务落点那一台。
///
/// `auto` 的落点会在内置引擎与外接 qB 之间翻转（BUG-5731），落点能力全齐时，旧 DLL
/// 内置引擎上的种子照样缺暂停原语；反过来落点是旧 DLL 的内置引擎时，qB 上的种子照样
/// 能暂停。闸门与动作都经 [RoutedTorrentBackend.capabilitiesOf] 按种子取能力位——
/// 视图顶层的 `capabilities` 不含按种子的能力位（[TorrentFeatureScope.holder]）。
///
/// 与设计系统无关的纯逻辑层（下载对话框调用，测试直接驱动）。
library;

import 'package:fushi_engine/media/torrent/routed_torrent_backend.dart';
import 'package:fushi_engine/media/torrent/torrent_backend.dart';

/// [setTorrentPaused] 的结果。
enum TorrentPauseOutcome {
  /// 后端已执行。
  done,

  /// 种子所在那台后端不支持暂停 / 恢复，没有发请求。
  unsupported,

  /// 后端支持，但拒绝了这次请求。
  rejected,
}

/// 一批种子各自所在那台后端是否支持暂停 / 恢复（键是传入的 id）。哪台都不认识的
/// 种子按落点那一台答（新任务就投在那里）。先一次列表定出各在哪台，逐颗问能力时
/// 不再逐台查找。
Future<Map<String, bool>> probeTorrentPauseSupport(
  RoutedTorrentBackend backend,
  Iterable<String> torrentIds,
) async {
  final Set<String> ids = torrentIds.toSet();
  if (ids.isEmpty) return const <String, bool>{};
  await backend.listTorrentsByBackend(hashes: ids);
  return <String, bool>{
    for (final String id in ids)
      id: (await backend.capabilitiesOf(id)).has(TorrentEngineFeature.pause),
  };
}

/// 暂停（[pause] = true）或恢复 [torrentId]：先按它所在那台的能力位过闸门，再分派
/// 到那一台。
Future<TorrentPauseOutcome> setTorrentPaused(
  RoutedTorrentBackend backend,
  String torrentId, {
  required bool pause,
}) async {
  if (!(await backend.capabilitiesOf(
    torrentId,
  )).has(TorrentEngineFeature.pause)) {
    return TorrentPauseOutcome.unsupported;
  }
  final bool ok = pause
      ? await backend.pauseTorrent(torrentId)
      : await backend.resumeTorrent(torrentId);
  return ok ? TorrentPauseOutcome.done : TorrentPauseOutcome.rejected;
}
