/// Kavita EPUB 的阅读进度双向同步（打开时拉取 + 阅读中推送）。
///
/// 位置映射（**有损，已接受**）：Kavita 的 EPUB 进度是 `pageNum`（脊柱页下标，
/// 0 起）+ 可选 `bookScrollId`；Fushi 存的是 `sectionIndex`（同样的脊柱章下标）+
/// 章内字符偏移。脊柱下标两侧一一对应，所以章级位置能精确往返；章内偏移没有共同
/// 单位，只留在本地（`bookScrollId` v1 不产生也不消费）。采用服务器进度时落在目标章
/// 的章首。
///
/// 流程：
/// 1. [attach] 在阅读器恢复位置**之前**调用：拉服务器进度 → 与本地阅读位置按
///    `resolveKavitaProgress` 决策 → 采用服务器（写本地位置，阅读器随后自然恢复到
///    那里）/ 推本地 / 冲突时询问 / 不动。拉取有短超时，离线直接放行，不卡开书；
///    服务器不可达会被 [KavitaReachability] 记住（与漫画同步共用一份），之后开书不再
///    等这次拉取（后台照发、只当探针），直到服务器对任何一个请求答上话；
/// 2. 阅读中每次位置落库后调 [onPositionSaved]，由 `KavitaProgressSync` 防抖上报；
/// 3. 关书时 [close]：限时 flush 再释放。
///
/// 非 Kavita 书（`sourceMetadata` 不是绑定）或服务器未配置 / 已停用时 [attach] 返回
/// null，阅读器按普通书处理。
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show debugPrint;

import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/kavita/kavita_api.dart';
import 'package:fushi_engine/media/kavita/kavita_models.dart';

import 'package:fushi/src/media/kavita/kavita_book_binding.dart';
import 'package:fushi/src/media/kavita/kavita_book_binding_store.dart';
import 'package:fushi/src/media/kavita/kavita_progress_resolver.dart';
import 'package:fushi/src/media/kavita/kavita_progress_sync.dart';
import 'package:fushi/src/media/kavita/kavita_reachability.dart';
import 'package:fushi/src/media/kavita/kavita_server_config.dart';
import 'package:fushi/src/media/remote_progress_ownership.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

/// 两侧都动过时询问用户：返回 [KavitaSyncAction.adoptServer] /
/// [KavitaSyncAction.pushLocal]，其它值（或抛错）按「没裁决」处理：两边原样保留，用户
/// 真翻页之前不推，下次打开再问。
typedef KavitaConflictPrompt =
    Future<KavitaSyncAction> Function(
      KavitaProgress server,
      ReaderPositionRow? local,
    );

class KavitaEpubSyncSession {
  KavitaEpubSyncSession._({
    required KavitaProgressSync sync,
    required this.bookKey,
  }) : _sync = sync;

  final KavitaProgressSync _sync;
  final String bookKey;

  /// 拉取超时：开书路径上的网络等待上限。
  static const Duration kPullTimeout = Duration(seconds: 4);

  /// 关书时 flush 的等待上限。
  static const Duration kCloseFlushTimeout = Duration(seconds: 5);

  /// 为 [row] 建同步会话（含打开时的拉取与决策）；不适用返回 null。
  ///
  /// [reachability] 记着这台服务器不可达时不等拉取；缺省用进程级的
  /// [KavitaReachability.session]（与漫画开章同一份：任一侧发现断开，另一侧也不再等）。
  static Future<KavitaEpubSyncSession?> attach({
    required FushiDatabase db,
    required EpubBookRow row,
    required List<KavitaServerConfig> servers,
    required KavitaApi Function(KavitaServerConfig) apiFor,
    KavitaConflictPrompt? promptConflict,
    void Function(int serverSections, int localSections)?
    onSectionCountMismatch,
    KavitaReachability? reachability,
    Duration pullTimeout = kPullTimeout,
    Duration debounce = const Duration(seconds: 10),
    int Function()? nowMs,
  }) async {
    final KavitaBookBinding? binding = KavitaBookBinding.tryParse(
      row.sourceMetadata,
    );
    if (binding == null || row.uid.isEmpty) return null;
    KavitaServerConfig? server;
    for (final KavitaServerConfig s in servers) {
      if (s.id == binding.serverConfigId) server = s;
    }
    if (server == null || !server.isUsable) return null;

    final int Function() now =
        nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);
    final KavitaApi api = apiFor(server);
    final RemoteProgressOwnership ownership = KavitaProgressSync.takeOwnership(
      api,
      binding.chapterId,
    );
    final KavitaBookBindingStore store = KavitaBookBindingStore(
      db: db,
      nowMs: now,
    );
    final int lastSection = row.chapterCount > 0 ? row.chapterCount - 1 : 0;

    final KavitaReachability reach = reachability ?? KavitaReachability.session;
    final String serverId = server.id;
    KavitaProgress? remote;
    int? serverPages;
    final Future<KavitaEpubPull> pull = pullKavitaEpubProgress(
      api,
      chapterId: binding.chapterId,
      chapterCount: row.chapterCount,
    );
    if (reach.isUnreachable(serverId, api, within: pullTimeout)) {
      // 已知不可达：不等，按离线放行（首次推送前再校验）。请求照发、只当探针——
      // 服务器答上来协议层的答话计数就动，标记随之失效。探针自己的失败不用处理。
      unawaited(pull.then<void>((KavitaEpubPull _) {}, onError: (Object _) {}));
    } else {
      try {
        (:remote, :serverPages) = await pull.timeout(pullTimeout);
      } on Object catch (e, stack) {
        remote = null; // 离线 / 超时 / 服务器错误：放行，稍后首次推送前再校验。
        reportKavitaSyncFailure(
          source: 'KavitaEpubSync.pull',
          error: e,
          stack: stack,
          reachability: reach,
          serverId: serverId,
          api: api,
        );
      }
    }
    // Kavita 的 pageNum 与本地 sectionIndex 都是脊柱下标，只有两侧章数一致才一一
    // 对应。不一致（Fushi 丢了非 HTML / 缺文件的脊柱项，或 Kavita 跳过了某些项）时
    // 任何拉取 / 推送都会落到错的一章，宁可整本不同步——但不能静默：交给调用方
    // 告诉用户这本书的进度不会同步（阅读器弹提示）。
    if (isKavitaPageCountMismatch(
      server: serverPages,
      local: row.chapterCount,
    )) {
      debugPrint(
        '[kavita-sync] ${row.bookKey}: server lists $serverPages sections, '
        'local copy has ${row.chapterCount}; progress sync disabled',
      );
      onSectionCountMismatch?.call(serverPages!, row.chapterCount);
      return null;
    }

    int? lastPushedPage = binding.lastPushedPage;
    bool pushLocalNow = false;
    int? localPageToPush;
    int? heldPage;
    if (remote != null) {
      // 对上账了：只有下面确认两侧一致的页才算「已推过、不必再推」。留着旧基线的话，本地
      // 停在 / 翻回那一页会被当成已推，而服务器其实在别的页。
      lastPushedPage = null;
      final ReaderPositionRow? local = await db.getReaderPosition(row.uid);
      final KavitaSyncDecision decision = decideKavitaEpubSync(
        binding: binding,
        remote: remote,
        local: local,
        ownership: ownership,
      );
      KavitaSyncAction action = decision.action;
      if (action == KavitaSyncAction.conflict) {
        action = KavitaSyncAction.none;
        if (promptConflict != null) {
          try {
            action = await promptConflict(remote, local);
          } on Object {
            action = KavitaSyncAction.none;
          }
        }
      }
      switch (action) {
        case KavitaSyncAction.adoptServer:
          final int page = remote.pageNum.clamp(0, lastSection);
          // 决定（含冲突时问用户）是对着上面读到的 local 做的；写入时本地已被别的写者
          // 改写就作废，按现行本地位置开书，下次开书 / 后台对账重判。
          final ReaderProgressOutcome adopted = await ReaderProgressStore(db)
              .commit(
                kavitaServerProgressWrite(
                  bookUid: row.uid,
                  page: page,
                  serverAt: remote.lastModifiedUtc,
                  decidedAgainst: local,
                ),
              );
          if (adopted.written) {
            lastPushedPage = page;
            await store.recordSync(row.bookKey, pulled: true, page: page);
          } else {
            // 这次对账作废，等于没谈拢：现行本地页先不推。
            heldPage = (await db.getReaderPosition(row.uid))?.sectionIndex;
          }
        case KavitaSyncAction.pushLocal:
          pushLocalNow = local != null;
          // 基线等推成功（onPushed）再记：现在记，推不出去时下次会判成两侧都没动过。
          localPageToPush = local?.sectionIndex;
        case KavitaSyncAction.none:
        case KavitaSyncAction.conflict:
          if (local != null && local.sectionIndex == remote.pageNum) {
            lastPushedPage = remote.pageNum;
            await store.recordSync(
              row.bookKey,
              pulled: true,
              page: remote.pageNum,
            );
          } else {
            // 没谈拢：不推本地停着的这一章，也不记基线（记了下次就当成两侧都没动过，不再
            // 问，清理缓存 / 离线重开还会把它推上去）。
            heldPage = local?.sectionIndex;
          }
      }
    }

    final KavitaBookBinding fresh =
        await store.bindingFor(row.bookKey) ?? binding;
    final KavitaProgressSync sync = KavitaProgressSync(
      api: api,
      target: KavitaProgressTarget(
        seriesId: binding.seriesId,
        volumeId: binding.volumeId,
        chapterId: binding.chapterId,
        libraryId: binding.libraryId,
        totalPages: row.chapterCount,
      ),
      debounce: debounce,
      lastPushedPage: lastPushedPage,
      lastSyncAt: _maxOrNull(fresh.lastPushedAt, fresh.lastPulledAt),
      // 拉取成功并决策过 = 已确认服务器状态，推送前不必再校验。
      serverVerified: remote != null,
      // 没拉到的章数在首次推送前补核对：对不上就不推，同样告诉用户。
      pageCountVerified: serverPages != null,
      onPageCountMismatch: (int pages) =>
          onSectionCountMismatch?.call(pages, row.chapterCount),
      heldPage: heldPage,
      ownership: ownership,
      nowMs: now,
      onPushed: (int page, String? scrollId, int at) {
        unawaited(
          store
              .recordSync(row.bookKey, pushed: true, page: page)
              .catchError((Object _) {}),
        );
      },
      onPushFailed: (Object error, StackTrace stack) => reportKavitaSyncFailure(
        source: 'KavitaEpubSync.push',
        error: error,
        stack: stack,
        reachability: reach,
        serverId: serverId,
        api: api,
      ),
    );
    final KavitaEpubSyncSession session = KavitaEpubSyncSession._(
      sync: sync,
      bookKey: row.bookKey,
    );
    if (pushLocalNow && localPageToPush != null) {
      sync.reportPage(localPageToPush);
      unawaited(sync.flush());
    } else if (remote == null) {
      // 没对上账：上次一致之后动过的本地页交给本会话，先校验再推。
      final ReaderPositionRow? local = await db.getReaderPosition(row.uid);
      if (local != null && local.sectionIndex != (fresh.lastPushedPage ?? 0)) {
        sync.offerLocalPage(local.sectionIndex);
      }
    }
    return session;
  }

  /// 阅读器每次位置落库后调用；[sectionIndex] 即脊柱页下标。
  void onPositionSaved(int sectionIndex) => _sync.reportPage(sectionIndex);

  bool get hasPending => _sync.hasPending;

  /// 关书：限时 flush 待推进度，然后释放。永不抛错（关书路径不能被网络拖住）。
  Future<void> close() async {
    try {
      await _sync.flush().timeout(kCloseFlushTimeout);
    } on TimeoutException {
      // 推送挂过了关书上限（服务器慢 / 不可达）：未推出的进度下次打开时由本地位置
      // 与服务器对账。推送本身的失败由 onPushFailed 记账，这里不重复记。
    } on Object catch (e, stack) {
      ErrorLogService.instance.log('KavitaEpubSync.close', e, stack);
    } finally {
      _sync.dispose();
    }
  }
}

/// 一次拉取的结果：服务器进度 + 服务器报的章数（给不出时 null）。
typedef KavitaEpubPull = ({KavitaProgress? remote, int? serverPages});

/// 打开时与后台对账共用的拉取：进度与章数一起取，章数只用来核对两侧的脊柱下标对不对得上。
Future<KavitaEpubPull> pullKavitaEpubProgress(
  KavitaApi api, {
  required int chapterId,
  required int chapterCount,
}) async {
  final List<Object?> results = await Future.wait<Object?>(<Future<Object?>>[
    api.getProgress(chapterId, totalPages: chapterCount),
    fetchKavitaPageCount(api, chapterId),
  ]);
  return (
    remote: results[0] as KavitaProgress?,
    serverPages: results[1] as int?,
  );
}

/// 打开时与后台对账共用的决策：服务器进度 [remote] 对本地位置 [local]，以绑定里的
/// 同步戳与 `lastPushedPage` 为基线；[ownership] 记着基线之后本机往服务器写过的页。
KavitaSyncDecision decideKavitaEpubSync({
  required KavitaBookBinding binding,
  required KavitaProgress remote,
  required ReaderPositionRow? local,
  required RemoteProgressOwnership ownership,
}) {
  final int? syncedAt = _maxOrNull(binding.lastPushedAt, binding.lastPulledAt);
  return resolveKavitaProgress(
    serverPage: remote.lastModifiedUtc == null ? null : remote.pageNum,
    serverModifiedAt: remote.lastModifiedUtc?.millisecondsSinceEpoch,
    localPage: local?.sectionIndex,
    localUpdatedAt: local?.updatedAt,
    lastSyncAt: syncedAt,
    // 章内滚动也会刷新 updatedAt；本地仍停在上次一致的那章就不算动过。
    lastSyncedPage: binding.lastPushedPage,
    serverPageWrittenHere: ownership.wroteSince(remote.pageNum, syncedAt),
  );
}

int? _maxOrNull(int? a, int? b) {
  if (a == null) return b;
  if (b == null) return a;
  return a > b ? a : b;
}
