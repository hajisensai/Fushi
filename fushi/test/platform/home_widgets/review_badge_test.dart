import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/platform/host_platform.dart';
import 'package:fushi/src/platform/home_widgets/review_badge.dart';
import 'package:fushi/src/settings/setting_applicability.dart';
import 'package:fushi_engine/foundation/pref_store.dart';
import 'package:fushi/src/platform/home_widgets/apple_widgets_host.dart';
import 'package:fushi/src/platform/home_widgets/home_widget_channel.dart';
import 'package:fushi/src/prefs/app_pref_keys.dart';
import 'package:fushi/src/prefs/pref_providers.dart';
import 'package:fushi/src/srs/srs_providers.dart';

class _Prefs extends Fake implements PrefStore {}

class _Decks extends Fake implements SrsDeckListData {
  _Decks({this.rwkvPending = false});
  @override
  final bool rwkvPending;
  @override
  int get todayNew => 2;
  @override
  int get todayLearn => 3;
  @override
  int get todayReview => 4;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => debugHostPlatformOverride = HostPlatform.ios);
  tearDown(() => debugHostPlatformOverride = null);

  test('only iOS with an enabled review module honors a saved opt-in', () {
    final SettingApplicabilityInputs inputs = SettingApplicabilityInputs(
      modules: const ModuleVisibility(<ModuleId>{ModuleId.srs}),
      prefs: _Prefs(),
    );
    for (final HostPlatform platform in HostPlatform.values) {
      debugHostPlatformOverride = platform;
      expect(reviewBadgeApplicability.applies(inputs), platform.isIOS);
      expect(effectiveReviewBadge(inputs, true), platform.isIOS);
      expect(effectiveReviewBadge(inputs, false), isFalse);
    }
  });

  test(
    'off by default, disabled module never opens a store, switch clears stale counts',
    () async {
      final StateProvider<bool> enabled = StateProvider<bool>(
        (Ref ref) => false,
      );
      final StateProvider<bool> module = StateProvider<bool>(
        (Ref ref) => false,
      );
      final StateProvider<SrsDeckListData?> decks =
          StateProvider<SrsDeckListData?>((Ref ref) => _Decks());
      int reads = 0;
      final ProviderContainer container = ProviderContainer(
        overrides: [
          prefRawProvider(
            kReviewAppBadgePref.name,
          ).overrideWith((Ref ref) => ref.watch(enabled) ? 'true' : null),
          reviewBadgeInputsProvider.overrideWith(
            (Ref ref) => SettingApplicabilityInputs(
              modules: ModuleVisibility(<ModuleId>{
                if (ref.watch(module)) ModuleId.srs,
              }),
              prefs: _Prefs(),
            ),
          ),
          srsDeckListProvider.overrideWith((Ref ref) async {
            reads++;
            return ref.watch(decks);
          }),
        ],
      );
      addTearDown(container.dispose);
      final List<int> writes = <int>[];
      final ProviderSubscription<int> count = container.listen<int>(
        reviewBadgeCountProvider,
        (int? _, int next) => writes.add(next),
      );
      expect(count.read(), 0);
      container.read(enabled.notifier).state = true;
      expect(count.read(), 0);
      expect(reads, 0);
      container.read(module.notifier).state = true;
      await container.pump();
      await container.read(srsDeckListProvider.future);
      expect(count.read(), 9);
      container.read(decks.notifier).state = _Decks(rwkvPending: true);
      await container.read(srsDeckListProvider.future);
      expect(count.read(), 0);
      container.read(decks.notifier).state = _Decks();
      await container.read(srsDeckListProvider.future);
      expect(count.read(), 9);
      container.read(module.notifier).state = false;
      expect(count.read(), 0);
      expect(writes.last, 0);
      container.read(module.notifier).state = true;
      expect(count.read(), 9);
      container.read(enabled.notifier).state = false;
      expect(count.read(), 0);
    },
  );

  test('refreshes and clears never request permission', () async {
    const MethodChannel channel = MethodChannel('test/reviewBadge');
    final HomeWidgetChannel bridge = HomeWidgetChannel(channel: channel);
    final List<MethodCall> calls = <MethodCall>[];
    final TestDefaultBinaryMessenger messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (MethodCall call) async {
      calls.add(call);
      return call.method == 'requestReviewBadge' ? false : null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await bridge.setReviewBadge(4);
    await bridge.setReviewBadge(0);
    expect(calls.map((MethodCall call) => call.method), <String>[
      'setReviewBadge',
      'setReviewBadge',
    ]);
    expect(calls.last.arguments, <String, Object?>{'count': 0});
    expect(await bridge.requestReviewBadge(), isFalse);
  });
}
