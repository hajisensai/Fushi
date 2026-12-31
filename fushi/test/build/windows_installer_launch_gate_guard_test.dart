import 'dart:io';

import 'package:fushi/src/utils/misc/updaters/windows_updater.dart'
    show
        kWindowsInstallInProgressMutex,
        kWindowsSetupInProgressMutex,
        kWindowsUpdateLauncherMutex;
import 'package:test/test.dart';

import '../helpers/source_guard.dart';

/// BUG-4028 回归守卫：安装器替换安装目录期间，新启动的 fushi.exe 必须立即退出。
///
/// 现场（反馈 umcyzpaebn）：旧实例为更新退出后，安装器的清场（`InitializeSetup` 关实例、
/// `PrepareToInstall` 的 `KillProcessesUnderDir`）是**一次性快照**；之后一个由 explorer
/// 拉起的新 fushi.exe 把 `fbdaom.dll` 映射进来，复制阶段 `DeleteFile` code 5 →
/// `/SUPPRESSMSGBOXES` 默认 Abort → 整包回滚，留下「新 exe + 旧 app.so」半更新态。
///
/// 修复是一道两侧共享的命名互斥量门：安装器在清场**之前**建、全部文件落地
/// （ssPostInstall）时放；fushi.exe 启动第一步、以及等完退出中的旧实例之后各看一次，
/// 门在就立即退出。Inno 脚本与 C++ runner 都没有可跑的单测框架，沿用本目录的源码守卫。
void main() {
  late String iss;
  late String runner;
  late String launcher;

  setUpAll(() {
    final File issFile = File('windows/installer/fushi.iss');
    final File runnerFile = File('windows/runner/main.cpp');
    final File launcherFile = File('windows/runner/update_launcher.cpp');
    expect(issFile.existsSync(), isTrue, reason: '安装脚本路径变了要同步改守卫');
    expect(runnerFile.existsSync(), isTrue, reason: 'runner 路径变了要同步改守卫');
    expect(launcherFile.existsSync(), isTrue, reason: 'launcher 路径变了要同步改守卫');
    iss = issFile.readAsStringSync();
    runner = runnerFile.readAsStringSync();
    launcher = launcherFile.readAsStringSync();
  });

  /// Inno Pascal 过程/函数体（从签名行到缩进为 0 的 `end;`）。
  String pascalRoutine(String source, String signature) {
    final List<String> lines = source.replaceAll('\r\n', '\n').split('\n');
    final int start = lines.indexWhere((String l) => l.startsWith(signature));
    expect(start, greaterThanOrEqualTo(0), reason: '锚不到 `$signature`');
    final int end = lines.indexWhere((String l) => l == 'end;', start + 1);
    expect(end, greaterThan(start), reason: '锚不到 `$signature` 对应的 `end;`');
    return lines.sublist(start, end + 1).join('\n');
  }

  test('安装器与 runner 用同一个门名', () {
    final RegExp issName = RegExp(r"FushiInstallGateMutexName = '([^']+)';");
    final RegExp runnerName = RegExp(
      r'kInstallInProgressMutex\[\] = L"([^"]+)";',
    );
    final String? fromIss = issName.firstMatch(iss)?.group(1);
    final String? fromRunner = runnerName.firstMatch(runner)?.group(1);
    expect(fromIss, isNotNull);
    expect(fromRunner, isNotNull);
    expect(fromRunner, fromIss, reason: '两侧名字不一致 = 门形同虚设');
  });

  test('PrepareToInstall 先建门、再清场', () {
    final String body = pascalRoutine(
      iss,
      'function PrepareToInstall(var NeedsRestart: Boolean): String;',
    );
    final int gate = body.indexOf('OpenFushiInstallGate();');
    final int sweep = body.indexOf('KillProcessesUnderDir(');
    expect(gate, greaterThan(0), reason: 'PrepareToInstall 必须建门');
    expect(sweep, greaterThan(0));
    expect(gate, lessThan(sweep), reason: '门晚于清场建 = 清场与建门之间启动的实例两头都漏');
    expect(
      pascalRoutine(iss, 'procedure OpenFushiInstallGate();'),
      contains('CreateMutexW(0, False, FushiInstallGateMutexName)'),
    );
  });

  test('全部文件落地（ssPostInstall）后放门，[Run] 拉起的新版不被挡', () {
    final String body = pascalRoutine(
      iss,
      'procedure CurStepChanged(CurStep: TSetupStep);',
    );
    final int postInstall = body.indexOf('if CurStep <> ssPostInstall then');
    final int close = body.indexOf('CloseFushiInstallGate();');
    expect(postInstall, greaterThan(0));
    expect(close, greaterThan(postInstall), reason: '门只能在复制成功之后放');
    expect(
      iss,
      contains('Filename: "{app}\\fushi.exe"; Description:'),
      reason: '[Run] 自启条目仍在（它在 ssPostInstall 之后执行）',
    );
  });

  test('runner 启动第一步与等完旧实例后各看一次门，门在就立即退出', () {
    final String main = methodBody(runner, 'int APIENTRY wWinMain(');
    final int webviewSetup = main.indexOf(
      'EnsureWritableWebView2UserDataFolder();',
    );
    expect(webviewSetup, greaterThan(0));
    final int firstCheck = main.indexOf(
      'if (!test_runner && InstallInProgress()) {',
    );
    final int mutex = main.indexOf(
      'SingleInstanceMutex single_instance_mutex(',
    );
    final int secondCheck = main.lastIndexOf(
      'if (!test_runner && InstallInProgress()) {',
    );
    final int handoff = main.indexOf('if (another_instance) {');
    expect(firstCheck, greaterThan(0), reason: '启动第一步必须看门');
    expect(firstCheck, lessThan(mutex), reason: '门要在抢单实例互斥量之前判');
    expect(secondCheck, greaterThan(handoff), reason: '等完退出中的旧实例后、建引擎前必须再看一次门');
    expect(
      secondCheck,
      lessThan(webviewSetup),
      reason: '第二次看门必须在建 WebView2 / 引擎之前',
    );
    for (final int at in <int>[firstCheck, secondCheck]) {
      final String branch = main.substring(at, at + 200);
      expect(branch, contains('return EXIT_SUCCESS;'), reason: '门在就立即退出');
      expect(
        branch.contains('Wait('),
        isFalse,
        reason: '不能等门放开：等待期间进程映像与插件 DLL 一直被映射，安装照样失败',
      );
    }
  });

  test('提权安装建的门对普通权限进程是「拒绝访问」，同样算门在', () {
    final String probe = methodBody(runner, 'bool InstallInProgress() {');
    expect(
      probe,
      contains('OpenMutexW(SYNCHRONIZE, FALSE, kInstallInProgressMutex)'),
    );
    expect(probe, contains('ERROR_ACCESS_DENIED'));
  });

  group('BUG-6965：Windows 更新链端到端单实例互斥与 EnsureAppBack 门控', () {
    test('三处互斥量名在 fushi.iss / update_launcher.cpp / main.cpp / Dart 侧逐字一致', () {
      final String? setupFromIss = RegExp(
        r'^SetupMutex=([^\r\n]+)$',
        multiLine: true,
      ).firstMatch(iss)?.group(1)?.trim();
      final String? setupFromLauncher = RegExp(
        r'kSetupInProgressMutex\[\] = L"([^"]+)";',
      ).firstMatch(launcher)?.group(1);
      expect(
        setupFromIss,
        isNotNull,
        reason: 'fushi.iss [Setup] 必须声明 SetupMutex',
      );
      expect(setupFromLauncher, setupFromIss);
      expect(kWindowsSetupInProgressMutex, setupFromIss);

      final String? launcherFromCpp = RegExp(
        r'kUpdateLauncherMutex\[\] = L"([^"]+)";',
      ).firstMatch(launcher)?.group(1);
      expect(launcherFromCpp, isNotNull);
      expect(kWindowsUpdateLauncherMutex, launcherFromCpp);

      final String? gateFromIss = RegExp(
        r"FushiInstallGateMutexName = '([^']+)';",
      ).firstMatch(iss)?.group(1);
      final String? gateFromLauncher = RegExp(
        r'kInstallInProgressMutex\[\] = L"([^"]+)";',
      ).firstMatch(launcher)?.group(1);
      expect(gateFromLauncher, gateFromIss);
      expect(kWindowsInstallInProgressMutex, gateFromIss);

      // main.cpp 只认安装门、不得认 SetupMutex：Inno [Run]（nowait postinstall）
      // 拉起新版 fushi.exe 时 Setup 进程尚在收尾退出，SetupMutex 仍可能短暂存在。
      final String runnerProbe = methodBody(
        runner,
        'bool InstallInProgress() {',
      );
      expect(
        runnerProbe,
        isNot(contains(setupFromIss!)),
        reason: 'runner 门控若查 SetupMutex 会误杀 [Run] 刚拉起的新版 fushi.exe',
      );
    });

    test('launcher 入口写 marker 前先抢单实例互斥量，拉安装器前检查活跃安装', () {
      final String entry = methodBody(launcher, 'int APIENTRY wWinMain(');
      final int guard = entry.indexOf(
        'LauncherSingleInstanceGuard launcher_guard;',
      );
      final int check = entry.indexOf('if (!launcher_guard.owns()) {');
      final int marker = entry.indexOf('AppendMarkerFields(args.marker_path,');
      expect(guard, greaterThan(0));
      expect(check, greaterThan(guard));
      expect(
        check,
        lessThan(marker),
        reason: '重复 launcher 必须在写 marker 之前退出，否则会污染在途交接记录',
      );
      expect(marker, lessThan(entry.indexOf('WaitForParentExit(args);')));
      expect(balancedBlockFrom(entry, check), contains('return 6;'));

      // 等完父进程与单实例互斥量后、调用 LaunchInstaller 前再复查一次，消除等待窗 TOCTOU。
      final int released = entry.indexOf(
        'const bool mutex_released = WaitForMutexReleased();',
      );
      final int recheck = entry.indexOf('if (InstallOrSetupInProgress()) {');
      expect(released, greaterThan(marker));
      expect(
        recheck,
        greaterThan(released),
        reason: '等待旧进程退出的窗口里若另一份安装器已启动，不得再拉第二份安装器',
      );
      expect(
        recheck,
        lessThan(entry.indexOf('if (!LaunchInstaller(args, &run')),
      );
      final String deferred = balancedBlockFrom(entry, recheck);
      // app 已经为这次更新退出：推迟之后必须仍由 launcher 负责把它拉回来，用户取消那份
      // 安装时没有别人会做这件事。
      final int ensure = deferred.indexOf('EnsureAppBack(args,');
      expect(ensure, greaterThan(0));
      expect(deferred.indexOf('return 6;'), greaterThan(ensure));
    });

    test('EnsureAppBack 等活跃安装结束才看 app，StartApp 前再查一次安装门', () {
      final String body = methodBody(launcher, 'void EnsureAppBack(');
      final int wait = body.indexOf('if (!WaitForActiveInstallToFinish(');
      final int waitAlive = body.indexOf('WaitForAppAlive(kAppRelaunchWaitMs)');
      final int recheck = body.indexOf(
        'if (!InstallOrSetupInProgress()) break;',
      );
      final int startApp = body.indexOf('StartApp(app)');
      expect(wait, greaterThan(0));
      expect(
        balancedBlockFrom(body, wait, what: '等不到安装结束的分支'),
        contains('return;'),
        reason: '等到上限仍有安装在途，绝不拉起 fushi.exe',
      );
      expect(waitAlive, greaterThan(wait));
      expect(recheck, greaterThan(waitAlive), reason: '20s 观察窗口里可能又冒出新的安装器');
      expect(startApp, greaterThan(recheck), reason: '安装门不在才允许 StartApp');

      final String waiter = methodBody(
        launcher,
        'bool WaitForActiveInstallToFinish(',
      );
      expect(waiter, contains('while (InstallOrSetupInProgress()) {'));
      expect(waiter, contains('return false;'), reason: '等待必须有上限');
      final String namedProbe = methodBody(launcher, 'bool NamedMutexExists(');
      expect(namedProbe, contains('ERROR_ACCESS_DENIED'));
    });
  });
}
