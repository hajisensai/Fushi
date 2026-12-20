/// 漫画「朗读」对过期成品改用现场合成 + 工作台「移除已生成的有声」的设备层验收
/// （feat/manga-read-aloud-live-tts）。
///
/// 一卷两页、每页一个中文块的本地漫画（中文：Windows 自带中文系统语音，现场合成
/// 真能出声；没装日文语音的机器上日文会报「系统语音不支持」）；登记一份 OCR 签名对不上的成品清单（等于
/// 「生成之后 OCR 重跑过」）。然后：
///  1. 阅读器里按朗读快捷键（K）→ 提示「成品过期、改用现场合成」，起的是现场合成
///     （[MangaReadAloudBar]），会话里没有成品驱动。
///  2. 工作台「生成」一步 →「移除已生成的有声」→ 确认（Enter）→ 登记撤掉，清单与
///     句子文件还在磁盘上。
///  3. 回到阅读器再按 K → 直接现场合成，不再提示过期。
///
/// 全程焦点驱动（快捷键 / Tab / Enter），不点坐标。
///
/// 跑法（fushi/ 下）：
///   powershell -ExecutionPolicy Bypass -File tool/run_windows_itest.ps1 \
///       integration_test/manga_read_aloud_live_fallback_itest.dart
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/focus/fushi_focus_target.dart';
import 'package:fushi/src/media/audiobook/tts/system_tts_provider.dart';
import 'package:fushi/src/media/audiobook/tts/tts_services.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_library.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_playback_driver.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_workbench_page.dart';
import 'package:fushi/src/media/manga/reader/manga_fushi_page.dart';
import 'package:fushi/src/media/manga/reader/manga_read_aloud_bar.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/app_ui_scale.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/tts/cast/cast_line_kind.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_render.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'helpers/focus_driver.dart';
import 'helpers/generate_test_image.dart';
import 'helpers/library_fixture.dart';
import 'helpers/observe_capture.dart';
import 'support/test_app_launcher.dart';
import 'test_helpers.dart';

const String _bookKey = 'itest-manga-live-fallback';
const String _voiceId = 'itest-manga-live-voice';

void _log(String message) => debugPrint('[manga-live] $message');

Future<bool> _pumpUntil(
  WidgetTester tester,
  bool Function() done, {
  int polls = 40,
}) async {
  for (int i = 0; i < polls; i++) {
    if (done()) return true;
    await tester.pump(const Duration(milliseconds: 250));
  }
  return done();
}

/// 两页、每页一个中文块的漫画卷；返回卷目录。
Directory _writeVolume() {
  final Directory dir = Directory.systemTemp.createTempSync('manga_live_tts_');
  const TestImageGenerator gen = TestImageGenerator();
  final Directory images = Directory(p.join(dir.path, 'images'))..createSync();
  final List<String> texts = <String>['你好，最近怎么样？', '我很好，谢谢。'];
  final List<Map<String, Object?>> pages = <Map<String, Object?>>[];
  for (int i = 0; i < texts.length; i++) {
    final String name = 'p00${i + 1}.png';
    File(
      p.join(images.path, name),
    ).writeAsBytesSync(gen.pngBytes(width: 800, height: 1200, seed: i + 1));
    pages.add(<String, Object?>{
      'url': name,
      'width': 800,
      'height': 1200,
      'blocks': <Object?>[
        <String, Object?>{
          'box': <double>[200, 200, 600, 400],
          'vertical': false,
          'font_size': 32.0,
          'lines': <String>[texts[i]],
        },
      ],
    });
  }
  File(
    p.join(dir.path, 'manga.json'),
  ).writeAsStringSync(jsonEncode(<String, Object?>{'pages': pages}));
  return dir;
}

/// 一份「生成于旧 OCR」的成品：页数对得上，OCR 签名对不上。
Future<File> _writeStaleManifest(Directory volume) async {
  final Directory audioDir = Directory(p.join(volume.path, 'manga_audio'))
    ..createSync();
  final File manifestFile = File(p.join(audioDir.path, 'manifest.json'));
  const MangaRenderedLine line = MangaRenderedLine(
    lineId: 'p0b0',
    page: 0,
    blocks: <int>[0],
    speaker: 'A',
    kind: CastLineKind.spoken,
    beatMs: 0,
    file: 'a/p0b0.wav',
    durationMs: 1000,
    text: '你好，最近怎么样？',
  );
  final MangaRenderManifest manifest = MangaRenderManifest(
    pageCount: 2,
    engineSignature: 'itest-stale-ocr-signature',
    lines: const <MangaRenderedLine>[line],
  );
  final File lineFile = File(mangaAudioLinePath(manifestFile, line));
  lineFile.parent.createSync(recursive: true);
  lineFile.writeAsBytesSync(<int>[0x52, 0x49, 0x46, 0x46]);
  manifestFile.writeAsStringSync(jsonEncode(manifest.toJson()));
  return manifestFile;
}

Future<void> _push(AppModel appModel, Widget page) async {
  final NavigatorState nav = appModel.navigatorKey.currentState!;
  final BuildContext navContext = nav.context;
  if (!navContext.mounted) fail('navigator context unmounted');
  unawaited(
    nav.push(
      adaptivePageRoute<void>(
        context: navContext,
        builder: (BuildContext context) =>
            FushiAppUiScaleNeutralizer(child: page),
      ),
    ),
  );
}

Future<void> _openReader(WidgetTester tester, AppModel appModel) async {
  await _push(appModel, const MangaFushiPage(item: null, bookKey: _bookKey));
  expect(
    await _pumpUntil(
      tester,
      () => find
          .byKey(const ValueKey<String>('manga_content_ready'))
          .evaluate()
          .isNotEmpty,
    ),
    isTrue,
    reason: 'manga reader must load',
  );
  await tester.pump(const Duration(seconds: 2));
}

/// 关掉阅读器：先按 K 停掉朗读（若在读），再出栈。
Future<void> _closeReader(WidgetTester tester, AppModel appModel) async {
  if (find.byType(MangaReadAloudBar).evaluate().isNotEmpty) {
    await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
    await _pumpUntil(
      tester,
      () => find.byType(MangaReadAloudBar).evaluate().isEmpty,
      polls: 20,
    );
  }
  appModel.navigatorKey.currentState!.pop();
  await tester.pump(const Duration(seconds: 1));
}

/// 工作台的行 / 步骤项挂在 FushiFocusRoot 下：经焦点控制器按 id 取焦点（顺带滚进
/// 视野）再按 Enter，与键盘 / 手柄走同一条激活路径。
Future<bool> _focusAndActivate(WidgetTester tester, Finder target) async {
  final Finder managed = find.descendant(
    of: target,
    matching: find.byType(FushiFocusTarget),
  );
  if (managed.evaluate().isEmpty) return _focusInkAndActivate(tester, target);
  final FushiFocusId id = tester.widget<FushiFocusTarget>(managed.first).id;
  final FushiFocusController? controller = FushiFocusRoot.maybeControllerOf(
    tester.element(managed.first),
  );
  if (controller == null) return _focusInkAndActivate(tester, target);
  final bool requested = controller.requestById(id);
  await tester.pump(const Duration(milliseconds: 400));
  final bool focused =
      controller.activeId == id && controller.primaryFocusIsManagedTarget;
  _log('focus ${id.value}: requested=$requested focused=$focused');
  if (!focused) return false;
  await tester.sendKeyEvent(LogicalKeyboardKey.enter);
  await tester.pump(const Duration(milliseconds: 400));
  return true;
}

/// 没有 FushiFocusRoot 时行 / 步骤片自己就是焦点停靠点：给它里面第一个可取焦点的
/// 节点取焦点，再按 Enter（与 Tab 走到它再按 Enter 同一条激活路径）。
Future<bool> _focusInkAndActivate(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pump(const Duration(milliseconds: 300));
  final Finder nodes = find.descendant(
    of: target,
    matching: find.byType(Focus),
  );
  for (final Element element in nodes.evaluate()) {
    // FocusableActionDetector 的 Focus 不传 focusNode（内部自建）：从它的子树取。
    FocusNode? node = (element.widget as Focus).focusNode;
    if (node == null) {
      element.visitChildElements((Element child) {
        node ??= Focus.maybeOf(child, scopeOk: true, createDependency: false);
      });
    }
    final FocusNode? n = node;
    if (n == null || !n.canRequestFocus || n.skipTraversal) continue;
    n.requestFocus();
    await tester.pump(const Duration(milliseconds: 300));
    if (FocusManager.instance.primaryFocus != n) continue;
    _log('focused ${n.debugLabel ?? n.runtimeType}');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump(const Duration(milliseconds: 400));
    return true;
  }
  _log('no focusable node in $target');
  return false;
}

bool _sessionHasGeneratedDriver(AppModel appModel) =>
    appModel.audiobookHost.audiobookSession.companion
        is MangaAudioPlaybackDriver;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('stale generated manga audio falls back to live TTS; removing '
      'it from the workbench leaves Read aloud on live TTS', (
    WidgetTester tester,
  ) async {
    await launchFushiTestApp();
    expect(await waitForHome(tester), isTrue, reason: '主页应在 90s 内出现');
    await tester.pump(const Duration(seconds: 2));
    final AppModel appModel = await readyAppModel(tester);
    final FocusDriver driver = FocusDriver(tester);

    final TtsServices tts = TtsServices.of(appModel.prefsRepo);
    final List<TtsVoicePreset> presetsBefore = tts.store.loadPresets();
    final String? activeBefore = tts.store.activePresetId;
    // 固定态底栏常驻：朗读播放条随底栏画出来，才能拿它判「现场合成起了」。
    final bool floatingBefore = appModel.prefsRepo.mangaChromeFloating;
    final Directory volume = _writeVolume();
    try {
      await appModel.prefsRepo.setMangaChromeFloating(false);
      await tts.store.savePresets(const <TtsVoicePreset>[
        TtsVoicePreset(
          id: _voiceId,
          providerId: SystemTtsDescriptor.providerId,
          name: 'System voice',
        ),
      ]);
      await tts.store.setActivePresetId(_voiceId);

      await appModel.database.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: _bookKey,
          title: 'Live fallback volume',
          epubPath: 'manga.json',
          extractDir: rootRegistry.toStored(volume.path),
          chapterCount: 2,
          chaptersJson: '[]',
          importedAt: DateTime.now().millisecondsSinceEpoch,
          format: const Value<String>('manga'),
        ),
      );
      await appModel.database.updateEpubBookLanguage(_bookKey, 'zh');
      final File manifestFile = await _writeStaleManifest(volume);
      final MangaRenderManifest manifest = (await MangaRenderManifest.load(
        manifestFile,
      ))!;
      await registerMangaAudio(
        appModel.database,
        bookKey: _bookKey,
        manifestFile: manifestFile,
        manifest: manifest,
      );
      expect(await loadMangaAudio(appModel.database, _bookKey), isNotNull);

      // ── 1. 过期成品 → 提示 + 现场合成 ───────────────────────────────
      await _openReader(tester, appModel);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      final Finder staleLive = find.text(t.manga_audio_playback_ocr_stale_live);
      final bool toastSeen = await _pumpUntil(
        tester,
        () => staleLive.evaluate().isNotEmpty,
      );
      await captureFlutterFrame(tester, '01-stale-audio-notice');
      final bool liveStarted = await _pumpUntil(
        tester,
        () => find.byType(MangaReadAloudBar).evaluate().isNotEmpty,
      );
      await captureFlutterFrame(tester, '02-stale-audio-live-bar');
      final String liveStatus = find
          .descendant(
            of: find.byType(MangaReadAloudBar),
            matching: find.byType(Text),
          )
          .evaluate()
          .map((Element e) => (e.widget as Text).data ?? '')
          .where((String s) => s.isNotEmpty)
          .join(' | ');
      _log('live bar text: $liveStatus');
      _log(
        'stale: toast=$toastSeen liveBar=$liveStarted '
        'generatedDriver=${_sessionHasGeneratedDriver(appModel)}',
      );
      expect(toastSeen, isTrue, reason: 'stale audio must say it reads live');
      expect(liveStarted, isTrue, reason: 'Read aloud must start live TTS');
      expect(
        _sessionHasGeneratedDriver(appModel),
        isFalse,
        reason: 'the stale generated audio must not be playing',
      );
      await _closeReader(tester, appModel);

      // ── 2. 工作台：移除已生成的有声 ─────────────────────────────────
      await _push(
        appModel,
        MangaAudioWorkbenchPage(appModel: appModel, bookKey: _bookKey),
      );
      const String prefix = MangaAudioWorkbenchView.keyPrefix;
      final Finder renderStep = find.byKey(
        const ValueKey<String>('$prefix-step-render'),
      );
      expect(
        await _pumpUntil(tester, () => renderStep.evaluate().isNotEmpty),
        isTrue,
        reason: 'workbench must show its steps',
      );
      await tester.pump(const Duration(seconds: 1));
      expect(
        await _focusAndActivate(tester, renderStep),
        isTrue,
        reason: 'the Generate step must take focus',
      );
      await tester.pump(const Duration(seconds: 1));
      await captureFlutterFrame(tester, '03-workbench-generate-step');
      _log(
        'render body shown='
        '${find.byKey(const ValueKey<String>('$prefix-step-body-render')).evaluate().isNotEmpty}',
      );
      final Finder removeRow = find.byKey(
        const ValueKey<String>('$prefix-remove-audio'),
      );
      final bool rowShown = await _pumpUntil(
        tester,
        () => removeRow.evaluate().isNotEmpty,
      );
      if (!rowShown) await captureFlutterFrame(tester, '03c-workbench-no-row');
      expect(
        rowShown,
        isTrue,
        reason: 'registered audio must offer "Remove generated audio"',
      );
      await tester.pump(const Duration(seconds: 1));
      await captureFlutterFrame(tester, '03b-workbench-remove-row');
      expect(
        await _focusAndActivate(tester, removeRow),
        isTrue,
        reason: 'the remove row must take focus',
      );
      final Finder confirmText = find.text(t.manga_audio_remove_confirm);
      expect(
        await _pumpUntil(tester, () => confirmText.evaluate().isNotEmpty),
        isTrue,
        reason: 'removing must ask first',
      );
      await captureFlutterFrame(tester, '04-remove-confirm');
      await driver.activate(); // Enter = 确认（确认键 autofocus）
      final Finder removed = find.text(t.manga_audio_removed);
      final bool removedToast = await _pumpUntil(
        tester,
        () => removed.evaluate().isNotEmpty,
      );
      final bool rowGone = await _pumpUntil(
        tester,
        () => removeRow.evaluate().isEmpty,
      );
      await captureFlutterFrame(tester, '05-after-remove');
      final bool registered =
          await loadMangaAudio(appModel.database, _bookKey) != null;
      _log(
        'remove: toast=$removedToast rowGone=$rowGone registered=$registered '
        'manifestKept=${manifestFile.existsSync()}',
      );
      expect(removedToast, isTrue);
      expect(rowGone, isTrue, reason: 'row hides once nothing is registered');
      expect(registered, isFalse);
      expect(manifestFile.existsSync(), isTrue, reason: 'files are kept');
      appModel.navigatorKey.currentState!.pop();
      await tester.pump(const Duration(seconds: 1));

      // ── 3. 移除后「朗读」直接现场合成 ───────────────────────────────
      await _openReader(tester, appModel);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      final bool liveAgain = await _pumpUntil(
        tester,
        () => find.byType(MangaReadAloudBar).evaluate().isNotEmpty,
      );
      final bool staleAgain = staleLive.evaluate().isNotEmpty;
      await captureFlutterFrame(tester, '06-after-remove-live');
      _log('after remove: liveBar=$liveAgain staleToast=$staleAgain');
      expect(liveAgain, isTrue);
      expect(staleAgain, isFalse, reason: 'nothing stale is left to report');
      await _closeReader(tester, appModel);
    } finally {
      await appModel.prefsRepo.setMangaChromeFloating(floatingBefore);
      await tts.store.savePresets(presetsBefore);
      await tts.store.setActivePresetId(activeBefore);
      if (volume.existsSync()) volume.deleteSync(recursive: true);
    }
  });
}
