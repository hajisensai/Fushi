import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/pages/implementations/secure_storage_unmerged_notice.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/platform_fixed_restore.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

/// BUG-6372：合并不回来的加密存储文件，启动后告诉用户它在哪；同一份只说一次。
void main() {
  testWidgets('解不开的旧密码文件：弹一次、写明位置，第二次启动不再弹', (WidgetTester tester) async {
    final Directory tmp = Directory.systemTemp.createTempSync('fushi_notice_');
    final Directory support = Directory(p.join(tmp.path, 'root', 'support'))
      ..createSync(recursive: true);
    final Directory platform = Directory(p.join(tmp.path, 'platform'))
      ..createSync();
    final File stray = File(p.join(support.path, 'flutter_secure_storage.dat'))
      ..writeAsStringSync('sealed by someone else');
    const MethodChannel channel = MethodChannel(
      'plugins.flutter.io/path_provider',
    );
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (MethodCall call) async => platform.path,
    );
    AppPaths.debugDataRootReader = () async => p.dirname(support.path);
    addTearDown(() {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      );
      AppPaths.debugDataRootReader = null;
      tmp.deleteSync(recursive: true);
    });
    SharedPreferences.setMockInitialValues(<String, Object>{});

    late BuildContext context;
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          home: Builder(
            builder: (BuildContext c) {
              context = c;
              return const SizedBox();
            },
          ),
        ),
      ),
    );
    const Key dialog = ValueKey<String>('secure_storage_unmerged_notice');

    Future<void> start() async {
      await tester.runAsync(restorePlatformFixedEntriesAtStartup);
      maybeShowSecureStorageUnmergedNotice(context: context);
      await tester.pumpAndSettle();
    }

    await start();
    expect(find.byKey(dialog), findsOneWidget);
    expect(find.textContaining(stray.path), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey<String>('secure_storage_unmerged_notice_ok')),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(dialog), findsNothing);

    await start();
    expect(find.byKey(dialog), findsNothing);
    expect(stray.readAsStringSync(), 'sealed by someone else');
  });
}
