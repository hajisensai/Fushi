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
  Timer? _deadline;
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
        _armDeadline(id, ticket);
      case 'commit':
        final OverlayMineTicket? ticket = _tickets[id];
        if (ticket == null || !ticket.pending.settlesOnSubmit) return;
        if (raw['overwrite'] != true) {
          ticket.onLookupMined?.call(
            MinePopupResult.queuedLanding(
              ticket._landing.future,
            ).lookupMinedCard(ticket.fields)!,
          );
        }
        ticket._closedEarly = true;
        ticket.pending.settleAccepted();
        FushiToast.showMine(
          msg: t.card_mining_pending,
          status: MineToastStatus.pending,
          term: ticket.fields['expression'],
          reading: ticket.fields['reading'],
        );
      case 'end':
        final OverlayMineTicket? ticket = _tickets[id];
        if (ticket == null) return;
        final bool told =
            raw['shown'] == true && ticket.pending.originOnScreen();
        _drop(id, failed: raw['failed'] == true && !told);
    }
  }

  /// 到点没送来就报失败；已经认领的只是收走登记（页面可能没来得及说 end 就被拆了）。
  void _armDeadline(String id, OverlayMineTicket ticket) {
    ticket._deadline = Timer(kMineDeliveryTimeout, () {
      // 窗口还开着：用户看得到按钮在转，也可能正在页内面板里选覆盖哪张，不替他判失败。
      if (!ticket._claimed &&
          !ticket._closedEarly &&
          ticket.pending.originOnScreen()) {
        _armDeadline(id, ticket);
        return;
      }
      _drop(id, failed: true);
    });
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

  /// 送来的制卡 / 覆写内容（[fields]）属于哪一次提交；不带标识或已经认领过的返回 null。
  OverlayMineTicket? claim(Map<Object?, Object?> fields) {
    final OverlayMineTicket? ticket = _tickets[fields[submissionIdKey]];
    if (ticket == null || ticket._claimed) return null;
    ticket._claimed = true;
    return ticket;
  }

  /// payload 里的提交标识（popup.js `buildMinePayload`），不进卡片。
  static const String submissionIdKey = '__fushiConfirmId';
}
