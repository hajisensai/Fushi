// 7-Zip 来源（app 侧）：确认 → 下载进度 → 失败重试的对话框，以及批量导入并发来要时
// 只问一次的排队。
import 'dart:async';
import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/import/seven_zip_provisioner.dart';
import 'package:fushi_engine/utils/archive/seven_zip_tool.dart';
import 'package:fushi_engine/utils/misc/resumable_downloader.dart';
import 'package:fushi_engine/utils/tools/pinned_tool.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

const PinnedToolPackage _package = PinnedToolPackage(
  url: 'https://example.invalid/7z.tar.xz',
  sizeBytes: 2 * 1024 * 1024,
  sha256: '00',
  format: PinnedToolArchiveFormat.tarXz,
  executable: '7zz',
);

const SevenZipProvisionRequest _missing = SevenZipProvisionRequest(
  archivePath: '/dl/卷1.cbr',
);

void main() {
  Future<BuildContext> pumpHost(WidgetTester tester) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late BuildContext hostContext;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(useMaterial3: true),
        home: Scaffold(
          body: Builder(
            builder: (BuildContext context) {
              hostContext = context;
              return const SizedBox.expand();
            },
          ),
        ),
      ),
    );
    return hostContext;
  }

  testWidgets('确认后下载：显示进度，装好自动关闭并交回路径', (WidgetTester tester) async {
    final BuildContext context = await pumpHost(tester);
    final Completer<String> finish = Completer<String>();
    late void Function(int received, int total) report;
    final Future<String?> result = showSevenZipDownloadDialog(
      context: context,
      request: _missing,
      package: _package,
      version: '26.02',
      install:
          ({
            required void Function(int received, int total) onProgress,
            required PinnedToolInstallCancel cancel,
          }) {
            report = onProgress;
            return finish.future;
          },
    );
    await tester.pumpAndSettle();
    expect(
      find.text(t.archive_tool_download_message_missing(name: '卷1.cbr')),
      findsOneWidget,
    );
    expect(
      find.text(
        t.archive_tool_download_detail(
          version: '26.02',
          size: '2.0 MB',
          source: 'example.invalid',
        ),
      ),
      findsOneWidget,
    );

    await tester.tap(find.text(t.archive_tool_download_action));
    await tester.pump();
    report(1024 * 1024, _package.sizeBytes);
    await tester.pump(const Duration(milliseconds: 500));
    expect(
      find.text(
        t.archive_tool_download_progress(received: '1.0 MB', total: '2.0 MB'),
      ),
      findsOneWidget,
    );
    report(_package.sizeBytes, _package.sizeBytes);
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text(t.archive_tool_download_installing), findsOneWidget);

    finish.complete('/tools/7zz');
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(await result, '/tools/7zz');
  });

  testWidgets('7-Zip 太旧用另一句说明；取消返回 null', (WidgetTester tester) async {
    final BuildContext context = await pumpHost(tester);
    final Future<String?> result = showSevenZipDownloadDialog(
      context: context,
      request: const SevenZipProvisionRequest(
        archivePath: '/dl/a.rar',
        rejectedVersion: '22.01',
      ),
      package: _package,
      version: '26.02',
      install:
          ({
            required void Function(int received, int total) onProgress,
            required PinnedToolInstallCancel cancel,
          }) => fail('没点下载不该开始'),
    );
    await tester.pumpAndSettle();
    expect(
      find.text(t.archive_tool_download_message_outdated(name: 'a.rar')),
      findsOneWidget,
    );
    await tester.tap(find.text(t.dialog_cancel));
    await tester.pumpAndSettle();
    expect(await result, isNull);
  });

  testWidgets('下载失败：显示原因，可重试；下载中取消会断开并返回 null', (WidgetTester tester) async {
    final BuildContext context = await pumpHost(tester);
    int attempts = 0;
    PinnedToolInstallCancel? running;
    final Completer<String> second = Completer<String>();
    final Future<String?> result = showSevenZipDownloadDialog(
      context: context,
      request: _missing,
      package: _package,
      version: '26.02',
      install:
          ({
            required void Function(int received, int total) onProgress,
            required PinnedToolInstallCancel cancel,
          }) async {
            attempts++;
            if (attempts == 1) {
              throw const PinnedToolInstallException(
                PinnedToolInstallFailure.integrity,
                'sha256 mismatch',
              );
            }
            running = cancel;
            return second.future;
          },
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.archive_tool_download_action));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text(t.archive_tool_download_failed_integrity), findsOneWidget);

    await tester.tap(find.text(t.archive_tool_download_retry));
    await tester.pump();
    expect(attempts, 2);
    await tester.tap(find.text(t.dialog_cancel));
    await tester.pump();
    expect(running!.isCancelled, isTrue);
    second.completeError(
      const PinnedToolInstallException(PinnedToolInstallFailure.cancelled),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(await result, isNull);
  });

  group('AppSevenZipProvisioner', () {
    late Directory root;
    final List<int> body = utf8.encode('archive bytes');
    final PinnedTool tool = PinnedTool(
      id: '7zip',
      version: '1.0',
      packages: <Abi, PinnedToolPackage>{
        Abi.linuxX64: PinnedToolPackage(
          url: 'https://example.invalid/7z.tar.xz',
          sizeBytes: body.length,
          sha256: sha256.convert(body).toString(),
          format: PinnedToolArchiveFormat.tarXz,
          executable: '7zz',
        ),
      },
    );

    setUp(() => root = Directory.systemTemp.createTempSync('seven_zip_app_'));
    tearDown(() => root.deleteSync(recursive: true));

    PinnedToolInstaller installer({Abi abi = Abi.linuxX64}) =>
        PinnedToolInstaller(
          root: () async => root,
          httpClientFactory: HttpClient.new,
          abi: abi,
          open: (HttpClient _, Uri _, Map<String, String> _) async =>
              ResumableDownloadResponse.bytes(statusCode: 200, body: body),
          extract: (PinnedToolArchiveFormat _, String _, String into) async =>
              File(p.join(into, '7zz')).writeAsStringSync('exe'),
        );

    test('并发来要：只问一次，装好后排在后面的直接拿到路径', () async {
      final PinnedToolInstaller i = installer();
      int asked = 0;
      final AppSevenZipProvisioner provisioner = AppSevenZipProvisioner(
        installer: i,
        tool: tool,
        ask: (SevenZipProvisionRequest _, PinnedToolPackage _) {
          asked++;
          return i.install(tool);
        },
      );
      expect(await provisioner.installed(), isNull);
      final List<String?> paths = await Future.wait(<Future<String?>>[
        provisioner.provision(_missing),
        provisioner.provision(_missing),
        provisioner.provision(_missing),
      ]);
      expect(asked, 1);
      expect(paths.toSet(), hasLength(1));
      expect(File(paths.first!).existsSync(), isTrue);
      expect(await provisioner.installed(), paths.first);
    });

    test('用户说不要：同一批排在后面的不再问；之后再来的照常问', () async {
      int asked = 0;
      final AppSevenZipProvisioner provisioner = AppSevenZipProvisioner(
        installer: installer(),
        tool: tool,
        ask: (SevenZipProvisionRequest _, PinnedToolPackage _) async {
          asked++;
          return null;
        },
      );
      expect(
        await Future.wait(<Future<String?>>[
          provisioner.provision(_missing),
          provisioner.provision(_missing),
        ]),
        <String?>[null, null],
      );
      expect(asked, 1);
      expect(await provisioner.provision(_missing), isNull);
      expect(asked, 2);
    });

    test('本平台没有发行包：不问、不装', () async {
      final AppSevenZipProvisioner provisioner = AppSevenZipProvisioner(
        installer: installer(abi: Abi.androidArm64),
        tool: tool,
        ask: (SevenZipProvisionRequest _, PinnedToolPackage _) =>
            fail('没有发行包的平台不该弹框'),
      );
      expect(await provisioner.installed(), isNull);
      expect(await provisioner.provision(_missing), isNull);
    });
  });
}
