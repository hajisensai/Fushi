import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/anki/anki_deck_reposition.dart';
import 'package:fushi/src/anki/anki_deck_reposition_dialogs.dart';
import 'package:fushi/src/anki/anki_deck_reposition_runner.dart';
import 'package:fushi/src/anki/anki_view_model.dart';
import 'package:fushi_anki/fushi_anki.dart';
import '../helpers/glass_unwrap.dart';

// 「按词频重排新卡」弹窗的行为守卫：
//   - 词典来源下没有装载词频词典 → 预览按钮禁用并给出原因；切到「笔记字段」
//     来源就能跑；
//   - 装载了词典时按名字渲染多选 chip，且勾选状态从设置里恢复；
//   - 设置页真的接了入口行（接线守卫），且非 AnkiConnect 后端置灰。

class _FakeRepo extends BaseAnkiRepository {
  _FakeRepo({required this.supported, AnkiSettings? settings})
    : _settings = settings ?? const AnkiSettings();

  final bool supported;
  AnkiSettings _settings;

  @override
  bool get supportsDeckReposition => supported;

  @override
  Future<AnkiSettings> loadSettings() async => _settings;

  @override
  Future<void> saveSettings(AnkiSettings s) async => _settings = s;

  @override
  Future<AnkiFetchResult> fetchConfiguration() async =>
      const AnkiFetchResult.error('unused');

  @override
  Future<MineOutcome> mineEntry({
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async => MineOutcome.failure('unused');

  @override
  Future<bool> isDuplicate(String expression, String reading) async => false;

  @override
  Future<bool> createNoteType(AnkiNoteTypeTemplate template) async => true;

  @override
  Future<bool> createDeck(String name) async => true;
}

const AnkiSettings _settings = AnkiSettings(
  selectedDeckId: 1,
  availableDecks: <AnkiDeck>[
    AnkiDeck(id: 1, name: 'Mining'),
    AnkiDeck(id: 2, name: 'Other'),
  ],
  repositionDictionaries: <String>['JPDB'],
);

Future<AnkiViewModel> _pumpDialog(
  WidgetTester tester, {
  required List<String> loaded,
}) async {
  final _FakeRepo repo = _FakeRepo(supported: true, settings: _settings);
  final AnkiViewModel vm = AnkiViewModel(repo);
  // 让 vm.state.settings 拿到牌组表（弹窗初始化只读一次快照）。
  await vm.setRepositionOptions(
    source: AnkiRepositionSource.dictionaries,
    dictionaries: const <String>['JPDB'],
    aggregate: 'harmonic',
    rareFirst: false,
  );
  late BuildContext hostContext;
  await tester.pumpWidget(
    TranslationProvider(
      child: MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (BuildContext ctx) {
              hostContext = ctx;
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    ),
  );
  showAnkiDeckRepositionDialog(
    hostContext,
    viewModel: vm,
    loadedFrequencyDictionaries: loaded,
  );
  await tester.pumpAndSettle();
  return vm;
}

void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.zhCn));

  test('BUG-4255：挖词目标 = Fushi 复习时进度不写「从 Anki 读取」', () {
    const AnkiRepositionProgress fetch = AnkiRepositionProgress(
      stage: AnkiRepositionStage.fetch,
    );
    for (final AnkiRepositionProgress? p in <AnkiRepositionProgress?>[
      null,
      fetch,
    ]) {
      final String srs = ankiRepositionProgressLabel(p, srsTarget: true);
      expect(srs, t.anki_reposition_progress_fetch_srs);
      expect(srs, isNot(contains('Anki')));
      expect(
        ankiRepositionProgressLabel(p, srsTarget: false),
        t.anki_reposition_progress_fetch,
      );
    }
    expect(t.anki_reposition_srs_order_hint, isNot(contains('Anki')));
  });

  // 反馈 aA3fKlAm45：手动整组重排会刷新已有卡的修改时间，别的设备未同步的学习进度
  // 会在下次同步时被覆盖——确认前必须把这个风险摆在预览里。
  group('预览弹窗的同步风险提示', () {
    AnkiRepositionPlan plan({required bool changed}) =>
        planCardPositions('Mining', <AnkiRepositionCard>[
          for (int i = 1; i <= 2; i++)
            AnkiRepositionCard(
              card: AnkiCardInfo(
                cardId: i,
                noteId: i,
                ord: 0,
                due: changed ? 3 - i : i,
                type: 0,
                queue: 0,
                modelName: 'Basic',
                deckName: 'Mining',
                fields: const <String, String>{},
              ),
              expression: 'w$i',
              rank: i,
            ),
        ]);

    Future<void> pumpPreview(
      WidgetTester tester,
      AnkiRepositionPlan p, {
      required bool srsTarget,
    }) async {
      late BuildContext hostContext;
      await tester.pumpWidget(
        TranslationProvider(
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (BuildContext ctx) {
                  hostContext = ctx;
                  return const SizedBox.shrink();
                },
              ),
            ),
          ),
        ),
      );
      unawaited(
        showAnkiRepositionPreviewDialog(hostContext, p, srsTarget: srsTarget),
      );
      await tester.pumpAndSettle();
    }

    final Finder warning = find.byKey(
      const Key('anki_reposition_sync_warning'),
    );

    testWidgets('Anki 牌组、有卡要写：显示', (WidgetTester tester) async {
      await pumpPreview(tester, plan(changed: true), srsTarget: false);
      expect(warning, findsOneWidget);
      expect(find.text(t.anki_reposition_sync_warning), findsOneWidget);
    });

    testWidgets('Fushi 复习牌组：不显示', (WidgetTester tester) async {
      await pumpPreview(tester, plan(changed: true), srsTarget: true);
      expect(warning, findsNothing);
    });

    testWidgets('一张都不写：不显示', (WidgetTester tester) async {
      await pumpPreview(tester, plan(changed: false), srsTarget: false);
      expect(warning, findsNothing);
    });
  });

  testWidgets('Anki 目标的弹窗仍显示 Anki 牌组选项提示', (WidgetTester tester) async {
    final AnkiViewModel vm = await _pumpDialog(
      tester,
      loaded: const <String>[],
    );
    expect(vm.repositionTargetsSrs, isFalse);
    expect(find.text(t.anki_reposition_gather_order_hint), findsOneWidget);
    expect(find.text(t.anki_reposition_srs_order_hint), findsNothing);
  });

  testWidgets('没有词频词典时预览禁用；切到笔记字段来源后可用', (WidgetTester tester) async {
    await _pumpDialog(tester, loaded: const <String>[]);
    expect(find.text(t.anki_reposition_dicts_none), findsOneWidget);
    FilledButton preview = tester.widget<FilledButton>(
      glassUnwrap<FilledButton>(
        find.byKey(const Key('anki_reposition_preview')),
      ),
    );
    expect(preview.onPressed, isNull);

    await tester.tap(find.text(t.anki_reposition_source_field));
    await tester.pumpAndSettle();
    expect(find.text(t.anki_reposition_source_field_hint), findsOneWidget);
    preview = tester.widget<FilledButton>(
      glassUnwrap<FilledButton>(
        find.byKey(const Key('anki_reposition_preview')),
      ),
    );
    expect(preview.onPressed, isNotNull);
  });

  testWidgets('按词典名渲染 chip，勾选状态从设置恢复，多本时显示复合方式', (WidgetTester tester) async {
    await _pumpDialog(tester, loaded: const <String>['JPDB', 'BCCWJ']);
    final FilterChip jpdb = tester.widget<FilterChip>(
      glassUnwrap<FilterChip>(
        find.byKey(const Key('anki_reposition_dict_JPDB')),
      ),
    );
    final FilterChip bccwj = tester.widget<FilterChip>(
      glassUnwrap<FilterChip>(
        find.byKey(const Key('anki_reposition_dict_BCCWJ')),
      ),
    );
    expect(jpdb.selected, isTrue);
    expect(bccwj.selected, isFalse);
    // 只勾一本：复合方式无意义，不显示。
    expect(find.byKey(const Key('anki_reposition_aggregate')), findsNothing);

    await tester.tap(find.byKey(const Key('anki_reposition_dict_BCCWJ')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('anki_reposition_aggregate')), findsOneWidget);
    final FilledButton preview = tester.widget<FilledButton>(
      glassUnwrap<FilledButton>(
        find.byKey(const Key('anki_reposition_preview')),
      ),
    );
    expect(preview.onPressed, isNotNull);
  });

  test('view model 的支持位随后端走', () {
    expect(
      AnkiViewModel(_FakeRepo(supported: false)).supportsDeckReposition,
      isFalse,
    );
    expect(
      AnkiViewModel(_FakeRepo(supported: true)).supportsDeckReposition,
      isTrue,
    );
  });

  test('接线守卫：设置页接了入口行并按后端能力置灰', () {
    final String page = File(
      'lib/src/pages/implementations/anki_settings_page.dart',
    ).readAsStringSync();
    expect(page, contains('_buildDeckRepositionRow(vm)'));
    // 门控 = 后端类型支持 且 探测没有明确说不能（新版 AnkiConnect 缺原生
    // scheduling.repositionNewCards 时置灰并给版本提示，BUG-4111）。
    expect(page, contains('vm.canRepositionDeck'));
    expect(page, contains('probeDeckReposition()'));
    expect(page, contains('t.anki_reposition_ankiconnect_unsupported'));
    expect(page, contains('showAnkiDeckRepositionDialog('));
  });
}
