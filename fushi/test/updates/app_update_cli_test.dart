import 'dart:async';
import 'dart:io';

import 'package:fushi_engine/updates/release_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/settings/settings_cli_tasks.dart';
import 'package:fushi/src/updates/app_update_cli.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/utils/misc/platform_updater.dart';
import 'package:fushi/src/utils/misc/update_checker.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:fushi/src/models/preferences_repository.dart';

import '../helpers/test_platform_services.dart';
import '../helpers/memory_prefs.dart';

class _AppModel extends AppModel {
  _AppModel() : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
  }

  @override
  PackageInfo get packageInfo => PackageInfo(
    appName: 'Fushi',
    packageName: 'jp.fushi.test',
    version: '1.0.0',
    buildNumber: '1',
  );

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _AppModelPrefs ? prefsRepo : _AppModelPrefs(prefsRepo),
      );
}

/// [_AppModel] 覆写的偏好 getter，其余读写落到当下接着的那份偏好上。
class _AppModelPrefs extends PreferencesRepository {
  _AppModelPrefs(super.base) : super.sharing();

  @override
  bool get updateBetaChannel => false;

  @override
  bool get updateDebugChannel => false;

  @override
  String get updateCustomProxy => '';
}

class _FakeUpdater extends PlatformUpdater {
  _FakeUpdater({this.installable = true, this.restarts = true});

  final bool installable;
  final bool restarts;
  final List<String> applied = <String>[];

  @override
  bool get restartsAfterInstall => restarts;

  @override
  AppStorageArea get updateDownloadsArea => AppStorageArea.updateDownloadsCache;

  @override
  bool get supportsUpdateCheck => true;

  @override
  bool get supportsInAppInstall => installable;

  @override
  Future<UpdateAsset?> selectAsset(
    List<Map<String, dynamic>> assets, {
    UpdateChannel channel = UpdateChannel.stable,
  }) async => null;

  @override
  Future<void> apply(File file, String version) async {
    applied.add('${file.path}@$version');
  }
}

class _FakeManagedUpdater extends PackageManagedUpdater {
  final List<String> staged = <String>[];
  final List<String> restartedInto = <String>[];

  @override
  bool get restartsAfterInstall => true;

  @override
  AppStorageArea get updateDownloadsArea => AppStorageArea.updateDownloadsCache;

  @override
  bool get supportsUpdateCheck => true;

  @override
  bool get supportsInAppInstall => true;

  @override
  Future<UpdateAsset?> selectAsset(
    List<Map<String, dynamic>> assets, {
    UpdateChannel channel = UpdateChannel.stable,
  }) async => null;

  @override
  Future<void> stage(
    String version, {
    required void Function(double progress) onProgress,
    UpdateDownloadCancellation? cancellation,
  }) async {
    onProgress(1);
    staged.add(version);
  }

  @override
  Future<void> restartIntoStagedUpdate(String version) async {
    restartedInto.add(version);
  }
}

const HeadlessUpdateCheck _update = HeadlessUpdateCheck(
  version: '1.1.0',
  asset: UpdateAsset(name: 'fushi-setup.exe', url: 'https://x/setup.exe'),
  releaseNotes: '- 新功能',
  htmlUrl: 'https://github.com/x/releases/tag/1.1.0',
);

/// 控制通道的应用自更新三步：检查（不弹对话框）→ 后台下载（进度 / 取消与下载
/// 浮层共用一个令牌）→ 确认安装（交给同一个 PlatformUpdater.apply）。
void main() {
  late Directory tmp;
  late SettingsCliTaskRegistry registry;
  late _AppModel app;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('fushi_update_cli_');
    registry = SettingsCliTaskRegistry();
    app = _AppModel();
  });

  tearDown(() {
    debugSetAppUpdateCliBackend(null);
    tmp.deleteSync(recursive: true);
  });

  AppUpdateCliBackend backend({
    required PlatformUpdater updater,
    HeadlessUpdateCheck? update = _update,
    UpdateDownloadTarget? replacement,
    Future<File> Function(
      UpdateDownloadCancellation cancellation,
      void Function(double) onProgress,
    )?
    download,
  }) => AppUpdateCliBackend(
    updater: updater,
    check: (AppModel _) async => update,
    download:
        (
          AppModel _,
          HeadlessUpdateCheck u,
          UpdateDownloadCancellation cancellation,
          void Function(double) onProgress,
        ) async {
          final UpdateDownloadTarget target =
              replacement ?? (version: u.version, asset: u.asset!);
          if (download != null) {
            return (
              target: target,
              file: await download(cancellation, onProgress),
            );
          }
          onProgress(0.5);
          final File file = File('${tmp.path}/${target.asset.name}')
            ..writeAsStringSync('pkg');
          onProgress(1);
          return (target: target, file: file);
        },
    stage:
        (
          AppModel _,
          HeadlessUpdateCheck u,
          PackageManagedUpdater managed,
          UpdateDownloadCancellation cancellation,
          void Function(double) onProgress,
        ) => managed.stage(
          u.version,
          onProgress: onProgress,
          cancellation: cancellation,
        ),
  );

  test('download → install on a package-managed platform (Flatpak): the '
      'package manager deploys, install only restarts into it', () async {
    final _FakeManagedUpdater updater = _FakeManagedUpdater();
    debugSetAppUpdateCliBackend(backend(updater: updater));
    final SettingsCliTask download = startAppUpdateDownloadForCli(
      app,
      registry: registry,
    );
    await download.whenDone;
    expect(download.status, SettingsCliTaskStatus.done);
    expect(download.result!['staged'], isTrue);
    expect(updater.staged, <String>['1.1.0']);
    expect(appUpdateDownloadedForCli?.file, isNull);

    final SettingsCliTask install = installAppUpdateForCli(
      app,
      registry: registry,
    );
    await install.whenDone;
    expect(install.status, SettingsCliTaskStatus.done);
    expect(updater.restartedInto, <String>['1.1.0']);
  });

  test('check：已是最新 / 有新版带说明与可安装标记', () async {
    debugSetAppUpdateCliBackend(backend(updater: _FakeUpdater(), update: null));
    final Map<String, Object?> latest = await checkAppUpdateForCli(app);
    expect(latest['updateAvailable'], isFalse);
    expect(latest['currentVersion'], '1.0.0');
    expect(latest['channel'], 'stable');

    debugSetAppUpdateCliBackend(backend(updater: _FakeUpdater()));
    final Map<String, Object?> found = await checkAppUpdateForCli(app);
    expect(found['updateAvailable'], isTrue);
    expect(found['version'], '1.1.0');
    expect(found['releaseNotes'], '- 新功能');
    expect(found['installable'], isTrue);
  });

  test('check：不能应用内安装的平台给出下载页', () async {
    debugSetAppUpdateCliBackend(
      backend(updater: _FakeUpdater(installable: false)),
    );
    final Map<String, Object?> found = await checkAppUpdateForCli(app);
    expect(found['installable'], isFalse);
    expect(found['downloadPage'], 'https://github.com/x/releases/tag/1.1.0');
    expect(
      () => startAppUpdateDownloadForCli(app, registry: registry),
      throwsStateError,
    );
  });

  test('download → install：装的是下载好的那个包，安装任务进入提交阶段', () async {
    final _FakeUpdater updater = _FakeUpdater();
    debugSetAppUpdateCliBackend(backend(updater: updater));
    expect(
      () => installAppUpdateForCli(app, registry: registry),
      throwsStateError,
      reason: '没下载就安装要拒绝',
    );
    final SettingsCliTask download = startAppUpdateDownloadForCli(
      app,
      registry: registry,
    );
    expect(
      () => startAppUpdateDownloadForCli(app, registry: registry),
      throwsStateError,
      reason: '同时只能有一个下载',
    );
    await download.whenDone;
    expect(download.status, SettingsCliTaskStatus.done);
    expect(download.result!['version'], '1.1.0');
    expect(appUpdateDownloadedForCli?.version, '1.1.0');

    final SettingsCliTask install = installAppUpdateForCli(
      app,
      registry: registry,
    );
    expect(install.toJson()['cancellable'], isFalse);
    expect(install.detail['version'], '1.1.0');
    expect(install.detail['restartRequired'], isTrue);
    expect(updater.applied, isEmpty, reason: '应答送出之前不交给安装器');
    await install.whenDone;
    expect(install.status, SettingsCliTaskStatus.done);
    expect(updater.applied.single, endsWith('fushi-setup.exe@1.1.0'));
  });

  test('404 重选后下载回执、缓存与安装交接用实际版本', () async {
    final _FakeUpdater updater = _FakeUpdater();
    const String replacement = '1.1.0-debug.6425';
    debugSetAppUpdateCliBackend(
      backend(
        updater: updater,
        update: const HeadlessUpdateCheck(
          version: '1.1.0-debug.6421',
          asset: UpdateAsset(name: 'old.exe', url: 'https://x/old.exe'),
          releaseNotes: '',
          htmlUrl: null,
        ),
        replacement: (
          version: replacement,
          asset: const UpdateAsset(name: 'new.exe', url: 'https://x/new.exe'),
        ),
      ),
    );
    final SettingsCliTask download = startAppUpdateDownloadForCli(
      app,
      registry: registry,
    );
    await download.whenDone;
    expect(download.detail['version'], replacement);
    expect(download.result!['version'], replacement);
    expect(appUpdateDownloadedForCli!.version, replacement);
    final SettingsCliTask install = installAppUpdateForCli(
      app,
      registry: registry,
    );
    await install.whenDone;
    expect(install.result!['version'], replacement);
    expect(updater.applied.single, endsWith('new.exe@$replacement'));
  });

  test('下载结束等待清理时取消，即使后端正常返回也不能提交安装包', () async {
    final _FakeUpdater updater = _FakeUpdater();
    final Completer<File> cleanup = Completer<File>();
    debugSetAppUpdateCliBackend(
      backend(
        updater: updater,
        download:
            (
              UpdateDownloadCancellation cancellation,
              void Function(double) report,
            ) {
              report(1);
              return cleanup.future;
            },
      ),
    );
    final SettingsCliTask download = startAppUpdateDownloadForCli(
      app,
      registry: registry,
    );
    await pumpEventQueue();
    cancelAppUpdateDownloadForCli(registry: registry);
    cleanup.complete(File('${tmp.path}/new.exe')..writeAsStringSync('pkg'));
    await download.whenDone;
    expect(download.status, SettingsCliTaskStatus.cancelled);
    expect(appUpdateDownloadedForCli, isNull);
    expect(
      () => installAppUpdateForCli(app, registry: registry),
      throwsStateError,
    );
    expect(updater.applied, isEmpty);
  });

  test('安装后要不要重启问安装器本身，不按平台猜', () async {
    debugSetAppUpdateCliBackend(
      backend(updater: _FakeUpdater(restarts: false)),
    );
    final SettingsCliTask download = startAppUpdateDownloadForCli(
      app,
      registry: registry,
    );
    await download.whenDone;
    final SettingsCliTask install = installAppUpdateForCli(
      app,
      registry: registry,
    );
    expect(install.detail['restartRequired'], isFalse);
    await install.whenDone;
  });

  test('cancel：触发下载令牌，任务以 cancelled 结束、不留可安装的包', () async {
    final Completer<File> pending = Completer<File>();
    debugSetAppUpdateCliBackend(
      backend(
        updater: _FakeUpdater(),
        download: (UpdateDownloadCancellation cancellation, _) {
          cancellation.registerAbort(
            () =>
                pending.completeError(const UpdateDownloadCancelledException()),
          );
          return pending.future;
        },
      ),
    );
    final SettingsCliTask download = startAppUpdateDownloadForCli(
      app,
      registry: registry,
    );
    await pumpEventQueue();
    final Map<String, Object?> cancelled = cancelAppUpdateDownloadForCli(
      registry: registry,
    );
    expect(cancelled['outcome'], 'requested');
    await download.whenDone;
    expect(download.status, SettingsCliTaskStatus.cancelled);
    expect(appUpdateDownloadedForCli, isNull);
    expect(
      () => cancelAppUpdateDownloadForCli(registry: registry),
      throwsStateError,
    );
  });
}
