import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/anki/mine_failure_notice.dart';
import 'package:fushi/src/lookup/overlay_mine_tickets.dart';
import 'package:fushi/src/lookup/popup_bridge_manifest.dart';
import 'package:fushi/src/mining/mine_settlement.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/toast_severity.dart';

/// 应用外查词窗：点了「+」就关窗 / 换词，那张卡仍按点下时的例句与委托落地，没落成要说。
void main() {
  late List<String> messages;
  late List<Map<String, Object?>> replies;
  late OverlayMineTickets tickets;
  late int closed;
  late int lookups;
  String sentence = '';

  setUp(() {
    LocaleSettings.setLocale(AppLocale.en);
    messages = <String>[];
    replies = <Map<String, Object?>>[];
    tickets = OverlayMineTickets();
    closed = 0;
    lookups = 0;
    sentence = '最初の文。';
    MineFailureNotice.debugToastSink = (String message, MineToastStatus _) =>
        messages.add(message);
  });
  tearDown(() => MineFailureNotice.debugToastSink = null);

  OverlayMineTicket open({bool settles = true}) => OverlayMineTicket(
    fields: const <String, String>{'expression': '語', 'reading': 'ご'},
    sentenceContext: sentence,
    miningHandler: null,
    sentenceAudio: null,
    pending: MineSettlement(
      captureOrigin: () =>
          () => closed == 0,
      onAccepted: () => closed++,
      settleOnSubmit: () => settles,
    ).begin(),
    preMineSentenceEditor: null,
    onLookupMined: (_) => lookups++,
  );

  void send(String phase, {bool settles = true, bool failed = false}) =>
      tickets.onSubmission(<Object?, Object?>{
        'phase': phase,
        'id': 'a1',
        if (failed) 'failed': true,
      }, (_) => open(settles: settles));

  Map<Object?, Object?> payload() => <Object?, Object?>{
    'expression': '語',
    OverlayMineTickets.submissionIdKey: 'a1',
  };

  /// 送一次内容；返回 null 时看 [replies] 分清是不是被拒收。
  OverlayMineTicket? claim({
    PopupBridge bridge = PopupBridge.mineEntry,
    Map<Object?, Object?>? fields,
  }) => tickets.claimFor(
    bridge,
    <String, Object?>{
      '__bridgeId': 7,
      'args': <Object?>[
        bridge == PopupBridge.updateEntry
            ? <Object?, Object?>{'noteId': 1, 'fields': fields ?? payload()}
            : fields ?? payload(),
      ],
    },
    resolveBridge: (int id, Object? value) async =>
        replies.add(value! as Map<String, Object?>),
  ).ticket;

  testWidgets('已经报过失败的内容迟到：拒收，不当普通制卡再写一张', (WidgetTester tester) async {
    send('begin');
    send('commit');
    await tester.pump(kMineDeliveryTimeout);
    expect(messages, hasLength(1));
    for (final PopupBridge bridge in <PopupBridge>[
      PopupBridge.mineEntry,
      PopupBridge.updateEntry,
    ]) {
      final ({OverlayMineTicket? ticket, bool rejected}) stale = tickets
          .claimFor(
            bridge,
            <String, Object?>{
              '__bridgeId': 7,
              'args': <Object?>[
                bridge == PopupBridge.updateEntry
                    ? <Object?, Object?>{'fields': payload()}
                    : payload(),
              ],
            },
            resolveBridge: (int id, Object? value) async =>
                replies.add(value! as Map<String, Object?>),
          );
      expect(stale.rejected, isTrue);
    }
    expect(replies, hasLength(2));
    for (final Map<String, Object?> reply in replies) {
      expect(reply['staleConfirmation'], isTrue);
      expect(reply['ankiConnect'], isFalse);
    }
    expect(messages, hasLength(1), reason: '不再提示一遍');

    // 没有登记这一步的页面不带标识，照常制卡。
    replies.clear();
    expect(claim(fields: <Object?, Object?>{'expression': '語'}), isNull);
    expect(replies, isEmpty);
  });

  testWidgets('窗口开了很久才提交：从提交起给足时限', (WidgetTester tester) async {
    send('begin');
    await tester.pump(kMineDeliveryTimeout - const Duration(seconds: 2));
    send('commit');
    await tester.pump(kMineDeliveryTimeout - const Duration(seconds: 1));
    expect(messages, isEmpty);
    expect(claim(), isNotNull);
    send('end');
  });

  testWidgets('卡片被关、页面藏起来接着送：与页面那头同一起点，从那一刻算', (WidgetTester tester) async {
    send('begin');
    await tester.pump(kMineDeliveryTimeout - const Duration(seconds: 2));
    closed = 1;
    send('held');
    await tester.pump(kMineDeliveryTimeout - const Duration(seconds: 1));
    expect(messages, isEmpty);
    await tester.pump(const Duration(seconds: 1));
    expect(messages, hasLength(1));
  });

  testWidgets('提交时就关窗；换了词，内容仍认点下时的例句', (WidgetTester tester) async {
    send('begin');
    send('commit');
    expect((closed, lookups), (1, 1));
    sentence = '後の文。';
    final OverlayMineTicket? ticket = claim();
    expect(ticket!.sentenceContext, '最初の文。');
    expect(claim(), isNull, reason: '一次提交只认领一次');
    expect(replies, hasLength(1), reason: '第二份拒收，不当普通制卡写进去');
    ticket.pending.settleAccepted();
    ticket.settled(<String, Object?>{'ankiConnect': true});
    send('end');
    expect(closed, 1, reason: '落地不再关一次（那时可能已是下一次查词）');
    expect(messages, isEmpty);
    expect(tickets.isNotEmpty, isFalse);
  });

  testWidgets('偏好保留 / 还要问用户：提交时不动窗口', (WidgetTester tester) async {
    send('begin', settles: false);
    send('commit', settles: false);
    expect((closed, lookups), (0, 0));
    send('end');
  });

  testWidgets('页面被拆、内容一直没来：到点报一次失败', (WidgetTester tester) async {
    send('begin');
    send('commit');
    await tester.pump(kMineDeliveryTimeout);
    expect(messages, hasLength(1));
    expect(tickets.isNotEmpty, isFalse);
  });

  testWidgets('页面自己说没送成：窗口已关就由宿主说', (WidgetTester tester) async {
    send('begin');
    send('commit');
    send('end', failed: true);
    expect(messages, hasLength(1));
    await tester.pump(kMineDeliveryTimeout);
    expect(messages, hasLength(1));
  });

  testWidgets('窗口还开着：过了时限也不判失败，可能正在页内面板里选', (WidgetTester tester) async {
    send('begin');
    await tester.pump(kMineDeliveryTimeout * 2);
    expect(messages, isEmpty);
    expect(claim(), isNotNull);
    send('end');
  });

  test('「制卡中」停得比送达时限久', () {
    expect(
      mineNoticeDwell(MineToastStatus.pending, hasAction: false),
      greaterThan(kMineDeliveryTimeout),
    );
  });

  test('卡片页面送完再拆时放行的桥，与宿主放行的是同一份', () {
    final String js = File(
      'assets/popup/global_lookup_host.js',
    ).readAsStringSync();
    final String list = RegExp(
      r'var DELIVERING_BRIDGES = new Set\(\[([^\]]*)\]\)',
    ).firstMatch(js)!.group(1)!;
    expect(
      RegExp(
        r"'(\w+)'",
      ).allMatches(list).map((RegExpMatch m) => m.group(1)).toSet(),
      PopupBridge.values
          .where(OverlayMineTickets.servesMining)
          .map((PopupBridge b) => b.wireName)
          .toSet(),
    );
    expect(
      js,
      contains(
        'var MINE_DELIVERY_TIMEOUT_MS = '
        '${kMineDeliveryTimeout.inMilliseconds};',
      ),
    );
  });

  test('路由作废后只放行制卡要用的桥', () {
    for (final PopupBridge bridge in <PopupBridge>[
      PopupBridge.mineSubmission,
      PopupBridge.duplicateCheck,
      PopupBridge.resolveWordAudio,
      PopupBridge.mineEntry,
      PopupBridge.updateEntry,
    ]) {
      expect(OverlayMineTickets.servesMining(bridge), isTrue);
    }
    for (final PopupBridge? bridge in <PopupBridge?>[
      null,
      PopupBridge.tapOutside,
      PopupBridge.textSelected,
      PopupBridge.openAdvancedMining,
    ]) {
      expect(OverlayMineTickets.servesMining(bridge), isFalse);
    }
  });
}
