import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/lookup/overlay_bridge_handlers.dart';
import 'package:fushi/src/models/app_model.dart';

/// 反馈 9Jp-BAvUxp：顶层查词窗口（含游戏内查词卡）制卡被收下后，要把「制卡后行为」
/// 交给宿主；失败 / 未收下不能触发，否则会把没制成的卡关掉。
class _UntouchedModel implements AppModel {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('AppModel.${invocation.memberName} touched');
}

Future<int> _mine(Map<String, Object?> handled) async {
  int accepted = 0;
  final Completer<Object?> replied = Completer<Object?>();
  maybeHandleOverlayDeferredBridge(
    model: _UntouchedModel(),
    handler: 'mineEntry',
    message: <String, Object?>{
      '__bridgeId': 1,
      'args': <Object?>[
        <String, String>{'expression': '猫', 'sentence': 's'},
      ],
    },
    resolveBridge: (int id, Object? value) async => replied.complete(value),
    miningHandler:
        ({required Map<String, String> fields, int? updateNoteId}) async =>
            handled,
    onMineAccepted: () => accepted++,
  );
  await replied.future.timeout(const Duration(seconds: 10));
  await Future<void>.delayed(Duration.zero);
  return accepted;
}

void main() {
  test('queued 收下 -> 触发制卡后行为', () async {
    expect(
      await _mine(<String, Object?>{
        'ankiConnect': false,
        'noteId': null,
        'queued': true,
      }),
      1,
    );
  });

  test('失败 -> 不触发', () async {
    expect(
      await _mine(<String, Object?>{'ankiConnect': false, 'noteId': null}),
      0,
    );
  });
}
