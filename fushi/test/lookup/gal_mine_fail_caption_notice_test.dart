import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/lookup/gal_hook_overlay_palette.dart';
import 'package:fushi/src/lookup/global_lookup_channel.dart';
import 'package:fushi/src/lookup/overlay_queued_mines.dart';
import 'package:fushi/src/platform/gal_hook_text_overlay_channel.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/misc/toast_severity.dart';
import 'package:material_ui/material_ui.dart';

/// 拍板台 pr4413-mine-fail-closed-card（选 b）：gal 查词后台写卡失败时，发起它的查词卡
/// 若已关（用户挖完就关卡、继续推剧情），把失败闪在游戏内台词浮窗上——全屏游戏里主窗
/// toast 看不见，推回查词卡的那一推也落空了。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const GlobalLookupRoute galRoute = GlobalLookupRoute.galCard(
    routeEpoch: 3,
    lookupEpoch: 7,
  );
  const Map<String, Object?> failedReply = <String, Object?>{
    'ankiConnect': false,
    'noteId': null,
    'message': 'Anki 没开',
  };

  setUp(() {
    OverlayQueuedMines.debugReset();
    OverlayQueuedMines.debugPusher =
        (GlobalLookupRoute route, Map<String, Object?> json) async {};
  });

  tearDown(() {
    OverlayQueuedMines.debugReset();
    MineNotices.filter = (MineToastStatus _) => true;
  });

  QueuedMineTicket begin({bool Function()? originOnScreen}) =>
      OverlayQueuedMines.begin(
        expression: '猫',
        reading: 'ねこ',
        route: galRoute,
        originOnScreen: originOnScreen,
      );

  group('OverlayQueuedMines.unseenFailure', () {
    test('card closed + failure → reported with the host reason', () {
      final QueuedMineSettlement? unseen = OverlayQueuedMines.unseenFailure(
        begin(originOnScreen: () => false),
        failedReply,
      );
      expect(unseen, isNotNull);
      expect(unseen!.outcome, QueuedMineOutcome.failed);
      expect(unseen.expression, '猫');
      expect(unseen.message, 'Anki 没开');
    });

    test('card still on screen → the card says it in place, no flash', () {
      expect(
        OverlayQueuedMines.unseenFailure(
          begin(originOnScreen: () => true),
          failedReply,
        ),
        isNull,
      );
    });

    test('the probe is asked when the write SETTLES, not when it began', () {
      bool onScreen = true;
      final QueuedMineTicket ticket = begin(originOnScreen: () => onScreen);
      // 用户挖完就关卡：排队那一刻卡还在，落地时已不在。
      onScreen = false;
      expect(OverlayQueuedMines.unseenFailure(ticket, failedReply), isNotNull);
    });

    test('no probe given → treated as on screen (never guesses)', () {
      expect(OverlayQueuedMines.unseenFailure(begin(), failedReply), isNull);
    });

    test('landed / duplicate / still offline-queued are not failures', () {
      final QueuedMineTicket ticket = begin(originOnScreen: () => false);
      for (final Map<String, Object?> reply in <Map<String, Object?>>[
        <String, Object?>{'ankiConnect': true, 'noteId': 9},
        <String, Object?>{
          'ankiConnect': false,
          'duplicate': true,
          'message': '重复卡片',
        },
        <String, Object?>{'ankiConnect': false, 'queued': true},
      ]) {
        expect(
          OverlayQueuedMines.unseenFailure(ticket, reply),
          isNull,
          reason: '$reply',
        );
      }
    });

    test('retryable is carried so the caption can offer the retry', () {
      final QueuedMineTicket ticket = begin(originOnScreen: () => false);
      final QueuedMineSettlement? plain = OverlayQueuedMines.unseenFailure(
        ticket,
        failedReply,
      );
      expect(plain!.retryable, isFalse);
      final QueuedMineSettlement? retryable = OverlayQueuedMines.unseenFailure(
        ticket,
        failedReply,
        retryable: true,
      );
      expect(retryable!.retryable, isTrue);
      expect(retryable.token, ticket.token);
    });

    test('the user muted failure notices → nothing flashes either', () {
      MineNotices.filter = (MineToastStatus status) =>
          status != MineToastStatus.failed;
      expect(
        OverlayQueuedMines.unseenFailure(
          begin(originOnScreen: () => false),
          failedReply,
        ),
        isNull,
      );
    });
  });

  group('galHookNoticeColors', () {
    test('no theme → M3 baseline error red, opaque', () {
      expect(galHookNoticeColors(null), (
        background: 0xFFB3261E,
        text: 0xFFFFFFFF,
      ));
    });

    test('MD3 → errorContainer / onErrorContainer, forced opaque', () {
      final ThemeData theme = ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF6750A4)),
      );
      final GalHookNoticeColors colors = galHookNoticeColors(theme);
      expect(
        colors.background,
        0xFF000000 | (theme.colorScheme.errorContainer.toARGB32() & 0xFFFFFF),
      );
      expect(
        colors.text,
        0xFF000000 | (theme.colorScheme.onErrorContainer.toARGB32() & 0xFFFFFF),
      );
    });

    test('confirm tone → inverseSurface / onInverseSurface (both systems)', () {
      final ThemeData theme = ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF6750A4)),
      );
      final GalHookNoticeColors colors = galHookNoticeColors(
        theme,
        tone: GalHookNoticeTone.confirm,
      );
      expect(
        colors.background,
        0xFF000000 | (theme.colorScheme.inverseSurface.toARGB32() & 0xFFFFFF),
      );
      expect(
        colors.text,
        0xFF000000 | (theme.colorScheme.onInverseSurface.toARGB32() & 0xFFFFFF),
      );
      expect(
        galHookNoticeColors(null, tone: GalHookNoticeTone.confirm).background,
        isNot(galHookNoticeColors(null).background),
      );
    });

    test('e-ink → black on white text', () {
      final ThemeData theme = ThemeData(
        extensions: const <ThemeExtension<dynamic>>[FushiEinkTheme(true)],
      );
      expect(galHookNoticeColors(theme), (
        background: 0xFF000000,
        text: 0xFFFFFFFF,
      ));
    });
  });

  group('flashNotice channel', () {
    const MethodChannel channel = MethodChannel(
      'app.fushi.reader/gal_hook_text',
    );
    late List<MethodCall> calls;

    setUp(() {
      calls = <MethodCall>[];
      GalHookTextOverlayChannel.platformOverride = true;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
            calls.add(call);
            return null;
          });
    });

    tearDown(() {
      GalHookTextOverlayChannel.platformOverride = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('carries text, ARGB colours and the three motion phases', () async {
      await GalHookTextOverlayChannel.flashNotice(
        text: '「猫」没写进 Anki：Anki 没开',
        backgroundColor: 0xFFB3261E,
        textColor: 0xFFFFFFFF,
        enterMs: 325,
        holdMs: 8000,
        exitMs: 165,
      );
      expect(calls, hasLength(1));
      expect(calls.single.method, 'flashNotice');
      expect(calls.single.arguments, <String, Object?>{
        'text': '「猫」没写进 Anki：Anki 没开',
        'bgColor': 0xFFB3261E,
        'textColor': 0xFFFFFFFF,
        'enterMs': 325,
        'holdMs': 8000,
        'exitMs': 165,
        'id': 0,
      });
    });

    test(
      'onTap: native reports the id once; a newer notice voids it',
      () async {
        int taps = 0;
        int lastId() =>
            (calls.last.arguments as Map<Object?, Object?>)['id']! as int;
        await GalHookTextOverlayChannel.flashNotice(
          text: 'a',
          backgroundColor: 0,
          textColor: 0,
          enterMs: 0,
          holdMs: 0,
          exitMs: 0,
          onTap: () => taps++,
        );
        final int id = lastId();
        expect(id, greaterThan(0));
        expect(GalHookTextOverlayChannel.debugPendingNoticeTapId, id);
        GalHookTextOverlayChannel.debugNoticeTapped(id + 1);
        expect(taps, 0, reason: 'a stale / foreign id is ignored');
        GalHookTextOverlayChannel.debugNoticeTapped(id);
        GalHookTextOverlayChannel.debugNoticeTapped(id);
        expect(taps, 1, reason: 'one-shot');

        await GalHookTextOverlayChannel.flashNotice(
          text: 'b',
          backgroundColor: 0,
          textColor: 0,
          enterMs: 0,
          holdMs: 0,
          exitMs: 0,
          onTap: () => taps += 10,
        );
        final int older = lastId();
        await GalHookTextOverlayChannel.flashNotice(
          text: 'c',
          backgroundColor: 0,
          textColor: 0,
          enterMs: 0,
          holdMs: 0,
          exitMs: 0,
        );
        expect(lastId(), 0);
        GalHookTextOverlayChannel.debugNoticeTapped(older);
        expect(taps, 1, reason: 'the replaced notice no longer retries');
        expect(GalHookTextOverlayChannel.debugPendingNoticeTapId, isNull);
      },
    );

    test('empty text / unsupported platform send nothing', () async {
      await GalHookTextOverlayChannel.flashNotice(
        text: '',
        backgroundColor: 0,
        textColor: 0,
        enterMs: 0,
        holdMs: 0,
        exitMs: 0,
      );
      GalHookTextOverlayChannel.platformOverride = false;
      await GalHookTextOverlayChannel.flashNotice(
        text: 'x',
        backgroundColor: 0,
        textColor: 0,
        enterMs: 0,
        holdMs: 0,
        exitMs: 0,
      );
      expect(calls, isEmpty);
    });
  });

  group('wiring (Windows)', () {
    String read(String path) => File(path).readAsStringSync();

    test('the gal controller flashes unseen background-write failures', () {
      final String src = read(
        'lib/src/lookup/gal_hook_text_overlay_controller.dart',
      );
      // 判据是派发时捕获的查词 route 在落地那一刻是否仍有效（关卡 / 换词都会作废它）。
      expect(
        src,
        contains('GlobalLookupController.instance.mineOriginOnScreen(origin)'),
      );
      expect(src, contains('OverlayQueuedMines.unseenFailure('));
      expect(src, contains('GalHookTextOverlayChannel.flashNotice('));
      // 时长取动效 token，不另立常量。
      expect(src, contains('FushiMotion.medium.inMilliseconds'));
      expect(src, contains('hold: FushiNoticeDwell.mineFailed'));
      // 胶囊上的重试与卡上的 + / toast 共用同一个一次性入口，不直接调 rewrite。
      expect(src, contains('retryable: rewrite != null'));
      expect(src, contains('OverlayQueuedMines.retry(token)'));
      // 胶囊上点的重试，结局（成功也算）报回胶囊。
      expect(src, contains('_captionRetryTokens.remove(queued.token)'));
    });

    test('native routes flashNotice to the caption window', () {
      final String runner = read('windows/runner/flutter_window.cpp');
      expect(runner, contains('gal_hook_text_window_->FlashNotice('));
      // 点了带 id 的胶囊回报 Dart（失败胶囊的「点按重试」）。
      expect(runner, contains('SetNoticeTapCallback('));
      expect(runner, contains('"noticeTapped"'));
      expect(
        read('lib/src/platform/gal_hook_text_overlay_channel.dart'),
        contains("case 'noticeTapped':"),
      );
      final String window = read('windows/runner/floating_lyric_window.cpp');
      // 隐藏时清掉：浮窗重新显示时不冒出一条过期的失败。
      expect(
        RegExp(
          r'void FloatingLyricWindow::Hide\(\) \{[^}]*ClearNotice\(\);',
        ).hasMatch(window),
        isTrue,
      );
      // 点胶囊收起它（带 id 时回报一次），排在按钮 / 查词 / 拖窗之前。
      final int dismiss = window.indexOf('on_notice_tap_(tapped);');
      final int controls = window.indexOf(
        'const std::string action = ControlActionAt(x, y);',
      );
      expect(dismiss, greaterThan(0));
      expect(dismiss, lessThan(controls));
      // 胶囊盖住的台词不判字：悬停 / 左键 / 中键 / 侧键查词都经 CharIndexAt。
      final int charIndexAt = window.indexOf(
        'int FloatingLyricWindow::CharIndexAt(',
      );
      final int occluded = window.indexOf(
        'if (NoticeContains(x, y)) {',
        charIndexAt,
      );
      expect(charIndexAt, greaterThan(0));
      expect(occluded, greaterThan(charIndexAt));
      // 命中走 HitTestChar（续行缩进留出的空白不算字），胶囊判定排在它之前。
      final int hitTest = window.indexOf('HitTestChar(', charIndexAt);
      expect(hitTest, greaterThan(charIndexAt));
      expect(occluded, lessThan(hitTest));
    });
  });
}
