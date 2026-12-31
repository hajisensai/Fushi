import 'dart:async';

import 'package:analyzer/dart/ast/ast.dart'
    show Argument, MethodInvocation, NamedArgument;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/lookup/global_lookup_controller.dart';
import 'package:fushi/src/lookup/overlay_bridge_handlers.dart';
import 'package:fushi/src/lookup/popup_bridge_manifest.dart';
import 'package:fushi/src/lookup/overlay_window_channel.dart';
import 'package:fushi/src/mining/mine_settlement.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi_anki/fushi_anki_core.dart' show AnkiNoteHandle;

import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';

/// 反馈 9Jp-BAvUxp：顶层查词窗口（含游戏内查词卡）制卡被收下后，要把「制卡后行为」
/// 交给宿主；失败 / 未收下不能触发，否则会把没制成的卡关掉。
class _UntouchedModel implements AppModel {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('AppModel.${invocation.memberName} touched');
}

Future<int> _mine(
  Map<String, Object?> handled, {
  bool overwrite = false,
  bool originGoneBeforeLanding = false,
}) async {
  bool originOnScreen = true;
  int accepted = 0;
  const Map<String, String> fields = <String, String>{
    'expression': '猫',
    'sentence': 's',
  };
  final Completer<Object?> replied = Completer<Object?>();
  maybeHandleOverlayDeferredBridge(
    model: _UntouchedModel(),
    handler: overwrite ? PopupBridge.updateEntry : PopupBridge.mineEntry,
    message: <String, Object?>{
      '__bridgeId': 1,
      'args': <Object?>[
        if (overwrite)
          <String, Object?>{'noteId': 7, 'fields': fields}
        else
          fields,
      ],
    },
    resolveBridge: (int id, Object? value) async => replied.complete(value),
    miningHandler:
        ({
          required Map<String, String> fields,
          AnkiNoteHandle? updateNote,
        }) async {
          // 制卡在途时用户关掉那张卡、查了下一个词。
          if (originGoneBeforeLanding) originOnScreen = false;
          return handled;
        },
    mineSettlement: MineSettlement(
      captureOrigin: () =>
          () => originOnScreen,
      onAccepted: () => accepted++,
    ),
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

  group('顶层查词窗口按发起方模块归行（反馈 9Jp-BAvUxp）', () {
    const GlobalLookupRoute desktop = GlobalLookupRoute.desktop(lookupEpoch: 1);
    const GlobalLookupRoute galCard = GlobalLookupRoute.galCard(
      routeEpoch: 1,
      lookupEpoch: 1,
    );

    test('galCard 恒归游戏', () {
      expect(
        GlobalLookupController.afterMiningRowFor(galCard, null),
        ModuleId.games,
      );
      expect(
        GlobalLookupController.afterMiningRowFor(galCard, ModuleId.video),
        ModuleId.games,
      );
    });

    test('桌面路由按 hostModule 归行，null 归查词', () {
      expect(
        GlobalLookupController.afterMiningRowFor(desktop, ModuleId.games),
        ModuleId.games,
      );
      expect(
        GlobalLookupController.afterMiningRowFor(desktop, ModuleId.video),
        ModuleId.video,
      );
      expect(
        GlobalLookupController.afterMiningRowFor(desktop, ModuleId.music),
        ModuleId.music,
      );
      expect(
        GlobalLookupController.afterMiningRowFor(desktop, null),
        ModuleId.lookup,
      );
    });

    // 发起方必须声明自己的模块：游戏台词浮窗走的是桌面路由（不是 galCard），不声明就
    // 落进「查词」那行，游戏那行的设置对它无效（本反馈的原始路径）。
    test('有模块归属的顶层查词入口都声明 hostModule', () {
      const Map<String, String> callers = <String, String>{
        'lib/src/lookup/gal_hook_text_overlay_controller.dart':
            'hostModule: ModuleId.games',
        'lib/src/lookup/gal_ingame_lookup_controller.dart':
            'hostModule: ModuleId.games',
        'lib/src/pages/implementations/video_fushi/web_source.part.dart':
            'hostModule: ModuleId.video',
        'lib/src/media/audiobook/floating_lyric_lookup_routing.dart':
            'hostModule: hostModule',
      };
      callers.forEach((String path, String expected) {
        final List<MethodInvocation> calls = _callsOf(
          DartSource.file(path),
          'lookupText',
          target: 'GlobalLookupController.instance',
        );
        expect(calls, isNotEmpty, reason: path);
        for (final MethodInvocation call in calls) {
          expect(
            'hostModule: ${_namedArg(call, 'hostModule')}',
            expected,
            reason: path,
          );
        }
      });
      final List<MethodInvocation> lyric = _callsOf(
        DartSource.library('lib/src/models/app_model.dart'),
        'tryFloatingLyricGlobalLookup',
      );
      expect(lyric, isNotEmpty);
      for (final MethodInvocation call in lyric) {
        expect(
          _namedArg(call, 'hostModule'),
          'hostModule',
          reason: '音乐桌面歌词的 hostModule 要传进顶层查词',
        );
      }
    });
  });

  // 反馈 Pj1CjbIZel：给已有卡的词覆写也是把卡收下，和新制同一个制卡后行为。
  test('覆写已有卡收下 -> 触发；失败 / 取消 -> 不触发', () async {
    expect(
      await _mine(<String, Object?>{
        'ankiConnect': true,
        'noteId': 7,
      }, overwrite: true),
      1,
    );
    expect(
      await _mine(<String, Object?>{
        'ankiConnect': false,
        'queued': true,
      }, overwrite: true),
      1,
    );
    expect(
      await _mine(<String, Object?>{
        'ankiConnect': false,
        'noteId': null,
      }, overwrite: true),
      0,
    );
    expect(
      await _mine(<String, Object?>{
        'ankiConnect': false,
        'cancelled': true,
      }, overwrite: true),
      0,
    );
  });

  test('收下时发起的那张卡已不在屏上 -> 不触发（BUG-6937）', () async {
    for (final bool overwrite in <bool>[true, false]) {
      expect(
        await _mine(
          <String, Object?>{'ankiConnect': true, 'noteId': 7},
          overwrite: overwrite,
          originGoneBeforeLanding: true,
        ),
        0,
      );
    }
  });

  test('失败 -> 不触发', () async {
    expect(
      await _mine(<String, Object?>{'ankiConnect': false, 'noteId': null}),
      0,
    );
  });
}

/// [source] 里全部名为 [method] 的调用；给了 [target] 时只要接收者源码等于它的。
List<MethodInvocation> _callsOf(
  DartSource source,
  String method, {
  String? target,
}) => <MethodInvocation>[
  for (final unit in source.units)
    for (final MethodInvocation call in nodesOf<MethodInvocation>(unit))
      if (call.methodName.name == method &&
          (target == null || receiverOf(call)?.toSource() == target))
        call,
];

/// [call] 的命名实参 [label] 的源码；没有这个实参返回 null。
String? _namedArg(MethodInvocation call, String label) {
  for (final Argument a in call.argumentList.arguments) {
    if (a is NamedArgument && a.name.lexeme == label) {
      return a.argumentExpression.toSource();
    }
  }
  return null;
}
