import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/lookup/popup_jump/popup_jump_controller.dart';
import 'package:fushi/src/lookup/popup_jump/popup_jump_state.dart';
import 'package:fushi/src/lookup/popup_nav_options.dart';

void main() {
  test('popupNavState 容错：不认识的形状当没有，坏项占位不错位', () {
    expect(PopupJumpState.parse(null), PopupJumpState.hidden);
    expect(PopupJumpState.parse('x'), PopupJumpState.hidden);
    final PopupJumpState state = PopupJumpState.parse(const <String, Object?>{
      'visible': true,
      'dictIndex': 99,
      'dictTotal': 3.0,
      'entryTotal': '2',
      'can': <String, Object?>{'dictnext': true, 'top': 1, 'what': true},
      'dicts': <Object?>[
        <String, Object?>{'name': '大辞林', 'onScreen': true},
        7,
        <String, Object?>{'name': '明鏡'},
      ],
      'prevDict': '',
      'nextDict': '明鏡',
    });
    expect(state.visible, isTrue);
    expect(state.dictIndex, 2);
    expect(state.dictTotal, 3);
    expect(state.entryTotal, 0);
    expect(state.can, <PopupJumpCommand>{PopupJumpCommand.nextDictionary});
    expect(state.dictionaries.map((PopupJumpDictionary d) => d.name), <String>[
      '大辞林',
      '',
      '明鏡',
    ]);
    expect(state.prevDictionary, isNull);
    expect(state.nextDictionary, '明鏡');
    expect(
      PopupJumpState.parse(const <String, Object?>{'visible': true}).dictIndex,
      -1,
    );
  });

  test('位置只在 inline / outside 变了时告诉网页，换文档后重说一遍', () {
    final List<String> sent = <String>[];
    const PopupJumpConfig config = PopupJumpConfig(
      display: PopupNavDisplay.bar,
      touch: false,
    );
    final PopupJumpSource source = PopupJumpSource(
      runJs: sent.add,
      evalJs: (String _) async => null,
      savePosition: (int _) async {},
    );
    final PopupJumpController shell = PopupJumpController();
    source.bind(shell);
    shell.setOutside(true);
    expect(sent, isEmpty, reason: '页面还没就绪');
    source.pageReady(config);
    expect(sent.single, contains("fushiNavSetPlacement('outside')"));
    shell.setOutside(true);
    source.pageReady(config);
    expect(sent, hasLength(1));
    source.pageGone();
    source.pageReady(config);
    expect(sent, hasLength(2));
    // 搬到没有外壳的地方：网页自己画。
    source.bind(null);
    expect(sent.last, contains("fushiNavSetPlacement('inline')"));
    source.dispose();
    shell.dispose();
  });
}
