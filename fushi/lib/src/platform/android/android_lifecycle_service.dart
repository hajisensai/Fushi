import 'package:flutter_exit_app/flutter_exit_app.dart';
import 'package:fushi_platform/fushi_channels.dart';
import 'package:fushi_platform/fushi_platform.dart';
import 'package:fushi/src/platform/app_exit_coordinator.dart';
import 'package:restart_app/restart_app.dart';

class AndroidLifecycleService implements PlatformLifecycleService {
  @override
  bool get supportsRestart => true;

  @override
  Future<void> restartApp() async {
    await AppExitCoordinator.instance.terminateVia('restart', () async {
      await Restart.restartApp();
    });
  }

  @override
  Future<void> exitApp() async {
    await AppExitCoordinator.instance.terminateVia('exitApp', () async {
      await FlutterExitApp.exitApp();
    });
  }

  @override
  Future<void> moveTaskToBack() async =>
      FushiChannels.lifecycle.invokeMethod<void>('moveTaskToBack');

  /// 原生侧（`DatabaseHolderProcesses.kt`）结束 `:popup` / `:second_screen` 并等到它们退出。
  @override
  Future<void> stopDatabaseHolderProcesses() async =>
      FushiChannels.lifecycle.invokeMethod<void>('stopDatabaseHolderProcesses');
}
