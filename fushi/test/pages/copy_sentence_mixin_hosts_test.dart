import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/favorites/favorite_lookup_context.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/pages/implementations/dictionary_page_mixin.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_controller.dart';
import 'package:material_ui/material_ui.dart';

class _TestMixinHost with DictionaryPageMixin {
  _TestMixinHost({this.favoriteContext, this.baseSentence});

  FavoriteLookupContext? favoriteContext;
  String? baseSentence;

  @override
  FavoriteLookupContext? get favoriteLookupContext => favoriteContext;

  @override
  String? sentenceForPopupLayer(
    int index,
    DictionaryPopupController controller,
  ) {
    if (baseSentence != null) {
      if (index > 0 && index < controller.entries.length) {
        final String nested = controller.entries[index].contextSentence.trim();
        if (nested.isNotEmpty) return nested;
      }
      final String base = baseSentence!.trim();
      return base.isEmpty ? null : base;
    }
    return super.sentenceForPopupLayer(index, controller);
  }

  Future<String> Function()? handlerFor(
    int index,
    DictionaryPopupController controller,
  ) => copySentenceHandlerForLayer(index, controller);

  String? resolveFor(int index, DictionaryPopupController controller) =>
      sentenceForPopupLayer(index, controller);

  @override
  BuildContext get context => throw UnimplementedError();

  @override
  void dropLookupPauseMark() {}

  @override
  ModuleId? get lookupHostModule => null;

  @override
  AppModel get mixinAppModel => throw UnimplementedError();

  @override
  ThemeData get mixinTheme => ThemeData.light();

  @override
  bool get mounted => true;

  @override
  WidgetRef get ref => throw UnimplementedError();

  @override
  void setState(VoidCallback fn) => fn();
}

void main() {
  group('BUG-6264 DictionaryPageMixin 逐层当前句与复制按钮门控', () {
    test('无句源宿主且无 contextSentence：返回 null 回调以隐藏按钮', () {
      final DictionaryPopupController controller = DictionaryPopupController(
        lowMemory: false,
      );
      addTearDown(controller.dispose);
      controller.beginTop(
        term: '猫',
        rect: const Rect.fromLTWH(0, 0, 10, 10),
        reuseWarmSlot: false,
        replaceStack: true,
        visible: true,
      );
      final _TestMixinHost host = _TestMixinHost();
      expect(host.resolveFor(0, controller), isNull);
      expect(host.handlerFor(0, controller), isNull);
    });

    test('无宿主级句源但该层有 contextSentence：返回该层句子', () async {
      final DictionaryPopupController controller = DictionaryPopupController(
        lowMemory: false,
      );
      addTearDown(controller.dispose);
      controller.beginTop(
        term: '世間知らず',
        rect: const Rect.fromLTWH(0, 0, 10, 10),
        reuseWarmSlot: false,
        replaceStack: true,
        visible: true,
        contextSentence: '  まだ世間知らずの若者だ。  ',
      );
      final _TestMixinHost host = _TestMixinHost();
      final Future<String> Function()? handler = host.handlerFor(0, controller);
      expect(handler, isNotNull);
      expect(await handler!(), 'まだ世間知らずの若者だ。');
    });

    test(
      '带基础句宿主（favoriteLookupContext 或覆写）：0 层回基础句、嵌套层优先 contextSentence',
      () async {
        final DictionaryPopupController controller = DictionaryPopupController(
          lowMemory: false,
        );
        addTearDown(controller.dispose);
        controller.beginTop(
          term: '走る',
          rect: const Rect.fromLTWH(0, 0, 10, 10),
          reuseWarmSlot: false,
          replaceStack: true,
          visible: true,
        );
        controller.pushChild(
          term: '急ぐ',
          rect: const Rect.fromLTWH(0, 0, 10, 10),
          parentIndex: 0,
          visible: true,
          contextSentence: '急いで駅へ向かう。',
        );
        controller.pushChild(
          term: '駅',
          rect: const Rect.fromLTWH(0, 0, 10, 10),
          parentIndex: 1,
          visible: true,
        );

        final _TestMixinHost favHost = _TestMixinHost(
          favoriteContext: const FavoriteLookupContext(sentence: '彼は走る。'),
        );
        expect(await favHost.handlerFor(0, controller)!(), '彼は走る。');
        expect(await favHost.handlerFor(1, controller)!(), '急いで駅へ向かう。');
        expect(await favHost.handlerFor(2, controller)!(), '彼は走る。');

        final _TestMixinHost customHost = _TestMixinHost(
          baseSentence: '字幕の原文です。',
        );
        expect(await customHost.handlerFor(0, controller)!(), '字幕の原文です。');
        expect(await customHost.handlerFor(1, controller)!(), '急いで駅へ向かう。');
        expect(await customHost.handlerFor(2, controller)!(), '字幕の原文です。');

        // 基础句清空后，无 contextSentence 的层重新返回 null。
        customHost.baseSentence = '   ';
        expect(customHost.handlerFor(0, controller), isNull);
        expect(await customHost.handlerFor(1, controller)!(), '急いで駅へ向かう。');
      },
    );

    test('7 个 mixin 宿主均已接入 sentenceForPopupLayer 与嵌套 contextSentence', () {
      const List<String> hostFiles = <String>[
        'lib/src/pages/implementations/home_dictionary_page.dart',
        'lib/src/pages/implementations/web_video_fushi_page.dart',
        'lib/src/media/audiobook/floating_lyric_lookup_host.dart',
        'lib/src/pages/implementations/texthooker_page.dart',
        'lib/src/pages/implementations/srs/srs_card_lookup.dart',
        'lib/src/pages/implementations/video_remote_page.dart',
        'lib/src/pages/implementations/popup_dictionary_page.dart',
      ];
      for (final String path in hostFiles) {
        final String src = File(path).readAsStringSync();
        expect(
          src,
          contains('String? sentenceForPopupLayer('),
          reason: '$path must override sentenceForPopupLayer',
        );
      }
      final String popupPage = File(
        'lib/src/pages/implementations/popup_dictionary_page.dart',
      ).readAsStringSync();
      expect(
        popupPage,
        contains('onCopySentence: copySentenceHandlerForLayer(index, _popup)'),
      );
      final String homePage = File(
        'lib/src/pages/implementations/home_dictionary_page.dart',
      ).readAsStringSync();
      expect(homePage, contains('PopupSentenceBridge('));
    });
  });
}
