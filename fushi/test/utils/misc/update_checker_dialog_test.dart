// flutter_markdown 仍渲染 SDK 旧 Material 的 SelectableText（未随 446e7b6 迁到
// material_ui），按旧类型找。
import 'package:flutter/material.dart' as legacy show SelectableText;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi_engine/utils/misc/resumable_downloader.dart';
import 'package:fushi/src/utils/adaptive/legacy_design_compat.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi/src/utils/misc/update_handoff.dart';
import 'package:fushi/src/utils/misc/update_checker.dart';
import 'package:fushi/src/utils/misc/mac_update_handoff.dart';
import 'package:fushi/src/utils/misc/platform_updater.dart';

void main() {
  setUp(() {
    LocaleSettings.setLocale(AppLocale.en);
  });

  Widget windowsHandoffDialog({required WindowsUpdateHandoffResult result}) =>
      UpdateHandoffResultDialog(outcome: windowsHandoffOutcome(result));

  Widget buildApp(Widget child) {
    // 与生产 main.dart 同构：根上挂 LegacyDesignCompatibility，把 material_ui
    // 主题/本地化桥给 MarkdownBody 等仍用 SDK 旧 Material 的第三方组件。
    return TranslationProvider(
      child: MaterialApp(
        builder: (BuildContext context, Widget? navigator) =>
            LegacyDesignCompatibility(child: navigator!),
        home: Scaffold(body: child),
      ),
    );
  }

  testWidgets('update available dialog fits a compact desktop window', (
    WidgetTester tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 240);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      buildApp(
        UpdateAvailableDialog(
          version: '9.9.9',
          releaseNotes: [
            '## Changes',
            '',
            '- Very long release note item that wraps in a compact dialog.',
            '- Another item with [a link](https://example.com).',
          ].join('\n'),
          primaryLabel: t.update_download,
          onPrimary: () {},
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    expect(find.text(t.update_available), findsOneWidget);
    expect(find.text(t.update_download), findsOneWidget);
  });

  // TODO-965 崩溃B / TODO-966: MarkdownBody(selectable: true) 必须传 onSelectionChanged，
  // 否则 flutter_markdown 0.6.23 在选区变化时无条件解引用 onSelectionChanged! → 用户
  // 选中 release notes 文本即崩。这里在渲染出的可选文本上发起一次拖拽选区，断言不崩。
  testWidgets('selecting release notes text does not crash (TODO-966)', (
    WidgetTester tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 520);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      buildApp(
        UpdateAvailableDialog(
          version: '9.9.9',
          releaseNotes: 'Selectable release note line for selection test.',
          primaryLabel: t.update_download,
          onPrimary: () {},
        ),
      ),
    );

    final Finder selectable = find.byType(legacy.SelectableText);
    expect(
      selectable,
      findsWidgets,
      reason: 'MarkdownBody(selectable: true) 应渲染出可选文本',
    );

    // 长按文本触发选词，这会让 SelectableText 调 onSelectionChanged
    // （cause=longPress）→ 命中 builder.dart:957 的 onSelectionChanged!。
    // 修复前该回调为 null，长按选词即抛 Null check operator used on a null value。
    await tester.longPress(selectable.first);
    await tester.pump();
    // 再拖一段扩大选区，覆盖 drag 触发的选区变化路径。
    final Rect box = tester.getRect(selectable.first);
    final TestGesture gesture = await tester.startGesture(box.center);
    await tester.pump(const Duration(milliseconds: 600));
    await gesture.moveTo(box.centerRight - const Offset(2, 0));
    await tester.pump();
    await gesture.up();
    await tester.pump();

    expect(
      tester.takeException(),
      isNull,
      reason: '选中文本不得因 onSelectionChanged! 解引用 null 崩溃',
    );
  });

  testWidgets('download diagnostics overlay fits a compact desktop window', (
    WidgetTester tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 240);
    addTearDown(tester.view.reset);

    final ValueNotifier<double> progress = ValueNotifier<double>(0.42);
    final ValueNotifier<String> status = ValueNotifier<String>(
      t.update_downloading,
    );
    final ValueNotifier<UpdateDownloadDiagnostics?>
    diagnostics = ValueNotifier<UpdateDownloadDiagnostics?>(
      const UpdateDownloadDiagnostics(
        sourceUrl:
            'https://ghproxy.net/https://github.com/hajisensai/hibiki/releases/download/v9.9.9/hibiki-9.9.9-windows-setup.exe',
        sourceHost: 'ghproxy.net',
        receivedBytes: 1234567,
        totalBytes: 987654321,
        bytesPerSecond: 123456,
        resumeOutcome: DownloadResumeOutcome.none,
      ),
    );
    addTearDown(progress.dispose);
    addTearDown(status.dispose);
    addTearDown(diagnostics.dispose);

    await tester.pumpWidget(
      buildApp(
        Stack(
          children: <Widget>[
            buildUpdateDownloadOverlayForTest(
              progress: progress,
              status: status,
              diagnostics: diagnostics,
              onHide: () {},
            ),
          ],
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    expect(find.textContaining('ghproxy.net'), findsOneWidget);
    expect(find.textContaining('1.2 MB'), findsOneWidget);
    expect(find.textContaining('120.6 KB/s'), findsOneWidget);
    // 全新下载没有可报的续传事实：整行不出现（不再显示「续传：未续传」）。
    expect(
      find.textContaining(t.update_download_resume_status(status: '')),
      findsNothing,
      reason: '无断点可续时不得渲染续传行',
    );
  });

  testWidgets('下载遮罩把「本次没用上所选来源」说出来，没事时不占位', (WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 520);
    addTearDown(tester.view.reset);

    final ValueNotifier<double> progress = ValueNotifier<double>(0);
    final ValueNotifier<String> status = ValueNotifier<String>(
      t.update_connecting,
    );
    final ValueNotifier<UpdateDownloadDiagnostics?> diagnostics =
        ValueNotifier<UpdateDownloadDiagnostics?>(null);
    final ValueNotifier<String?> notice = ValueNotifier<String?>(null);
    addTearDown(progress.dispose);
    addTearDown(status.dispose);
    addTearDown(diagnostics.dispose);
    addTearDown(notice.dispose);

    await tester.pumpWidget(
      buildApp(
        Stack(
          children: <Widget>[
            buildUpdateDownloadOverlayForTest(
              progress: progress,
              status: status,
              diagnostics: diagnostics,
              notice: notice,
              onHide: () {},
            ),
          ],
        ),
      ),
    );

    final String message = t.update_download_source_unavailable(
      source: t.update_download_source_cloudflare,
    );
    expect(find.text(message), findsNothing, reason: '无事可报时不该占一行');

    // 「所选来源对这个资产不适用」以前是纯静默降级：UI 零提示，用户以为自己锁定了
    // Cloudflare。现在它是一等信息，必须能在遮罩上看见。
    notice.value = message;
    await tester.pump();
    expect(find.text(message), findsOneWidget);
  });

  testWidgets(
    'download diagnostics only shows the resume line when it resumed',
    (WidgetTester tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(420, 520);
      addTearDown(tester.view.reset);

      final ValueNotifier<double> progress = ValueNotifier<double>(0.42);
      final ValueNotifier<String> status = ValueNotifier<String>(
        t.update_downloading,
      );
      final ValueNotifier<UpdateDownloadDiagnostics?> diagnostics =
          ValueNotifier<UpdateDownloadDiagnostics?>(
            const UpdateDownloadDiagnostics(
              sourceUrl: 'https://example.com/hibiki-9.9.9-windows-setup.exe',
              sourceHost: 'example.com',
              receivedBytes: 1234567,
              totalBytes: 987654321,
              bytesPerSecond: 123456,
              resumeOutcome: DownloadResumeOutcome.resumed,
            ),
          );
      addTearDown(progress.dispose);
      addTearDown(status.dispose);
      addTearDown(diagnostics.dispose);

      await tester.pumpWidget(
        buildApp(
          Stack(
            children: <Widget>[
              buildUpdateDownloadOverlayForTest(
                progress: progress,
                status: status,
                diagnostics: diagnostics,
                onHide: () {},
              ),
            ],
          ),
        ),
      );

      expect(find.textContaining(t.update_download_resumed), findsOneWidget);

      diagnostics.value = const UpdateDownloadDiagnostics(
        sourceUrl: 'https://example.com/hibiki-9.9.9-windows-setup.exe',
        sourceHost: 'example.com',
        receivedBytes: 1234567,
        totalBytes: 987654321,
        bytesPerSecond: 123456,
        resumeOutcome: DownloadResumeOutcome.restartedFromZero,
      );
      await tester.pump();
      expect(
        find.textContaining(t.update_download_restarted_from_zero),
        findsOneWidget,
      );
    },
  );

  // TODO-738: the download overlay exposes a Cancel escape hatch that fires the
  // onCancel callback (lets the user abort the multi-minute connecting hang).
  testWidgets('download overlay shows a cancel button wired to onCancel', (
    WidgetTester tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 520);
    addTearDown(tester.view.reset);

    final ValueNotifier<double> progress = ValueNotifier<double>(0);
    final ValueNotifier<String> status = ValueNotifier<String>(
      t.update_connecting,
    );
    final ValueNotifier<UpdateDownloadDiagnostics?> diagnostics =
        ValueNotifier<UpdateDownloadDiagnostics?>(null);
    addTearDown(progress.dispose);
    addTearDown(status.dispose);
    addTearDown(diagnostics.dispose);

    var cancelled = false;
    await tester.pumpWidget(
      buildApp(
        Stack(
          children: <Widget>[
            buildUpdateDownloadOverlayForTest(
              progress: progress,
              status: status,
              diagnostics: diagnostics,
              onHide: () {},
              onCancel: () => cancelled = true,
            ),
          ],
        ),
      ),
    );

    expect(find.text(t.update_cancel), findsOneWidget);
    await tester.tap(find.text(t.update_cancel));
    await tester.pump();
    expect(cancelled, isTrue, reason: 'tapping Cancel must fire onCancel');
  });

  testWidgets('installer handoff success dialog shows the target version', (
    WidgetTester tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 520);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      buildApp(
        windowsHandoffDialog(
          result: WindowsUpdateHandoffResult(
            status: WindowsUpdateHandoffStatus.installed,
            record: WindowsUpdateHandoffRecord(
              targetVersion: '9.9.9',
              installerPath: r'C:\tmp\hibiki-9.9.9-windows-setup.exe',
              innoLogPath: r'C:\tmp\hibiki-9.9.9.install.log',
              startedAt: DateTime.utc(2026, 6, 17, 10, 30),
              installerLaunchSucceeded: true,
            ),
          ),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    expect(find.text(t.update_install_success_title), findsOneWidget);
    expect(find.textContaining('9.9.9'), findsOneWidget);
  });

  testWidgets('installer handoff dialog opens from navigatorKey context', (
    WidgetTester tester,
  ) async {
    final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();
    BuildContext? builderContext;

    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          navigatorKey: navigatorKey,
          home: const Scaffold(body: Text('home')),
          builder: (BuildContext context, Widget? child) {
            builderContext = context;
            return child!;
          },
        ),
      ),
    );

    expect(builderContext, isNotNull);
    expect(
      UpdateChecker.canShowDialogFromContext(builderContext!),
      isFalse,
      reason: 'MaterialApp.builder context is above the Navigator.',
    );

    final BuildContext? navigatorContext = navigatorKey.currentContext;
    expect(navigatorContext, isNotNull);
    expect(
      UpdateChecker.canShowDialogFromContext(navigatorContext!),
      isTrue,
      reason: 'Startup handoff must use the Navigator-backed app context.',
    );

    final Future<void> dialogFuture = showAppDialog<void>(
      context: navigatorContext,
      builder: (_) => windowsHandoffDialog(
        result: WindowsUpdateHandoffResult(
          status: WindowsUpdateHandoffStatus.installed,
          record: WindowsUpdateHandoffRecord(
            targetVersion: '9.9.9',
            installerPath: r'C:\tmp\hibiki-9.9.9-windows-setup.exe',
            innoLogPath: r'C:\tmp\hibiki-9.9.9.install.log',
            startedAt: DateTime.utc(2026, 6, 17, 10, 30),
            installerLaunchSucceeded: true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text(t.update_install_success_title), findsOneWidget);
    expect(find.textContaining('9.9.9'), findsOneWidget);

    Navigator.of(navigatorContext, rootNavigator: true).pop();
    await tester.pumpAndSettle();
    await dialogFuture;
  });

  testWidgets('installer handoff failure dialog keeps the Inno log visible', (
    WidgetTester tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 260);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      buildApp(
        windowsHandoffDialog(
          result: WindowsUpdateHandoffResult(
            status: WindowsUpdateHandoffStatus.incomplete,
            record: WindowsUpdateHandoffRecord(
              targetVersion: '9.9.9',
              installerPath: r'C:\tmp\hibiki-9.9.9-windows-setup.exe',
              innoLogPath: r'C:\tmp\hibiki-9.9.9.install.log',
              startedAt: DateTime.utc(2026, 6, 17, 10, 30),
              installerLaunchSucceeded: true,
              launcherPid: 3131,
              parentExitObserved: true,
              installerFailureSummary:
                  'Inno Setup reported that Hibiki was still running.',
              installerPid: 4242,
              innoLogExists: false,
            ),
          ),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    expect(find.text(t.update_install_incomplete_title), findsOneWidget);
    expect(
      find.textContaining(r'C:\tmp\hibiki-9.9.9.install.log'),
      findsOneWidget,
    );
    expect(
      find.text(
        t.update_install_launcher_pid(pid: 3131),
        findRichText: true,
        skipOffstage: false,
      ),
      findsOneWidget,
    );
    expect(
      find.text(t.update_install_parent_exit_observed, skipOffstage: false),
      findsOneWidget,
    );
    expect(
      find.textContaining(
        'Inno Setup reported that Hibiki was still running',
        findRichText: true,
        skipOffstage: false,
      ),
      findsOneWidget,
    );
    expect(
      find.text(t.update_install_installer_pid(pid: 4242)),
      findsOneWidget,
    );
    expect(find.text(t.update_install_log_not_observed), findsOneWidget);
  });

  testWidgets(
    'installer handoff failure dialog shows holder diagnostics and restart '
    'only with lock evidence',
    (WidgetTester tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(420, 360);
      addTearDown(tester.view.reset);

      final WindowsUpdateHandoffRecord
      record = WindowsUpdateHandoffRecord.fromJson(<String, dynamic>{
        'targetVersion': '9.9.9',
        'installerPath': r'C:\tmp\hibiki-9.9.9-windows-setup.exe',
        'innoLogPath': r'C:\tmp\hibiki-9.9.9.install.log',
        'startedAt': '2026-06-17T10:30:00Z',
        'installerLaunchSucceeded': true,
        'installerPid': 4242,
        'innoLogExists': true,
        'currentExecutablePath': r'D:\Portable\Hibiki\hibiki.exe',
        'currentInstallDir': r'D:\Portable\Hibiki',
        'targetInstallDir': r'D:\Portable\Hibiki',
        'detectedInstallLocations': <Map<String, dynamic>>[
          <String, dynamic>{
            'source': 'registered',
            'path': r'D:\Program\Hibiki',
          },
          <String, dynamic>{'source': 'legacy', 'path': r'D:\APP\Hibiki'},
        ],
        'pathMismatchWarning':
            r'Registered install location D:\Program\Hibiki differs from current D:\Portable\Hibiki. Do not delete it automatically; clean old shortcuts manually if needed.',
        'runningFushiProcesses': <Map<String, dynamic>>[
          <String, dynamic>{
            'pid': 5678,
            'path': r'D:\Portable\Hibiki\hibiki.exe',
          },
        ],
        'libmpvModuleHolders': <Map<String, dynamic>>[
          <String, dynamic>{
            'pid': 5678,
            'path': r'D:\Portable\Hibiki\hibiki.exe',
          },
        ],
        'innoLogDeleteFileFailures': <Map<String, dynamic>>[
          <String, dynamic>{
            'path': r'D:\Portable\Hibiki\libmpv-2.dll',
            'code': 5,
          },
        ],
      });

      await tester.pumpWidget(
        buildApp(
          windowsHandoffDialog(
            result: WindowsUpdateHandoffResult(
              status: WindowsUpdateHandoffStatus.incomplete,
              record: record,
            ),
          ),
        ),
      );

      expect(tester.takeException(), isNull);
      expect(find.textContaining(r'D:\Portable\Hibiki'), findsWidgets);
      expect(find.textContaining(r'D:\Program\Hibiki'), findsWidgets);
      expect(find.textContaining(r'D:\APP\Hibiki'), findsWidgets);
      expect(find.textContaining('5678'), findsWidgets);
      expect(find.textContaining('libmpv-2.dll'), findsWidgets);
      expect(find.textContaining('code 5'), findsWidgets);
      expect(find.textContaining('Close Fushi'), findsOneWidget);
      expect(find.textContaining('retry'), findsOneWidget);
      expect(find.textContaining('restart Windows'), findsOneWidget);
    },
  );

  testWidgets(
    'installer handoff launch failure does not suggest reboot without lock '
    'evidence',
    (WidgetTester tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(420, 320);
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        buildApp(
          windowsHandoffDialog(
            result: WindowsUpdateHandoffResult(
              status: WindowsUpdateHandoffStatus.launchFailed,
              record: WindowsUpdateHandoffRecord(
                targetVersion: '9.9.9',
                installerPath: r'C:\tmp\hibiki-9.9.9-windows-setup.exe',
                innoLogPath: r'C:\tmp\hibiki-9.9.9.install.log',
                startedAt: DateTime.utc(2026, 6, 17, 10, 30),
                installerLaunchSucceeded: false,
                launchError: 'access denied',
              ),
            ),
          ),
        ),
      );

      expect(tester.takeException(), isNull);
      expect(find.textContaining('access denied'), findsOneWidget);
      expect(find.textContaining('restart Windows'), findsNothing);
    },
  );

  testWidgets(
    'mac handoff incomplete goes through the same dialog with the script '
    'reason and a download action',
    (WidgetTester tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(420, 360);
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        buildApp(
          UpdateHandoffResultDialog(
            outcome: macHandoffOutcome(
              MacUpdateHandoffResult(
                status: MacUpdateHandoffStatus.incomplete,
                record: MacUpdateHandoffRecord(
                  targetVersion: '9.9.9',
                  targetAppPath: '/Applications/fushi.app',
                  startedAt: DateTime.utc(2026, 6, 17, 10, 30),
                ),
                message: 'ditto failed: disk full',
              ),
            ),
          ),
        ),
      );

      expect(tester.takeException(), isNull);
      expect(find.text(t.update_install_incomplete_title), findsOneWidget);
      expect(
        find.text(t.update_mac_install_incomplete_message),
        findsOneWidget,
      );
      expect(find.textContaining('disk full'), findsOneWidget);
      expect(find.text(t.update_download), findsOneWidget);
    },
  );
}
