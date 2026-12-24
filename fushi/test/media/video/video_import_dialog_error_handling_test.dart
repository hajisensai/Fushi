import 'dart:io';

import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi/src/media/video/video_import_dialog.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_core/fushi_core.dart';
import '../../helpers/glass_unwrap.dart';

/// BUG-1117 守卫：VideoImportDialog 四个导入方法（_doImport / _importStreamUrl /
/// _importPlaylistFromPath / _pickFolder）此前是 `try{}finally{}` 无 catch，
/// 导入异常逃逸 async zone（三处调用点还是 fire-and-forget），用户只见 spinner
/// 停住、无任何提示。修复后异常必须被捕获：ErrorLogService 落日志 + toast 提示，
/// `importing` 在 finally 复位——该模式现已结构化为 `ImportFlowMixin.runImport`
/// 模板（审计 §1-K），四个方法全部改走模板，行为不变。
///
/// 两层守卫：
/// 1) **widget 行为层**：注入按 uid 读视频行必抛的数据库（导入都经入库单一入口
///    `VideoLibraryIntake`，流 URL 按身份 uid 先查已有行，在进 ffmpeg 前
///    确定性触发 catch），断言
///    异常不再逃逸 zone（`takeException() == null`，修复前此断言红）且 `importing`
///    已复位（确认按钮恢复可用、spinner 消失）。
/// 2) **源码扫描层**：对 4 个方法各断言以对应 logTag 走 `runImport(` 模板，
///    覆盖 widget 测试驱动不到的 `_importPlaylistFromPath` / `_pickFolder`
///    （依赖 FilePicker / 目录选择器静态入口，无法在 widget 测试注入）；模板
///    体内的 catch/log/toast 契约由 import_flow_mixin_test.dart 守卫。
void main() {
  setUp(() {
    LocaleSettings.setLocale(AppLocale.en);
  });

  Widget buildApp(Widget child) {
    return TranslationProvider(
      child: MaterialApp(home: Scaffold(body: child)),
    );
  }

  group('import errors are caught, logged, and _busy is reset', () {
    testWidgets('stream url import failure does not escape the zone', (
      WidgetTester tester,
    ) async {
      final FushiDatabase db = _ThrowingSnapshotDb();
      addTearDown(db.close);
      final VideoBookRepository repo = VideoBookRepository(db);
      final int entriesBefore = ErrorLogService.instance.entries.length;

      await tester.pumpWidget(buildApp(VideoImportDialog(repo: repo)));

      // 第一个输入框是流 URL（按 EditableText 找：Material 与 Apple 外观用的控件不同）；可播 URL 使确认按钮可用并短路到
      // _importStreamUrl。
      await tester.enterText(
        find.byType(EditableText).first,
        'https://example.com/v.mp4',
      );
      await tester.pump();

      final Finder confirm = find.widgetWithText(
        FilledButton,
        t.video_import_confirm,
      );
      expect(
        tester
            .widget<FilledButton>(glassUnwrap<FilledButton>(confirm))
            .onPressed,
        isNotNull,
      );
      await tester.tap(confirm);
      await tester.pumpAndSettle();

      // 修复核心：异常被 catch，不再逃逸 async zone（修复前此断言红）。
      expect(tester.takeException(), isNull);
      // 落进错误日志（用户可在错误日志页看到，而非完全静默）。
      expect(
        ErrorLogService.instance.entries
            .skip(entriesBefore)
            .any(
              (ErrorLogEntry e) => e.source == 'VideoImportDialog.importStream',
            ),
        isTrue,
      );
      // finally 复位 _busy：确认按钮恢复可用、spinner 消失（不再卡住）。
      expect(
        tester
            .widget<FilledButton>(glassUnwrap<FilledButton>(confirm))
            .onPressed,
        isNotNull,
      );
      expect(find.byType(CircularProgressIndicator), findsNothing);
    });

    testWidgets(
      'fire-and-forget auto import (initialStreamUrl) failure is caught',
      (WidgetTester tester) async {
        final FushiDatabase db = _ThrowingSnapshotDb();
        addTearDown(db.close);
        final VideoBookRepository repo = VideoBookRepository(db);
        final int entriesBefore = ErrorLogService.instance.entries.length;

        // 拖入 URL 的 postFrameCallback 自动导入是 fire-and-forget：无 catch 时
        // 异常必然无人接、直接逃逸 zone。
        await tester.pumpWidget(
          buildApp(
            VideoImportDialog(
              repo: repo,
              initialStreamUrl: 'https://example.com/auto.mp4',
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(
          ErrorLogService.instance.entries
              .skip(entriesBefore)
              .any(
                (ErrorLogEntry e) =>
                    e.source == 'VideoImportDialog.importStream',
              ),
          isTrue,
        );
        expect(find.byType(CircularProgressIndicator), findsNothing);
      },
    );
  });

  group('source guard: all import methods route through runImport', () {
    late String source;

    setUpAll(() {
      // 测试 cwd 是 fushi/；源码相对路径稳定（范式同 video_import_dialog_busy_guard_test）。
      source = File(
        'lib/src/media/video/video_import_dialog.dart',
      ).readAsStringSync();
    });

    // _importPlaylistFromPath 依赖拖入路径，widget 测试驱动不到，靠源码扫描
    // 锁住「以对应 logTag 走 runImport 模板」。（_pickFolder 已随旧「对话框内
    // 建合集」入口删除，2026-08-19 用户指令；文件夹导入统一走导入页入口。）
    for (final String tag in const <String>[
      'VideoImportDialog.import', // _doImport
      'VideoImportDialog.importStream', // _importStreamUrl
      'VideoImportDialog.importPlaylist', // _importPlaylistFromPath（拖入 m3u8）
    ]) {
      test('import method routes through runImport with tag $tag', () {
        // dart format 可能折行，故用允许空白的正则而非裸 contains。
        expect(
          RegExp("logTag:\\s*'${RegExp.escape(tag)}',").hasMatch(source),
          isTrue,
          reason:
              '导入方法必须以 logTag $tag 走 ImportFlowMixin.runImport 模板'
              '（模板保证 catch 落日志 + toast + importing 复位），'
              '否则导入异常回到静默逃逸（BUG-1117 回归）',
        );
      });
    }

    test(
      'no handwritten try/finally or direct ErrorLogService call remains',
      () {
        // 四方法收敛到 runImport 后，本文件不应再出现手写 finally 或直接
        // ErrorLogService 调用——防止未来新增导入方法复制旧的 try{}finally{}
        // 形态（无 catch，异常静默逃逸 async zone）回归。
        // 禁的是「无 catch 的 try/finally」那种形态：异常穿过 finally 后无人接，
        // 静默逃逸 async zone（BUG-1117）。**释放句柄**用 finally 是对的，而且必须
        // 用 finally——异常照常向上传到 runImport 的 catch，什么都没被吞。所以判据
        // 从「整文件不许出现 finally」收成「只有登记的函数可以用」：新增导入方法
        // 抄旧的 try{}finally{} 仍然当场红。
        const Set<String> allowedFinallyFunctions = <String>{
          // 封面写入闸门的 lease 释放：try 里只有一句 await，没有 catch，异常原样
          // 上抛给 runImport 模板。
          '_runVideoImportCoverMutation',
          // 撤销新建时持有同一维护闸门，在封面临界区退出后释放 lease。
          'withVideoCreationLock',
        };
        // `(?:<[^>]*>)?` 是必需的：泛型函数 `Future<T> _foo<T>(` 的名字与 `(` 之间
        // 夹着类型参数，少了它整条声明匹配不到，归属会退回 <file-scope>。
        final RegExp declaration = RegExp(
          r'^ {0,2}(?:static )?(?:[\w<>?,]+ )+(\w+)\s*(?:<[^>]*>)?\s*[({]',
        );
        final Set<String> finallyOwners = <String>{};
        String current = '<file-scope>';
        for (final String line in source.split('\n')) {
          // 形参行（`Future<T> Function(bool x) action,`）与声明行同形，靠尾逗号
          // 区分：真声明行以 `{` 或 `(` 收尾，形参行以 `,` 收尾。
          final String trimmedEnd = line.trimRight();
          final RegExpMatch? decl = trimmedEnd.endsWith(',')
              ? null
              : declaration.firstMatch(line);
          if (decl != null) current = decl.group(1)!;
          if (line.contains('} finally {')) finallyOwners.add(current);
        }
        expect(
          finallyOwners,
          allowedFinallyFunctions,
          reason:
              '新增导入方法必须走 ImportFlowMixin.runImport 模板，'
              '不要手写 try/finally（BUG-1117 回归风险）。'
              '实际=$finallyOwners 登记=$allowedFinallyFunctions',
        );
        expect(
          source.contains('ErrorLogService.instance.log('),
          isFalse,
          reason: '导入错误日志统一由 runImport 模板落，不在本文件手写',
        );
        // 模板体内 catch 在 finally 之前、且落日志 + toast——锁在 mixin 源码上。
        final String mixinSource = File(
          'lib/src/media/import/import_flow_mixin.dart',
        ).readAsStringSync();
        expect(
          mixinSource.indexOf('} catch (e, stack) {'),
          allOf(isNonNegative, lessThan(mixinSource.indexOf('} finally {'))),
          reason:
              'runImport 模板必须 catch 后 finally（catch 落日志/提示、'
              'finally 复位 importing）',
        );
      },
    );
  });
}

/// 导入都经入库单一入口 `VideoLibraryIntake`；流 URL 带身份 uid，它在任何 prepare
/// （封面 ffmpeg、字幕解析）之前先按 uid 查已有行（`getVideoBookByBookUid`，BUG-5785
/// 起入库按需查库、不再整表读）——让它抛错即可在进外部进程前确定性触发 catch 路径。
final class _ThrowingSnapshotDb extends FushiDatabase {
  _ThrowingSnapshotDb() : super.forTesting(NativeDatabase.memory());

  @override
  Future<VideoBookRow?> getVideoBookByBookUid(String bookUid) async =>
      throw StateError('boom');

  /// 入库按批先预取已有行，单条导入也走这个读口。
  @override
  Future<List<VideoBookRow>> getVideoBooksByBookUids(
    Iterable<String> bookUids,
  ) async => throw StateError('boom');
}
