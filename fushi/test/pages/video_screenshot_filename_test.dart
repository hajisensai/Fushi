import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/video_screenshot_filename.dart';

import '../helpers/dart_decl_ast.dart';

void main() {
  group('videoScreenshotBaseName', () {
    test(
      'TODO-564: 文件名 = 视频名 + 播放时刻(HH-MM-SS)，去掉 hibiki_ 前缀与毫秒/墙钟戳，保留 Unicode 标题',
      () {
        final String name = videoScreenshotBaseName(
          sourcePathOrTitle: r'D:\video\響け！ユーフォニアム 第1話?.mkv',
          positionMs: 65234,
        );

        // 旧名形如 hibiki_<标题>_at_00h01m05s234_20260617_231205_987.jpg，
        // 新名只保留语义化的「视频名 + 播放时刻」。
        expect(name, '響け！ユーフォニアム 第1話_00-01-05.jpg');
      },
    );

    test('TODO-564: 文件名不再含旧前缀/毫秒/墙钟时间戳段', () {
      final String name = videoScreenshotBaseName(
        sourcePathOrTitle: '/videos/episode 01.mp4',
        positionMs: 90000,
      );

      expect(name, 'episode 01_00-01-30.jpg');
      expect(name.startsWith('hibiki_'), isFalse);
      expect(name.contains('_at_'), isFalse);
      // 无 9 位以上的连续墙钟时间戳数字串（旧的 YYYYMMDD/毫秒）。
      expect(RegExp(r'\d{8,}').hasMatch(name), isFalse);
    });

    test('TODO-564: 同一视频同一播放秒得到同名，唯一性交给去重层兜底', () {
      final String first = videoScreenshotBaseName(
        sourcePathOrTitle: '/videos/episode 01.mp4',
        positionMs: 90000,
      );
      final String second = videoScreenshotBaseName(
        sourcePathOrTitle: '/videos/episode 01.mp4',
        positionMs: 90120,
      );

      // 同一秒（90000ms 与 90120ms 都落在 00:01:30）→ 名字相同，
      // 由 uniqueVideoScreenshotBaseName 的 (n) 后缀保证不撞名。
      expect(first, second);
      expect(first, 'episode 01_00-01-30.jpg');
    });

    test('带字幕截图是 PNG，扩展名跟着产物走', () {
      expect(
        videoScreenshotBaseName(
          sourcePathOrTitle: 'episode 01.mkv',
          positionMs: 90000,
          extension: 'png',
        ),
        'episode 01_00-01-30.png',
      );
    });
  });

  group('uniqueVideoScreenshotBaseName', () {
    test('已存在同名时追加递增计数后缀（同一视频同一播放秒连点截图靠这层兜唯一）', () async {
      const String desired = 'episode 01_00-01-30.jpg';
      final Set<String> existing = <String>{
        desired,
        'episode 01_00-01-30 (2).jpg',
      };

      expect(
        await uniqueVideoScreenshotBaseName(desired, claim: existing.add),
        'episode 01_00-01-30 (3).jpg',
      );
    });

    test('并发占名：两次调用交错 await 也各得一个名字，不互相覆盖（BUG-5605 审查后修正）', () async {
      const String desired = 'episode 01_00-01-30.jpg';
      final Set<String> taken = <String>{};
      // 每次占名都让出一次事件循环，模拟网络盘上的异步 stat / create。
      Future<bool> slowClaim(String name) async {
        await Future<void>.delayed(Duration.zero);
        return taken.add(name);
      }

      final List<String> names = await Future.wait(<Future<String>>[
        uniqueVideoScreenshotBaseName(desired, claim: slowClaim),
        uniqueVideoScreenshotBaseName(desired, claim: slowClaim),
      ]);
      expect(names.toSet(), hasLength(2));
      expect(names, contains(desired));
    });

    test('claimVideoScreenshotFile：独占新建，同名已存在答 false', () async {
      final Directory dir = await Directory.systemTemp.createTemp('fushi_shot');
      addTearDown(() => dir.delete(recursive: true));
      final String path = '${dir.path}${Platform.pathSeparator}a.jpg';
      expect(await claimVideoScreenshotFile(path), isTrue);
      expect(await File(path).exists(), isTrue);
      expect(await claimVideoScreenshotFile(path), isFalse);
    });
  });

  group('_saveScreenshot 源码守卫', () {
    final DartSource page = DartSource.library(
      'lib/src/pages/implementations/video_fushi_page.dart',
    );

    final FunctionBody save = page.body('_saveScreenshot');
    final FunctionBody shortcuts = page.body('_buildVideoShortcutActions');
    final FunctionBody dialog = page.body('_saveScreenshotViaDialog');
    final FunctionBody compose = page.body('_composeScreenshotWithSubtitles');
    final FunctionBody frame = page.body('_composeSubtitleFrame');
    final FunctionBody clipboard = page.body('_copyScreenshotToClipboard');
    final FunctionBody directory = page.body('_writeScreenshotToDirectory');

    test('桌面保存和移动分享使用同一去重文件名，MIME 跟随扩展名', () {
      expect(
        callsNamed(
          variableInitializerIn(save, 'screenshotName'),
          'videoScreenshotBaseName',
        ),
        hasLength(1),
      );
      expect(
        callsNamed(
          variableInitializerIn(dialog, 'uniqueName'),
          'uniqueVideoScreenshotBaseName',
        ),
        hasLength(1),
      );
      final Expression picker = callsNamed(dialog, 'saveFile').single;
      expect(namedArgumentOf(picker, 'fileName')?.toSource(), 'uniqueName');
      final Expression share = callsNamed(dialog, 'shareFiles').single;
      expect(namedArgumentOf(share, 'subject')?.toSource(), 'uniqueName');
      expect(
        namedArgumentIn(share, 'mimeType').toSource(),
        "extension == 'png' ? 'image/png' : 'image/jpeg'",
      );
    });

    test('剪贴板、直写目录、询问三种去向分别执行，未设目录回退到对话框', () {
      final SwitchStatement destinations = nodesOf<SwitchStatement>(
        save,
      ).single;
      SwitchMember destination(String name) => destinations.members.singleWhere(
        (SwitchMember member) => member.toSource().startsWith(
          'case VideoScreenshotDestination.$name:',
        ),
      );
      expect(
        callsNamed(destination('clipboard'), '_copyScreenshotToClipboard'),
        hasLength(1),
      );
      expect(callsNamed(clipboard, 'copyImageToClipboard'), hasLength(1));
      expect(
        callsNamed(destination('ask'), '_saveScreenshotViaDialog'),
        hasLength(1),
      );
      final IfStatement empty = nodesOf<IfStatement>(destination('directory'))
          .singleWhere(
            (IfStatement branch) =>
                branch.expression.toSource() == 'directory.isEmpty',
          );
      expect(
        countExpressions(
          empty.thenStatement,
          't.video_screenshot_directory_unset',
        ),
        1,
      );
      expect(
        callsNamed(empty.thenStatement, '_saveScreenshotViaDialog'),
        hasLength(1),
      );
      expect(
        callsNamed(empty.elseStatement!, '_writeScreenshotToDirectory'),
        hasLength(1),
      );
      expect(callsNamed(directory, 'uniqueVideoScreenshotPath'), hasLength(1));
    });

    test('带字幕截图复用片段渲染器并走 Dart 合成，不打开 libmpv 字幕', () {
      expect(callsNamed(save, '_composeScreenshotWithSubtitles'), hasLength(1));
      final Expression render = callsNamed(
        compose,
        '_composeSubtitleFrame',
      ).single;
      expect(countExpressions(render, '_clipExportSubtitleRenderer()'), 1);
      expect(callsNamed(frame, 'composeScreenshotWithOverlays'), hasLength(1));
    });

    test('两条快捷键分别接到同一执行体的两种参数', () {
      for (final bool subtitled in <bool>[false, true]) {
        final String action = subtitled ? 'screenshotSubtitled' : 'screenshot';
        expect(
          countExpressions(
            namedArgumentIn(shortcuts, action),
            '_saveScreenshot(withSubtitles: $subtitled)',
          ),
          1,
          reason: action,
        );
      }
    });

    test('截图处理链不改原生字幕可见性，也不回退到固定文件名', () {
      for (final FunctionBody body in <FunctionBody>[
        save,
        compose,
        frame,
        page.body('_snapshotMiningSubtitles'),
        clipboard,
        directory,
        dialog,
      ]) {
        expect(page.code(body), isNot(contains('sub-visibility')));
        expect(
          page.code(body),
          isNot(contains(r'hibiki_${p.basenameWithoutExtension')),
        );
      }
    });
  });
}
