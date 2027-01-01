import 'dart:async';

import 'package:fushi/src/anki/mine_failure_notice.dart';
import 'package:fushi/src/lookup/overlay_bridge_handlers.dart'
    show OverlayLookupMined, OverlayMiningHandler;
import 'package:fushi/src/lookup/popup_bridge_manifest.dart';
import 'package:fushi/src/lookup/pre_mine_sentence_edit.dart'
    show PreMineSentenceEditor;
import 'package:fushi/src/mining/cross_app_audio/cross_app_audio_clip.dart'
    show CrossAppAudioSnapshot;
import 'package:fushi/src/mining/mine_settlement.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart'
    show MinePopupResult;
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi_anki/fushi_anki.dart' show AnkiNoteHandle;

/// 应用外查词窗上点下「+」的一次提交：那一刻的例句、制卡委托、句子音频与查词身份。
///
/// 与应用内弹窗的提交登记（`DictionaryPopupWebViewState`）同一份契约：内容从卡片页面送回来
/// 之前隔着查重与取音，其间窗口可以关掉、换词；送回来时一律用这里的，不看控制器此刻的。
final class OverlayMineTicket {
  OverlayMineTicket({
    required this.fields,
    required this.sentenceContext,
    required this.miningHandler,
    required this.sentenceAudio,
    required this.pending,
    required this.preMineSentenceEditor,
    required this.onLookupMined,
  });

  /// 是哪个词（`expression` / `reading`）。
  final Map<String, String> fields;
  final String sentenceContext;
  final OverlayMiningHandler? miningHandler;
  final Future<CrossAppAudioSnapshot?>? sentenceAudio;
  final PendingMine pending;
  final PreMineSentenceEditor? preMineSentenceEditor;
  final OverlayLookupMined? onLookupMined;

  /// 内容已经交到宿主手上。
  bool _claimed = false;
  bool _closedEarly = false;
  MineDeliveryDeadline? _deadline;
  final Completer<MinePopupResult> _landing = Completer<MinePopupResult>();

  /// 窗口已经在提交时收起：结果没有按钮可画，得由主窗说。
  bool get closedEarly => _closedEarly;

  String get _term => fields['expression'] ?? '';

  void _finish(MinePopupResult result) {
    if (!_landing.isCompleted) _landing.complete(result);
    // 进了后台 / 待发队列的，结果由写它的那条链说。
    if (!_closedEarly || result.queued) return;
    if (result.ankiConnect && FushiToast.hasPendingMine(_term)) {
      // 写卡的那条路没有自己的成功提示（它靠卡上的按钮翻 ✓）：窗口已收起，在这里说。
      FushiToast.showMine(
        msg: t.card_exported_no_deck,
        status: MineToastStatus.added,
        term: _term,
      );
    }
    FushiToast.dismissPendingMine(_term);
  }

  /// 宿主写完（或没写成）：[reply] 是回给页面的结果。
  void settled(Map<String, Object?> reply) => _finish(
    reply['ankiConnect'] == true
        ? MinePopupResult.success(note: AnkiNoteHandle.fromMap(reply))
        : reply['queued'] == true
        ? const MinePopupResult.queued()
        : const MinePopupResult.told(),
  );
}

/// 应用外查词窗在途的提交，由控制器持有，不随窗口收起 / 换词作废。
final class OverlayMineTickets {
  final Map<String, OverlayMineTicket> _tickets = <String, OverlayMineTicket>{};

  /// 制卡途中页面会用到的桥：窗口已经收起、它那次查词已经作废时，只要还有没送完的提交就照常
  /// 应答，否则卡就停在半路了。其余桥（定位、嵌套查词、关窗……）属于已经结束的查词，不理。
  static bool servesMining(PopupBridge? bridge) => switch (bridge) {
    PopupBridge.mineSubmission ||
    PopupBridge.duplicateCheck ||
    PopupBridge.overwriteTargetNoteId ||
    PopupBridge.findMinedMatches ||
    PopupBridge.resolveWordAudio ||
    PopupBridge.queryLocalAudio ||
    PopupBridge.listWordAudioSources ||
    PopupBridge.getDictAsset ||
    PopupBridge.dictStorage ||
    PopupBridge.mineEntry ||
    PopupBridge.updateEntry ||
    PopupBridge.queueOverwrite ||
    PopupBridge.mineFailureUnseen => true,
    _ => false,
  };

  bool get isNotEmpty => _tickets.isNotEmpty;

  /// 处理一条 `mineSubmission`。[open] 只在 `begin` 时调，取此刻的制卡上下文。
  void onSubmission(
    Map<Object?, Object?> raw,
    OverlayMineTicket Function(Map<Object?, Object?> raw) open,
  ) {
    final Object? id = raw['id'];
    if (id is! String || id.isEmpty) return;
    switch (raw['phase']) {
      case 'begin':
        if (_tickets.containsKey(id)) return;
        final OverlayMineTicket ticket = open(raw);
        _tickets[id] = ticket;
        // 已经认领的到点只是收走登记（页面可能没来得及说 end 就被拆了）。
        ticket._deadline = MineDeliveryDeadline(
          visible: () =>
              !ticket._claimed &&
              !ticket._closedEarly &&
              ticket.pending.originOnScreen(),
          onExpired: () => _drop(id, failed: true),
        );
      case 'commit':
        final OverlayMineTicket? ticket = _tickets[id];
        if (ticket == null) return;
        if (!ticket.pending.settlesOnSubmit) {
          ticket._deadline?.restart();
          return;
        }
        if (raw['overwrite'] != true) {
          ticket.onLookupMined?.call(
            MinePopupResult.queuedLanding(
              ticket._landing.future,
            ).lookupMinedCard(ticket.fields)!,
          );
        }
        ticket._closedEarly = true;
        ticket.pending.settleAccepted();
        ticket._deadline?.restart(gone: true);
        FushiToast.showMine(
          msg: t.card_mining_pending,
          status: MineToastStatus.pending,
          term: ticket.fields['expression'],
          reading: ticket.fields['reading'],
        );
      // 卡片被关掉 / 换掉、页面藏起来接着送（global_lookup_host.js holdForDelivery）：那头也从
      // 这一刻起算同一段时限。
      case 'held':
        _tickets[id]?._deadline?.restart(gone: true);
      case 'end':
        final OverlayMineTicket? ticket = _tickets[id];
        if (ticket == null) return;
        final bool told =
            raw['shown'] == true && ticket.pending.originOnScreen();
        _drop(id, failed: raw['failed'] == true && !told);
    }
  }

  void _drop(String id, {required bool failed}) {
    final OverlayMineTicket? ticket = _tickets.remove(id);
    ticket?._deadline?.cancel();
    // 已经交给宿主的由宿主收尾（[OverlayMineTicket.settled]）。
    if (ticket == null || ticket._claimed) return;
    if (failed) {
      MineFailureNotice.settle(
        <String, Object?>{
          'ankiConnect': false,
          'message': t.card_export_failed,
        },
        originOnScreen: false,
        term: ticket._term,
      );
    }
    ticket._finish(const MinePopupResult.told());
  }

  /// [message] 送来的制卡 / 覆写内容属于哪一次提交。不是这两根桥、或不带标识（没有登记这一步
  /// 的页面）时 `ticket` 为 null，按普通消息走。
  ///
  /// `rejected`：带着标识、却没有还在等它的登记——已经报过失败，或同一份送了第二次。这里已经
  /// 回包拒收，调用方不能再往下走：用户看到失败可能已经再制了一张，照写就重复了。与应用内弹窗
  /// 的 `_ExpiredConfirmation` 同一口径，popup.js 收到后什么都不做，也不再提示一遍。
  ({OverlayMineTicket? ticket, bool rejected}) claimFor(
    PopupBridge? bridge,
    Map<String, Object?> message, {
    required Future<void> Function(int id, Object? value) resolveBridge,
  }) {
    final Object? args = message['args'];
    final Object? raw = args is List && args.isNotEmpty ? args.first : null;
    final Object? fields = switch (bridge) {
      PopupBridge.mineEntry => raw,
      PopupBridge.updateEntry => raw is Map ? raw['fields'] : null,
      _ => null,
    };
    final Object? id = fields is Map ? fields[submissionIdKey] : null;
    if (id == null) return (ticket: null, rejected: false);
    final OverlayMineTicket? ticket = _tickets[id];
    if (ticket == null || ticket._claimed) {
      if (message['__bridgeId'] case final num bridgeId) {
        unawaited(
          resolveBridge(bridgeId.toInt(), const <String, Object?>{
            'ankiConnect': false,
            'staleConfirmation': true,
          }),
        );
      }
      return (ticket: null, rejected: true);
    }
    ticket._claimed = true;
    return (ticket: ticket, rejected: false);
  }

  /// payload 里的提交标识（popup.js `buildMinePayload`），不进卡片。
  static const String submissionIdKey = '__fushiConfirmId';
}
