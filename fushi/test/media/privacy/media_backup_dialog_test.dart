import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/privacy/media_backup_dialog.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi_engine/sync/locked_music_backup.dart';
import 'package:path/path.dart' as p;

void main() {
  test('备份和恢复禁止选择现有来源及其子目录，允许相似名称的其他目录', () async {
    final Directory temp = await Directory.systemTemp.createTemp(
      'media-destination-',
    );
    addTearDown(() => temp.delete(recursive: true));
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final Directory root = await Directory(p.join(temp.path, 'a')).create();
    final Directory nested = await Directory(p.join(root.path, 'sub')).create();
    final Directory other = await Directory(p.join(temp.path, 'ab')).create();
    await db.customStatement(
      "INSERT INTO media_sources (id,label,media_kind,root_path,created_at) VALUES (1,'a','music',?,1)",
      <Object>[root.path],
    );
    expect(await isSeparateBackupDestination(db, root.path), isFalse);
    expect(await isSeparateBackupDestination(db, nested.path), isFalse);
    expect(await isSeparateBackupDestination(db, other.path), isTrue);
  });
  test('备份失败各报各的原因：格式更新、截断、损坏、密码不对；文件只写名字', () {
    String message(LockedMusicBackupFailure failure, {String? path}) =>
        mediaBackupFailureMessage(
          LockedMusicBackupException(failure, path: path),
        );
    final Set<String> messages = <String>{
      message(LockedMusicBackupFailure.newerFormat),
      message(LockedMusicBackupFailure.unrecognized),
      message(LockedMusicBackupFailure.truncated),
      message(LockedMusicBackupFailure.corrupt),
      message(LockedMusicBackupFailure.wrongPassphrase),
      t.media_backup_failed,
    };
    expect(messages, hasLength(6));
    final String long = message(
      LockedMusicBackupFailure.pathTooLong,
      path: p.join('private-folder', 'song.flac'),
    );
    expect(long, contains('song.flac'));
    expect(long, isNot(contains('private-folder')));
    expect(
      mediaBackupFailureMessage(const FileSystemException('private details')),
      t.media_backup_failed,
    );
  });
  for (final bool apple in <bool>[false, true]) {
    testWidgets('备份密码长度、确认和错误脱敏 apple=$apple', (WidgetTester tester) async {
      int calls = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildFushiThemeData(
            scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
            textTheme: Typography.material2021().black,
            glass: FushiGlassMaterial.off,
            glassDesign: apple,
          ),
          home: FushiGlassScope(
            child: Scaffold(
              body: MediaBackupDialog(
                restore: false,
                run: (String password) async {
                  calls++;
                  throw const FileSystemException('private details');
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> submit(String a, String b) async {
        await tester.enterText(find.byType(EditableText).first, a);
        await tester.enterText(find.byType(EditableText).last, b);
        await tester.tap(find.text(t.media_backup_create).last);
        await tester.pumpAndSettle();
      }

      await submit('short', 'short');
      expect(calls, 0);
      await submit('sample long password', 'other');
      expect(calls, 0);
      expect(find.text(t.media_lock_passcode_mismatch), findsOneWidget);
      await submit('sample long password', 'sample long password');
      expect(calls, 1);
      expect(find.text(t.media_backup_failed), findsOneWidget);
      expect(find.textContaining('private details'), findsNothing);
      for (final EditableText field in tester.widgetList<EditableText>(
        find.byType(EditableText),
      )) {
        expect(field.obscureText, isTrue);
        expect(field.controller.text, isEmpty);
      }
    });
  }
}
