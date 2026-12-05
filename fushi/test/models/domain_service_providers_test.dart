import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';

import '../helpers/memory_prefs.dart';
import '../helpers/test_platform_services.dart';

/// 换代时像生产里那样广播（生产由库会话切换后的全局通知完成）。
class _GenerationApp extends AppModel {
  _GenerationApp() : super(testPlatformServices());

  void adoptGeneration(PreferencesRepository prefs) {
    wirePreferencesForTesting(prefs);
    notifyListeners();
  }
}

void main() {
  test('preferencesRepositoryProvider：仓库写入通知依赖方，换代换实例', () async {
    final _GenerationApp app = _GenerationApp();
    final PreferencesRepository first = await openMemoryPrefs();
    app.adoptGeneration(first);
    final ProviderContainer container = ProviderContainer(
      overrides: <Override>[appProvider.overrideWith((Ref ref) => app)],
    );
    addTearDown(container.dispose);

    int notified = 0;
    container.listen<PreferencesRepository>(
      preferencesRepositoryProvider,
      (PreferencesRepository? _, PreferencesRepository __) => notified++,
    );
    expect(container.read(preferencesRepositoryProvider), same(first));

    // 偏好写入：依赖方收到通知（以前经 AppModel 全局广播收到的那一次）。
    await first.setMangaPanelNavigation(!first.mangaPanelNavigation);
    await container.pump();
    expect(notified, greaterThan(0));

    // 换代：拿到新一代的仓库，旧仓库的通知不再牵动依赖方。
    final PreferencesRepository second = await openMemoryPrefs();
    app.adoptGeneration(second);
    await container.pump();
    expect(container.read(preferencesRepositoryProvider), same(second));
    final int afterSwap = notified;
    await first.setMangaPanelNavigation(!first.mangaPanelNavigation);
    await container.pump();
    expect(notified, afterSwap, reason: '旧一代的仓库已退订');
  });
}
