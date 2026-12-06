import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/sync/sync_host_assembly.dart';

import '../helpers/memory_prefs.dart';
import '../helpers/test_platform_services.dart';

/// 换代时像生产里那样广播（生产由库会话切换后的全局通知完成）。
class _GenerationApp extends AppModel {
  _GenerationApp() : super(testPlatformServices());

  void adoptGeneration(PreferencesRepository prefs) {
    wirePreferencesForTesting(prefs);
    notifyListeners();
  }

  /// 像每次 `initialise` 那样按装载的偏好新建本地发音库并广播。
  void reinitialiseLocalAudio(PreferencesRepository prefs, Directory root) {
    wireLocalAudioForTesting(prefsRepo: prefs, databaseDirectory: root);
    notifyListeners();
  }
}

/// 互联域替身：能从测试里发一次通知（生产里是同步落库后的刷新 / 删除传播应用完）。
class _PokableSyncHost extends SyncHostAssembly {
  _PokableSyncHost(SyncHostContext context) : super(context);

  void poke() => notifyListeners();
}

class _SyncHostApp extends AppModel {
  _SyncHostApp() : super(testPlatformServices());

  @override
  SyncHostAssembly createSyncHost() => _PokableSyncHost(this);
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

  test('localAudioProvider：取本次初始化的本地发音库，重新初始化换实例', () async {
    final _GenerationApp app = _GenerationApp();
    final Directory root = Directory.systemTemp.createTempSync('fushi_la_');
    addTearDown(() => root.deleteSync(recursive: true));
    final PreferencesRepository prefs = await openMemoryPrefs();
    app.reinitialiseLocalAudio(prefs, root);
    final ProviderContainer container = ProviderContainer(
      overrides: <Override>[appProvider.overrideWith((Ref ref) => app)],
    );
    addTearDown(container.dispose);

    final LocalAudioManager first = container.read(localAudioProvider);
    expect(first, same(app.localAudioManager));
    expect(first.entries, isEmpty);

    // 再初始化一次（生产：`:popup` 热复用之外的每次 initialise）：新实例 + 全局广播。
    app.reinitialiseLocalAudio(prefs, root);
    await container.pump();
    final LocalAudioManager second = container.read(localAudioProvider);
    expect(second, isNot(same(first)));
    expect(second, same(app.localAudioManager));
  });

  test('syncHostProvider：取进程级互联域，它的通知牵动依赖方与 AppModel 全局广播', () async {
    final _SyncHostApp app = _SyncHostApp();
    final ProviderContainer container = ProviderContainer(
      overrides: <Override>[appProvider.overrideWith((Ref ref) => app)],
    );
    addTearDown(container.dispose);

    int notified = 0;
    container.listen<SyncHostAssembly>(
      syncHostProvider,
      (SyncHostAssembly? _, SyncHostAssembly __) => notified++,
    );
    int appNotified = 0;
    app.addListener(() => appNotified++);
    final SyncHostAssembly host = container.read(syncHostProvider);
    expect(host, same(app.syncHost));

    (host as _PokableSyncHost).poke();
    await container.pump();
    expect(notified, greaterThan(0));
    expect(appNotified, greaterThan(0), reason: '互联域的通知接到 AppModel 全局广播');
  });
}
