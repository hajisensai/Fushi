import 'dart:convert';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart';
import 'package:fushi_anki/fushi_anki_core.dart';

import '../../helpers/dart_decl_ast.dart';

/// 「高级制卡」确认往返回点出来的制卡 fields 在交宿主前的合并（[applyConfirmMineChoices]）：
/// 单词音频改写 `audio`（null 不改 / 空串不要 / 其余替换），其余调整经
/// [MiningRequestOverrides.attach] 附上。四个制卡桥 handler 共用这一处。
void main() {
  const Map<String, String> fields = <String, String>{
    'expression': '諦める',
    'audio': 'https://default.test/a.mp3',
  };

  test('wordAudioUrl 为 null：audio 原样保留', () {
    expect(applyConfirmMineChoices(fields), fields);
  });

  test('wordAudioUrl 为空串：清空 audio（不要单词音频）', () {
    final Map<String, String> out = applyConfirmMineChoices(
      fields,
      wordAudioUrl: '',
    );
    expect(out['audio'], '');
    expect(out['expression'], '諦める');
    expect(fields['audio'], 'https://default.test/a.mp3', reason: '不改入参');
  });

  test('wordAudioUrl 为 URL：替换 audio', () {
    expect(
      applyConfirmMineChoices(
        fields,
        wordAudioUrl: 'https://peer.test/b.mp3?token=2',
      )['audio'],
      'https://peer.test/b.mp3?token=2',
    );
  });

  test('与覆盖项一起：audio 被替换，覆盖项也附上', () {
    final Map<String, String> out = applyConfirmMineChoices(
      fields,
      overrides: const MiningRequestOverrides(deckName: '日语::动画'),
      wordAudioUrl: 'https://peer.test/b.mp3',
    );
    expect(out['audio'], 'https://peer.test/b.mp3');
    final Object? raw = out[MiningRequestOverrides.wireKey];
    expect(raw, isA<String>());
    expect(
      MiningRequestOverrides.readFrom(<String, dynamic>{
        MiningRequestOverrides.wireKey: raw,
      })?.deckName,
      '日语::动画',
    );
    expect(jsonDecode(raw! as String), isA<Map<String, dynamic>>());
  });

  test('空覆盖项不附 wire key', () {
    expect(
      applyConfirmMineChoices(
        fields,
        overrides: const MiningRequestOverrides(),
      ).containsKey(MiningRequestOverrides.wireKey),
      isFalse,
    );
  });

  // 往返状态只活一次往返：finally 不清干净，下一次普通「+」会继续带上次选的音源 /
  // 「不要」/ 覆盖项。State 里的往返无法脱离 WebView 驱动，守住源码契约。
  test('mineEntryByIndex 的 finally 同时清空覆盖项与单词音频', () {
    final DartSource popup = DartSource.file(
      'lib/src/pages/implementations/dictionary_popup_webview.dart',
    );
    const String owner = 'DictionaryPopupWebViewState';
    final FunctionBody mine = popup.body('mineEntryByIndex', owner: owner);
    final Block cleanup = nodesOf<TryStatement>(
      mine,
    ).map((TryStatement s) => s.finallyBlock).whereType<Block>().single;
    expect(hasStatement(cleanup, '_confirmMineOverrides = null;'), isTrue);
    expect(hasStatement(cleanup, '_confirmMineWordAudioUrl = null;'), isTrue);

    // 四个桥各自都要经过合并入口，别的 handler 多调一次不能替它们补数。
    final FunctionBody callback = popup.body('_callbackFor', owner: owner);
    final List<SwitchExpressionCase> cases = nodesOf<SwitchExpressionCase>(
      callback,
    );
    for (final String handler in const <String>[
      'mineEntry',
      'updateEntry',
      'queueOverwrite',
      'minedCardAction',
    ]) {
      final SwitchExpressionCase branch = cases.singleWhere(
        (SwitchExpressionCase c) =>
            c.guardedPattern.pattern.toSource() == 'PopupBridge.$handler',
      );
      expect(
        callsNamed(branch.expression, '_withConfirmMineOverrides'),
        isNotEmpty,
        reason: handler,
      );
    }
    expect(
      callsNamed(
        popup.body('_withConfirmMineOverrides', owner: owner),
        'applyConfirmMineChoices',
      ),
      isNotEmpty,
    );
  });
}
