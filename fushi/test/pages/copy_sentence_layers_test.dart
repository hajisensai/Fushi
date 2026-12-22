// tests-for-changes: fushi/lib/**

import 'package:analyzer/dart/ast/ast.dart' show Expression, MethodInvocation;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/pages/implementations/dictionary_page_mixin.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_controller.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';
import '../helpers/source_corpus.dart';

class _Host with DictionaryPageMixin {
  String? base;

  @override
  String? get popupBaseSentence => base;

  Future<String> Function()? handler(int index, DictionaryPopupController c) =>
      copySentenceHandlerForLayer(index, c);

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

/// BUG-6307：「复制当前句」逐层取句只有 mixin 一份实现，宿主只给最底层那一句；取不到
/// 句子就没有回调，弹窗不画按钮。
void main() {
  test('嵌套层优先用被点处那一句，否则用宿主那一句；都没有就没有回调', () async {
    final DictionaryPopupController c = DictionaryPopupController(
      lowMemory: false,
    );
    addTearDown(c.dispose);
    c
      ..beginTop(
        term: '走る',
        rect: Rect.zero,
        reuseWarmSlot: false,
        replaceStack: true,
        visible: true,
      )
      ..pushChild(
        term: '急ぐ',
        rect: Rect.zero,
        parentIndex: 0,
        visible: true,
        contextSentence: ' 急いで駅へ向かう。 ',
      )
      ..pushChild(term: '駅', rect: Rect.zero, parentIndex: 1, visible: true);

    final _Host host = _Host()..base = ' 彼は走る。 ';
    expect(await host.handler(0, c)!(), '彼は走る。');
    expect(await host.handler(1, c)!(), '急いで駅へ向かう。');
    expect(await host.handler(2, c)!(), '彼は走る。');

    // 点按时取当时的句子，不是画按钮那一刻的。
    final Future<String> Function() copy = host.handler(0, c)!;
    host.base = '次の行。';
    expect(await copy(), '次の行。');

    for (final String? empty in <String?>[null, '', '  ']) {
      host.base = empty;
      expect(host.handler(0, c), isNull);
      expect(await host.handler(1, c)!(), '急いで駅へ向かう。');
    }
  });

  test('每处 onCopySentence 接线都经 copyHandlerOf，不自己给恒非空的回调', () {
    final List<String> found = <String>[];
    final List<String> bad = <String>[];
    for (final SourceFile file in dartSourcesUnder('lib')) {
      if (!file.masked.contains('onCopySentence:')) continue;
      for (final Expression e in namedArgumentNodes(
        DartSource.file(file.path).unit,
        'onCopySentence',
      )) {
        final String value = switch (e) {
          MethodInvocation(:final methodName) =>
            isBareCall(e)
                ? methodName.name
                : '${receiverOf(e)}.${methodName.name}',
          _ => e.toSource(),
        };
        found.add('${file.path}: $value');
        if (value != 'PopupSentenceBridge.copyHandlerOf' &&
            value != 'copySentenceHandlerForLayer' &&
            // DictionaryPopupLayer 把宿主给的值原样转交给桥。
            value != 'onCopySentence') {
          bad.add('${file.path}: $value');
        }
      }
    }
    expect(found.length, greaterThanOrEqualTo(5), reason: '$found');
    expect(bad, isEmpty);
  });
}
