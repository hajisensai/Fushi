// ignore_for_file: invalid_use_of_protected_member
import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/anki/anki_config_controls.dart';
import 'package:fushi/src/anki/anki_view_model.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/anki_settings_page.dart';
import 'package:fushi/src/platform/platform_providers.dart'
    show platformServicesProvider;
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_platform/fushi_channels.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/memory_prefs.dart';
import '../helpers/test_platform_services.dart';

/// 「Anki 应用」切换 / 刷新与在途的「创建并选用 Lapis」之间的并发：新的那次接管
/// 界面状态，旧的那次以 [LapisSetupOutcome.superseded] 收场——不弹失败、不再写
/// 牌组或设置、不覆盖新状态（PR #5240 接手）。
class _ControllableAnkiRepo extends BaseAnkiRepository {
  AnkiSettings _settings = const AnkiSettings();
  AnkiFetchResult nextResult = const AnkiFetchResult.success(
    decks: <AnkiDeck>[AnkiDeck(id: 1, name: 'Mining')],
    noteTypes: <AnkiNoteType>[
      AnkiNoteType(id: 2, name: 'Basic', fields: <String>['Front']),
    ],
  );
  Completer<AnkiFetchResult>? pendingFetch;
  Completer<bool>? pendingCreateNoteType;
  int createDeckCalls = 0;
  int saveSettingsCalls = 0;

  @override
  Future<AnkiSettings> loadSettings() async => _settings;

  @override
  Future<void> saveSettings(AnkiSettings s) async {
    saveSettingsCalls++;
    _settings = s;
  }

  @override
  Future<AnkiFetchResult> fetchConfiguration() async {
    final Completer<AnkiFetchResult>? pending = pendingFetch;
    if (pending != null) {
      pendingFetch = null;
      return pending.future;
    }
    if (nextResult case AnkiFetchSuccess(:final decks, :final noteTypes)) {
      _settings = _settings.copyWith(
        availableDecks: decks,
        availableNoteTypes: noteTypes,
      );
    }
    return nextResult;
  }

  @override
  Future<bool> createNoteType(AnkiNoteTypeTemplate template) async {
    final Completer<bool>? pending = pendingCreateNoteType;
    if (pending != null) {
      pendingCreateNoteType = null;
      return pending.future;
    }
    return false;
  }

  @override
  Future<bool> createDeck(String name) async {
    createDeckCalls++;
    return false;
  }

  @override
  Future<MineOutcome> mineEntry({
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async => const MineOutcome.notConfigured();

  @override
  Future<bool> isDuplicate(String expression, String reading) async => false;
}

class _TestAppModel extends AppModel {
  _TestAppModel(MemoryHost host) : super(testPlatformServices()) {
    wireMemoryHost(this, host);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MemoryHost host;

  setUp(() async {
    LocaleSettings.setLocale(AppLocale.zhCn);
    host = await openMemoryHost();
  });

  group('AnkiViewModel supersede', () {
    test('late stale fetch cannot overwrite a newer fetch result', () async {
      final Completer<AnkiFetchResult> slow = Completer<AnkiFetchResult>();
      final _ControllableAnkiRepo repo = _ControllableAnkiRepo()
        ..pendingFetch = slow;
      final AnkiViewModel vm = AnkiViewModel(repo);
      await Future<void>.delayed(Duration.zero);

      final Future<bool> first = vm.fetchConfiguration();
      final bool secondOk = await vm.fetchConfiguration();
      expect(secondOk, isTrue);
      expect(vm.state.errorMessage, isNull);

      slow.complete(
        const AnkiFetchResult.error(
          'old denial',
          code: AnkiErrorCode.permissionPermanentlyDenied,
        ),
      );
      expect(await first, isFalse);
      expect(vm.state.errorMessage, isNull);
      expect(vm.state.isFetching, isFalse);
    });

    test(
      'createLapisSetup superseded by a newer fetch is its own outcome and stops writing',
      () async {
        final Completer<bool> slowModel = Completer<bool>();
        final _ControllableAnkiRepo repo = _ControllableAnkiRepo()
          ..pendingCreateNoteType = slowModel;
        final AnkiViewModel vm = AnkiViewModel(repo);
        await Future<void>.delayed(Duration.zero);

        final Future<LapisSetupResult> lapis = vm.createLapisSetup();
        expect(await vm.fetchConfiguration(), isTrue);

        final int savesBefore = repo.saveSettingsCalls;
        slowModel.complete(true);
        final LapisSetupResult res = await lapis;
        expect(res.outcome, LapisSetupOutcome.superseded);
        expect(res.message, isNull);
        expect(repo.createDeckCalls, 0);
        expect(repo.saveSettingsCalls, savesBefore);
        expect(vm.state.errorMessage, isNull);
      },
    );

    test(
      'switching the Anki app mid-setup supersedes it, even when the old call then throws',
      () async {
        final List<MethodCall> calls = <MethodCall>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(FushiChannels.anki, (
              MethodCall call,
            ) async {
              calls.add(call);
              if (call.method == 'setAnkiApp') {
                return <String, Object?>{
                  'apps': <Object?>[],
                  'preferred':
                      (call.arguments as Map<Object?, Object?>)['package'],
                  'active': null,
                };
              }
              return null;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(FushiChannels.anki, null);
        });

        final Completer<bool> slowModel = Completer<bool>();
        final _ControllableAnkiRepo repo = _ControllableAnkiRepo()
          ..pendingCreateNoteType = slowModel;
        final AnkiViewModel vm = AnkiViewModel(repo);
        await Future<void>.delayed(Duration.zero);

        final Future<LapisSetupResult> lapis = vm.createLapisSetup();
        await vm.chooseAnkiDroidApp('io.github.pedrubik2000.kuma3');
        expect(
          calls.map((MethodCall c) => c.method),
          contains('setAnkiApp'),
          reason:
              'the user choice made while Lapis setup runs must reach native',
        );
        expect(vm.state.isFetching, isFalse);

        slowModel.completeError(
          PlatformException(code: 'CREATE_MODEL_FAILED', message: 'old target'),
        );
        final LapisSetupResult res = await lapis;
        expect(res.outcome, LapisSetupOutcome.superseded);
        expect(repo.createDeckCalls, 0);
        expect(vm.state.errorMessage, isNull);
      },
    );
  });

  group('Lapis setup result presentation', () {
    Future<GlobalKey<ScaffoldMessengerState>> pumpMessenger(
      WidgetTester tester,
    ) async {
      final GlobalKey<ScaffoldMessengerState> messengerKey =
          GlobalKey<ScaffoldMessengerState>();
      await tester.pumpWidget(
        TranslationProvider(
          child: MaterialApp(
            scaffoldMessengerKey: messengerKey,
            home: const Scaffold(body: SizedBox.shrink()),
          ),
        ),
      );
      return messengerKey;
    }

    testWidgets('superseded shows no snackbar at all', (
      WidgetTester tester,
    ) async {
      final GlobalKey<ScaffoldMessengerState> key = await pumpMessenger(tester);
      showLapisSetupResult(
        key.currentState!,
        const LapisSetupResult(LapisSetupOutcome.superseded),
      );
      await tester.pumpAndSettle();
      expect(find.byWidgetPredicate((Widget w) => w is SnackBar), findsNothing);
    });

    testWidgets(
      'only a permanent denial offers Open settings (BUG-2098 design)',
      (WidgetTester tester) async {
        final GlobalKey<ScaffoldMessengerState> key = await pumpMessenger(
          tester,
        );
        showLapisSetupResult(
          key.currentState!,
          const LapisSetupResult(
            LapisSetupOutcome.failed,
            'denied once',
            AnkiErrorCode.permissionDenied,
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byWidgetPredicate((Widget w) => w is SnackBar),
          findsOneWidget,
        );
        expect(find.text(t.anki_action_open_settings), findsNothing);

        key.currentState!.clearSnackBars();
        await tester.pumpAndSettle();
        showLapisSetupResult(
          key.currentState!,
          const LapisSetupResult(
            LapisSetupOutcome.failed,
            'denied forever',
            AnkiErrorCode.permissionPermanentlyDenied,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text(t.anki_action_open_settings), findsOneWidget);
      },
    );

    testWidgets('failed refresh does not pop the Create Lapis suggestion', (
      WidgetTester tester,
    ) async {
      final _ControllableAnkiRepo repo = _ControllableAnkiRepo()
        .._settings = const AnkiSettings(
          availableDecks: <AnkiDeck>[AnkiDeck(id: 1, name: 'Mining')],
          availableNoteTypes: <AnkiNoteType>[
            AnkiNoteType(id: 2, name: 'Basic', fields: <String>['Front']),
          ],
        )
        ..nextResult = const AnkiFetchResult.error(
          'perm denied',
          code: AnkiErrorCode.permissionPermanentlyDenied,
        );
      final AnkiViewModel vm = AnkiViewModel(repo);
      final _TestAppModel app = _TestAppModel(host);
      await tester.pumpWidget(
        ProviderScope(
          overrides: <Override>[
            appProvider.overrideWith((Ref ref) => app),
            platformServicesProvider.overrideWithValue(testPlatformServices()),
            ankiViewModelProvider.overrideWith((Ref ref) => vm),
          ],
          child: TranslationProvider(
            child: MaterialApp(
              home: Scaffold(
                body: ListView(
                  children: const <Widget>[
                    AnkiSettingsBody(row: AnkiSectionRow.fetch),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text(t.anki_fetch));
      await tester.pumpAndSettle();

      expect(find.text(t.anki_lapis_suggest_title), findsNothing);
    });
  });

  test('the Anki app picker never drops a choice while work is in flight', () {
    // 在途时 onChanged 直接 return 会把用户的选择静默吞掉；正确做法是交给
    // chooseAnkiDroidApp 顶掉在途的那次（设置页与 CLI 共用的入口
    // selectAnkiDroidApp 就走它）。
    final String page = File(
      'lib/src/pages/implementations/anki_settings_page.dart',
    ).readAsStringSync();
    final int start = page.indexOf('Widget _buildAnkiAppRow(');
    final int end = page.indexOf('\n  }\n', start);
    expect(start, greaterThan(-1));
    final String body = page.substring(start, end);
    expect(body, contains('selectAnkiDroidApp(ref, packageName)'));
    expect(body, isNot(contains('isFetching')));
  });
}
