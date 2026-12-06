import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/lookup/lookup_ime_binding.dart';
import 'package:fushi/src/lookup/lookup_ime_channel.dart';
import 'package:fushi_core/fushi_core.dart' show ContractError;
import 'package:fushi_platform/fushi_channels.dart';

/// 输入法语言绑定的行为契约。最要紧的是**还原**：桌面端切的是系统全局输入法，
/// 漏掉一次还原，用户去别的应用打字就会发现自己在打日语。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final MethodChannel channel = FushiChannels.lookupIme.debugMethodChannel;
  late List<Object?> sent;
  late List<Object?> persisted;

  setUp(() {
    sent = <Object?>[];
    persisted = <Object?>[];
    // 切换输入法只在清单登记了 setLanguage 的平台发；钉成 Windows，与宿主机无关。
    debugFushiChannelPlatformOverride = FushiChannelPlatform.windows;
    LookupImeChannel.resetForTesting();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
          if (call.method == 'setLanguage') {
            sent.add(call.arguments);
          }
          if (call.method == 'persistLanguage') {
            persisted.add(call.arguments);
          }
          return null;
        });
  });

  tearDown(() {
    debugFushiChannelPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('attach 立刻告知语言——iOS 要在任何聚焦之前就设好', () async {
    final LookupImeBinding binding = LookupImeBinding(languageOf: () => 'ja');
    binding.attach();
    await Future<void>.delayed(Duration.zero);
    expect(sent, <Object?>['ja']);
  });

  test('detach 必须还原，否则系统输入法留在我们切过去的语言上', () async {
    final LookupImeBinding binding = LookupImeBinding(languageOf: () => 'ja');
    binding.attach();
    await Future<void>.delayed(Duration.zero);
    binding.detach();
    await Future<void>.delayed(Duration.zero);
    expect(sent, <Object?>['ja', null]);
  });

  testWidgets('焦点离开查词框就还原，回来再设上', (WidgetTester tester) async {
    final FocusNode focusNode = FocusNode();
    addTearDown(focusNode.dispose);
    await tester.pumpWidget(
      Focus(focusNode: focusNode, child: const SizedBox.shrink()),
    );

    final LookupImeBinding binding = LookupImeBinding(languageOf: () => 'ja');
    binding.attach(focusNode: focusNode);
    await tester.pump();
    expect(sent, <Object?>['ja'], reason: 'attach 时先设上');

    focusNode.requestFocus();
    await tester.pump();
    expect(sent, <Object?>['ja'], reason: '已经是这个语言了，不该重复打扰系统');

    focusNode.unfocus();
    await tester.pump();
    expect(sent, <Object?>['ja', null], reason: '焦点离开查词框必须还原——桌面端切的是系统全局输入法');

    focusNode.requestFocus();
    await tester.pump();
    expect(sent, <Object?>['ja', null, 'ja'], reason: '回到查词框再设上');
  });

  test('未设置语言时发 null，不发空串', () async {
    final LookupImeBinding binding = LookupImeBinding(languageOf: () => null);
    binding.attach();
    await Future<void>.delayed(Duration.zero);
    // 去重：null 是初始状态，什么都不该发。
    expect(sent, isEmpty);
  });

  test('两个查词入口交叠时，关掉其中一个不该还原另一个还要着的语言', () async {
    // 桌面实景：词典主页搜索框聚焦着（已切日语），再打开弹窗词典、然后关掉它。
    // 弹窗那句「我不要了」只能撤回它自己的请求，不能把主页那份一起还原。
    final LookupImeBinding home = LookupImeBinding(languageOf: () => 'ja');
    final LookupImeBinding popup = LookupImeBinding(languageOf: () => 'ja');

    home.attach();
    await Future<void>.delayed(Duration.zero);
    popup.attach();
    await Future<void>.delayed(Duration.zero);
    popup.detach();
    await Future<void>.delayed(Duration.zero);
    expect(sent, <Object?>['ja'], reason: '主页那份还活着，关掉弹窗不该发出任何还原');

    home.detach();
    await Future<void>.delayed(Duration.zero);
    expect(sent, <Object?>['ja', null], reason: '最后一个请求者走了才还原');
  });

  test('后开的入口要别的语言：它走了要回落到先前那个', () async {
    final LookupImeBinding home = LookupImeBinding(languageOf: () => 'ja');
    final LookupImeBinding popup = LookupImeBinding(languageOf: () => 'ko');

    home.attach();
    await Future<void>.delayed(Duration.zero);
    popup.attach();
    await Future<void>.delayed(Duration.zero);
    expect(sent, <Object?>['ja', 'ko'], reason: '后登记的赢');

    popup.detach();
    await Future<void>.delayed(Duration.zero);
    expect(sent, <Object?>['ja', 'ko', 'ja'], reason: '回落到仍然活跃的那个请求者，而不是无条件还原');
  });

  group('persistForNativeSurfaces（给原生查词输入框的持久化值）', () {
    // 只有 Android 登记了 persistLanguage（原生查词输入框在那里）。
    setUp(() {
      debugFushiChannelPlatformOverride = FushiChannelPlatform.android;
      declareFushiAndroidEngine(FushiAndroidEngine.main);
    });
    tearDown(debugResetFushiAndroidEngine);

    test('发的是 persistLanguage，不碰切换通道', () async {
      await LookupImeChannel.persistForNativeSurfaces('ja');
      expect(persisted, <Object?>['ja']);
      expect(sent, isEmpty, reason: '持久化不该顺带切换输入法——桌面上那会在启动时就把用户切走');
    });

    test('未设置时存空串而不是 null', () async {
      // Android 侧读的是 String，空串表示「用户没选」；null 过不去 codec 的类型约定。
      await LookupImeChannel.persistForNativeSurfaces(null);
      expect(persisted, <Object?>['']);
    });

    test('副引擎上不发：lookup_ime 只装在主引擎，isSupported 按「平台 + 引擎」回答', () async {
      expect(FushiChannels.lookupIme.androidEngines, <FushiAndroidEngine>{
        FushiAndroidEngine.main,
      });
      for (final FushiAndroidEngine engine in FushiAndroidEngine.values) {
        if (engine == FushiAndroidEngine.main) continue;
        declareFushiAndroidEngine(engine);
        try {
          expect(FushiLookupImeMethods.persistLanguage.isSupported, isFalse);
          expect(FushiChannels.lookupIme.isSupported, isFalse);
          await LookupImeChannel.persistForNativeSurfaces('ja');
          expect(persisted, isEmpty, reason: engine.name);
          expect(
            () => FushiChannels.lookupIme.invoke<void>(
              FushiLookupImeMethods.persistLanguage,
              'ja',
            ),
            throwsA(isA<ContractError>()),
            reason: '${engine.name}：漏判就是编程错误，不等到 MissingPluginException',
          );
        } finally {
          declareFushiAndroidEngine(FushiAndroidEngine.main);
        }
      }
      expect(FushiLookupImeMethods.persistLanguage.isSupported, isTrue);
    });

    test('没声明引擎的 isolate（插件自建的引擎）不当成主引擎：一律不支持', () async {
      debugResetFushiAndroidEngine();
      expect(currentFushiAndroidEngine, isNull);
      expect(FushiLookupImeMethods.persistLanguage.isSupported, isFalse);
      expect(FushiChannels.anki.isSupported, isFalse);
      await LookupImeChannel.persistForNativeSurfaces('ja');
      expect(persisted, isEmpty);
    });

    test('Android 上不发 setLanguage（清单没登记，切不了系统输入法）', () async {
      await LookupImeChannel.persistForNativeSurfaces('ja');
      await LookupImeChannel.setLanguage('ja');
      expect(persisted, <Object?>['ja']);
      expect(sent, isEmpty);
    });
  });

  group('没有登记该方法的平台不发调用', () {
    test('Windows 不发 persistLanguage', () async {
      await LookupImeChannel.persistForNativeSurfaces('ja');
      expect(persisted, isEmpty);
    });

    test('Linux 既不切换也不探测', () async {
      debugFushiChannelPlatformOverride = FushiChannelPlatform.linux;
      await LookupImeChannel.setLanguage('ja');
      expect(sent, isEmpty);
      expect(await LookupImeChannel.probe(), isNull);
    });
  });

  test('每次同步都重新取值——用户可能在查词页面开着时改了设置', () async {
    String? current = 'ja';
    final LookupImeBinding binding = LookupImeBinding(
      languageOf: () => current,
    );
    binding.attach();
    await Future<void>.delayed(Duration.zero);
    current = 'ko';
    binding.detach();
    await Future<void>.delayed(Duration.zero);
    binding.attach();
    await Future<void>.delayed(Duration.zero);
    expect(sent, <Object?>['ja', null, 'ko']);
  });
}
