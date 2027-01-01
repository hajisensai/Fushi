import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/lookup/overlay_bridge_handlers.dart';
import 'package:fushi/src/lookup/popup_bridge_manifest.dart';

import '../helpers/source_guard.dart' show maskComments;

/// 取各平台由 Dart 异步答复的真实集合；漏登会导致 native 先答 null，反向漏接
/// 则会让 iframe 内的 Promise 永远不完成。只读对应的 native 表，不扫其它代码。
Set<String> _nativeDeferred(
  String path,
  RegExp declaration, {
  required RegExp pattern,
}) {
  final String source = File(path).readAsStringSync();
  final RegExpMatch? match = declaration.firstMatch(source);
  expect(match, isNotNull, reason: path);
  final String block = maskComments(match![1]!);
  final Set<String> names = pattern
      .allMatches(block)
      .map((Match match) => match[1]!)
      .toSet();
  expect(names, contains('mineEntry'), reason: path);
  return names;
}

void main() {
  const OverlayPopupBridgeHost desktop = OverlayPopupBridgeHost(
    advancedMiningHandoff: true,
    sourceStrip: true,
    crossAppAudio: true,
    cardTextInput: true,
  );
  const OverlayPopupBridgeHost nested = OverlayPopupBridgeHost(
    advancedMiningHandoff: false,
    sourceStrip: false,
    crossAppAudio: false,
  );

  test('覆盖窗使用卡片内的已制卡面板，按卡片来源和平台下发能力', () {
    final Map<String, bool> caps = popupBridgeCaps(desktop);
    expect(caps['minedCardAction'], isFalse);
    expect(caps['findMinedMatches'], isTrue);
    expect(caps['openMinedNote'], isTrue);
    expect(caps['mineEntry'], isTrue);
    expect(caps['playWordAudioNative'], isFalse);
    expect(caps['resolveWordAudio'], isTrue);
    expect(caps['popupRendered'], isTrue);
    expect(caps['onLinkClick'], isTrue);
    expect(caps['textSelected'], isTrue);
    for (final PopupBridge bridge in <PopupBridge>[
      PopupBridge.openAdvancedMining,
      PopupBridge.sourceStripLookup,
      PopupBridge.crossAppAudioAvailable,
      PopupBridge.crossAppAudioPreview,
      PopupBridge.cardTextInput,
    ]) {
      expect(desktop.supports(bridge), isTrue);
      expect(nested.supports(bridge), isFalse);
    }
  });

  test('每一条桌面原生异步请求都由对应的 Dart 处理器接下，且只回包一次', () async {
    final Set<String> windows = _nativeDeferred(
      'windows/runner/global_lookup_window.cpp',
      RegExp(r'const bool deferred\s*=\s*([\s\S]+?npos);'),
      pattern: RegExp(r'body\.find\("\\"(\w+)\\""\)'),
    );
    final RegExp names = RegExp(r'"(\w+)"');
    final Set<String> mac = _nativeDeferred(
      'macos/Runner/GlobalLookupOverlay.swift',
      RegExp(r'deferredHandlers:\s*Set<String>\s*=\s*\[([^\]]+)\]'),
      pattern: names,
    );
    final Set<String> linux = _nativeDeferred(
      'linux/lookup_card/card_overlay.cc',
      RegExp(r'std::set<std::string> handlers\s*=\s*\{([^}]+)\};'),
      pattern: names,
    );
    final Set<String> handled = <String>{};
    final List<int> replied = <int>[];
    final List<Future<void>> receipts = <Future<void>>[];
    for (final PopupBridge bridge in PopupBridge.values) {
      // 失败提示与制卡提交时机属于无回包通知，不属于 native 等候的请求。
      if (bridge == PopupBridge.mineFailureUnseen ||
          bridge == PopupBridge.mineSubmission) {
        continue;
      }
      final Completer<void> reply = Completer<void>();
      final bool dispatched = maybeHandleOverlayDeferredBridge(
        model: null,
        handler: PopupBridge.fromWire(bridge.wireName),
        message: <String, Object?>{
          '__bridgeId': bridge.index,
          'args': <Object?>[],
        },
        resolveBridge: (int id, Object? value) async {
          expect(id, bridge.index, reason: bridge.wireName);
          replied.add(id);
          reply.complete();
        },
      );
      if (!dispatched) continue;
      expect(desktop.supports(bridge), isTrue, reason: bridge.wireName);
      handled.add(bridge.wireName);
      receipts.add(reply.future);
    }
    expect(handled, windows);
    final Set<String> common = handled
        .where((String name) => nested.supports(PopupBridge.fromWire(name)!))
        .toSet();
    // 卡内改句子：Windows / macOS 的窗口能把键盘交给卡片，Linux 的不能。
    expect(<String>{...common, PopupBridge.cardTextInput.wireName}, mac);
    expect(common, linux);
    await Future.wait(receipts);
    expect(replied, hasLength(handled.length));
  });
}
