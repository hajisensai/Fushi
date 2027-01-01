import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_controller.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_realm.dart';

/// 点了制卡、内容还没从页面送出来就关掉弹窗：查重与取音还在那个页面里跑，拆了它那张卡就
/// 没了。弹窗栈把这一层停驻到送完为止——低内存（平时关层即拆）与超上限都一样。
void main() {
  Future<_RealmState> mount(
    WidgetTester tester,
    GlobalKey<DictionaryPopupRealmState> key,
  ) async {
    await tester.pumpWidget(ProviderScope(child: _Realm(key: key)));
    return tester.state<_RealmState>(find.byType(_Realm));
  }

  DictionaryPopupEntry open(DictionaryPopupController c) => c.beginTop(
    term: '語',
    rect: Rect.zero,
    reuseWarmSlot: true,
    replaceStack: true,
    visible: true,
  );

  testWidgets('低内存：有没送完的制卡就留着，送完再放', (WidgetTester tester) async {
    final DictionaryPopupController c = DictionaryPopupController(
      lowMemory: true,
    );
    addTearDown(c.dispose);
    final DictionaryPopupEntry entry = open(c);
    final _RealmState realm = await mount(tester, entry.webViewKey);
    final Completer<void> delivered = Completer<void>();
    realm.busy = delivered.future;

    c.dismissAt(0);
    expect(c.hasVisiblePopup, isFalse, reason: '弹窗照常立刻关');
    expect(c.parkedRealms, contains(entry.webViewKey));

    int notified = 0;
    c.addListener(() => notified++);
    realm.busy = null;
    delivered.complete();
    await tester.pump();
    expect(c.parkedRealms, isEmpty);
    expect(notified, 1, reason: '宿主要重建才会拆掉这一层');
  });

  testWidgets('低内存：没有在途制卡，关层照旧即拆', (WidgetTester tester) async {
    final DictionaryPopupController c = DictionaryPopupController(
      lowMemory: true,
    );
    addTearDown(c.dispose);
    final DictionaryPopupEntry entry = open(c);
    await mount(tester, entry.webViewKey);
    c.dismissAt(0);
    expect(c.parkedRealms, isEmpty);
  });

  testWidgets('页面拆掉后不再算挂着：弹窗栈取不到它', (WidgetTester tester) async {
    final DictionaryPopupController c = DictionaryPopupController(
      lowMemory: true,
    );
    addTearDown(c.dispose);
    final DictionaryPopupEntry entry = open(c);
    final _RealmState realm = await mount(tester, entry.webViewKey);
    realm.busy = Completer<void>().future;
    expect(entry.webViewKey.mountedRealm, same(realm));

    await tester.pumpWidget(const SizedBox.shrink());
    expect(entry.webViewKey.mountedRealm, isNull);
    c.dismissAt(0);
    expect(c.parkedRealms, isEmpty);
  });
}

class _Realm extends ConsumerStatefulWidget {
  const _Realm({super.key});

  @override
  ConsumerState<_Realm> createState() => _RealmState();
}

class _RealmState extends DictionaryPopupRealmState<_Realm> {
  Future<void>? busy;

  @override
  Future<void>? get undeliveredMines => busy;

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();

  @override
  Future<String> focusEntryMove(bool forward) async => 'blocked';

  @override
  Future<void> mineFirstVisibleEntry() async {}

  @override
  Future<void> playFirstVisibleAudio() async {}

  @override
  Future<void> scrollContentBy(double dy) async {}

  @override
  Future<bool> runPopupAction(String actionId) async => false;

  @override
  void toggleTableOfContents() {}

  @override
  Future<void> openFind() async {}
}
