import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/reader_fushi/controllers/reader_panel_controller.dart';

/// G6：小说阅读器面板会话（[ReaderPanelController]）——重入守卫、原地换种类、按种类
/// 停表（统计不停表，BUG-2208 / BUG-3994）、BUG-2276 透明遮罩旗。
void main() {
  late List<bool> holds;
  late ReaderPanelController panel;

  setUp(() {
    holds = <bool>[];
    panel = ReaderPanelController(
      kindHoldsClock: (String kind) => kind != 'statistics',
      holdModal: holds.add,
    );
  });

  test('重入守卫：会话在途时第二次开被挡下，结束后复位', () {
    expect(panel.tryBeginSession(), isTrue);
    expect(panel.sessionOpen, isTrue);
    expect(panel.tryBeginSession(), isFalse);
    final ValueNotifier<String> kind = ValueNotifier<String>('settings');
    panel.endSession(kind);
    expect(panel.sessionOpen, isFalse);
    expect(panel.tryBeginSession(), isTrue);
  });

  test('没装种类前 switchTo 不接管；装上后原地换种类', () {
    expect(panel.switchTo('navigation'), isFalse);
    panel.tryBeginSession();
    final ValueNotifier<String> kind = ValueNotifier<String>('settings');
    panel.attach(kind);
    expect(panel.switchTo('navigation'), isTrue);
    expect(kind.value, 'navigation');
    panel.endSession(kind);
    expect(panel.switchTo('settings'), isFalse);
  });

  test('按种类持有 / 释放停表，切换种类跟着变，结束时释放', () {
    panel.tryBeginSession();
    final ValueNotifier<String> kind = ValueNotifier<String>('navigation');
    panel.attach(kind);
    expect(holds, <bool>[true]);
    kind.value = 'audiobook';
    expect(holds, <bool>[true], reason: '同为停表种类不重复持有');
    kind.value = 'statistics';
    expect(holds, <bool>[true, false]);
    kind.value = 'settings';
    expect(holds, <bool>[true, false, true]);
    panel.endSession(kind);
    expect(holds, <bool>[true, false, true, false]);
    expect(panel.holdsClock, isFalse);
    kind.value = 'navigation';
    expect(holds.length, 4, reason: '会话结束后不再跟种类');
  });

  test('openKind 跟着正显示的面板走，关掉后为 null（迷你播放条让位的唯一判据）', () {
    final List<String?> seen = <String?>[];
    panel.openKind.addListener(() => seen.add(panel.openKind.value));
    panel.tryBeginSession();
    expect(panel.openKind.value, isNull, reason: '还没推路由');
    final ValueNotifier<String> kind = ValueNotifier<String>('audiobook');
    panel.attach(kind);
    panel.switchTo('navigation');
    panel.switchTo('audiobook');
    panel.endSession(kind);
    expect(seen, <String?>['audiobook', 'navigation', 'audiobook', null]);
  });

  test('统计侧板开会话不停表；attach 前结束不碰停表', () {
    panel.tryBeginSession();
    final ValueNotifier<String> early = ValueNotifier<String>('settings');
    panel.endSession(early);
    expect(holds, isEmpty);
    panel.tryBeginSession();
    final ValueNotifier<String> stats = ValueNotifier<String>('statistics');
    panel.attach(stats);
    panel.endSession(stats);
    expect(holds, isEmpty);
  });

  test('透明遮罩旗只在呈现期间为真，异常也复位', () async {
    expect(panel.sideSheetOpen, isFalse);
    await panel.whileSideSheet(() async {
      expect(panel.sideSheetOpen, isTrue);
    });
    expect(panel.sideSheetOpen, isFalse);
    await expectLater(
      panel.whileSideSheet(() async => throw StateError('boom')),
      throwsStateError,
    );
    expect(panel.sideSheetOpen, isFalse);
  });
}
