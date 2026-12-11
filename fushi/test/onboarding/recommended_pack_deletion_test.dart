import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/onboarding/recommended_pack.dart';
import 'package:fushi/src/onboarding/recommended_pack_download_controller.dart';
import 'package:fushi/src/onboarding/recommended_pack_download_mini_bar.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/misc/toast_severity.dart';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('pack_deletion'));
  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  File artifact(String suffix, [String content = 'partial']) =>
      File('${dir.path}/$kRecommendedPackFileName$suffix')
        ..writeAsStringSync(content);

  test('prepare excludes deletion until its async work settles', () async {
    artifact('.part');
    int deletions = 0;
    final RecommendedPackDownloadController controller =
        RecommendedPackDownloadController(
          packDirectory: () => dir,
          deletionRunner: (Directory _) async {
            deletions++;
            return true;
          },
          showOutcome: (String _, ToastSeverity __) {},
        );
    addTearDown(controller.dispose);
    await controller.prepareDiskState();
    final Future<void> preparing = controller.prepareDiskState();
    // Invoke while preparing, before awaiting completion.
    expect(await controller.deletePack(), isFalse);
    await preparing;
    expect(deletions, 0);
  });

  test(
    'partial delete failure keeps orphan mpart visible and retryable',
    () async {
      final File body = artifact('.mpart', 'preallocated body');
      final File metadata = artifact('.mpart.json', '{"parts":{"0":5}}');
      final List<String> outcomes = <String>[];
      int attempts = 0;
      final RecommendedPackDownloadController controller =
          RecommendedPackDownloadController(
            packDirectory: () => dir,
            deletionRunner: (Directory packDir) async {
              attempts++;
              if (attempts == 1) {
                metadata.deleteSync();
                return false;
              }
              await packDir.delete(recursive: true);
              return true;
            },
            showOutcome: (String message, ToastSeverity _) =>
                outcomes.add(message),
          );
      addTearDown(controller.dispose);
      await controller.prepareDiskState();
      controller.dismissMiniBar();
      expect(await controller.deletePack(), isFalse);
      expect(body.existsSync(), isTrue);
      expect(controller.isActive, isTrue);
      expect(controller.stage.value, RecommendedPackDownloadStage.paused);
      expect(controller.receivedBytes.value, 0);
      expect(controller.error.value, t.onboarding_pack_discard_failed);
      expect(outcomes, <String>[t.onboarding_pack_discard_failed]);
      expect(controller.miniBarDismissed.value, isFalse);
      final RecommendedPackDownloadController restarted =
          RecommendedPackDownloadController(packDirectory: () => dir);
      addTearDown(restarted.dispose);
      await restarted.prepareDiskState();
      expect(restarted.stage.value, RecommendedPackDownloadStage.paused);
      expect(restarted.receivedBytes.value, 0);
      expect(await controller.deletePack(), isTrue);
      expect(controller.error.value, isNull);
      expect(controller.isActive, isFalse);
    },
  );

  test(
    'thrown deletion error releases lock and exposes deletion outcome',
    () async {
      artifact('.part');
      final RecommendedPackDownloadController controller =
          RecommendedPackDownloadController(
            packDirectory: () => dir,
            deletionRunner: (Directory _) async =>
                throw const FileSystemException('locked'),
            showOutcome: (String _, ToastSeverity __) {},
          );
      addTearDown(controller.dispose);
      await controller.prepareDiskState();
      expect(await controller.deletePack(), isFalse);
      expect(controller.isDeleting.value, isFalse);
      expect(controller.error.value, t.onboarding_pack_discard_failed);
      expect(controller.stage.value, RecommendedPackDownloadStage.paused);
    },
  );

  testWidgets(
    'deleting disables the delete action, then re-enables on failure',
    (WidgetTester tester) async {
      artifact('.mpart');
      final Completer<bool> deletion = Completer<bool>();
      final RecommendedPackDownloadController controller =
          RecommendedPackDownloadController(
            packDirectory: () => dir,
            deletionRunner: (Directory _) => deletion.future,
            showOutcome: (String _, ToastSeverity __) {},
          );
      addTearDown(controller.dispose);
      // prepareDiskState 走真实异步文件 IO；testWidgets 的 FakeAsync 区里它永不
      // 完成（挂死），必须放进 runAsync 用真时钟跑。
      await tester.runAsync(controller.prepareDiskState);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RecommendedPackDownloadMiniBarView(
              controller: controller,
              onDelete: () {},
            ),
          ),
        ),
      );
      await tester.pump(const Duration(seconds: 2));
      final Finder button = find.ancestor(
        of: find.text(t.onboarding_pack_delete_action),
        matching: find.byWidgetPredicate((Widget w) => w is ButtonStyleButton),
      );
      expect(tester.widget<ButtonStyleButton>(button).onPressed, isNotNull);

      final Future<bool> deleted = controller.deletePack();
      await tester.pump();
      expect(find.text(t.onboarding_pack_discard_running), findsOneWidget);
      expect(tester.widget<ButtonStyleButton>(button).onPressed, isNull);

      deletion.complete(false);
      await deleted;
      await tester.pump();
      expect(
        find.textContaining(t.onboarding_pack_discard_failed),
        findsOneWidget,
      );
      expect(tester.widget<ButtonStyleButton>(button).onPressed, isNotNull);
    },
  );
}
