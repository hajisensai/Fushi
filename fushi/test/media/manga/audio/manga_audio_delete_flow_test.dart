import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/tts/studio/audio_production_host.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_delete_flow.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_volume_busy.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_workbench_page.dart';
import 'package:fushi/src/settings/settings_kit_core.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart'
    show FushiGlassMaterial;
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:material_ui/material_ui.dart';

// 工作台「试听与导出」一步的「删除有声版本」：有有声版本才出现，点了先确认（说明演出稿与
// 声音选择保留），确认后才去删。删除本体见 manga_audio_delete_test.dart。

const String _p = MangaAudioWorkbenchView.keyPrefix;

const MangaAudioWorkbenchSnapshot _ready = MangaAudioWorkbenchSnapshot(
  pageCount: 10,
  ocrPages: 10,
  blockCount: 40,
  annotatedPages: 10,
  lineCount: 20,
  renderedLines: 20,
  hasAudio: true,
);

/// 确认之后的删除本体不该碰到宿主（忙卷判据先拒绝）。
class _UnusedHost extends Fake implements AudioProductionHost {}

Widget _app({required bool glass, required Widget child}) => MaterialApp(
  theme: buildFushiThemeData(
    scheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
    textTheme: Typography.material2021().black,
    glass: glass ? FushiGlassMaterial.premium : FushiGlassMaterial.off,
    glassDesign: glass,
  ),
  home: FushiGlassScope(child: Scaffold(body: child)),
);

Future<void> _pumpView(
  WidgetTester tester, {
  required bool glass,
  VoidCallback? onDeleteAudio,
}) async {
  tester.view.physicalSize = const Size(1280, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    _app(
      glass: glass,
      child: MangaAudioWorkbenchView(
        snapshot: _ready,
        selected: MangaAudioWorkbenchStep.render,
        onSelect: (MangaAudioWorkbenchStep _) {},
        onRecognize: () {},
        onOpenScript: () {},
        onOpenStudio: () {},
        onImport: () {},
        onOpenAudiobookSource: () {},
        onOpenDramaTrack: () {},
        onDeleteAudio: onDeleteAudio,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  for (final bool glass in <bool>[false, true]) {
    final String look = glass ? 'Apple' : 'MD3';

    testWidgets('$look：有有声版本时「试听与导出」一步出现删除行，点它走回调', (
      WidgetTester tester,
    ) async {
      int deletes = 0;
      await _pumpView(tester, glass: glass, onDeleteAudio: () => deletes++);
      final Finder row = find.byKey(const ValueKey<String>('$_p-delete-audio'));
      await tester.scrollUntilVisible(
        row,
        200,
        scrollable: find
            .descendant(
              of: find.byKey(const ValueKey<String>('$_p-step-body-render')),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      expect(row, findsOneWidget);
      expect(find.text('Delete audio version'), findsOneWidget);
      tester.widget<SettingsDangerRow>(row).onTap();
      expect(deletes, 1);
    });

    testWidgets('$look：没有有声版本（回调为 null）时不出现删除行', (WidgetTester tester) async {
      await _pumpView(tester, glass: glass);
      expect(
        find.byKey(const ValueKey<String>('$_p-delete-audio')),
        findsNothing,
      );
    });

    testWidgets('$look：确认框写明保留什么；取消不删，确认才去删（忙卷被拒、返回 false）', (
      WidgetTester tester,
    ) async {
      late BuildContext context;
      await tester.pumpWidget(
        _app(
          glass: glass,
          child: Builder(
            builder: (BuildContext c) {
              context = c;
              return const SizedBox.expand();
            },
          ),
        ),
      );
      int attempts = 0;
      MangaVolumeBusy? busy(String bookKey) {
        attempts++;
        return MangaVolumeBusy.rendering;
      }

      // 取消：Esc。
      final Future<bool> cancelled = confirmAndDeleteMangaAudioVersion(
        context,
        host: _UnusedHost(),
        bookKey: 'vol-1',
        stopPlayback: (_) async {},
        busy: busy,
      );
      await tester.pumpAndSettle();
      expect(find.text(t.manga_audio_delete_title), findsOneWidget);
      expect(find.text(t.manga_audio_delete_body), findsOneWidget);
      expect(t.manga_audio_delete_body, contains('voice choices are kept'));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(await cancelled, isFalse);
      expect(attempts, 0);

      // 确认：确认键默认获得焦点，Enter 即确认。
      final Future<bool> confirmed = confirmAndDeleteMangaAudioVersion(
        context,
        host: _UnusedHost(),
        bookKey: 'vol-1',
        stopPlayback: (_) async {},
        busy: busy,
      );
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text(t.manga_audio_delete_title), findsNothing);
      expect(await confirmed, isFalse);
      expect(attempts, 1);
    });
  }
}
